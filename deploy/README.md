# 服务端部署说明

> 客户端构建说明另见：
> - Windows：`deploy/build-windows.md`（一键脚本 `deploy/build-windows.ps1`）
> - iOS 控制端：`deploy/build-ios.md`（一键脚本 `deploy/build-ios.sh`）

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
- 直链：<https://api.hdmp.cn/downloads/RemoteDesk-1.5.7-portable.exe>
- 静态目录在服务器 `/var/www/hdmp-downloads/`，由 `setup-api.sh` 创建，
  nginx 在 hdmp-api 站点里用 `location /downloads/ { alias ...; }` 暴露。
  不用 hdmp.cn 官网（那是另一个 Next.js 站点，/downloads 会 308 到它的 /en/downloads）。
- 校验：下载后比对 sha256（Windows：`Get-FileHash <文件> -Algorithm SHA256`）。
  每个安装包旁边放一个 `<文件名>.sha256` 旁文件，下载页会读它；上传新构建时
  两个文件一起放（只放 exe 不放旁文件，页面就只标大小不标 sha）。
- 当前构建（线上实际文件，2026-12-30 核对）：
  - `RemoteDesk-1.5.7-portable.exe` —— 24388096 字节，
    sha256 `1ea567703aeef2e13b6a2a565282a113d06a7a453027b438037ddccb425d8216`。
    这一版**带 `install = true` 打包标记**（`libs/portable/generate.py` 写进 `app_metadata.toml`），
    双击即弹安装页装服务，不再依赖文件名。
    这一版还修了**升级换不掉旧文件**的缺陷：解包目录里的 `librustdesk.dll` / `RemoteDesk.exe`
    被正在运行的旧客户端占着时，打包器此前会静默跳过写失败，客户双击新包仍然跑旧代码；
    现在写失败会先停掉从解包目录启动的旧客户端再重试，仍失败则弹窗报错，不再启动陈旧载荷。
    **修了「重装后一直离线」**：`stop-service` 残留标记会让客户端既不注册 hbbs
    也不发心跳，对端只看到「远程电脑处于离线状态」。细节见 `REBRAND.md` §12。
    **修了标签页拖出成独立窗口**（之前从来没工作过）和**会话窗口里直接新建连接**，
    细节见 `REBRAND.md` §14。
  - `RemoteDesk-1.5.7-x86_64.msi` —— 24858413 字节，
    sha256 `00a1924513192eb5b668195d76845de52a0b4c7fc461095f4bab344c721d539c`。
    **行为变化**：MSI 安装现在一律重建服务（不再因为配置里残留 `stop-service='Y'` 而跳过），
    见 `REBRAND.md` §12。
- **Windows 包会安装系统服务**：双击 `RemoteDesk-1.5.7-portable.exe` 后点「安装」并确认一次 UAC，
  RemoteDesk 会被装进系统目录并注册为开机自启的服务。不装服务就远控不了锁屏/登录界面
  （鼠标点击与自动输入密码都依赖服务以 winlogon 权限启动的进程），所以它不再是"绿色免安装"；
  已经装过服务的机器再双击，直接进主界面，不会重复弹安装页。
- MSI：线上架的是本地构建的 `RemoteDesk-1.5.7-x86_64.msi`（装服务）。本地构建步骤：
  ```powershell
  cd res\msi
  python preprocess.py --arp --app-name RemoteDesk -d ../../flutter/build/windows/x64/runner/Release -v 1.5.7
  # 必须带 --app-name RemoteDesk：默认 RustDesk 会找不到 RustDesk.exe，直接报错退出
  & "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\MSBuild\Current\Bin\MSBuild.exe" `
    "Package\Package.wixproj" -p:BuildProjectReferences=false -p:Configuration=Release -p:Platform=x64 `
    -p:TargetVersion=Windows10 -v:m -nologo
  git checkout -- res/msi   # preprocess.py 会就地改写 res/msi/*，构建完还原
  ```
  产物在 `res/msi/Package/bin/x64/Release/en-us/Package.msi`，改名成
  `RemoteDesk-1.5.7-x86_64.msi` 后上传到 `/var/www/hdmp-downloads/`（连同 `<文件名>.sha256`
  旁文件），下载页会自动多列一条（按扩展名 `.msi` 标成「Windows 安装包」，
  按文件名里的 `x86_64` / `aarch64` 标架构）。
  CI 的 `.github/workflows/flutter-build.yml` "Build msi" 步骤也会产出
  `SignOutput/RemoteDesk-${VERSION}-${arch}.msi`（x86_64 与 aarch64 各一个），同样是装服务。
  1.5.6 起文件名带版本号，所以 **9 个产物的直链每次换版本都会改名**（下载页地址不变），
  旧版本的文件备份后从下载目录移除，页面始终列 9 个产物。
  换版本后要给客户的链接要一起换（页面上的链接是按文件名生成的 ✓）。

### macOS / Linux 产物（2026-12-30 重建）

CI（`.github/workflows/build-crossplatform.yml`，手动触发，run `52741893766`）出包，
文件名带版本号，所以是**新文件**（不是覆盖同名文件）：
`/var/www/hdmp-downloads/` 里装上 `*-1.5.7-*`，1.5.6 的旧件备份到
`/var/backups/hdmp/cross-bak/` 之后从下载目录移除。

| 文件 | 字节 | sha256 |
|---|---|---|
| `RemoteDesk-1.5.7-x86_64.dmg` | 38081827 | `4bc9b1adbae5e8eb41d2670bc857abd9554a90801b00b53dd05ed937d02f4ec3` |
| `RemoteDesk-1.5.7-aarch64.dmg` | 31437672 | `0ee50a161411d3cad3aa8b06b80513d0f8a1ff500726eb094d350b899582e777` |
| `remotedesk-1.5.7-x86_64.deb` | 25744220 | `95822503fb3eaef2ba811d9689b96442eccf729ad93119af77c477030a70362f` |
| `remotedesk-1.5.7-aarch64.deb` | 23977516 | `4c8d4d37a5b1d033e98b91205f0435b41020b62d25822f34df977a662d1b907f` |
| `RemoteDesk-1.5.7-x86_64.AppImage` | 89242104 | `e5c0b42862b5bf0ec0bbc87d4dc98f07d58aa73b1ea2fa94d0f1f72f08ce63af` |
| `RemoteDesk-1.5.7-aarch64.AppImage` | 86022664 | `f11ca420d5f92dfe71d25a8b2deaf26b019601c15e71a36486e369d9da54a17f` |

（1.5.6 那一版的 38068335 / `cf3e3c72…`、31416361 / `45730291…`、25755592 /
`3ea152d2…`、23985300 / `4a449475…`、89065976 / `0d00be58…`、86145544 /
`589b00a8…` 都已被本次替换。）

macOS 的 dmg 由 `build.py` 打包，**带 ad-hoc 签名**（含嵌套的 service helper），
所以 Apple Silicon 客户双击不会遇到 "RemoteDesk.app is damaged"；仍未做 Apple 公证，
首次打开需右键 →「打开」，或 `xattr -dr com.apple.quarantine /Applications/RemoteDesk.app`。
两个 dmg 里的 `Contents/MacOS/RemoteDesk` 与 `Contents/MacOS/service` 都带
`LC_CODE_SIGNATURE`（ad-hoc 签名存在），`_CodeSignature/CodeResources` 也在。

#### aarch64 dmg 的 CI 排队问题（2026-12-26）

`build-crossplatform.yml` 里 aarch64 用 `runs-on: macos-26`，这个 ARM runner 标签
当天拿不到机器：连续两轮（run `51817719704` attempt 1/2）排队 15 分钟后被 GitHub
取消，Linux/AppImage/x86_64 都正常。后来用 `macos-15` 在一个临时分支上跑了
只编 aarch64 的精简 workflow（run `51871156340`，约 33 分钟）才拿到包。
临时分支已删除，`build-crossplatform.yml` 未改动。

2026-12-27 重建（run `52045970450`）时 `macos-26` 又能拿到机器了，aarch64 与 x86_64
两个 dmg 都由同一个 workflow 直接跑出来（macOS x86_64 那个 job 用了约 3 小时，
`build.py` 那一步占绝大部分时间），不用再开临时分支。

2026-12-28 重建（run `52128865718`）时同一个问题又出现一次：aarch64 那个 job
（`runs-on: macos-26`）排队 15 分钟后被 GitHub 取消，runner 一直没分到。
**用 workflow 的「Re-run failed jobs」重跑一次就拿到了**（约 49 分钟），
不用再开临时分支，也不用改 `build-crossplatform.yml`。

### 仅被控端版本（`host-only`）

`RemoteDesk-1.5.7-host-only-portable.exe` —— 24386048 字节，
sha256 `442ef6828cd02b98c3a9d94d9bf835fa432a448041b2562f7e5d671453238144`
（1.5.6 那一版 24379904 字节 / `47dd6fca…`、1.5.5 那一版 24363520 字节 /
`a321bdd6…` 都已被本次替换）。
只能被别人远程控制，不能主动控制别人；界面保留本机 ID 和密码，隐藏设备列表和主控面板。

本地构建：

```powershell
cargo build --locked --features flutter,incoming-only --lib --release
python build.py --portable --flutter --incoming-only
```

`build.py` 最后一步是 `os.rename` 到 `remotedesk-<ver>-install.exe`，**目标已存在会失败**
（Windows 不覆盖），先把旧的挪走；产物再改名成 `RemoteDesk-1.5.7-host-only-portable.exe` 上传。

上传到 `/var/www/hdmp-downloads/`（连同 `<文件名>.sha256` 旁文件），下载页自动多列一条，
标题是「Windows 仅被控端单文件版 (.exe)」（`api-server/server.js` 的 `describeArtifact()`
按文件名里的 `host-only` 单独给标题和说明）。现共 9 个产物。

**同一个机器只能装一个版本**：仅被控端版和完整版用同一个服务名和安装目录
（`RemoteDesk` / `C:\Program Files\RemoteDesk`），换版本就是覆盖安装。

## 客户端功能：标签页拖出成独立窗口

2026-12-27 起，远程桌面 / 远程摄像头的窗口里可以**把标签页拖出成独立窗口**：

- 拖动标签到窗口外面松手，新窗口就开在落点所在的那台显示器上（可以拖到另一块屏）；
- 标签 hover 时还有一个 `open_in_new` 分离按钮，效果同上游右键菜单的
  「Move tab to new window」；
- 之后每个会话各自一个窗口，可以分别缩放 / 最大化，按各自的会话分辨率显示。

纯客户端功能，不涉及服务端协议，服务器侧无需任何改动；hbbs / hbbr / API 都不受影响。
实现细节见 `REBRAND.md` 第 11 节；**这个功能在 1.5.6 上其实一次都没成功过**
（拖拽的手势输给列表滚动、坐标算错、取不到全局光标、按钮的消息插值少花括号），
1.5.7 才修好，见 `REBRAND.md` §14。

## 1.5.7 发布说明（2026-12-30）

见 `REBRAND.md` §14。要点：

- **标签页拖出 / ⊞ 分离按钮真的能用了**（1.5.6 上从来没成功过）。
- **会话窗口里可以直接新建连接**：tab 栏里多一个「⊞ 添加」按钮，ID 栏是可输入的
  下拉菜单，列出已保存过的连接，点一条直接连上；没保存过的填 ID + 密码。
- **macOS 录屏/辅助功能权限**：采集失败时 app 会主动弹窗请求录屏权限；
  但我们�� dmg 是 **ad-hoc 签名**，每次升级签名都会变，macOS 会把上一次的授权作废，
  升级后需要在「系统设置 → 隐私与安全性 → 屏幕录制 / 辅助功能」里重新授权
  （必要时 `tccutil reset ScreenCapture cn.hdmp.remotedesk` /
  `tccutil reset Accessibility cn.hdmp.remotedesk` 后重新允许），并完全退出重开 app。

## 1.5.6 发布说明（2026-12-28）

这一版修的是 **Windows 重装后一直离线**（对端显示「远程电脑处于离线状态」），
并把产物版本号从 1.5.5 提到 1.5.6：9 个产物的文件名都跟着变了
（`*-1.5.5-*` → `*-1.5.6-*`），**下载页地址不变**
（<https://api.hdmp.cn/releases/latest>），直链要换。根因与改动见 `REBRAND.md` §12。

### 给客户的话

- **Windows**：换新的客户端即可。如果之前装过 MSI，或者手工删过服务，
  建议再装一次 `RemoteDesk-1.5.6-x86_64.msi` —— 新版安装包会无条件把
  `RemoteDesk` 服务装回来。1.5.5 的安装包会因为配置里残留的 `stop-service='Y'`
  而**跳过装服务**，服务没起来，客户端就不注册 hbbs 也不发心跳，对端只看到「离线」。
- **macOS**：升级后请在「系统设置 → 隐私与安全性 → 屏幕录制」和「辅助功能」里
  **重新授权 RemoteDesk**。新版本签名变了，macOS 会撤销旧授权。

### 还没定位完的

macOS 被控端「连上但没有画面」仍在查（`REBRAND.md` §13）：已排除编码太慢、
解码器不匹配、连接层三个方向，最可能是 macOS 的屏幕录制授权。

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

## 监控与告警

脚本 `deploy/monitor-server.sh`，服务器安装位 `/usr/local/sbin/hdmp-rustdesk-monitor.sh`；
cron `/etc/cron.d/hdmp-rustdesk-monitor` 每 5 分钟、偏移 2 分（`2-59/5`，避开整点尖峰）。
配置 `/etc/hdmp-monitor.conf`（600，root-only）：`RESEND_API_KEY` / `MAIL_FROM` / `MAIL_TO`
（默认收件人 9600912@qq.com，可覆盖）；模板 `deploy/monitor-server.conf.example` 只有占位符，
真实密钥不进仓库。日志 `/var/log/hdmp-rustdesk-monitor.log`（超过 512 KiB 截断保留后一半）。

### 检查项与判据

| 检查项 | 正常判据 | 异常级别 |
|---|---|---|
| systemd/rustdesk-hbbs、systemd/rustdesk-hbbr | ActiveState=active | FAIL |
| pm2/hdmp-rustdesk-api | pm2 jlist 中 status=online | FAIL |
| nginx | active 且 `nginx -t` 通过 | FAIL |
| ports | 21115-21119 全部 LISTEN（ss -tln） | FAIL |
| api | `127.0.0.1:21114/version/latest` 返回 200（回环，不依赖外网） | FAIL |
| cert/api.hdmp.cn、cert/docs.hdmp.cn、cert/hdmp.cn | 证书剩余 ≥ 30 天 | WARN（<30 天） |
| disk | 根分区使用率 ≤ 85% | WARN |
| inode | 根分区 inode 使用率 ≤ 85% | WARN |
| backup | 最新备份包距今 ≤ 36 小时（备份每天 4:40 跑，36h 留余量） | WARN；一个包都没有 = FAIL |

### 告警行为（防轰炸状态机）

- **全部 OK → 静默**，一封邮件都不发；日志每次运行都写。
- 某项进入 WARN/FAIL 的**状态迁移**时发一封邮件：主题 `[HDMP][告警][严重]`（含 FAIL）
  或 `[HDMP][告警][警告]`（仅 WARN）；同一故障未恢复期间不重发；恢复后发一封
  `[HDMP][恢复]`（也只一次）。状态存 `/var/lib/hdmp-monitor/state/<检查项>.state`，
  只在迁移时写入。
- **nginx 自愈**：nginx 不在 active、但 `nginx -t` 通过时，监控直接 `systemctl start nginx`
  再判定。配置本身坏了就不碰，只报 FAIL（`nginx -t` 不过 → 不会被自动改动）。
- 演练：`--test` 发一封自检邮件；`--simulate-fail=<检查项>` / `--simulate-warn=<检查项>`
  注入假故障（只改判定，不碰真实服务），检查项名如 `pm2/hdmp-rustdesk-api`、`cert/api.hdmp.cn`。

### nginx 曾经把整个站点带崩（2026-12-26 06:14）

`apt-daily-upgrade` 在 06:13 重启了 nginx，而 `/etc/nginx/sites-available/hdmp-docs` 里
`proxy_pass https://rustdesk.com/docs/` 是**启动时**解析上游域名——那一刻 DNS 解析失败，
nginx 直接 `[emerg] host not found in upstream` 拒绝启动，于是下载页和客户端 API
（心跳/策略下发都走它）一起挂了 **1 小时 58 分钟**，直到 08:12 手工 `systemctl start nginx`。
监控在 06:17 发了 `[严重]` 告警邮件，但只报不修。

两处已修：

- `deploy/setup-docs.sh` 改成变量形式的 `proxy_pass`（`set $docs_upstream ...;
  proxy_pass $docs_upstream$uri$is_args$args;` + `resolver 127.0.0.53 ipv6=off`），
  上游域名改为**按请求解析**，nginx 启动不再依赖它。已实测：把 `rustdesk.com` 指到
  `0.0.0.0` 后 `systemctl restart nginx` 仍能起来，只有 docs 这个站返回 502。
- 监控脚本加了 nginx 自愈（见上）。

排查线索：`journalctl -u nginx | tail -30` 里的 `[emerg] host not found in upstream`。

### 各类故障的第一响应

- **systemd/\* FAIL**：`systemctl status rustdesk-hbbs` → `journalctl -u rustdesk-hbbs -n 50`；
  常见根因是机器重启后服务没自启，先 `systemctl is-enabled rustdesk-hbbs rustdesk-hbbr`。
- **pm2 FAIL**：`pm2 logs hdmp-rustdesk-api --lines 50`；按 `/opt/hdmp-api/ecosystem.config.js`
  重启，或 `pm2 resurrect`（清单在 `/root/.pm2/dump.pm2`，已含在备份里）。
- **nginx FAIL**：`nginx -t` 看具体报错；`systemctl status nginx`。
- **ports FAIL**：几乎总是 hbbs/hbbr 没起来（端口由它们监听），先按 systemd 项处理。
- **api FAIL**：`curl -v http://127.0.0.1:21114/version/latest`；对照 pm2 项与
  `/opt/hdmp-api/.env`。
- **cert WARN**：`certbot renew --dry-run` 后正式 renew；证书由 certbot 的 systemd timer
  续期，查 `systemctl status certbot.timer` 与 `/var/log/letsencrypt/`。
- **disk / inode WARN**：`du -xh / --max-depth=2 | sort -h | tail -15`；重点看
  `/var/log`、`/opt/hdmp-api/data`、`/var/backups`。
- **backup WARN**（与备份文档的对应关系）：`tail /var/log/hdmp-rustdesk-backup.log` 看上次
  运行是否报错；`cat /etc/cron.d/hdmp-rustdesk-backup` 确认 cron 还在；手动跑一次
  `/usr/local/sbin/hdmp-rustdesk-backup.sh`。包损坏或整目录丢失时按
  `deploy/backup-server.sh` 头部注释恢复：包内是相对路径，`tar -xzf <包> -C /` 原样归位，
  sqlite 的 -wal/-shm 三件一起恢复后由 sqlite 自行回放。

### 对外部服务的依赖

告警邮件依赖 Resend（api.resend.com）。**Resend 不可用时监控不崩**：发信失败只记日志，
检查项判定与退出码不受影响，`/var/log/hdmp-rustdesk-monitor.log` 是最后防线。发件域被
Resend 拒绝（未验证一类错误）时自动回退测试发件人 `onboarding@resend.dev`（只投递到账号
本人邮箱），日志与邮件正文都会注明。检查本身不依赖外网：api 走回环、证书走本地
certbot 数据。
