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

// 部署时写在同目录 .env（600 权限）里的私密配置，不进版本库。
function loadEnvFile() {
  let raw;
  try {
    raw = fs.readFileSync(path.join(__dirname, '.env'), 'utf8');
  } catch (_) {
    return;
  }
  for (const line of raw.split(/\r?\n/)) {
    const m = line.match(/^\s*([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*?)\s*$/);
    if (!m) continue;
    let value = m[2];
    if (
      (value.startsWith('"') && value.endsWith('"')) ||
      (value.startsWith("'") && value.endsWith("'"))
    ) {
      value = value.slice(1, -1);
    }
    if (process.env[m[1]] === undefined) process.env[m[1]] = value;
  }
}
loadEnvFile();

const PORT = parseInt(process.env.PORT || '21114', 10);
const HOST = process.env.HOST || '127.0.0.1';
const DATA_DIR = process.env.DATA_DIR || path.join(__dirname, 'data');
const ADMIN_TOKEN = process.env.ADMIN_TOKEN || '';
const RELEASE_URL = process.env.RELEASE_URL || 'https://api.hdmp.cn/releases/latest';
const SITE_URL = process.env.SITE_URL || 'https://hdmp.cn';
const DOWNLOAD_DIR = process.env.DOWNLOAD_DIR || '/var/www/hdmp-downloads';
const DOWNLOAD_URL_BASE = process.env.DOWNLOAD_URL_BASE || 'https://api.hdmp.cn/downloads';

// 下载页访问密码。为空时保持原样（页面和文件全部公开）；设置后：
// 未带有效会话 cookie 的访问只看到登录页，静态文件由 nginx 的 auth_request
// 调 /auth/download-check 校验，通过才放行。
const DOWNLOAD_PASSWORD = process.env.DOWNLOAD_PASSWORD || '';
const DOWNLOAD_SESSION_TTL = parseInt(process.env.DOWNLOAD_SESSION_TTL || '43200', 10);
const DL_COOKIE = 'hdmp_dl';
const DL_LOGIN_MAX_FAILS = 10;
const DL_LOGIN_LOCK_MS = 15 * 60 * 1000;

const DEVICES_FILE = path.join(DATA_DIR, 'devices.json');
const STRATEGY_FILE = path.join(DATA_DIR, 'strategy.json');
const RECORD_DIR = path.join(DATA_DIR, 'records');

// 下载目录里的文件名对普通用户不直观（.deb / .dmg / .AppImage / .exe 混在一起），
// 这里按扩展名反查它到底是哪个系统、哪种 CPU、要不要安装。
const ARTIFACT_TYPES = {
  '.dmg': {
    platform: 'macOS',
    format: '磁盘镜像 (.dmg)',
    note: '双击挂载后把 RemoteDesk 拖进「应用程序」文件夹。本包未做 Apple 公证，首次打开请右键选择「打开」，或在终端执行 xattr -dr com.apple.quarantine /Applications/RemoteDesk.app',
  },
  '.deb': {
    platform: 'Linux',
    format: 'Debian/Ubuntu 安装包 (.deb)',
    note: '安装：sudo dpkg -i &lt;本文件&gt;；若提示缺依赖，先执行 sudo apt -f install',
  },
  '.appimage': {
    platform: 'Linux',
    format: '免安装绿色版 (.AppImage)',
    note: '免安装：chmod +x &lt;本文件&gt; 后直接运行。Ubuntu 24.04 可能需要 libfuse2，或用 --appimage-extract-and-run 启动',
  },
  '.exe': {
    platform: 'Windows',
    format: 'Windows 单文件版 (.exe)',
    note: '双击即可运行（自解压到本地目录，无需安装向导）；首次运行会弹出安装页，点「安装」并确认一次 UAC，把 RemoteDesk 注册为系统服务（开机自启）——不安装服务就无法在锁屏/登录界面被远控。已装过服务的机器再双击直接进主界面',
  },
  '.msi': {
    platform: 'Windows',
    format: 'Windows 安装包 (.msi)',
    note: 'MSI 安装：把 RemoteDesk 装进系统目录并注册为系统服务（开机自启）。必须安装服务才能在锁屏/登录界面被远控——鼠标点击与自动输入密码都依赖服务启动的 winlogon 权限进程',
  },
};

const PLATFORM_ORDER = ['Windows', 'macOS', 'Linux'];

function escapeHtml(s) {
  return String(s)
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;');
}

function describeArtifact(name) {
  const ext = (name.match(/\.([A-Za-z0-9]+)$/) || [])[1];
  const type = ext ? ARTIFACT_TYPES['.' + ext.toLowerCase()] : undefined;
  if (!type) return null;
  const isArm = /aarch64|arm64/i.test(name);
  const isX64 = /x86_64|amd64|x64/i.test(name);
  let arch = '';
  if (type.platform === 'macOS') {
    arch = isArm ? 'Apple Silicon (M 系列)' : isX64 ? 'Intel Mac' : '';
  } else if (type.platform === 'Linux') {
    arch = isArm ? 'ARM64 (ARM 主机)' : isX64 ? 'x86_64 (AMD/Intel)' : '';
  } else if (type.platform === 'Windows') {
    arch = isArm ? 'Windows ARM64' : 'Windows 10/11 64 位 (x64)';
  }
  const version = (name.match(/(\d+\.\d+\.\d+)/) || [])[1] || '';
  // The controlled-side-only build ships as its own Windows file. The generic .exe
  // note describes a build that can also control other machines, so it needs its
  // own label and wording.
  if (type.platform === 'Windows' && /host-only/i.test(name)) {
    return {
      platform: type.platform,
      format: 'Windows 仅被控端单文件版 (.exe)',
      arch,
      version,
      note: '仅被控端版本：只能被别人远程控制，不能主动控制其他电脑。界面保留本机 ID 与密码，被连上时自动接受。双击即可运行（自解压到本地目录，无需安装向导）；首次运行会弹出安装页，点「安装」并确认一次 UAC，把 RemoteDesk 注册为系统服务（开机自启）——不安装服务就无法在锁屏/登录界面被远控。已装过服务的机器再双击直接进主界面',
    };
  }
  return { platform: type.platform, format: type.format, arch, version, note: type.note };
}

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
/* 下载页访问密码                                                      */
/* ------------------------------------------------------------------ */

function safeEqual(a, b) {
  const x = Buffer.from(String(a));
  const y = Buffer.from(String(b));
  return x.length === y.length && crypto.timingSafeEqual(x, y);
}

function dlSessionSecret() {
  return crypto
    .createHash('sha256')
    .update('hdmp-download-session|' + DOWNLOAD_PASSWORD)
    .digest();
}

function makeDlSession() {
  const exp = Math.floor(Date.now() / 1000) + DOWNLOAD_SESSION_TTL;
  const sig = crypto
    .createHmac('sha256', dlSessionSecret())
    .update(String(exp))
    .digest('base64url');
  return `${exp}.${sig}`;
}

function validDlSession(token) {
  if (!token) return false;
  const parts = String(token).split('.');
  if (parts.length !== 2) return false;
  const [exp, sig] = parts;
  if (!/^\d+$/.test(exp) || Number(exp) * 1000 < Date.now()) return false;
  const want = crypto
    .createHmac('sha256', dlSessionSecret())
    .update(exp)
    .digest('base64url');
  return safeEqual(sig, want);
}

function cookieValue(req, name) {
  for (const part of String(req.headers.cookie || '').split(';')) {
    const [key, ...rest] = part.trim().split('=');
    if (key === name) return decodeURIComponent(rest.join('='));
  }
  return '';
}

function downloadAuthorized(req) {
  if (!DOWNLOAD_PASSWORD) return true;
  return validDlSession(cookieValue(req, DL_COOKIE));
}

function clientIp(req) {
  return String(req.headers['x-real-ip'] || req.socket.remoteAddress || 'unknown');
}

// 同一 IP 连续失败太多次就临时锁住，避免密码被在线猜解。
const dlLoginFails = new Map();

function dlLoginLocked(ip) {
  const rec = dlLoginFails.get(ip);
  if (!rec) return false;
  if (Date.now() > rec.until) {
    dlLoginFails.delete(ip);
    return false;
  }
  return rec.count >= DL_LOGIN_MAX_FAILS;
}

function recordDlLoginFail(ip) {
  if (dlLoginFails.size > 10000) {
    for (const [key, rec] of dlLoginFails) {
      if (Date.now() > rec.until) dlLoginFails.delete(key);
    }
  }
  const rec = dlLoginFails.get(ip) || { count: 0, until: 0 };
  rec.count += 1;
  rec.until = Date.now() + DL_LOGIN_LOCK_MS;
  dlLoginFails.set(ip, rec);
}

function downloadLoginHtml(message) {
  return `<!doctype html>
<html lang="zh-CN"><head><meta charset="utf-8">
<meta name="robots" content="noindex,nofollow">
<title>HDMP 客户端下载 - 访问验证</title>
<style>body{font-family:system-ui,-apple-system,"Microsoft YaHei",sans-serif;max-width:420px;margin:88px auto;padding:0 20px;line-height:1.7}
h1{font-size:20px}input{width:100%;box-sizing:border-box;padding:9px 12px;font-size:15px;border:1px solid #d4d4d8;border-radius:6px}
button{width:100%;margin-top:12px;padding:10px;font-size:15px;border:0;border-radius:6px;background:#4f46e5;color:#fff;cursor:pointer}
.err{color:#b91c1c;font-size:14px}.hint{color:#71717a;font-size:13px}</style></head>
<body>
<h1>HDMP 远控客户端</h1>
<p>该下载页仅供内部使用，请输入访问密码。</p>
${message ? `<p class="err">${escapeHtml(message)}</p>` : ''}
<form method="post" action="/auth/download-login">
<input type="password" name="password" placeholder="访问密码" autofocus required>
<button type="submit">进入下载页</button>
</form>
<p class="hint">连续输错 ${DL_LOGIN_MAX_FAILS} 次会临时锁定 ${DL_LOGIN_LOCK_MS / 60000} 分钟。</p>
</body></html>`;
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
      // 客户端只解析 rsp.strategy（src/hbbs_http/sync.rs 的 rsp.remove("strategy")），
      // 顶层的 config_options/extra 会被整个丢弃；顶层字段保留只为不破坏既有调用方。
      rsp.strategy = { config_options: strategy.config_options, extra: strategy.extra };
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

  // ---- 下载页访问密码 ----
  if (route === '/auth/download-login') {
    const ip = clientIp(req);
    if (dlLoginLocked(ip)) {
      sendText(res, 429, downloadLoginHtml('尝试次数过多，请稍后再试。'), 'text/html; charset=utf-8');
      return;
    }
    if (req.method === 'GET' || req.method === 'HEAD') {
      sendText(res, 200, downloadLoginHtml(), 'text/html; charset=utf-8');
      return;
    }
    if (req.method !== 'POST') {
      sendText(res, 405, 'method not allowed');
      return;
    }
    const form = new URLSearchParams(await readBody(req, 64 * 1024));
    if (!safeEqual(form.get('password') || '', DOWNLOAD_PASSWORD)) {
      recordDlLoginFail(ip);
      sendText(res, 401, downloadLoginHtml('密码不正确。'), 'text/html; charset=utf-8');
      return;
    }
    dlLoginFails.delete(ip);
    res.writeHead(302, {
      Location: '/releases/latest',
      'Set-Cookie': `${DL_COOKIE}=${encodeURIComponent(
        makeDlSession()
      )}; Path=/; Max-Age=${DOWNLOAD_SESSION_TTL}; HttpOnly; SameSite=Lax; Secure`,
      'Cache-Control': 'no-store',
    });
    res.end();
    return;
  }

  // nginx 的 auth_request 后端：2xx 放行，其余拒绝。
  if (route === '/auth/download-check') {
    res.writeHead(downloadAuthorized(req) ? 204 : 401, { 'Cache-Control': 'no-store' });
    res.end();
    return;
  }

  if (route === '/auth/download-logout' && req.method === 'POST') {
    res.writeHead(302, {
      Location: '/auth/download-login',
      'Set-Cookie': `${DL_COOKIE}=; Path=/; Max-Age=0; HttpOnly; SameSite=Lax; Secure`,
    });
    res.end();
    return;
  }

  // ---- 更新页（hbbs -u 指向这里）----
  if (route === '/releases/latest' && req.method === 'GET') {
    if (!downloadAuthorized(req)) {
      sendText(res, 200, downloadLoginHtml(), 'text/html; charset=utf-8');
      return;
    }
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
    // 按平台分组，组内保持文件名排序；每个文件带上系统/架构/格式标注。
    const groups = new Map();
    for (const f of items) {
      const desc = describeArtifact(f.name);
      const key = desc ? desc.platform : '其他';
      if (!groups.has(key)) groups.set(key, []);
      groups.get(key).push({ ...f, desc });
    }
    const groupKeys = [...groups.keys()].sort((a, b) => {
      const ia = PLATFORM_ORDER.indexOf(a);
      const ib = PLATFORM_ORDER.indexOf(b);
      return (ia < 0 ? 99 : ia) - (ib < 0 ? 99 : ib);
    });
    const rows = groupKeys
      .map((key) => {
        const list = groups
          .get(key)
          .map((f) => {
            const d = f.desc;
            const tags = [];
            if (d) {
              tags.push(d.format);
              if (d.arch) tags.push(d.arch);
              if (d.version) tags.push('版本 ' + d.version);
            }
            return (
              `  <li><a href="${DOWNLOAD_URL_BASE}/${encodeURIComponent(f.name)}">${escapeHtml(f.name)}</a>` +
              (tags.length ? ` <span class="tag">${escapeHtml(tags.join(' · '))}</span>` : '') +
              ` <span class="size">${(f.size / 1048576).toFixed(1)} MiB</span>` +
              (d ? `<br><span class="note">${d.note}</span>` : '') +
              (f.sha ? `<br><code>sha256: ${f.sha}</code>` : '') +
              `</li>`
            );
          })
          .join('\n');
        return `<h2>${escapeHtml(key)}</h2>\n<ul>\n${list}\n</ul>`;
      })
      .join('\n');
    const html = `<!doctype html>
<html lang="zh-CN"><head><meta charset="utf-8">
<title>HDMP 客户端下载</title>
<style>body{font-family:system-ui,-apple-system,"Microsoft YaHei",sans-serif;max-width:820px;margin:48px auto;padding:0 20px;line-height:1.7}
h1{font-size:22px}h2{font-size:18px;margin:28px 0 6px;padding-bottom:6px;border-bottom:1px solid #e4e4e7}
code{background:#f4f4f5;padding:2px 6px;border-radius:4px}
li{margin:10px 0}.tag{color:#4f46e5;font-size:13px}.size{color:#71717a;font-size:13px}.note{color:#52525b;font-size:13px}</style></head>
<body>
<h1>HDMP 远控客户端</h1>
<p>以下为自建部署实际提供的客户端安装包（只列出下载目录中真实存在的文件）。每个文件后面的标注说明了它对应的<b>操作系统</b>、<b>CPU 架构</b>和<b>安装方式</b>，请按自己的系统选择：</p>
${rows || '<p>（下载目录为空）</p>'}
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
// 空策略（modified_at = 0）等于什么都不下发：客户端只在 modified_at 变大时才收到策略。
// 缺文件时直接种一条默认策略，锁屏/登录界面的自动输入密码默认开启。
if (!fs.existsSync(STRATEGY_FILE)) {
  writeJson(STRATEGY_FILE, {
    config_options: { 'allow-logon-screen-password': 'Y' },
    extra: {},
    modified_at: Date.now(),
  });
}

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
