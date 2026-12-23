# HDMP 客户端 API 服务

RustDesk 客户端除了连 ID 服务器（hbbs）和中继（hbbr），还会向 **API 服务器**发几类 HTTP 请求。
本目录实现这些端点，构成"自建服务端"的后台层，也是后续团队功能（设备清单 / 策略下发 / 账号体系）的落点。

- 服务实现：`server.js`（Node.js，**零第三方依赖**）
- 托管方式：PM2（与同机已有的业务站点共用 PM2）
- 监听：`127.0.0.1:21114`（不对公网暴露，由 nginx 反代到 `api.hdmp.cn`）

## 端点契约

契约来自 RustDesk 客户端源码，不是猜的：

| 端点 | 方法 | 客户端调用处 | 说明 |
|---|---|---|---|
| `/api/heartbeat` | POST | `src/hbbs_http/sync.rs:256` | 心跳。上报 `id`/`uuid`/`ver`/`conns`/`modified_at`；返回 `modified_at` 与策略 `config_options` |
| `/api/sysinfo` | POST | `src/hbbs_http/sync.rs:222` | 首次上线上传系统信息，返回 `SYSINFO_UPDATED` |
| `/api/sysinfo_ver` | POST | `src/hbbs_http/sync.rs:204` | 服务端 sysinfo 版本号 |
| `/api/login-options` | GET | `src/hbbs_http/account.rs` | 账号登录能力探测 |
| `/version/latest` | GET | `libs/hbb_common/src/lib.rs:511` | 客户端版本检查，返回 `{"url": "..."}` |
| `/releases/latest` | GET | hbbs 的 `-u` 参数 | 更新下载页 |
| `/api/record` | POST | `src/common.rs` 录制上传 | Phase 2 占位（当前仅落盘） |

### 心跳返回体的字段含义

```jsonc
{
  "modified_at": 1737000000000,   // 策略版本；客户端带旧值上来时才下发 config_options
  "config_options": {              // 下发给客户端的策略选项
    "allow-remote-config-change": "Y"
  },
  "extra": {}
}
```

**服务端不要下发会改变信任关系的选项。** 客户端侧有一份黑名单
（`src/hbbs_http/sync.rs:310` `BLOCKED_CONFIG_OPTIONS`），包含
`custom-rendezvous-server`、`rendezvous-servers`、`api-server`、`relay-server`、`key`、
`allow-insecure-tls-fallback`、`allow-websocket` 等——这些键会被客户端直接拒绝并打日志。
也就是说**服务端无法把客户端改指到别的服务器**，这是刻意的设计。

## 设备清单

`data/devices.json` 记录每台客户端的上报信息（id、uuid、版本、主机名、用户名、首次/最近上线时间）。
管理端接口（需要 `ADMIN_TOKEN`）：

```bash
curl -H "Authorization: Bearer $ADMIN_TOKEN" https://api.hdmp.cn/api/devices
```

## 策略下发

策略文件 `data/strategy.json`：

```json
{
  "config_options": {
    "allow-remote-config-change": "Y",
    "stop-service": "N"
  },
  "extra": {},
  "modified_at": 1737000000000
}
```

改完直接 `POST /api/strategy`（带管理员令牌）会更新文件并把 `modified_at` 置为当前时间，
客户端下一次心跳就会收到新策略。**只有 `modified_at` 变化时才会下发**，避免每 3 秒的心跳都带一份大对象。

## 部署

见 `../deploy/setup-api.sh`。要点：

- `ADMIN_TOKEN` 用环境变量注入，不要写进仓库：
  ```bash
  ADMIN_TOKEN='<随机串>' pm2 restart hdmp-rustdesk-api --update-env
  ```
- nginx 反代到 `127.0.0.1:21114`，证书用 certbot 签发 `api.hdmp.cn`
- 证书签发**需要先把 `api.hdmp.cn` 的 A 记录指向服务器**（HTTP-01 校验依赖公网可达）

## Phase 2 待办

- `/api/oidc/auth` + `/api/oidc/auth-query`：账号登录（客户端 `src/hbbs_http/account.rs` 已有完整调用）
- `/api/record`：录制文件上传与归档
- 设备分组 / 策略按组下发
- 管理后台（Web UI）
