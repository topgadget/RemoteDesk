# Fork 改造记录（HDMP 自建远控）

> **加新功能前先看 [`DEV-PITFALLS.md`](DEV-PITFALLS.md)** —— 那里记了这次踩过的坑
> （多窗口 Flutter 的数据隔离、手势竞技场、字符串插值、ad-hoc 签名与 TCC、CI runner 排队等），
> 以及发布脚本的用法。

本仓库是 `rustdesk/rustdesk` 的 fork，用于部署一套**完全自控**的远程桌面基础设施。

- 上游：<https://github.com/rustdesk/rustdesk>（AGPL-3.0）
- 本部署的 ID/中继服务器：`101.132.103.209`（华东2 上海），域名 `hdmp.cn`
- 客户端默认 ID 服务器：`rs.hdmp.cn`；API 服务器：`https://api.hdmp.cn`

## 0. 许可证义务（AGPL-3.0）

本 fork 携带上游代码，**必须**以 AGPL-3.0 发布；任何衍生修改也必须公开源码，且通过网络与之交互的用户需能获得对应源码（AGPL §13）。内部团队使用同样受此约束——把修改后的客户端部署到同事的机器上并让其远程连入，即构成 §13 意义上的"网络交互用户"。

未修改的部分仍归属上游作者，版权声明保持原样。

## 1. 端点清零：官方端点替换清单

替换原则：**客户端运行路径上不得残留任何官方 RustDesk 端点**。已按"运行时行为 > UI 文案 > 打包元数据"优先级处理。

### A 类 — 运行时行为端点（全部已替换）

| 原位置 | 原值 | 新值 | 不替换的后果 |
|---|---|---|---|
| `libs/hbb_common/src/config.rs` `RENDEZVOUS_SERVERS` | `rs-ny.rustdesk.com` | `rs.hdmp.cn` | 客户端去连官方 ID 服务器，自建 hbbs 收不到注册 |
| `libs/hbb_common/src/config.rs` `RS_PUB_KEY` | 官方服务器 Ed25519 公钥 | 本部署 `id_ed25519.pub` 的**原始内容** | 密钥交换报"invalid public key from rendezvous server"，**中继/端口代理完全用不了** |
| `libs/hbb_common/src/lib.rs` `version_check_request` | `https://api.rustdesk.com/version/latest` | `config::BRAND_UPDATE_URL` | 客户端向官方查版本，提示升级后**覆盖本定制版** |
| `src/common.rs` `get_api_server_` 兜底 | `https://admin.rustdesk.com` | `config::BRAND_API_SERVER` | 心跳/策略下发/OIDC 登录/录制上传全部打到官方 |
| `src/common.rs` 注释 | 指向官方 URL | 指向本部署 | 仅误导，附带修正 |

新增的单一事实来源（`libs/hbb_common/src/config.rs`）：

```rust
pub const BRAND_API_SERVER: &str = "https://api.hdmp.cn";
pub const BRAND_WEBSITE:    &str = "https://hdmp.cn";
pub const BRAND_UPDATE_URL: &str = "https://api.hdmp.cn/version/latest";
```

### A 类的陷阱：`RS_PUB_KEY` 的正确格式

`RS_PUB_KEY` 必须是 **`id_ed25519.pub` 文件的原始内容**，也就是 32 字节公钥的 base64：

```
F40Nst+6MvPPyClo4dvcK0vb7rPToc5l5CqrePBWKOI=
```

客户端用 `get_rs_pk()` 解析它（`src/common.rs`）：

```rust
pub fn get_rs_pk(str_base64: &str) -> Option<sign::PublicKey> {
    if let Ok(pk) = crate::decode64(str_base64) {
        get_pk(&pk).map(|x| sign::PublicKey(x))   // get_pk 要求长度正好 32
    } else { None }
}
```

**曾经踩过的坑**：把这个值又 base64 了一次，写成
`RjQwTnN0KzZNdlBQeUNsbzRkdmNLMHZiN3JQVG9jNWw1Q3FyZVBCV0tPST0=`。它解出来是 44 字节，
`get_pk()` 直接返回 `None`，于是**每一次密钥交换**都报
*Handshake failed: invalid public key from rendezvous server*。

**这个错误特别容易漏掉**：设备注册（客户端 `register_pk` → hbbs 日志 `update_pk`）
**照样成功**，界面上设备也能出现在服务器里；只有走密钥交换的路径
（中继 hbbr 的端口代理、`/api/*` 的 TCP 代理兜底）才会失败。

自检方法（两条都要过）：

```bash
# 1) 解出来必须正好 32 字节
base64 -d <<< "$RS_PUB_KEY" | wc -c          # -> 32

# 2) 必须等于 id_ed25519.pub，且与私钥配套
cat /root/.rustdesk/id_ed25519.pub
base64 -d <<< "$(cat /root/.rustdesk/id_ed25519)" | tail -c 32 | base64
```

> `id_ed25519`（私钥文件）是 64 字节 = 32 字节种子 + 32 字节公钥，
> 后 32 字节再 base64 就是公钥，可以据此确认公钥和私钥是配套的。

### B 类 — UI 文案里的官网/文档链接（已替换）

`flutter/lib/**`、`src/client.rs`、`src/lang/en.rs`、`libs/hbb_common/src/config.rs` 中的 `LINK_DOCS_HOME` / `LINK_DOCS_X11_REQUIRED` / `SCRAP_X11_REF_URL`，共 17 处。

### C 类 — 打包元数据（已替换）

`res/rpm.spec`、`res/rpm-flutter.spec`、`res/rpm-flutter-suse.spec`、`flatpak/com.rustdesk.RustDesk.metainfo.xml`、`.github/workflows/flutter-build.yml`。

### D 类 — 品牌重命名（产品名已定：**RemoteDesk**，2026-12-23）

产品名定为 `RemoteDesk`。实现方式刻意选择了**上游已有的自定义客户端机制**，
而不是逐个字符串硬改：

| 改动 | 位置 | 效果 |
|---|---|---|
| `APP_NAME` 默认值 → `RemoteDesk` | `libs/hbb_common/src/config.rs` | 配置目录（`%APPDATA%\RemoteDesk`）、窗口标题、Windows 服务名、URI scheme（`remotedesk://`）全部跟随 |
| — | 同上 | `crate::common::is_custom_client()` 变为 **true**（上游用 `APP_NAME != "RustDesk"` 判定），于是**官方更新通道自动关闭**、Pro 升级引导隐藏 |
| — | `src/lang.rs` | 上游已有逻辑：非官方客户端会把翻译文案里的 "RustDesk" 全部替换成 app name，所以 24 种语言的 UI 文案**不需要逐条改** |
| `BINARY_NAME` → `RemoteDesk` | `flutter/windows/CMakeLists.txt` | 产物 `RemoteDesk.exe` |
| ProductName / CompanyName / OriginalFilename | `flutter/windows/runner/Runner.rc` | Windows 文件属性 |
| 窗口类名兜底值 | `flutter/windows/runner/main.cpp` | 单实例查找用的窗口名 |
| 标题栏文字 | `flutter/lib/desktop/widgets/tabbar_widget.dart` | 托盘页标题 |
| 打包器默认入口 | `libs/portable/generate.py`、`build.py` | 便携版打包指向 `RemoteDesk.exe` |
| 深链 scheme 测试 | `flutter/test/uri_login_method_test.dart` | `remotedesk://` |
| macOS 产品名 / bundle id | `flutter/macos/Runner/Configs/AppInfo.xcconfig`、`project.pbxproj`×3、`Info.plist` | `RemoteDesk.app`、`cn.hdmp.remotedesk`、URI scheme `remotedesk`（Phase 1b，2026-12-24） |
| macOS xib 模块名 | `flutter/macos/Runner/Base.lproj/MainMenu.xib` | `customModule="RemoteDesk"`（跟随 PRODUCT_NAME，否则 xib 解析不到类） |
| macOS launchd label | `src/platform/macos.rs`×6 | `cn.hdmp.{AppName}_service` / `_server` |
| Linux 二进制 / app id | `flutter/linux/CMakeLists.txt` | `BINARY_NAME=RemoteDesk`、`APPLICATION_ID=cn.hdmp.remotedesk` |
| Linux 打包 | `res/`（desktop/service/DEBIAN 脚本）、`build.py`、`appimage/`、`flatpak/` | deb `remotedesk`、`/usr/bin/remotedesk`、AppImage/flatpak id `cn.hdmp.RemoteDesk` |
| 图标资产全量重绘 | 生成脚本 `res/gen_remotedesk_icons.py`；产物：`res/icon.png`、`res/mac-icon.png`、`res/32x32.png`、`res/64x64.png`、`res/128x128.png`、`res/128x128@2x.png`、`res/icon.ico`、`res/tray-icon.ico`、`res/scalable.svg`、`res/mac-tray-dark-x2.png`、`res/mac-tray-light-x2.png`、`flutter/assets/icon.svg`、`flutter/macos/Runner/AppIcon.icns`、`flutter/windows/runner/resources/app_icon.ico` | 靛蓝渐变圆角方块（#4F46E5→#312E81）+ 白色 "R" + 右上角白色显示器徽标；"R" 字形来源 DejaVu Sans Bold，许可证 `res/DejaVu-LICENSE.txt`（2026-12-24 完成） |

**命名标识符（Phase 1b 定案）**：`cn.hdmp.remotedesk` = macOS bundle id 与 Linux
APPLICATION_ID；`cn.hdmp.RemoteDesk` = Flatpak / AppImage app id；`remotedesk` = Linux
二进制、desktop/service 单元名与 URI scheme；`RemoteDesk` = 产品名（与 Windows 侧一致）。

**仍然保留上游品牌标识**（Phase 1 有意不动，改动风险与收益不匹配）：

- crate 名 `librustdesk` / DLL 名 `librustdesk.dll` —— 被 `src/client.rs`、`flutter/windows/runner/main.cpp`、
  `libs/scrap` 等多处硬编码，改名要动 ABI 层
- ~~macOS bundle id 与 launchd label~~ —— **已改**（Phase 1b，2026-12-24）：bundle id
  `cn.hdmp.remotedesk`，launchd label `cn.hdmp.{AppName}_service/_server`
- Android 包名 `com.carriez.flutter_hbb`（改动需同步 JNI 导出符号，见 `AGENTS.md` 的 Android JNI 章节）
- ~~Flatpak app id `com.rustdesk.RustDesk`~~ —— **已改**：`cn.hdmp.RemoteDesk`
- ~~`res/icons/` 与托盘图标~~ —— **已处理**（2026-12-24）：`res/icons/` 实为空目录（Git 不跟踪空目录），真正的图标在 `res/` 根下，已全部重绘替换（含托盘图标 `res/tray-icon.ico`、`res/mac-tray-*-x2.png`）
- `src/lang/` 24 种语言（Phase 1 建议只保留 `zh-CN` 与 `en`，其余清空）
- ~~RPM `Vendor:` 字段~~ —— **已修复**（2026-12-24）：`res/rpm-flutter.spec` 改为 `HDMP <info@hdmp.cn>`
- ~~`Cargo.toml` `[package.metadata.bundle]`~~ —— **已改**（2026-12-24）：`name` → `RemoteDesk`、`identifier` → `cn.hdmp.remotedesk`（与 macOS/Linux 打包标识一致）
- ~~`build.py` 的 `os.rename('rustdesk.deb', ...)` 与 `dpkg-deb -b tmpdeb remotedesk.deb` 文件名错配~~ —— **已修**（2026-12-24，两处：`build_deb_from_folder()` 与 `main()` 的 sciter 重打包段）；不修则对应 Linux deb 打包路径直接 FileNotFoundError
- ~~`libs/portable/Cargo.toml` `[package.metadata.winres]`~~ —— **已改**（2026-12-24）：ProductName / OriginalFilename / FileDescription / LegalCopyright → `RemoteDesk` / `RemoteDesk.exe` / `RemoteDesk Remote Desktop` / `HDMP`；该块会写进线上发布的 Windows portable exe 的 PE 版本资源
- `fastlane/metadata/android/*/full_description.txt`（9 个语言，含非 ASCII，**未改动**：多语言文件用 ANSI 代码页读写会破坏编码，留待 Android 阶段用 UTF-8 显式读写统一重写）

**仍未处理的遗留**（留给 Phase 2，不影响发版产物）：

- 根 `Cargo.toml` 的 `[package.metadata.winres]` 仍是上游值 —— 只影响不发布的 sciter 版 `rustdesk.exe`，改它会触发整个客户端 crate 重编译，零用户可见收益
- `src/manual_update.rs` 的 `PUBLIC_MACOS_BUNDLE_ID` —— 本 fork 不走官方客户端更新通道
- Android / iOS 启动图标仍是上游图（Phase 2）
- `res/logo.svg`、`res/design.svg`、`res/logo-header.svg` 未被任何打包路径引用，仍是上游图
- AppImage / flatpak 的 app id 是 `cn.hdmp.RemoteDesk`，与 `cn.hdmp.remotedesk` 的命名约定不一致（沿用上游写法，未改）

> 上面这些"保留"项都会在成品界面上露出上游痕迹，属于**待清理的合规/品牌欠账**，
> 不是遗漏。bundle id 与 Flatpak id 已在 Phase 1b（macOS/Linux 打包，2026-12-24）处理；
> 图标已于 2026-12-24 全部重绘替换（生成脚本 `res/gen_remotedesk_icons.py`）。

## 2. 刻意保留的官方端点（以及原因）

| 位置 | 内容 | 保留原因 |
|---|---|---|
| `src/common.rs` `is_public()` | 官方域名判定 | **不要改语义**。它表示"这是官方公共服务"，用于禁用心跳。改错方向会让本部署的 API 被判成 public，导致策略下发与心跳**静默失效**且不报错 |
| `src/common.rs` 单测 `assert!(!is_public("https://rustdesk.com@evil.test"))` | userinfo 混淆用例 | 该函数仍识别官方域名，此断言才有意义 |
| `libs/hbb_common/src/websocket.rs` `mod tests` 内的 `api.rustdesk.com` / `rustdesk.com:8443` | 测试夹具 | 仅测试数据，非运行路径 |
| `fastlane/**` | Android 商店文案 | 见上 D 类 |

## 3. 服务端部署

见 `deploy/setup-server.sh` 与 `deploy/README.md`。要点：

- hbbs / hbbr 以**原生二进制 + systemd**运行（不装 Docker：这台机器只有 1.6 GiB 内存，dockerd 本身要吃掉几百 MB）
- `hbbs` 只监听，`hbbr` 不接受 `-r` 参数（中继地址由 hbbs 通过 `-r` 下发）
- 密钥在 `/root/.rustdesk/id_ed25519`（**必须备份**；更换后所有已注册设备需重新注册）
- `ufw` 已放行 21115-21119/tcp 与 21116/udp；**阿里云安全组仍需手工放行同样端口**

## 4. 客户端 API 服务（`api-server/`）

客户端除了连 hbbs/hbbr，还会向 API 服务器发心跳、策略拉取、版本检查等请求。
`api-server/server.js` 是零依赖的 Node 实现，已部署到 `/opt/hdmp-api`（PM2 托管，监听 `127.0.0.1:21114`，
nginx 以 `api.hdmp.cn` 反代）。端点契约见 `api-server/README.md`——全部照着客户端源码
（`src/hbbs_http/sync.rs`、`account.rs`、`libs/hbb_common/src/lib.rs`）实现，不是猜的。

**为什么不用官方 `custom.txt` 机制**：RustDesk 支持在 exe 旁放 `custom.txt` 内置服务器配置，
但该文件必须用**官方私钥**签名（`src/common.rs:2621` 硬编码了官方的公钥常量）。
我们没有那把私钥，因此改用**编译期常量**（`config.rs` 的 `RENDEZVOUS_SERVERS` / `RS_PUB_KEY` /
`BRAND_API_SERVER`）。效果等价，且不需要用户手工放文件。

## 5. 客户端构建

见 `deploy/build-windows.md`（依赖清单、步骤、坑）与 `deploy/build-windows.ps1`（幂等脚本）。
关键结论：

- `src/bridge_generated.rs`、`flutter/lib/generated_bridge.dart` 是 **gitignore 的生成物**，
  首次从零构建必须跑一次 `flutter_rust_bridge_codegen`（版本必须锁 1.80.1）
- Windows 上 `libs/scrap` 依赖 bindgen → 需要 **libclang**（Visual Studio 不自带）
- 原生库（libvpx/libyuv/aom/opus）走 vcpkg 的 `x64-windows-static` triplet；
  `vcpkg.json` 里额外的 ffmpeg / mfx 只服务 `--hwcodec`，首次构建可省

## 6. 待办

### 需要你操作（阻塞客户端连通）

- [ ] 阿里云 DNS：`rs.hdmp.cn` → `101.132.103.209`（A 记录）
- [ ] 阿里云 DNS：`api.hdmp.cn` → `101.132.103.209`（A 记录）
- [ ] 阿里云 DNS：`docs.hdmp.cn` → `101.132.103.209`（A 记录，文档站）
- [ ] 阿里云安全组放行 21115-21119/tcp、21116/udp
- [ ] `api.hdmp.cn` 的 TLS 证书（DNS 就绪后跑 `deploy/setup-api.sh`，内含 certbot）
- [x] `api.hdmp.cn/releases/latest` 放安装包 — 2026-12-24 已上架 7 个产物（Windows 便携版、
      macOS dmg ×2、Linux deb ×2、AppImage ×2），页面按平台分组并标注系统/架构/安装方式
- [x] 下载页加访问密码 — 2026-12-25：客户端只供内部使用，`/releases/latest` 与 `/downloads/`
      改为凭密码访问（密码在服务器 `/opt/hdmp-api/.env`，600 权限，不进仓库）。
      nginx 用 `auth_request` 校验会话 cookie，**7 个下载 URL 保持不变**。

### 发布到 GitHub（AGPL 要求公开源码）

- [ ] 建 `RemoteDesk` 主仓库（本 fork），推 `feature/hdmp-phase1-rebrand`
- [ ] fork `rustdesk/hbb_common`，把 `libs/hbb_common` 里的 `feature/hdmp-phase1` 分支推上去，
      再把主仓库的 submodule 指向自己的 fork —— 详见 `deploy/fork-setup.md`
- [ ] 把 `deploy/patches/hbb_common-phase1.patch` 作为备份（干净 checkout 时可重建该改动）

### 产品收尾

- [x] 图标 / 托盘图标换掉（Phase 1b）——2026-12-24 完成：14 个资产全量重绘（生成脚本 `res/gen_remotedesk_icons.py`，字形 DejaVu Sans Bold）
- [x] macOS bundle id `com.carriez.rustdesk` → `cn.hdmp.remotedesk`（需同步 `macos.rs` 里 10 处硬编码）——2026-12-24 完成
- [ ] Android 包名 / Flatpak app id（Phase 2）
- [ ] `src/lang/` 精简为 `zh-CN` + `en`

### 2026-12-25 事故：macOS x86_64 dmg 打不开（"is damaged"）

- **现象**：`RemoteDesk-1.5.5-x86_64.dmg` 里的 app 双击报
  "RemoteDesk.app is damaged and can't be opened"；`xattr -dr com.apple.quarantine` 无效。
  aarch64 那个 dmg 正常。
- **根因**：`build.py` 的 `build_flutter_dmg()` 在 `flutter build macos`（这一步由 Xcode 签名）
  **之后**才把 `target/release/service` 拷进 `Contents/MacOS/`。bundle 的 CodeResources `rules2`
  把 `MacOS/` 当作 nested code，其中每个可执行文件都必须自带有效签名，而 `service` 没签名。
  arm64 runner 上链接器会自动给 Mach-O 加 ad-hoc 签名，x86_64 不会 —— 所以只有 x86_64 的包坏。
- **修复**：`build.py` 拷贝 `service` 之后补一次 ad-hoc 签名
  （`codesign --force --deep --sign - --preserve-metadata=entitlements`，保留 Xcode 的 entitlements），
  并 `codesign --verify --deep` 让坏包在 CI 就失败，不再流到用户手里。
- **验证**：CI run 51631213302 的 x86_64 dmg，签名自检全绿（封条 4/4 一致、`service` 已签名、
  39 个 framework/dylib 全部有签名、entitlements 与旧包逐键一致）。
- **临时办法**（拿不到新包时）：`sudo codesign --force --deep --sign - /Applications/RemoteDesk.app`

### Phase 2

- [ ] OIDC 账号体系、录制上传、团队管理后台

## 7. 版本更新策略（当前关闭）

### 现状：关闭，且是有意设计

- **自动检查**：`check_software_update()`（src/common.rs）首行遇 `is_custom_client()` 即返回；
  `is_custom_client()` = `get_app_name() != "RustDesk"`，我们的 `APP_NAME = "RemoteDesk"` → 恒真。
- **updater 线程周期检查**（src/updater.rs `check_update(false)`）：Windows 上该线程只在
  `start_all()` 里 `is_installed() && is_server()` 时启动（rendezvous_mediator.rs:324，即
  已安装的服务进程），启动后还受本地选项 `allow-auto-update` 门控。
- **手动入口**：Flutter 侧 `checkUpdate()`（flutter/lib/common.dart）被 `bind.isCustomClient()`
  整段跳过；`manually_check_update()` 在本构建里没有调用者。
- 结论：当前构建在常规（非服务）运行下**客户端不会发起任何更新请求**。唯一能打到
  `/version/latest` 的路径是已安装服务进程 + `allow-auto-update = 'Y'`（启动 30 秒后
  `INITIAL_CHECK_DELAY`，updater 线程 POST 一次）。
- 实测边界（2026-12-24，非管理员机器）：用 `--server` + 伪 `ProgramFiles` 安装目录可以让
  `is_server()` / `is_installed()` 成立，但交互进程会停在 SCM 服务控制分发器
  （`start_os_service()`），线程不触发；端到端复现该路径需要真正的服务安装（要管理员）。

### 为什么响应是"无可用更新"

客户端 `process_software_update_check_response` → `release_id_from_update_url()`（src/common.rs）
只认 `https://github.com/rustdesk/rustdesk/releases/tag/<id>`；`/version/latest`
（api-server/server.js）**故意**返回 `{"url": "https://api.hdmp.cn/releases/latest"}`
（非该形式；客户端用 POST，端点 GET/POST 都应答）→ 解析失败 → `clear_software_update_url()`
→ 客户端安静落到"无可用更新"，不弹错、也不回落官方端点。**不要**把这个函数"修好"到能解析
我们的 URL，否则客户端会以为有更新而去下官方包。

### 为什么安全

客户端二进制里 `api.rustdesk.com` / `rustdesk.com` / `rustdesk.net` / `rs-ny.rustdesk.com`
出现次数为 **0**（2026-12-24 对新构建的 librustdesk.dll 复测，target 与 flutter bundle 两份
均 0/0/0/0）；运行路径上没有官方端点残留可供误回落。`hbbs` 的
`-u https://api.hdmp.cn/releases/latest` 是服务器侧更新页地址，与客户端检查无关；该页由
server.js 生成，只列真实存在的文件。

### 将来开自建自动升级（两件事必须同时做，缺一个静默失败）

1. 放宽 `release_id_from_update_url()`（src/common.rs）接受我们自己的 release URL 形式
   （例如 `https://api.hdmp.cn/releases/tag/<id>`）；
2. `/version/latest`（api-server/server.js）返回该 release 的真实 URL + 可解析的 release id。

改完照常规流程：cargo 增量构建 → grep 新二进制确认官方端点计数仍为 0 → 装服务 +
`allow-auto-update = 'Y'` 实测一次（nginx 日志 `POST /version/latest` 200、客户端日志是
解析失败而非崩溃）。

## 8. 2026-12-25：Windows 锁屏/登录界面点不动、自动登录密码不出现

### 现象

客户从下载页拿到 `RemoteDesk-1.5.5-portable.exe`，双击运行后连接正常；但机器按 Win+L 锁屏后，
远控端**点不进密码框**，自动登录密码也**始终不出现**。客户确认：只双击过这个 exe，
从没装过 Windows 服务。

### 根因

1. **控制登录界面必须持有 winlogon.exe 的令牌**，而这个进程由**已安装的 Windows 服务**启动：
   `src/platform/windows.rs` `run_service` → `launch_server` → `launch_privileged_process` →
   `LaunchProcessWin`（`src/platform/windows.cc`）取 winlogon.exe 的令牌在控制台会话里起进程。
   普通用户会话里的客户端切不到 Winlogon 桌面（`try_change_desktop` → `selectInputDesktop` 失败，
   日志 "Failed to switch desktop"）；`src/server/connection.rs::type_auto_login_password` 也会因为
   `is_logon_screen()` 为 false 直接把密码丢掉。Win+L 时用户会话的客户端还在跑，但停在默认桌面，
   鼠标和键盘事件都到不了安全桌面。
2. **"启动即安装服务"的语义只挂在文件名上**：`libs/portable/src/main.rs` 的
   `arg_exe.ends_with("install.exe")` 与 `src/common.rs::is_setup()`。上游发的包叫
   `rustdesk-<ver>-install.exe`（外加 MSI）；我们的产物改名成 `RemoteDesk-1.5.5-portable.exe` 之后
   `click_setup` 恒为 false → 不传 `--install` → 永远不装服务 → 登录界面永远控制不了。
3. **策略键 `allow-logon-screen-password` 走不到客户端**：它是 builtin 类键
   （`libs/base/src/config/keys.rs` 的 `KEYS_BUILDIN_SETTINGS`），客户端只通过
   `crate::get_builtin_option` 从 `config::BUILTIN_SETTINGS` 读，而 `BUILTIN_SETTINGS` 只有客户端侧
   `custom.txt`（`read_custom_client_advanced_settings`）会写；心跳策略
   （`src/hbbs_http/sync.rs::handle_config_options`）只写 `Config::set_options`。
   再加上线上策略是空的（`POST /api/heartbeat` 返回 `{"modified_at":0}`），一条策略都没下发。

### 修复

| 改动 | 位置 | 效果 |
|---|---|---|
| 包自述安装语义 | `libs/portable/generate.py` `write_app_metadata()`、`libs/portable/src/main.rs` | 元数据多写一行 `install = true`；打包器读到这行就按 `install.exe` 处理（`click_setup`），**发布的文件名不变** |
| 已安装时不再弹安装页 | `src/core_main.rs`、`src/flutter.rs`、`flutter/windows/runner/main.cpp` | `crate::platform::is_installed()` 为真时，`args` / `flutter_args` 以及 runner 转发给 Dart 入口的进程命令行里的 `--install` 全部丢弃，双击包直接进主界面 |
| CI 打包入口名 | `.github/workflows/flutter-build.yml` | `-e ../../rustdesk/RemoteDesk.exe`（原来是 `rustdesk.exe`，包里没有这个文件，spawn 失败又被 `execute()` 吞掉 → 发布的 exe 解压完什么都不做）；并加了"入口文件不存在就让构建失败"的守卫 |
| builtin 策略下发 | `src/hbbs_http/sync.rs` `handle_config_options` | 服务端下发的 `config_options` 里属于 `KEYS_BUILDIN_SETTINGS` 的键，同步写进 `config::BUILTIN_SETTINGS`（虚线名；空值 = 删除）。只取**服务端**那份 map，本地用户选项注入不进来 |
| 心跳返回体 | `api-server/server.js` | 策略包在 `rsp.strategy` 里下发——客户端只解析这个字段，顶层 `config_options` / `extra` 一直被丢弃 |
| 默认策略 | `api-server/server.js`、`deploy/setup-api.sh` | 至少带 `{"allow-logon-screen-password": "Y"}`，并把 `modified_at` 推到当前时间，客户端下一次心跳就拿到 |
| 下载页 | `api-server/server.js` `ARTIFACT_TYPES` | 新增 `.msi`（Windows 安装包），并把 `.exe` 的说明改成"会注册系统服务、需要一次 UAC" |

### 结论：为什么 Windows 产物必须装服务

**发布的 Windows 产物必须安装服务**：控制登录界面需要 winlogon 令牌进程，而这个进程只能由已安装的
服务启动。所以包名仍叫 `RemoteDesk-1.5.5-portable.exe`（客户链接不变），但语义上它不再是
"绿色免安装"——双击后点「安装」、确认一次 UAC 即可；已经装过服务的机器再双击，直接进主界面。

### MSI

`.github/workflows/flutter-build.yml` 的 "Build msi" 步骤本来就产出
`SignOutput/RemoteDesk-${VERSION}-${arch}.msi`（x86_64 / aarch64）。下载页按目录里真实存在的文件列出，
把 MSI 传到 `/var/www/hdmp-downloads/`（连同 `.sha256` 旁文件）之后页面自动多一条，
**既有 7 个下载 URL 不变**。上传步骤见 `deploy/README.md`。

线上已于 2026-12-25 上架本地构建的 `RemoteDesk-1.5.5-x86_64.msi`
（24826218 字节，sha256 `0529d54ebdc123e039452eed094ae638ca2971f36f2324780e22a6429c07df82`），
连同新构建的 `RemoteDesk-1.5.5-portable.exe`
（24364544 字节，sha256 `81f7431f748c3d02454090590199e63d8f389f537af8edbe46d84a3e64a05c13`，
**含 `install = true` 标记**）一起覆盖上传，下载 URL 全部不变，现共 8 个产物。
旧文件备份在服务器 `/var/backups/hdmp/win-bak/`。

### 升级换不掉旧文件（客户侧必现）

打包器解包时写文件失败会**静默忽略**（`libs/portable/src/bin_reader.rs` 的 `fs::write` 错误被丢弃）。
解包目录 `%LOCALAPPDATA%\remotedesk\` 里的 `librustdesk.dll` 与 `RemoteDesk.exe` 会被正在运行的
旧客户端占着，写不进去——于是客户双击新包，解包目录里仍是旧文件，跑的还是旧代码，
上面那些修复（装服务、策略下发）**一个都到不了老客户**。

已修：写失败不再被吞；改为先停掉从该解包目录启动的旧客户端进程再重试，
仍失败则弹窗报错并中止，不再启动陈旧载荷（`libs/portable/src/main.rs`）。
实测：旧包解包并运行后，用旧打包器的包覆盖 → dll 保持旧版；用新打包器的包覆盖 → dll 换成新版。

### 下载页文案

`.exe` 条目的标题从「Windows 免安装版」改成「Windows 单文件版」——它现在确实会装服务，
叫「免安装版」会误导客户；说明文字同步写清「首次运行弹安装页、已装服务则直接进主界面」。

## 9. 2026-12-26：Windows「仅被控端」版本

### 需求

要一个只能被别人远程控制、不能主动控制其他电脑的 Windows 客户端；界面保持现在的样子，
不相关的功能去掉。

### 实现

上游本来就有完整的 incoming-only 模式（协议层拒绝外连 + Flutter UI 自动隐藏设备列表和主控面板），
所以这个版本只是一个**构建开关**，没有新写的协议代码：

| 改动 | 位置 | 效果 |
|---|---|---|
| 新的 cargo 特性 | `Cargo.toml` `incoming-only = []` | 特性打开时 `crate::common::is_incoming_only()` 恒为 true |
| 新的构建参数 | `build.py` `--incoming-only` | `get_features()` 里追加 `incoming-only`，其余构建流程不变 |
| 统一的判定入口 | `src/common.rs` `is_incoming_only()` | 特性优先，没有特性时回落到运行时的 `conn-type` 设置（老行为不变） |
| 调用点切换 | `src/client.rs`、`src/flutter_ffi.rs`、`src/ui.rs` | 4 处从 `config::is_incoming_only()` 改为 `crate::common::is_incoming_only()` |

行为（全部由上游 incoming-only 逻辑提供）：

- 界面保留本机 ID 和密码，隐藏设备列表、主控面板、外连相关设置项；配色、布局、品牌不变；
- 主动发起连接一律被拒（`src/client.rs`：普通连接直接 `bail!("Incoming only mode")`）；
  被控端点「切换双方」时仍允许一次经过验证的回连；
- 仍然会安装系统服务——锁屏/登录界面要能被远控就必须有服务（见第 8 节）。

### 产物

`RemoteDesk-1.5.5-host-only-portable.exe`
**24363520 字节**，sha256 `a321bdd65895ae12d76d02a2f8102c3a9a9d4389a19a32f714503cf15f393c74`

构建命令（本地 Windows）：

```powershell
cargo build --locked --features flutter,incoming-only --lib --release
python build.py --portable --flutter --incoming-only
```

对比完整版（`RemoteDesk-1.5.5-portable.exe`，2026-12-27 重建后 24378368 字节）：包内 `librustdesk.dll`
md5 `2d791a0637bf2797fbebdc138af1a004`（仅被控端版）vs `bd81da463844acc84223c0e8d903d729`
（完整版），`dylib_virtual_display.dll` 两者一致；两个包都带 `install = true` 标记。

### 分发

下载页第 9 个产物（`api-server/server.js` 的 `describeArtifact()` 对 `host-only` 单独给标题和说明，
避免被当成「也能控制别人」的包）。既有 8 个下载 URL 不变。

**注意**：仅被控端版和完整版用的是同一个服务名和安装目录（`RemoteDesk` / `C:\Program Files\RemoteDesk`），
同一个机器上只能装其中一个；换版本就是覆盖安装。

## 10. 2026-12-26：macOS / Linux 产物重建 + 一次 nginx 事故

### 产物重建

macOS 与 Linux 的 6 个产物按第 8 节的修复全量重建并覆盖上架（文件名与 URL 全部不变，
旧文件备份在服务器 `/var/backups/hdmp/cross-bak/`）：

| 文件 | 字节 | sha256 |
|---|---|---|
| `RemoteDesk-1.5.5-x86_64.dmg` | 38052039 | `1c87996c5b444cd48ce91d803450456070130fb06a7224dbe708a90f40e40bc6` |
| `RemoteDesk-1.5.5-aarch64.dmg` | 31657223 | `78c09eecbadcd96c1fc6a6a64d930fbd82d411a92d7ae3069aec11ae8747564c` |
| `remotedesk-1.5.5-x86_64.deb` | 25723824 | `6db48cdf3cd17e84e63832cedc23b9d5b9d5d30d0a2eb4a99679c295c8d8539e` |
| `remotedesk-1.5.5-aarch64.deb` | 23966396 | `0e61eb3ddce2610087ec89b106407249348fcc45caa5a3eacbd332cce7cded07` |
| `RemoteDesk-1.5.5-x86_64.AppImage` | 83876344 | `c771b2ddbd999b25efe863ff5ce1eb6e21f08dafc4f3dec58c6906e64aed0ddc` |
| `RemoteDesk-1.5.5-aarch64.AppImage` | 81054216 | `c83c61f7b015475cb48f1d0c6285a1a1b1140a52f3726d26f99703e33e487014` |

两个 dmg 里 `Contents/MacOS/RemoteDesk` 与 `Contents/MacOS/service` 都带 `LC_CODE_SIGNATURE`，
`_CodeSignature/CodeResources` 也在（ad-hoc 签名，Apple Silicon 上不会报 "is damaged"）；
仍未做 Apple 公证，首次打开需右键 →「打开」。

aarch64 dmg 的 CI runner（`macos-26`）当天排队拿不到机器，两轮 job 都被取消；
最后在临时分支上用 `macos-15` 跑只编 aarch64 的精简 workflow 拿到包（run `51871156340`）。
临时分支已删，`build-crossplatform.yml` 未改动。

### nginx 事故（下载页挂了 1 小时 58 分）

`apt-daily-upgrade` 在 06:13 重启 nginx，`/etc/nginx/sites-available/hdmp-docs` 里的
`proxy_pass https://rustdesk.com/docs/` 是**启动时**解析上游域名，那一刻 DNS 解析失败，
nginx 直接 `[emerg] host not found in upstream` 拒绝启动 —— 下载页和客户端 API
（心跳/策略下发都走它）一起下线，直到 08:12 才手工拉起。监控 06:17 发了告警邮件但只报不修。

两处修复：

- `deploy/setup-docs.sh` 改成变量形式的 `proxy_pass`（`set $docs_upstream ...;
  proxy_pass $docs_upstream$uri$is_args$args;` + `resolver 127.0.0.53 ipv6=off`），
  上游域名改为**按请求解析**，nginx 启动不再依赖它。已实测：把 `rustdesk.com` 指到
  `0.0.0.0` 后 `systemctl restart nginx` 仍能起来，只有 docs 这个站返回 502。
- `deploy/monitor-server.sh` 增加 nginx 自愈：nginx 不在 active 但 `nginx -t` 通过时，
  直接 `systemctl start nginx` 再判定（配置本身坏了不碰，只报 FAIL）。

hbbs / hbbr 全程未受影响（自建服务器进程没重启过），全程也没在服务器上构建 RustDesk。

## 11. 2026-12-27：标签页拖出成独立窗口

### 需求

多个会话同时开在同一个窗口里时，它们共享同一块画布，没法给不同会话不同的分辨率，
也没法把某个会话单独拖到另一台显示器上。上游只有标签右键菜单里的「Move tab to new window」
（仅 tabs > 1 时出现），而且新窗口开在保存过的位置，不会跟着鼠标落点走。

### 做法

会话搬运走的是上游已有的路径（`kWindowEventMoveTabToNewWindow` → 主窗口
`rustDeskWinManager.moveTabToNewWindow()` → 新窗口用 `session_id` + `tab_window_id`
接管会话、旧窗口关掉旧标签），没有新增协议。本次新增的是「怎么决定新窗口开在哪」。

- `flutter/lib/utils/tab_detach.dart`（新文件）：拖出判定的纯函数与坐标换算。
  - `shouldDetachTab()`：拖出判定（拖动够远 + 光标越过窗口边界）。
  - `isCursorOutsideWindow()`：判断光标是否已经离开窗口。
  - `detachFrame()`：由当前窗口的 frame + 落点偏移算出新窗口的 frame。
  - `displayAt()` / `displayArea()`：找到光标所在显示器的可见区域，用来把新窗口留在那块屏上。
- `flutter/lib/desktop/widgets/tabbar_widget.dart`：标签栏上的拖出手势 + 一个分离按钮。
  - `_DetachableTab` 包住每个标签：按下时记下光标和指针位置，之后每 40ms 轮询
    `screenRetriever.getCursorScreenPoint()`。标签一旦被拖出窗口，窗口就收不到指针事件了，
    只能靠轮询全局光标判断（Windows 的纯 Dart 做不到 Chrome 那种原生拖出）。
  - 拖动超过 30px 且光标越过窗口边界 12px 才算拖出，避免误触。
  - 标签 hover 时出现 `Icons.open_in_new` 分离按钮，作用同上游右键菜单项。

### 坐标换算（读插件源码确认）

| | 光标（`screen_retriever`） | `WindowController.setFrame` |
|---|---|---|
| Windows | `GetCursorPos / devicePixelRatio`，虚拟屏左上原点 | `MoveWindow` 物理像素 |
| macOS | points，`y = visibleHeight - mouseLocation.y` | NSRect，`origin.y = 主屏高 - top - height` |
| Linux | gdk 逻辑像素 | `gtk_window_move/resize` 逻辑像素 |

光标坐标和 frame 坐标在 macOS 上原点不同，所以**只用差值**（光标位移、标签在窗口内的偏移），
不做绝对坐标换算；逻辑像素 → frame 单位只在 Windows 上要乘 `devicePixelRatio`。

### 改动清单

- `flutter/lib/utils/tab_detach.dart`（新）
- `flutter/lib/utils/multi_window_manager.dart`：`moveTabToNewWindow()` 多带一个 `frame`；
  带上 frame 时强制新建窗口（不复用已隐藏的窗口），并把 frame 放进新窗口的创建参数。
- `flutter/lib/desktop/widgets/tabbar_widget.dart`：`DesktopTab.onDetachTab`、拖出判定、分离按钮。
- `flutter/lib/desktop/pages/remote_tab_page.dart`、`view_camera_tab_page.dart`：接上拖出回调。
- `flutter/lib/desktop/pages/desktop_home_page.dart`：`kWindowEventMoveTabToNewWindow` 解析可选的 frame。
- `flutter/lib/main.dart`：新窗口如果带 frame 就用它定位，不再恢复保存过的位置。
- `flutter/lib/common.dart`：`parseParamFrame()`。
- `flutter/pubspec.yaml` / `pubspec.lock`：`screen_retriever` 改成直接依赖。
- `flutter/test/tab_detach_test.dart`（新）：坐标换算的单元测试。

### 用法与限制

- 只有远程桌面 / 远程摄像头的窗口、且窗口里不止一个标签时才能拖出。
- 新窗口沿用旧窗口的大小，并被限制在落点所在显示器的可见区域内；之后每个窗口可以独立
  缩放 / 最大化，各自按自己的会话分辨率显示。
- 拖动标签时该窗口标题栏的拖动手势会让位（Chrome 同款行为）；要拖窗口请拖标签栏空白处。
- 落点算的是窗口**内容区**的左上角。Windows 的窗口没有原生标题栏（标题栏是客户端自己画
  的，内容区就是整个窗口），所以新窗口正好落在光标处；macOS 有原生标题栏（约 28px），
  新窗口的标题栏会落在光标上方一点。
- Windows 上跨不同缩放比例的两块屏拖出时，落点会有几个像素到几十像素的误差
  （`screen_retriever` 用发起拖动的那个窗口的 `devicePixelRatio` 换算光标位置）。

### 产物

功能在 Flutter 层，9 个产物全部要重建才能带上这个功能。Windows 两个产物本地重建，
macOS / Linux 六个产物由 CI（`.github/workflows/build-crossplatform.yml`，手动触发，
run `52045970450`）重建；文件名、URL 全部不变，旧件备份在服务器
`/var/backups/hdmp/win-bak/` 与 `/var/backups/hdmp/cross-bak/`：

| 文件 | 字节 | sha256 |
|---|---|---|
| `RemoteDesk-1.5.5-portable.exe` | 24378368 | `3b83bd490aeee2ca4e4194c9e115599dcfe39ca84ddcd90eb8b3e8a03e0a709f` |
| `RemoteDesk-1.5.5-x86_64.msi` | 24858986 | `2dfd7e8a30af9c36db23fb93f21af4862f449528ed76e6014e0b5883ee156620` |
| `RemoteDesk-1.5.5-x86_64.dmg` | 38066085 | `d2f61e1acfa7cfa04a63705a4345a50bf29d5ebb978546234f9a626013dfd193` |
| `RemoteDesk-1.5.5-aarch64.dmg` | 31416529 | `ff295a201f8952726c1de1db7200029a82788dfa05f7194526275f3c9e188bc7b` |
| `remotedesk-1.5.5-x86_64.deb` | 25751024 | `8d6610091119ad45c7297691264834d80ddbbd06376113a34de05bcb7e435ad0` |
| `remotedesk-1.5.5-aarch64.deb` | 23987652 | `f28cbcc068502779bd1a0bf1fc61943f565d3465e6b6e4943debd3e457cd9ceb` |
| `RemoteDesk-1.5.5-x86_64.AppImage` | 89221624 | `32ef1302838dc470cfd17abb4d900a441d8f3b6e87b941de2944310d1419771e` |
| `RemoteDesk-1.5.5-aarch64.AppImage` | 86014472 | `23adc51e5ef61140ef8095413f50c5eba63e54a7ff52b92539672c1b30c4f575` |

仅被控端版（`RemoteDesk-1.5.5-host-only-portable.exe`）没重建：那个版本只能被远控，
没有多会话的标签栏，这个功能在它上面根本用不到。

MSI 是本地构建的（步骤见 `deploy/README.md`），包里的 `app.so` 是 13829024 字节的新版
Flutter bundle。

### 2026-12-29：这个功能其实一直没工作过（1.5.7 修）

真机一测发现按钮和拖拽都没反应。查下来是两个 bug：

1. **拖拽永远不开始**：拖拽检测挂在 tab 的 `GestureDetector.onPanStart` 上，而 tab 栏是
   一个**可横向滚动的 ListView**，它的横向拖动识别器在手势竞技场里先接受
   （横向 slop 18px vs pan slop 36px），tab 的 pan 根本不触发，轮询光标的逻辑从没跑过。
   改用 `Listener` 拿原始指针事件（不参与竞技场），里面保留 upstream 那个空的 pan，
   保持「拖 tab 时列表不滚动、窗口不跟着动」的上游行为。
2. **坐标算错**：`PointerEvent.position` 是**相对控件**的（相对 tab 栏），不是相对窗口的，
   窗口原点因此算错，「光标是否离开窗口」永远不成立。改用 GlobalKey 换算成窗口坐标。

另外按钮路径原来会**优先复用一个隐藏的「不活动」窗口**（tab 被搬过去但窗口不显示，
用户看着就是「什么都没反应」），而且中间任何异常都被 `async` 吞掉、一行日志都没有。
现在分离出来的 tab **一定开自己的新窗口**，每一步都有 `debugPrint`。

拖拽逻辑抽成了独立组件 `DetachableTab`（`flutter/lib/utils/tab_detach.dart`），
并补了 **widget 测试**（`flutter/test/tab_detach_widget_test.dart`）：用假的
`screen_retriever` 通道驱动真实指针事件，覆盖「拖出窗口会分离 / 点击不分离 /
窗口内拖动不分离」三个场景。上一版只有纯函数的单测，所以这两个 bug 一个都没被测出来。

## 12. 2026-12-27：Windows 重装后一直离线（`stop-service` 残留）+ 版本号升到 1.5.6

### 现象

客户机器上的被控端连不上：对端显示「远程电脑处于离线状态」。
客户端日志里既没有 `start rendezvous mediator of rs.hdmp.cn`，也没有心跳。

### 根因

`uninstall_service()`（`src/platform/windows.rs`）删掉服务后把 `stop-service = 'Y'`
写进 `RemoteDesk2.toml`，然后直接 `std::process::exit(0)` —— 这个标记永久留在配置里。

MSI 又把它放大了一次：安装包里的自定义动作 `SetPropertyServiceStop` 会读配置里的
`stop-service` 并写回 MSI 属性 `STOP_SERVICE`，而 `RustDesk.wxs` 里
`CreateStartService` 的条件是 `(NOT STOP_SERVICE="'Y'")` —— 于是安装器**干脆不创建服务**
（`sc qc RemoteDesk` → 1060「指定的服务未安装」）。

两件事叠加：服务不存在，配置里还留着 `stop-service='Y'`。
客户端看到这个标记就不注册 hbbs、也不发心跳
（`src/rendezvous_mediator.rs:329`、`src/hbbs_http/sync.rs:119`），
对端自然只看到「离线」。

本机验证：把配置里的 `stop-service` 清空后重启客户端，日志立刻出现
`start rendezvous mediator of rs.hdmp.cn`，心跳 200，hbbs 侧 `devices.json` 的
`last_seen` 跟着刷新。

### 修复

- **MSI**：安装时一律重建服务。`stop-service` 只是运行时标记，卸载会留下残值；
  服务注册状态也会被 `TryStopDeleteService` 先删后建。两者都不能决定「服务装没装」，
  所以删掉 `SetPropertyServiceStop`、`SetPropertyIsServiceRunning` 两个自定义动作、
  `STOP_SERVICE` 属性，以及 `TryDeleteStartupShortcut` 的条件。
  安装序列里 `TryStopDeleteService`（seq 3487）仍然排在 `CreateStartService`（seq 6593）
  之前，顺序上还是「先删旧服务、再建新服务」。
- **客户端**：服务确实已经注册时，清掉残留的 `stop-service` 标记
  （`src/platform/windows.rs::clear_stale_stop_service_option()`，由
  `src/server.rs::start_server()` 调用）。服务不在就不动 —— 用户主动删掉服务时，
  这个标记是有意义的（客户端不该再把自己注册上去）。

### 行为变化（要写进发布说明）

- MSI 安装现在**总会**把 Windows 服务装回来，即使配置里残留 `stop-service='Y'`。
  「装包 = 装服务」是 HDMP 无人值守场景需要的；客户如果主动卸载过服务，
  重装一次安装包就等于把服务重新装上。
- 已经装过服务的老机器，只要换新的客户端即可（客户端会自己清掉残留标记）。

### 版本号

产物文件名带版本号，所以这次把版本从 1.5.5 提到 **1.5.6**
（`Cargo.toml`、`flutter/pubspec.yaml`（`1.5.6+74`）、`Cargo.lock`、
两个 CI workflow 的 `VERSION`、两个 AppImage recipe、三个 rpm spec、`res/PKGBUILD`）。

**下载页地址不变**（<https://api.hdmp.cn/releases/latest>），
但 9 个产物的文件名从 `*-1.5.5-*` 变成 `*-1.5.6-*`，**直链要跟着换**。
线上 1.5.5 的旧件备份到 `/var/backups/hdmp/win-bak/` 与 `/var/backups/hdmp/cross-bak/`
之后从下载目录移除，页面仍然列 9 个产物（页面上的「版本 1.5.6」是从文件名里解析的，
api-server 不用改）。

### 产物

Windows 三个产物本地重建（完整版 / 仅被控端版用 `build.py --portable --flutter`，
MSI 用本地 WiX，见 `deploy/README.md`），macOS / Linux 六个产物由 CI
（`.github/workflows/build-crossplatform.yml`，手动触发，run `52128865718`）重建。
其中 macOS aarch64 那个 job 第一次因为 `macos-26` runner 排不到机器被取消
（排队 15 分钟后 GitHub 取消，和 2026-12-26 那次一样），
用 workflow 的「re-run failed jobs」重跑一次就拿到了。

| 文件 | 字节 | sha256 |
|---|---|---|
| `RemoteDesk-1.5.6-portable.exe` | 24380416 | `0035b2a342b4bab664bc7f5721fdf2103892190563c83d9c941919edf89cb2db` |
| `RemoteDesk-1.5.6-x86_64.msi` | 24846125 | `432450a43637db4f574a4c8d7ca27dd171cd12e09da1f128bd5c271dd27bd21c` |
| `RemoteDesk-1.5.6-host-only-portable.exe` | 24379904 | `47dd6fca3008072e47168a06e62c8dc8eb0a4d4b87c8dfd01649439c6e151f1e` |
| `RemoteDesk-1.5.6-x86_64.dmg` | 38068335 | `cf3e3c72215aba58306f696414835fa6fe5861b8d7d56fe6dde7134a81d4edfd` |
| `RemoteDesk-1.5.6-aarch64.dmg` | 31416361 | `45730291864468b76fa8cdc3c56d4aa5179f02db999fd86f185cd0124954cba9` |
| `remotedesk-1.5.6-x86_64.deb` | 25755592 | `3ea152d289caf90c2cb93dd788793ba502b2cefbeba596e32d54a1d393d3d99b` |
| `remotedesk-1.5.6-aarch64.deb` | 23985300 | `4a449475f7b41d9873436e65d58551b38a9b4cd7f7482f747c5206af442168c5` |
| `RemoteDesk-1.5.6-x86_64.AppImage` | 89065976 | `0d00be5863fb8ab1cb56e6e756d53d969333276e9c58b9fdab4a2c86b3861369` |
| `RemoteDesk-1.5.6-aarch64.AppImage` | 86145544 | `589b00a874d61753b883ec86e223b38844d268fed127f4ac1f396b01bf1441f8` |

这一轮**仅被控端版也重建了**（1.5.5 那轮没重建）：它也是被控端，
`stop-service` 残留同样会让它离线。

## 13. 2026-12-27：macOS 被控端「连上但没有画面」（等客户确认）

### 现象

Windows 客户端能连上 mac 被控端：TCP 直连打通、peer info 正常、音频/剪贴板正常，
但 37 秒内一个视频帧都没收到 —— 客户端日志既没有 `Received first video frame`，
也没有 `new video handler for display #0`。

### 已经排除的

- **不是编码太慢**：mac 侧自动选到 AV1（AOM 软编，3584x2240 = 8MP）。本机用同一个
  AOM 编码器实测（合成画面，8 线程）：1920x1080 约 48~60 ms/帧、
  3584x2240 约 56~78 ms/帧，也就是 ~15 fps，不至于「一帧都发不出来」。
- **不是解码器对不上**：mac 侧发来的 `update supported encoding` 是
  `{h264:false, h265:false, vp8:true, av1:true}` —— 它已经按「客户端能不能解」筛过一遍，
  选的就是客户端能解的 AV1；客户端这边的 AV1 解码器是好的
  （连 Windows 被控端时同样走 AV1，日志有 `create AV1 decoder success`）。
- **不是连接/协议层**：hbbs 配对、relay、peer info、音频都正常。
- **不是编码器**：mac 端日志 `connection count: 1, used preference: Auto, encoder: AV1`
  说明编码协商已经定了，根本没走到编码那一步。

### 2026-12-28 的 mac 端日志（决定性证据）

```
[08:26:10.401487] DEBUG [src/server/video_service.rs:487] #displays=1, current=0, origin: (0, 0), width=3584, height=2240, cpus=6/12, name:69734662
[08:26:10.401543] DEBUG [src/server/video_service.rs:516] Try create capturer with capturer privacy mode id 0
[08:26:10.401552] DEBUG [src/server/video_service.rs:365] Create capturer from scrap
[08:26:10.404964] INFO  [src/server/video_service.rs:1059] stop video service: monitor0
[08:26:10.405001] ERROR [src/server/service.rs:308] Error of monitor0 service: Failed to create capturer
```

每 ~1 秒重试一次，全程如此。**画面采集器根本没建起来** —— 显示器枚举正常
（`CGGetOnlineDisplayList` 不需要授权），音频采集也正常
（`Audio capture start call succeeded`），唯独 `CGDisplayStreamCreateWithDispatchQueue`
这一下失败。所以问题在 macOS 的采集侧，跟编码、协议、客户端都无关。

失败点在 `libs/scrap/src/quartz/capturer.rs::Capturer::new()`：
`CGDisplayStreamCreateWithDispatchQueue` 返回空 / `CGDisplayStreamStart` 返回错误。
上层用 `.with_context(|| "Failed to create capturer")` 包了一层，而
`src/server/service.rs:308` 用 `{}` 打印，**CGError 的具体码被丢掉了**。

### 1.5.7 的日志给出了最终答案（2026-12-28 晚）

客户装上带诊断的 1.5.7 之后，日志里同时出现了三行：

```
ERROR [libs/scrap/src/quartz/capturer.rs:73] CGDisplayStreamCreateWithDispatchQueue returned null for display 69734662 at 3584x2240
WARN  [libs/scrap/src/common/quartz.rs:44] Capture at 3584x2240 failed, retry at 1792x1120
ERROR [libs/scrap/src/quartz/capturer.rs:73] CGDisplayStreamCreateWithDispatchQueue returned null for display 69734662 at 1792x1120
ERROR [src/server/service.rs:308] Error of monitor0 service: Failed to create capturer: the screen recording permission is not granted
```

三件事同时确定：

1. **不是尺寸问题**：3584x2240 和降级后的 1792x1120 **两个尺寸都被拒**；
2. **app 自己说录屏权限没生效**：`CGPreflightScreenCaptureAccess()` 返回 false，
   也就是 TCC 里**当前这个二进制没有被授权**；
3. 于是 `CGDisplayStreamCreateWithDispatchQueue` 直接返回空 —— macOS 不给没授权的进程建流。

### 为什么会出现这种局面

- 我们的 dmg 是 **ad-hoc 签名**（`codesign -dv` 显示 `Signature=adhoc`、
  `TeamIdentifier=not set`），TCC 的授权记录是按**二进制的 code signature** 记的，
  **换一次包签名就变一次**，旧的授权立刻失效。
- 授权还必须在**进程启动时**才生效：给正在运行的 app 授权，不重启它是不算数的。
- 所以：给 1.5.6 授权 ≠ 给 1.5.7 授权；1.5.6 授权后没重启 app 也等于没授权。

这也解释了「为什么第一版在 16 寸上正常」：**那时机器上是 macOS 12/13**，
而且授权是给那一版签名的。同一份代码、同一台机器，12/13 上 `CGDisplayStream` 正常；
13 寸那台现在还停在 macOS 12.7.6，装 1.5.6 时现场授权过，所以一直正常。

### 1.5.7 的修法

- `libs/scrap/src/quartz/capturer.rs`：stream 为空、以及 `CGDisplayStreamStart` 的
  CGError 都打进日志；
- `src/server/video_service.rs`：
  - 采集失败时顺带查一次屏幕录制权限，没权限时错误信息直接写明
    「the screen recording permission is not granted」；
  - **缺权限时主动向 macOS 请求一次录屏权限**（每个进程只请求一次，
    `CGRequestScreenCaptureAccess()` 会弹出系统授权框）——
    客户在**被控的那台 mac**上点一下「允许」，下一秒采集就恢复，
    不用再翻系统设置、也不用再找我们；
- `libs/scrap/src/common/quartz.rs`：整分辨率采集被拒时退回逻辑分辨率再试一次
  （这次没派上用场，但对界面分辨率被缩放过的机器有用，保留）。

### 排除掉的

- **不是 macOS 26 的 TCC responsible-process 规则**：客户机是 macOS 15.8，
  那条规则是 26 才开始的（上游 discussion #15364）。
- **不是启动上下文**：手动双击打开 app 一样失败。
- **不是采集尺寸**：两个尺寸都被拒，见上面的日志。
- **不是编码/解码/连接层**：见上。
- **不是 ad-hoc 签名本身**：13 寸那台同样是 ad-hoc 签名，正常。

### 已知遗留（上游问题，我们没搬）

macOS 15 把 `CGDisplayStream` 标记为 obsoleted（内部转 ScreenCaptureKit），
上游 issue #16402 记录了另一种表现：**建流成功但画面全黑**，且「显示器睡眠再唤醒」能恢复。
兜底方案是上游 PR #16464（`CGWindowListCreateImage` 采集器 + 3 秒健康探测）。
我们这次没搬：它要改 5 个文件、约 250 行，而且本机没有 macOS 工具链，
**改完无法本地编译验证**，只能靠 CI 逐个试。客户机上的具体表现是「建不出流」，
不是「全黑」，所以先不做；等真遇到「授权给了还是黑屏」的机器再上。

### 发布说明要写

- 升级到新版本的 macOS 用户，请在「系统设置 → 隐私与安全性 → 屏幕录制」和
  「辅助功能」里**重新授权** RemoteDesk（我们的包是 ad-hoc 签名，每次升级签名都会变，
  macOS 会把旧授权作废）；授权后如果还没画面或还不能操作，请**完全退出 RemoteDesk 再打开**。
  - 症状：系统设置里明明是「开」的，但实际不生效 —— 那是**旧构建**的授权记录。
    重新授权的正确做法：`tccutil reset ScreenCapture cn.hdmp.remotedesk` /
    `tccutil reset Accessibility cn.hdmp.remotedesk`，再重新允许；
    或者在系统设置里把 RemoteDesk 用 **−** 删掉、再用 **+** 加回去。
  - 新版本（1.5.7 起）在采集因为缺权限失败时，会**主动弹窗请求录屏权限**，
    点「允许」即可，不需要手动去系统设置里找。
  - 根治要换签名方式：ad-hoc 签名每次构建都变，TCC 的授权（按代码签名记）必然失效。
    用开发者证书（TeamID 不变）或一个固定的自签证书，授权就能跨版本保留。

## 14. 2026-12-30：1.5.7 —— 标签页拖出真的能用 + 会话窗口里直接新建连接

这一版没有新功能，**是把之前一个都没工作过的功能修好了**（第 11 节和第 13 节记的那些坑）。
三个交互现在都实测通过（Windows 客户端 + macOS 被控端）。

### 拖标签出独立窗口 / ⊞ 按钮分离窗口

之前从来没成功过，原因有五个：

1. **拖拽的手势根本没开始**：拖拽检测挂在 tab 的 `GestureDetector.onPanStart` 上，
   而 tab 栏是一个**可横向滚动的 ListView**，它的横向拖动识别器在手势竞技场里先接受
   （横向 slop 18px vs pan slop 36px），tab 的 pan 永远不触发。
   改用 `Listener` 拿**原始指针事件**（不参与竞技场），里面保留 upstream 那个空的 pan，
   保持「拖 tab 时列表不滚动、窗口不跟着动」的上游行为。
2. **窗口坐标算错**：`PointerEvent.position` 是**相对控件**的（相对 tab 栏），
   不是相对窗口的，窗口原点因此算错，「光标是否离开窗口」永远不成立。
   改用 GlobalKey 换算成窗口坐标。
3. **取不到全局光标**：光标位置来自 `screen_retriever` 插件，而它在多窗口 app 里
   **只有主窗口注册了**（它的 channel 是静态变量），会话窗口里没有这个通道
   （`MissingPluginException`）。改成**向主窗口要光标位置**。
4. **⊞ 按钮的消息里插的是函数本身**：我们写的是 `'$windowId()'`，
   Dart 的字符串插值里 `$windowId` 插的是函数（`Closure: () => int from Function 'windowId'`），
   不是它的调用结果；upstream 写的是 `'${windowId()}'`。
   消息改由一个函数生成，并加了单测钉住格式。
5. **分离出来的 tab 消失了**：upstream 的逻辑会优先把 tab 搬进一个**隐藏的**窗口
   （用户看着就是「什么都没反应」）。分离出来的 tab 现在**一定开自己的新窗口**。

### 会话窗口里直接新建连接

之前只有主窗口有「列设备 + 填 ID」的页面，会话窗口想连别的机器只能把主窗口叫过来。
现在会话窗口的 tab 栏里多了一个 **「⊞ 添加」**按钮（紧挨着标签页），
弹出的对话框里：

- **ID 栏是可输入的下拉菜单**，默认列出**已保存过的连接**（主机名 + ID + 在线状态），
  点一条**直接连上**（自动带上它保存的密码）；
- 没保存过的机器就**手动填 ID + 密码**连接；
- 打字时按 ID / 主机名 / 用户名实时过滤。

和光标位置一样，**设备列表的数据在主窗口**，会话窗口通过 `get_peers` 事件向主窗口要
（peer 的模型是每个窗口各一份，会话窗口那份是空的）。

### 补的测试

`flutter/test/tab_detach_widget_test.dart` 用假的 `screen_retriever` 通道驱动真实指针事件，
覆盖「拖出窗口会分离 / 点击不分离 / 窗口内拖动不分离 / 消息以窗口 id 开头 /
消息带落点坐标」；`flutter/test/new_connection_dialog_test.dart` 覆盖设备列表的过滤。
之前只有纯函数的单测，没覆盖「窗口之间怎么拿数据」这条链路，
所以上面这些问题一个都没被测出来。

### 产物

9 个产物全部重建（Windows 三个本地构建，macOS / Linux 六个由 CI
`.github/workflows/build-crossplatform.yml` 重建，run `52741893766`），
1.5.7 的文件名换成了新名字，1.5.6 的旧件备份到
`/var/backups/hdmp/win-bak/` 与 `/var/backups/hdmp/cross-bak/` 之后下线，
下载页（<https://api.hdmp.cn/releases/latest>，地址不变）仍然列 9 个产物。

| 文件 | 字节 | sha256 |
|---|---|---|
| `RemoteDesk-1.5.7-portable.exe` | 24388096 | `1ea567703aeef2e13b6a2a565282a113d06a7a453027b438037ddccb425d8216` |
| `RemoteDesk-1.5.7-x86_64.msi` | 24858413 | `00a1924513192eb5b668195d76845de52a0b4c7fc461095f4bab344c721d539c` |
| `RemoteDesk-1.5.7-host-only-portable.exe` | 24386048 | `442ef6828cd02b98c3a9d94d9bf835fa432a448041b2562f7e5d671453238144` |
| `RemoteDesk-1.5.7-x86_64.dmg` | 38081827 | `4bc9b1adbae5e8eb41d2670bc857abd9554a90801b00b53dd05ed937d02f4ec3` |
| `RemoteDesk-1.5.7-aarch64.dmg` | 31437672 | `0ee50a161411d3cad3aa8b06b80513d0f8a1ff500726eb094d350b899582e777` |
| `remotedesk-1.5.7-x86_64.deb` | 25744220 | `95822503fb3eaef2ba811d9689b96442eccf729ad93119af77c477030a70362f` |
| `remotedesk-1.5.7-aarch64.deb` | 23977516 | `4c8d4d37a5b1d033e98b91205f0435b41020b62d25822f34df977a662d1b907f` |
| `RemoteDesk-1.5.7-x86_64.AppImage` | 89242104 | `e5c0b42862b5bf0ec0bbc87d4dc98f07d58aa73b1ea2fa94d0f1f72f08ce63af` |
| `RemoteDesk-1.5.7-aarch64.AppImage` | 86022664 | `f11ca420d5f92dfe71d25a8b2deaf26b019601c15e71a36486e369d9da54a17f` |

这一轮 CI 的 macOS aarch64 job（`runs-on: macos-26`）反复排队超时被取消，
最后靠 workflow 的「Re-run failed jobs」重跑才拿到（12-28 那轮也是这么解决的，
`build-crossplatform.yml` 没有改动）。


