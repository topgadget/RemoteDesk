# 服务端部署说明

## 目标

在 `101.132.103.209`（华东2 上海，Ubuntu 24.04，2C2G）上部署 RustDesk 的 ID 服务器（hbbs）与中继服务器（hbbr），与同机已有的业务站点（Next.js + PM2 + nginx，`hdmp.cn`）共存。

## 为什么不用 Docker

这台机器总内存 1.6 GiB，业务站点已占用约 800 MiB（其中 next-server 一个进程就占 330 MiB）。
Docker daemon 本身要吃掉数百 MB，且会引入 containerd、overlayfs 等额外常驻内存与 I/O 开销。
RustDesk 的 hbbs/hbbr 是 Go 静态二进制，**原生运行的常驻内存约 10 MB**（hbbs 8 MB + hbbr 2 MB），
对同机业务的影响可以忽略。

## 共存性评估

| 维度 | 网站 | RustDesk | 是否冲突 |
|---|---|---|---|
| 端口 | 80 / 443 / 3000 | 21115-21119 | 否 |
| 内存 | ~800 MiB | ~10 MiB | 否 |
| CPU | 空闲 | 转发型，接近 0 | 否 |
| 磁盘 | 7.5 G / 40 G | < 100 MB（日志） | 否 |
| 带宽 | 很低 | 中继流量为主要消耗 | 取决于月流量配额 |

**结论：可以共存，且不影响网站运行。**

隔离措施（已实施）：

- 两个服务各自独立 systemd unit，`PrivateTmp=true`、`NoNewPrivileges=true`、`ProtectSystem=full`，
  只允许写 `/root/.rustdesk`
- 不经过 nginx 反代（RustDesk 需要 TCP+UDP 直连，UDP 反代徒增复杂度）
- hbbs 与 hbbr 的 sqlite 数据库在 `/root/.rustdesk`，与站点目录 `/var/www/hdmp` 完全隔离

## 端口清单

| 端口 | 协议 | 用途 |
|---|---|---|
| 21115 | TCP | NAT 类型探测 |
| 21116 | TCP + UDP | ID 注册、心跳、打洞协调 |
| 21117 | TCP | 中继工作端口 |
| 21118 | TCP | Web 客户端接入 |
| 21119 | TCP | Web 客户端中继 |

`ufw` 已放行以上端口（脚本自动执行）。**阿里云安全组需要手工放行同样端口**——主机层与网络层是两道独立防线。

## 执行

```bash
SERVER_IP=101.132.103.209 SERVER_NAME=rs.hdmp.cn bash setup-server.sh
```

脚本是幂等的，可重复执行。完成后会打印服务器 Ed25519 公钥**及解码字节数自检**，
把打印出来的那串 base64 **原样**回填到客户端 `libs/hbb_common/src/config.rs` 的 `RS_PUB_KEY`
——它是 `id_ed25519.pub` 的原始内容（解码后 32 字节），**不要再 base64 一次**。

## 客户端下载地址

- 下载页（列真实存在的安装包 + 大小 + sha256）：<https://api.hdmp.cn/releases/latest>
- 直链：<https://api.hdmp.cn/downloads/RemoteDesk-1.5.5-portable.exe>
- 静态目录在服务器 `/var/www/hdmp-downloads/`，由 `setup-api.sh` 创建，
  nginx 在 hdmp-api 站点里用 `location /downloads/ { alias ...; }` 暴露。
  不用 hdmp.cn 官网（那是另一个 Next.js 站点，/downloads 会 308 到它的 /en/downloads）。
- 校验：下载后比对 sha256（Windows：`Get-FileHash <文件> -Algorithm SHA256`）。
  每个安装包旁边放一个 `<文件名>.sha256` 旁文件，下载页会读它；上传新构建时
  两个文件一起放（只放 exe 不放旁文件，页面就只标大小不标 sha）。
- 当前构建（2026-12-24）：`RemoteDesk-1.5.5-portable.exe`，
  24467456 字节，sha256 `84954eb009e483188b3ed6226be3f5cc2a8c1ea9eccc1b39c027a8e64a388b2c`。

## 关键运维要点

1. **`/root/.rustdesk/id_ed25519` 必须备份**。这是服务器身份密钥：
   - 客户端用它的公钥验证服务器签名
   - 换掉它 → 所有已注册设备必须重新注册
   - 丢失它 → 无法再接受任何新设备注册
2. **hbbs 与 hbbr 同机是单点**。服务器重启或带宽打满会中断全部中继会话。
   预算允许时应拆成两台（hbbs 只要 512 MB 小机器）。
3. **月流量配额是真正的成本**，不是峰值带宽。RustDesk 中继不转码，200 Mbps 峰值对中继足够，
   但按 1080p30 ≈ 3 Mbps 估算，10 人团队约需 300-500 GB/月。提高 TCP 打洞成功率比加带宽更划算。
4. `hbbs` 的 `-u` 参数指定更新包下载地址。**不设置它，服务器下发的更新链接会指向官方站点，
   用户一升级就会用官方版覆盖定制版。**
