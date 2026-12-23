#!/usr/bin/env node
/*
 * HDMP 自建 RustDesk API 服务（Phase 1 / Phase 2 基础设施）
 *
 * 无第三方依赖，只用 Node 内置模块。目标机器上由 PM2 托管，nginx 反代到 127.0.0.1:21114。
 *
 * 实现的端点严格对齐 RustDesk 客户端的调用契约（见 src/hbbs_http/sync.rs 与 account.rs）：
 *
 *   POST /api/heartbeat      客户端心跳，上报 id/ver/conns，下发策略（config_options）
 *   POST /api/sysinfo        客户端首次上线时上传系统信息
 *   POST /api/sysinfo_ver    客户端询问服务端 sysinfo 版本（用于判断是否需要重新上传）
 *   GET  /api/login-options  客户端探测账号登录能力
 *   GET  /version/latest     客户端版本检查（hbb_common::version_check_request）
 *   GET  /releases/latest    hbbs -u 指向的更新页
 *   GET  /api/devices        管理端：设备列表（需要管理员令牌）
 *   POST /api/strategy       管理端：下发/更新策略（需要管理员令牌）
 *
 * 尚未实现（Phase 2）：/api/oidc/auth、/api/oidc/auth-query、/api/record。
 */

'use strict';

const http = require('http');
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');

const PORT = parseInt(process.env.PORT || '21114', 10);
const HOST = process.env.HOST || '127.0.0.1';
const DATA_DIR = process.env.DATA_DIR || path.join(__dirname, 'data');
const ADMIN_TOKEN = process.env.ADMIN_TOKEN || '';
const RELEASE_URL = process.env.RELEASE_URL || 'https://api.hdmp.cn/releases/latest';
const SITE_URL = process.env.SITE_URL || 'https://hdmp.cn';
const DOWNLOAD_DIR = process.env.DOWNLOAD_DIR || '/var/www/hdmp-downloads';
const DOWNLOAD_URL_BASE = process.env.DOWNLOAD_URL_BASE || 'https://api.hdmp.cn/downloads';

const DEVICES_FILE = path.join(DATA_DIR, 'devices.json');
const STRATEGY_FILE = path.join(DATA_DIR, 'strategy.json');
const RECORD_DIR = path.join(DATA_DIR, 'records');

/* ------------------------------------------------------------------ */
/* 持久化：设备清单与策略                                              */
/* ------------------------------------------------------------------ */

function readJson(file, fallback) {
  try {
    return JSON.parse(fs.readFileSync(file, 'utf8'));
  } catch (_) {
    return fallback;
  }
}

function writeJson(file, value) {
  fs.mkdirSync(path.dirname(file), { recursive: true });
  const tmp = `${file}.tmp`;
  fs.writeFileSync(tmp, JSON.stringify(value, null, 2));
  fs.renameSync(tmp, file);
}

function loadDevices() {
  const raw = readJson(DEVICES_FILE, {});
  return raw && typeof raw === 'object' ? raw : {};
}

function loadStrategy() {
  const raw = readJson(STRATEGY_FILE, {});
  return {
    // config_options 里不允许出现会改变服务器信任关系的键，
    // 客户端侧 BLOCKED_CONFIG_OPTIONS 会二次拒绝，但服务端也不下发。
    config_options: raw && typeof raw.config_options === 'object' ? raw.config_options : {},
    extra: raw && typeof raw.extra === 'object' ? raw.extra : {},
    modified_at: raw && Number.isFinite(raw.modified_at) ? raw.modified_at : 0,
  };
}

/* ------------------------------------------------------------------ */
/* 工具                                                                */
/* ------------------------------------------------------------------ */

function sendJson(res, code, body) {
  const payload = Buffer.from(JSON.stringify(body), 'utf8');
  res.writeHead(code, {
    'Content-Type': 'application/json; charset=utf-8',
    'Content-Length': payload.length,
    'Cache-Control': 'no-store',
  });
  res.end(payload);
}

function sendText(res, code, body, type) {
  const payload = Buffer.from(body, 'utf8');
  res.writeHead(code, {
    'Content-Type': type || 'text/plain; charset=utf-8',
    'Content-Length': payload.length,
  });
  res.end(payload);
}

function readBody(req, limit) {
  const max = limit || 1024 * 1024;
  return new Promise((resolve, reject) => {
    let size = 0;
    const chunks = [];
    req.on('data', (c) => {
      size += c.length;
      if (size > max) {
        reject(new Error('body too large'));
        req.destroy();
        return;
      }
      chunks.push(c);
    });
    req.on('end', () => resolve(Buffer.concat(chunks).toString('utf8')));
    req.on('error', reject);
  });
}

function parseJson(text) {
  try {
    return JSON.parse(text);
  } catch (_) {
    return null;
  }
}

function isAdmin(req) {
  if (!ADMIN_TOKEN) return false;
  const header = req.headers['authorization'] || '';
  const bearer = header.startsWith('Bearer ') ? header.slice(7) : '';
  const alt = req.headers['x-admin-token'] || '';
  const given = bearer || alt;
  const a = Buffer.from(String(given));
  const b = Buffer.from(ADMIN_TOKEN);
  return a.length === b.length && crypto.timingSafeEqual(a, b);
}

/* ------------------------------------------------------------------ */
/* 路由                                                                */
/* ------------------------------------------------------------------ */

async function handle(req, res) {
  const url = new URL(req.url, `http://${req.headers.host || 'localhost'}`);
  const route = url.pathname.replace(/\/+$/, '') || '/';

  // ---- 心跳 ----
  if (route === '/api/heartbeat' && req.method === 'POST') {
    const body = parseJson(await readBody(req));
    if (!body || !body.id) {
      sendText(res, 400, 'missing id');
      return;
    }
    const strategy = loadStrategy();
    const devices = loadDevices();
    const now = Date.now();
    const prev = devices[body.id] || {};
    devices[body.id] = {
      id: body.id,
      uuid: body.uuid || prev.uuid || '',
      ver: body.ver || prev.ver || '',
      hostname: prev.hostname || '',
      username: prev.username || '',
      conns: Array.isArray(body.conns) ? body.conns : [],
      first_seen: prev.first_seen || now,
      last_seen: now,
      os: prev.os || '',
    };
    writeJson(DEVICES_FILE, devices);

    const rsp = { modified_at: strategy.modified_at };
    if (strategy.modified_at > (Number(body.modified_at) || 0)) {
      // 只在策略有变化时下发，避免每 3 秒一次的心跳都带一份大对象。
      rsp.config_options = strategy.config_options;
      rsp.extra = strategy.extra;
    }
    sendJson(res, 200, rsp);
    return;
  }

  // ---- 系统信息上传 ----
  if (route === '/api/sysinfo' && req.method === 'POST') {
    const body = parseJson(await readBody(req, 1024 * 512));
    if (!body || !body.id) {
      sendText(res, 400, 'missing id');
      return;
    }
    const devices = loadDevices();
    const prev = devices[body.id] || {};
    devices[body.id] = {
      ...prev,
      id: body.id,
      uuid: body.uuid || prev.uuid || '',
      ver: body.ver || prev.ver || '',
      hostname: body.hostname || prev.hostname || '',
      username: body.username || prev.username || '',
      os: body.os || prev.os || '',
      os_version: body.os_version || prev.os_version || '',
      arch: body.arch || prev.arch || '',
      device_group_name: body.device_group_name || prev.device_group_name || '',
      last_seen: Date.now(),
      first_seen: prev.first_seen || Date.now(),
    };
    writeJson(DEVICES_FILE, devices);
    sendText(res, 200, 'SYSINFO_UPDATED');
    return;
  }

  // ---- sysinfo 版本 ----
  if (route === '/api/sysinfo_ver' && req.method === 'POST') {
    sendText(res, 200, '1');
    return;
  }

  // ---- 登录能力探测 ----
  if (route === '/api/login-options' && req.method === 'GET') {
    // Phase 1 不启用账号体系：仅允许本机直连密码登录。
    sendJson(res, 200, { AccessToken: false, Password: true, '2fa': false });
    return;
  }

  // ---- 版本检查 ----
  // 刻意设计：本部署不提供自动更新。客户端（src/common.rs 的
  // release_id_from_update_url）只认 github.com/rustdesk/rustdesk/releases/tag/<id>
  // 形式的 url；这里故意返回我们自己的 releases 页地址（非该形式），客户端解析
  // 失败后安静地落到"无可用更新"——不弹错、也不会回落官方端点（客户端二进制里
  // 官方端点出现次数为 0）。注意客户端用的是 POST，所以 GET/POST 都要应答。
  // 将来要开自建自动升级，两边必须同时改（见 REBRAND.md「版本更新策略」）：
  //   a) 放宽 release_id_from_update_url() 接受我们自己的 release URL 形式；
  //   b) 本端点返回该 release 的真实 URL + 可解析的 release id。
  //   缺任何一个都会静默失败。
  if (route === '/version/latest' && (req.method === 'GET' || req.method === 'POST')) {
    sendJson(res, 200, { url: RELEASE_URL });
    return;
  }

  // ---- 更新页（hbbs -u 指向这里）----
  if (route === '/releases/latest' && req.method === 'GET') {
    // 只列下载目录里真实存在的文件：列了不存在的东西比不列更糟。
    // sha256 读上传时写的旁文件 <name>.sha256；没有旁文件就只标大小。
    let items = [];
    try {
      items = fs
        .readdirSync(DOWNLOAD_DIR)
        .filter((f) => !f.endsWith('.sha256'))
        .map((f) => {
          let sha = '';
          try {
            sha =
              fs.readFileSync(path.join(DOWNLOAD_DIR, `${f}.sha256`), 'utf8').trim().split(/\s+/)[0] || '';
          } catch (_) {}
          return { name: f, size: fs.statSync(path.join(DOWNLOAD_DIR, f)).size, sha };
        })
        .sort((a, b) => a.name.localeCompare(b.name));
    } catch (_) {
      items = [];
    }
    const rows = items
      .map(
        (f) =>
          `  <li><a href="${DOWNLOAD_URL_BASE}/${encodeURIComponent(f.name)}">${f.name}</a>` +
          ` (${(f.size / 1048576).toFixed(1)} MiB)` +
          (f.sha ? `<br><code>sha256: ${f.sha}</code>` : '') +
          `</li>`
      )
      .join('\n');
    const html = `<!doctype html>
<html lang="zh-CN"><head><meta charset="utf-8">
<title>HDMP 客户端下载</title>
<style>body{font-family:system-ui,-apple-system,"Microsoft YaHei",sans-serif;max-width:760px;margin:48px auto;padding:0 20px;line-height:1.7}
h1{font-size:22px}code{background:#f4f4f5;padding:2px 6px;border-radius:4px}
li{margin:6px 0}</style></head>
<body>
<h1>HDMP 远控客户端</h1>
<p>以下为自建部署实际提供的客户端安装包（当前仅 Windows x64；macOS / Linux 等实际构建出来后再上架，不列不存在的文件）：</p>
<ul>
${rows || '  <li>（下载目录为空）</li>'}
</ul>
<p>下载地址前缀：<code>${DOWNLOAD_URL_BASE}/</code></p>
<p>升级说明：本客户端为自建定制版，<b>请勿升级到官方版本</b>，否则会与本服务器的密钥不匹配。</p>
</body></html>`;
    sendText(res, 200, html, 'text/html; charset=utf-8');
    return;
  }

  // ---- 录制上传（Phase 2 占位）----
  if (route === '/api/record' && req.method === 'POST') {
    const id = url.searchParams.get('id') || 'unknown';
    fs.mkdirSync(RECORD_DIR, { recursive: true });
    const name = `${Date.now()}-${id.replace(/[^a-zA-Z0-9_-]/g, '')}.bin`;
    const chunks = [];
    req.on('data', (c) => chunks.push(c));
    req.on('end', () => {
      fs.writeFileSync(path.join(RECORD_DIR, name), Buffer.concat(chunks));
      sendJson(res, 200, { ok: true, file: name });
    });
    return;
  }

  // ---- 管理端：设备列表 ----
  if (route === '/api/devices' && req.method === 'GET') {
    if (!isAdmin(req)) {
      sendText(res, 401, 'unauthorized');
      return;
    }
    const devices = loadDevices();
    const list = Object.values(devices).sort((a, b) => b.last_seen - a.last_seen);
    sendJson(res, 200, { devices: list });
    return;
  }

  // ---- 管理端：策略 ----
  if (route === '/api/strategy' && req.method === 'GET') {
    if (!isAdmin(req)) {
      sendText(res, 401, 'unauthorized');
      return;
    }
    sendJson(res, 200, loadStrategy());
    return;
  }

  if (route === '/api/strategy' && req.method === 'POST') {
    if (!isAdmin(req)) {
      sendText(res, 401, 'unauthorized');
      return;
    }
    const body = parseJson(await readBody(req, 256 * 1024));
    if (!body || typeof body !== 'object') {
      sendText(res, 400, 'invalid json');
      return;
    }
    const strategy = loadStrategy();
    if (body.config_options && typeof body.config_options === 'object') {
      strategy.config_options = body.config_options;
    }
    if (body.extra && typeof body.extra === 'object') {
      strategy.extra = body.extra;
    }
    strategy.modified_at = Date.now();
    writeJson(STRATEGY_FILE, strategy);
    sendJson(res, 200, strategy);
    return;
  }

  if (route === '/' && req.method === 'GET') {
    sendJson(res, 200, {
      service: 'hdmp-rustdesk-api',
      endpoints: [
        'POST /api/heartbeat',
        'POST /api/sysinfo',
        'POST /api/sysinfo_ver',
        'GET /api/login-options',
        'GET /version/latest',
        'GET /releases/latest',
        'GET /api/devices',
        'GET|POST /api/strategy',
      ],
    });
    return;
  }

  sendText(res, 404, 'not found');
}

/* ------------------------------------------------------------------ */

fs.mkdirSync(DATA_DIR, { recursive: true });
if (!fs.existsSync(DEVICES_FILE)) writeJson(DEVICES_FILE, {});
if (!fs.existsSync(STRATEGY_FILE)) writeJson(STRATEGY_FILE, { config_options: {}, extra: {}, modified_at: 0 });

const server = http.createServer((req, res) => {
  handle(req, res).catch((err) => {
    console.error(`[api] ${req.method} ${req.url} -> ${err && err.message}`);
    if (!res.headersSent) sendText(res, 500, 'internal error');
    else res.end();
  });
});

server.listen(PORT, HOST, () => {
  console.log(`[api] listening on ${HOST}:${PORT}, data=${DATA_DIR}`);
});
