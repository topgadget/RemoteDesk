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
| LLVM | 任意近期版本 | **bindgen 需要 `libclang.dll`** | `D:\llvm`（另见 1.3） |
| vcpkg | 任意近期版本 | 提供 libvpx / libyuv / aom / opus | `D:\vcpkg` |
| nasm / ninja / cmake | nasm 2.16、ninja **1.13.2**、cmake 4.x | 编译 aom/libvpx | `C:\tools\nasm`、`C:\tools\ninja` |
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

### 1.3 libclang 的两个查找位置（都要满足）

`flutter_rust_bridge_codegen` 会调 Dart 侧的 `ffigen`，而 **ffigen 只在两个地方找 libclang**：

```
C:\Program Files\LLVM\bin\libclang.dll
%USERPROFILE%\scoop\apps\llvm\current\bin\libclang.dll
```

本机不是管理员，装不了 `C:\Program Files\LLVM`，所以把 LLVM 放在 `D:\llvm` 后，
再复制一份到 scoop 风格路径：

```powershell
$scoop = "$env:USERPROFILE\scoop\apps\llvm\current"
New-Item -ItemType Directory -Force -Path "$scoop\bin","$scoop\lib"
Copy-Item D:\llvm\bin\libclang.dll "$scoop\bin\"
Copy-Item D:\llvm\lib\clang "$scoop\lib\" -Recurse
$env:LIBCLANG_PATH = "$scoop\bin"
```

`LIBCLANG_PATH` 是给 **Rust 侧 bindgen** 用的，`scoop\bin` 那份是给 **Dart 侧 ffigen** 用的，
两个都要有。

### 1.4 国内网络上的两个坑

**crates.io 直连不可用**（index 超时、`static.crates.io` 只有 0.05 MB/s）。
`D:\cargo\config.toml` 里换成 rsproxy 稀疏索引：

```toml
[source.crates-io]
replace-with = "rsproxy-sparse"

[source.rsproxy-sparse]
registry = "sparse+https://rsproxy.cn/index/"

[http]
multiplexing = false
timeout = 120

[net]
retry = 10
git-fetch-with-cli = true
```

**vcpkg 自带的 curl 访问 github.com 会 TLS 失败**（`curl operation failed with error code 35`）。
vcpkg 需要的所有文件都可以先手动下到 `D:\vcpkg\downloads\` 里，它会直接复用：

```powershell
# 例：aom 需要 Strawberry Perl
Invoke-WebRequest "https://gh-proxy.com/https://github.com/StrawberryPerl/Perl-Dist-Strawberry/releases/download/SP_54221_64bit/strawberry-perl-5.42.2.1-64bit-portable.zip" `
  -OutFile "D:\vcpkg\downloads\strawberry-perl-5.42.2.1-64bit-portable.zip"
```

注意 pip 装的 `ninja` 版本号是 `1.13.2.git.kitware.jobserver-pipe-1`，**vcpkg 会拒绝**，
必须用官方 `ninja-win-1.13.2.zip` 解出来的 `C:\tools\ninja\ninja.exe`。

### 1.5 Windows 上没有开发者模式时的插件链接

`flutter pub get` 之后，Flutter 要在
`flutter\windows\flutter\ephemeral\.plugin_symlinks\`
和 `flutter\linux\flutter\ephemeral\.plugin_symlinks\`
下建**符号链接**指向各插件。非管理员 + 未开开发者模式时建不了，会报
*"Building with plugins requires symlink support"*。

> **两组都要建。** `createPluginSymlinks()` 只检查目录是否存在，而本仓库里
> `flutter/linux` 是存在的（RustDesk 支持 Linux 桌面），所以只建 windows 那组
> 仍然会在 linux 那组上失败——而且报的是同一个错误信息，很容易误判。

绕法：用**目录联接（junction）**代替符号链接，功能等价且不需要特权：

```powershell
# 读 .flutter-plugins-dependencies 的 windows / linux 段，逐个 mklink /J
cmd /c "mklink /J <linkDir>\<pluginName> <pluginPath>"
```

Dart 侧 `Link.existsSync()` 对 junction 返回 true，所以 Flutter 会直接跳过已存在的链接。
`deploy\build-windows.ps1` 已经内置了这一步。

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

> **已知问题（2026-12 实测记录，已闭环）**：这一步曾报 *"Unable to satisfy
> pubspec.yaml using pubspec.lock"*，而 build-windows.ps1 当时不检查退出码，
> 错误被静默吞掉（后面 `flutter build` 自己重新 pub get，整体仍 exit 0）。
> 根因有两层：① 当时 pubspec.lock 与 pubspec.yaml 不同步，ecab79a 重新生成
> 并提交了 lockfile（git 依赖 `ref:` 的引号规范化）后消除；② 脚本曾设
> `PUB_HOSTED_URL=https://pub.flutter-io.cn`（国内镜像）——pubspec.lock 逐包
> 记录 `url:`，设镜像后全部 hosted 条目判为不匹配，`--enforce-lockfile` 仍
> exit 65，普通 `pub get` 则把 lock 改写成镜像 URL（241+/241-，另有一个包
> 2.2.4→2.3.0）。pub.dev 实测直连可达（~1.5s，tarball CDN 同），故脚本不再
> 设 `PUB_HOSTED_URL`（仅保留 `FLUTTER_STORAGE_BASE_URL`，它只影响 SDK 工件
> 下载、不进 lock）。退出码检查的语义：**65 = 解析失败，throw**；**1 = 插件
> symlink 建不了（非管理员、无开发者模式），仅警告**——下一步的 junction 会
> 顶替它们，干净机器上 pub get 在 junction 建好之前必然 exit 1，严格 throw
> 会卡死该流程。若再遇到 exit 65：确认没设 `PUB_HOSTED_URL` 后，手动
> `flutter pub get` 重新生成 lockfile、确认 diff 合理后提交。

### 2.4 构建

```powershell
# 上游入口脚本，等价于 CI 的 build-for-windows-flutter
python build.py --portable --flutter --skip-portable-pack
```

产出在 `flutter\build\windows\x64\runner\Release\`，即可执行文件是 **`RemoteDesk.exe`**。

> `--hwcodec` 会打开 NVENC / Intel MediaSDK / AMD AMF 硬编。**它要求 vcpkg 里装上 ffmpeg 那一整套**，
> 首次验证建议先去掉 `--hwcodec`（软件编解码，x264/x265 走 RustDesk 自带的）
> 和 `--vram`（NVIDIA 显存直读，同样依赖 ffnvcodec）。

也可以分步执行（`build.py` 里 windows 分支做的事）：

```powershell
cargo build --locked --features flutter --lib --release      # 产出 target\release\librustdesk.dll
cargo build --locked --release --manifest-path libs\virtual_display\dylib\Cargo.toml
cd flutter; flutter build windows --release
```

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
2. **服务器公钥**：`RS_PUB_KEY` 必须是 `id_ed25519.pub` 的**原始内容**
   （`F40Nst+6MvPPyClo4dvcK0vb7rPToc5l5CqrePBWKOI=`，base64 解出来正好 32 字节）。

   > **踩过的坑**：曾经把它写成 `RjQwTnN0KzZNdlBQeUNsbzRkdmNLMHZiN3JQVG9jNWw1Q3FyZVBCV0tPST0=`
   > ——那是把 `id_ed25519.pub` 的**内容**又 base64 了一次。解出来是 44 字节，
   > `get_rs_pk()` 要求正好 32 字节，于是每次密钥交换都报
   > *Handshake failed: invalid public key from rendezvous server*。
   > **而设备注册（`register_pk` / hbbs 的 `update_pk`）却照样成功**，所以这个错误很容易被漏掉。
   > 校验方法：`base64 -d <<< "$KEY" | wc -c` 必须等于 32。

   另外，`id_ed25519`（私钥文件）里是 64 字节 = 32 字节种子 + 32 字节公钥，
   后 32 字节的 base64 就是公钥，可用来自检两者是否配套。
3. **端口**：阿里云安全组放行 21115-21119/tcp 与 21116/udp 之后，
   hbbs 日志里应能看到该设备的注册记录。
4. **产品名**：窗口标题与托盘应显示 `RemoteDesk`；配置目录应是 `%APPDATA%\RemoteDesk`
   （不是 `%APPDATA%\RustDesk`）；Windows 服务名应是 `RemoteDesk`。
   `is_custom_client()` 因此为 true，客户端**不会**去官方查更新。
5. **互通**：两台机器互相连接，画面、输入、剪贴板、文件传输均正常。

### 4.1 用二进制 grep 验证时的一个陷阱

想"直接 grep 二进制确认端点/公钥"时，注意 **`RemoteDesk` 在 `librustdesk.dll` 里
不是连续字节**。LLVM 把它拆成了两条立即数写进内存：

```
48 B9 "RemoteDe"     ; mov rcx, 0x654465...  (前 8 字节)
48 89 08             ; mov [rax], rcx
66 C7 40 08 "sk"     ; mov word [rax+8], 0x6B73
```

所以 `grep -c RemoteDesk librustdesk.dll` 会是 **0**，但程序运行时的 app name
确实是 `RemoteDesk`（IPC 管道路径 `\\.\pipe\RemoteDesk\query`、配置目录都能证明）。
同一个字符串在 `librustdesk.lib`（staticlib）和 `libhbb_common-*.rlib` 里则是连续的。

**结论**：验证二进制内容时，`rs.hdmp.cn`、公钥这类**较长**的字符串可以 grep 到；
`RemoteDesk` 这类**短**字符串要以运行结果为准，别因为 grep 不到就以为改名没生效。
