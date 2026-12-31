# iOS 控制端构建与内测说明

本文记录 **iOS 控制端（只做 Viewer，不做被控端）** 的构建、签名与内测链路。
CI（`.github/workflows/flutter-build.yml` 的 `build-rustdesk-ios` job）是权威参考，
本文只做取舍说明与**免费 Apple 账号**下的特殊处理。

Android 端是第二阶段，不在本文范围。

---

## 0. 一条命令

```bash
bash deploy/build-ios.sh
```

脚本是幂等的：已完成的步骤会跳过。常用开关：

| 开关 | 作用 |
|---|---|
| `--skip-codegen` | 不重新生成 Flutter bridge |
| `--no-codesign` | 出**未签名** ipa（交给 CI 或另一台 Mac 签名时用） |

> 没有 `--debug`：`project.pbxproj` 里 Rust 静态库的搜索路径写死在
> `release/`，cargo 出 debug 产物 Xcode 也不会链过去，混着用只会出错。

---

## 1. 依赖清单

| 依赖 | 版本 | 用途 | 说明 |
|---|---|---|---|
| macOS | 12+ | — | **iOS 只能在这上面编**，没有 Windows/Linux 的交叉编译路径 |
| Xcode | 15+（含 iOS 15 SDK） | 编译 / 签名 | `xcode-select --install` + App Store 下载 |
| Command Line Tools | 同 Xcode | `pod` / `git` | `xcode-select --install` |
| Rust | ≥ 1.75 | 核心 | CI 用 1.75；实测更新版本也能编 |
| Flutter | **3.24.5**（与 CI 一致） | UI 框架 | 见 §3.3 的补丁 |
| vcpkg | 任意近期版本 | libvpx / libyuv / aom / opus / ffmpeg | 见 §3.1 |
| CocoaPods | 1.15+ | Flutter 插件 | `sudo gem install cocoapods` |
| Python | 3.x | 脚本 | macOS 自带 |
| Pillow | 任意 | 重生成图标 | `pip3 install pillow`，仅在改图标时需要 |

`VCPKG_ROOT` **必须**指向 vcpkg 根目录：`libs/scrap/build.rs` 的 `find_package()`
先看 `VCPKG_ROOT`，找不到就退到 Homebrew，而 Homebrew 那条路对 iOS 直接 `panic!`。

```bash
export VCPKG_ROOT="$HOME/vcpkg"
export PATH="$VCPKG_ROOT:$PATH"
```

---

## 2. 账号与签名：免费账号的边界

本阶段用**免费 Apple Developer 账号（Personal Team）**。它能做的和不能做的：

| 能力 | 免费账号 | 付费 Program（$99/年） |
|---|---|---|
| Xcode 直接装到自己的设备 | ✅ | ✅ |
| 同时可注册的 iOS 设备数 | **3 台**（每年 10 台） | 不限 |
| 签名有效期 | **7 天**（到期必须重签） | 证书 1 年 / profile ≤ 1 年 |
| TestFlight 内测分发 | ❌ | ✅ |
| Ad Hoc 分发 | ❌ | ✅ |
| App Store Connect API Key | ❌ | ✅ |
| 推送 `aps-environment` | ❌ | ✅ |
| App Groups / iCloud / Keychain 共享 | ❌ | ✅ |

**结论**：免费账号只能做「开发者本人在自己的 Mac 上签、装到自己 iPhone 上」的功能验证。
要给同事或外部测试者装，**必须买 $99 的 Program**（见 §7）。

### 已经按免费账号改好的地方

`flutter/ios/Runner.xcodeproj/project.pbxproj`（三个 build configuration 都改了）：

- `PRODUCT_BUNDLE_IDENTIFIER` = `com.hdmp.remotedesk`（原来是上游的 `com.carriez.flutterHbb`）
- `DEVELOPMENT_TEAM` = `""`（原来是上游的 `HZF9JMC8YN`；留空让 Xcode 填你的 Personal Team）
- `CODE_SIGN_STYLE` = `Automatic`（原来没有这行，Personal Team 的自动签名需要它）
- `CODE_SIGN_IDENTITY[sdk=iphoneos*]` = `Apple Development`（原来 `iPhone Developer`，
  Xcode 14 起改名；旧名在新版 Xcode 里仍是别名，但改成新名更省事）

`flutter/ios/Runner/Runner.entitlements`：**已清空**。上游带的
`aps-environment`（推送）和 `com.apple.developer.networking.wifi-info`
（Wi-Fi 信息）在免费账号下**签不过**，而且代码里根本没人读 Wi-Fi 那个权限。

`flutter/ios/Runner/Info.plist`：

- 显示名 `RemoteDesk`（原来 `RustDesk`）
- URL scheme `remotedesk`（原来 `rustdesk`）。
  客户端自己算出来的 scheme 是 `APP_NAME.to_lowercase()`，见
  `src/common.rs` 的 `get_uri_prefix()`，而 `APP_NAME = "RemoteDesk"`
  （`libs/hbb_common/src/config.rs`）→ 上游留下的 `rustdesk://` 本来就对不上。
- **新增 `NSLocalNetworkUsageDescription`**。iOS 14+ 连局域网内的电脑（直连 IP）
  必须有这条声明和用户授权，**没有它系统会直接弹窗阻断**，只剩中继能用。
  这是远程控制类 App 最容易踩的坑。

`flutter/ios/exportOptions.plist`：`development` + `automatic`，去掉了上游的
team id 与 profile 名。

---

## 3. 步骤

### 3.1 vcpkg

用仓库自带的 manifest（`vcpkg.json`），triplet 是 **`arm64-ios`**
（`libs/scrap/build.rs` 的 `link_vcpkg()` 对 iOS 拼出来的正是 `arm64-ios`，
和 vcpkg 的 triplet 名一致）：

```bash
cd "$VCPKG_ROOT"
git checkout 9e593bb18ea69cc5095e012465dcd675a822ed0d   # vcpkg.json 的 baseline
cd -  # 回到仓库根
"$VCPKG_ROOT/vcpkg" install --triplet arm64-ios
```

产物落在 `$VCPKG_ROOT/installed/arm64-ios/{include,lib}`。

> iOS 这条链路上真正被链接的是 **libyuv / libvpx / aom**（`scrap/build.rs` 的
> `find_package()` 调用）。`vcpkg.json` 里还声明了 `opus`、`libjpeg-turbo`、
> `ffmpeg`，manifest 模式会一起装上，别手动裁剪。

### 3.2 Flutter bridge 代码生成

`src/bridge_generated.rs`、`src/bridge_generated.io.rs`、`flutter/lib/generated_bridge.dart`
是 **gitignore 的生成物**，仓库里没有，第一次构建必须生成一次
（否则 `src/lib.rs` 找不到 `bridge_generated` 模块，编译直接失败）：

```bash
cargo install flutter_rust_bridge_codegen --version 1.80.1 --features uuid --locked
flutter_rust_bridge_codegen \
  --rust-input ./src/flutter_ffi.rs \
  --dart-output ./flutter/lib/generated_bridge.dart \
  --c-output ./flutter/macos/Runner/bridge_generated.h
```

版本必须**严格锁 1.80.1**（`flutter/pubspec.yaml` 里 `flutter_rust_bridge: "1.80.1"`，
根 `Cargo.toml` 里 `=1.80`）。版本不一致 → Dart 与 Rust 两侧 ABI 不匹配，
表现是**运行期随机崩溃**，不是编译期报错。

> 上游 `AGENTS.md` 写「不要跑 codegen」，那条建议是给**改了 `src/flutter_ffi.rs`
> 之后想重新生成**的人看的（维护者本地没有锁定环境）。
> **首次从零构建必须生成一次**，改过 FFI 之后优先走 CI 的 `bridge.yml`。

### 3.3 Flutter 依赖

```bash
cd flutter
flutter pub get --enforce-lockfile
```

然后打上游那个补丁（CI 也在打）：

```bash
cd "$(dirname "$(dirname "$(which flutter)")")"
git apply "$REPO/.github/patches/flutter_3.24.4_dropdown_menu_enableFilter.diff"
cd -
```

补丁内容是「修复 Flutter 3.24 下拉框无法输入过滤」，不打只是 UI 小瑕疵，
但**和 CI 保持一致**能少一类「本地好好的、CI 挂了」的问题。

### 3.4 Rust 静态库

```bash
rustup target add aarch64-apple-ios
cargo build --locked --features flutter,hwcodec --release --target aarch64-apple-ios --lib
```

产物：`target/aarch64-apple-ios/release/liblibrustdesk.a`。

**这个路径是写死的** —— `project.pbxproj` 里三处
`LIBRARY_SEARCH_PATHS` 都指向 `$(PROJECT_DIR)/../../target/aarch64-apple-ios/release/liblibrustdesk.a`。
改输出目录会直接断链。

`--features flutter,hwcodec` 与 CI 一致（`hwcodec` → `scrap/hwcodec`，
拉 `rustdesk-org/hwcodec` crate）。

> **模拟器调试另需** `rustup target add x86_64-apple-ios`，
> 并且 `flutter/ios_x64.sh` 是**不带 `hwcodec`** 的（模拟器没有可用的硬解）。

### 3.5 Flutter 构建

```bash
cd flutter
flutter build ipa --release --no-codesign
```

产出：`flutter/build/ios/ipa/*.ipa`（未签名）。

带签名的构建：

```bash
flutter build ipa --release --export-options-plist=ios/exportOptions.plist
```

---

## 4. 签名与装机（免费账号）

### 4.1 一次性设置

1. Xcode → Settings → Accounts → **Add Apple Account**（登你的免费账号）
2. Xcode → Settings → Accounts → Manage Certificates → **+ Apple Development**
3. `open flutter/ios/Runner.xcworkspace`
4. 选中 **Runner** target → **Signing & Capabilities**
   - Team：选你的 Personal Team（Xcode 会把 Team ID 写回 `project.pbxproj`）
   - Bundle Identifier：`com.hdmp.remotedesk`（已经是了）
5. 用数据线连上 iPhone，在 Xcode 的 Devices 里选中它 → **Run**
   （第一次会提示信任证书，去 iPhone「设置 → 通用 → VPN 与设备管理」里信任）

### 4.2 每周重签

免费账号的 provisioning profile **7 天过期**。过期后 App 会闪退或提示签名无效，
重新 **Run** 一次即可（Xcode 会自动重新生成 profile）。

内测轮次期间把这件事记进日程 —— 每 7 天一次。

### 4.3 命令行装机（可选）

```bash
xcrun devicectl device install app \
  --device <UDID> \
  flutter/build/ios/Runner.app
```

适合「CI 出包 + 本地装」的流水线。

---

## 5. 验证清单

构建完成后按顺序验证：

1. **图标**：桌面上的图标是靛蓝渐变 + 白色「R」+ 显示器角标（`res/icon.png` 的设计），
   不是上游的蓝色圆环。图标由 `python3 res/gen_remotedesk_icons.py` 生成，
   该脚本现在**同时产出 iOS 的 appiconset**（全出血方形 + 无 alpha 通道，
   iOS 自己会加圆角遮罩，且 App Store 校验不接受带 alpha 的图标）。
2. **应用名**：图标下方显示 `RemoteDesk`。
3. **Bundle ID**：Xcode → target → Signing 里是 `com.hdmp.remotedesk`。
4. **服务器地址**：App 启动后日志里的 rendezvous 地址应是 **`rs.hdmp.cn`**，
   不是 `rs-ny.rustdesk.com`。这是「端点清零」的第一道验证。
5. **服务器公钥**：`RS_PUB_KEY` 是 `id_ed25519.pub` 的**原始内容**，
   base64 解出来正好 32 字节。写成双重 base64（44 字节）的话，
   每次密钥交换都会报 *Handshake failed: invalid public key from rendezvous server*，
   而**设备注册照样成功**，很容易被漏掉。
6. **局域网授权**：首次连接局域网内的电脑时，系统会弹「本地网络」授权框，
   **必须允许**。不允许就只有中继能用（表现为延迟高）。
7. **扫码连接**：扫码 → 连上一台电脑 → 画面正常 → 鼠标键盘可控 → 剪贴板双向同步。
8. **帧率与温度**：连续遥控 5 分钟，看是否掉帧、发烫。
   iOS 上 `hwcodec` 是否真的走 VideoToolbox 硬解**需要在这台机器上实测**
   （没走硬解就是软解，1080p 会明显掉帧）。

---

## 6. 已知限制

- **iOS 不能做被控端**。系统不允许截取其他 App 的画面，也不允许全局输入注入。
  内测说明里要写清楚「需配合电脑端使用」。
- **终端功能在 iOS 上没有**。Rust 侧对 iOS 关闭了终端
  （`src/connection.rs` 的 `cfg!(not(any(android, ios)))`），
  UI 上的入口要一并隐藏，别留一个点不动的按钮。
- **文件传输受沙盒限制**（`src/file_trait.rs` 有 iOS 分支），
  需在真机上确认是只读浏览还是可传输。
- **7 天过期**（免费账号），见 §2。
- **推送不可用**。控制端不需要推送（iOS 不做被控端，没有「有人连我」的场景）。
- **UI 文案仍有上游 "RustDesk" 字样**（`src/lang/*.rs` 尚未整体替换）。
  内测阶段可接受，见 `REBRAND.md` 的替换清单。

---

## 7. 升级到付费账号后要改什么

| 位置 | 改成 |
|---|---|
| `flutter/ios/exportOptions.plist` | `method` = `app-store`，补 `teamID` 与 `provisioningProfiles`（键为 `com.hdmp.remotedesk`） |
| `flutter/ios/Runner/Runner.entitlements` | 若要推送，加回 `aps-environment`；若要 Keychain 共享，加对应 group |
| 分发方式 | TestFlight（内测）/ Ad Hoc（少量）/ App Store |
| CI | 用 App Store Connect API Key 自动签名（`MACOS_P12_BASE64` secret 已在 workflow 里预留） |

`project.pbxproj` 里的 `DEVELOPMENT_TEAM` 换成付费账号的 Team ID，
`CODE_SIGN_STYLE` 保持 `Automatic` 即可。
