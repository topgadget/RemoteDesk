# 客户端构建说明（Windows x64 验证路径）

本文记录在**本机实测**的构建链路。CI（`.github/workflows/flutter-build.yml`）是权威参考，本文只做取舍说明。

## 0. 一条命令

```powershell
powershell -ExecutionPolicy Bypass -File deploy\build-windows.ps1
```

脚本是幂等的：已完成的步骤会跳过。

## 1. 依赖清单（缺一不可）

| 依赖 | 版本 | 用途 | 本机位置 |
|---|---|---|---|
| Rust | ≥ 1.75（实测 1.99.1） | 核心 | `D:\cargo` |
| MSVC Build Tools | 2022 (14.44) + Windows SDK 10.0.26100 | 链接 | `C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools` |
| Flutter | **3.24.5**（与上游 CI 一致） | UI 框架 | `D:\flutter\flutter` |
| LLVM | 任意近期版本 | **bindgen 需要 `libclang.dll`** | `C:\Program Files\LLVM` |
| vcpkg | 任意近期版本 | 提供 libvpx / libyuv / aom / opus | `D:\vcpkg` |
| Python | 3.12 | 上游 `build.py` | 已装 |

### 1.1 为什么必须要 LLVM

`libs/scrap/build.rs` 用 bindgen 直接对 vcpkg 头文件生成 FFI 绑定：

```rust
gen_vcpkg_package("libvpx", "vpx_ffi.h", "vpx_ffi.rs", "^[vV].*");
gen_vcpkg_package("aom",    "aom_ffi.h", "aom_ffi.rs", "^(aom|AOM|OBU|AV1).*");
gen_vcpkg_package("libyuv", "yuv_ffi.h", "yuv_ffi.rs", ".*");
```

bindgen 0.72 依赖 **libclang**。Visual Studio 自带的 C++ Clang 组件里没有 `libclang.dll`，
必须单独装 LLVM 并让 bindgen 找到它（`LIBCLANG_PATH`）。

### 1.2 为什么 vcpkg 只装 4 个包

`vcpkg.json` 里的清单比实际需要的大得多：

- `ffmpeg`（含 nvcodec / amf / qsv）只为 `--hwcodec` 硬件编解码服务，
  而对应的 `scrap/build.rs` 里的 `ffmpeg()` 函数**整段是注释掉的**，
  只有 `hwcodec` feature 才需要它。
- `mfx-dispatch`（Intel oneVPL）同理，仅 `hwcodec` 用。
- `libjpeg-turbo` 供 Android/iOS 移动端使用，桌面端用不到。

桌面端 x64 的**最小集合**是：

```
libvpx  libyuv  aom  opus
```

（`opus` 是 `magnum-opus` 的依赖，根 `Cargo.toml` 里是硬依赖，必须装。）

 triplet 必须是 `x64-windows-static`——`scrap/build.rs` 的 `link_vcpkg()` 在 Windows 上
硬编码拼 `format!("{}-windows-static", target_arch)`。

## 2. 步骤

### 2.1 vcpkg

```powershell
$env:VCPKG_ROOT = "D:\vcpkg"
& D:\vcpkg\vcpkg.exe install libvpx:x64-windows-static libyuv:x64-windows-static `
      aom:x64-windows-static opus:x64-windows-static
```

产物落在 `D:\vcpkg\installed\x64-windows-static\{include,lib}`。

### 2.2 Flutter bridge 代码生成

`src/bridge_generated.rs`、`src/bridge_generated.io.rs`、`flutter/lib/generated_bridge.dart`
是 **gitignore 的生成物**，仓库里没有，必须自己生成（上游 CI 有 `generate-bridge` job）：

```powershell
cargo install flutter_rust_bridge_codegen --version 1.80.1 --features uuid --locked
flutter_rust_bridge_codegen `
  --rust-input ./src/flutter_ffi.rs `
  --dart-output ./flutter/lib/generated_bridge.dart `
  --c-output ./flutter/macos/Runner/bridge_generated.h
```

版本必须**严格锁 1.80.1**（`flutter/pubspec.yaml` 里 `flutter_rust_bridge: "1.80.1"`，
根 `Cargo.toml` 里 `=1.80`）。版本不一致会导致 Dart 与 Rust 两侧 ABI 不匹配，
表现为运行期随机崩溃而非编译期报错。

> 上游 `AGENTS.md` 写的是"不要跑 codegen"——那条建议是给**改了 `src/flutter_ffi.rs` 之后
> 想重新生成**的人看的（维护者本地没有锁定环境）。**首次从零构建必须生成一次**，
> 否则 `src/lib.rs` 找不到 `bridge_generated` 模块，编译直接失败。

### 2.3 Flutter 依赖

```powershell
cd flutter
flutter pub get --enforce-lockfile
```

### 2.4 构建

```powershell
# 上游入口脚本，等价于 CI 的 build-for-windows-flutter
python build.py --portable --flutter --skip-portable-pack --hwcodec --vram
```

产出在 `flutter\build\windows\x64\runner\Release\`，即可执行文件是 `rustdesk.exe`。

> `--hwcodec` 会打开 NVENC / Intel MediaSDK / AMD AMF 硬编。**它要求 vcpkg 里装上 ffmpeg 那一整套**，
> 首次验证建议先去掉 `--hwcodec`（软件编解码，x264/x265 走 RustDesk 自带的）
> 和 `--vram`（NVIDIA 显存直读，同样依赖 ffnvcodec）。

## 3. 上游 CI 额外做的事（本地可跳过）

| CI 步骤 | 作用 | 跳过的影响 |
|---|---|---|
| 替换成 `rustdesk/engine` 的定制 Flutter 引擎 | RustDesk 定制引擎，含屏幕捕获相关改动 | 理论上 UI 表现一致；如遇视频相关异常再补 |
| 打 `flutter_3.24.4_dropdown_menu_enableFilter.diff` 补丁 | 修复 Flutter 3.24 下拉框无法输入过滤 | UI 小瑕疵，可先忽略 |
| 下载 `usbmmidd_v2.zip` | USB 模拟键鼠驱动（KVM 场景） | 无 KVM 需求可跳过 |
| 下载打印机驱动 | 远程打印 | 可跳过 |
| `cargo test --lib` | 回归测试 | 建议至少跑一次 |

## 4. 验证清单

构建完成后，按顺序验证：

1. **服务器地址**：客户端启动后，日志里出现的 rendezvous 地址应是 `rs.hdmp.cn`，
   而不是 `rs-ny.rustdesk.com`。这是"端点清零"是否成功的第一道验证。
2. **服务器公钥**：握手应使用我们自己的 `RS_PUB_KEY`
   （`RjQwTnN0KzZNdlBQeUNsbzRkdmNLMHZiN3JQVG9jNWw1Q3FyZVBCV0tPST0=`）。
   若仍是官方公钥，会直接报 *invalid public key from rendezvous server*。
3. **端口**：阿里云安全组放行 21115-21119/tcp 与 21116/udp 之后，
   hbbs 日志里应能看到该设备的注册记录。
4. **互通**：两台机器互相连接，画面、输入、剪贴板、文件传输均正常。
