# 一键构建 Windows x64 客户端（幂等）
#
# 需要的外部准备（脚本只做检查，不负责安装）：
#   - Rust (cargo)         >= 1.75          本机 D:\cargo
#   - Visual Studio Build Tools 2022 + Windows SDK
#   - Flutter 3.24.5       $FLUTTER_ROOT    本机 D:\flutter\flutter
#   - vcpkg                $VCPKG_ROOT      本机 D:\vcpkg
#       并已装好 libvpx/libyuv/aom/opus (x64-windows-static)
#   - LLVM (提供 libclang.dll)  $LLVM_ROOT   本机 D:\llvm
#   - nasm / ninja / cmake  在 PATH 上        本机 C:\tools\nasm、C:\tools\ninja
#
# 用法：
#   powershell -ExecutionPolicy Bypass -File deploy\build-windows.ps1
#   powershell -ExecutionPolicy Bypass -File deploy\build-windows.ps1 -SkipCodegen
#
# 详细说明见 deploy\build-windows.md

param(
    [switch]$SkipCodegen,
    [switch]$SkipFlutter,
    [switch]$Debug
)

$ErrorActionPreference = "Stop"
$Repo = Split-Path -Parent $PSScriptRoot
Set-Location $Repo

$FlutterRoot = if ($env:FLUTTER_ROOT) { $env:FLUTTER_ROOT } else { "D:\flutter\flutter" }
$VcpkgRoot   = if ($env:VCPKG_ROOT)   { $env:VCPKG_ROOT   } else { "D:\vcpkg" }
$LlvmRoot    = if ($env:LLVM_ROOT)    { $env:LLVM_ROOT    } else { "D:\llvm" }
$ToolsDir    = "C:\tools"

function Step($msg) { Write-Host "`n=== $msg ===" -ForegroundColor Cyan }

# ------------------------------------------------------------------ 环境
Step "环境检查"
$env:VCPKG_ROOT = $VcpkgRoot
$env:VCPKG_DEFAULT_HOST_TRIPLET = "x64-windows-static"
$env:LIBCLANG_PATH = "$LlvmRoot\bin"
$env:FLUTTER_STORAGE_BASE_URL = "https://storage.flutter-io.cn"
# 不设 PUB_HOSTED_URL：pubspec.lock 逐包记录 url:，设成镜像后全部 hosted 条目
# 判为不匹配，--enforce-lockfile 恒 exit 65；pub.dev 实测直连可达（~1.5s）。
# FLUTTER_STORAGE_BASE_URL 只影响 SDK 工件下载、不进 lock，保留。
$env:PATH = "$ToolsDir\ninja;$ToolsDir\nasm;$FlutterRoot\bin;$env:PATH"

foreach ($exe in @("cargo", "cmake", "ninja", "nasm")) {
    $c = Get-Command $exe -ErrorAction SilentlyContinue
    if (-not $c) { throw "缺少 $exe，请先安装或加入 PATH" }
    Write-Host ("  {0,-6} -> {1}" -f $exe, $c.Source)
}
if (-not (Test-Path "$LlvmRoot\bin\libclang.dll")) { throw "缺少 libclang.dll：$LlvmRoot\bin\libclang.dll" }
Write-Host ("  libclang -> $LlvmRoot\bin\libclang.dll")
if (-not (Test-Path "$VcpkgRoot\installed\x64-windows-static\lib")) {
    throw "vcpkg 依赖未安装：先执行 vcpkg install libvpx:x64-windows-static libyuv:x64-windows-static opus:x64-windows-static aom:x64-windows-static"
}

# ffigen（Dart 侧）只在两个位置找 libclang，其中 scoop 风格路径不需要管理员权限
$ScoopLlvm = "$env:USERPROFILE\scoop\apps\llvm\current"
if (-not (Test-Path "$ScoopLlvm\bin\libclang.dll")) {
    Write-Host "  复制 libclang 到 ffigen 的查找路径：$ScoopLlvm\bin"
    New-Item -ItemType Directory -Force -Path "$ScoopLlvm\bin","$ScoopLlvm\lib" | Out-Null
    Copy-Item "$LlvmRoot\bin\libclang.dll" "$ScoopLlvm\bin\libclang.dll" -Force
    if (Test-Path "$LlvmRoot\lib\clang") {
        Copy-Item "$LlvmRoot\lib\clang" "$ScoopLlvm\lib\" -Recurse -Force
    }
}
$env:LIBCLANG_PATH = "$ScoopLlvm\bin"

# ------------------------------------------------------------------ codegen
if (-not $SkipCodegen) {
    Step "生成 Flutter bridge（src/bridge_generated.rs 是 gitignore 的生成物）"
    $codegen = "flutter_rust_bridge_codegen"
    if (-not (Get-Command $codegen -ErrorAction SilentlyContinue)) {
        Write-Host "  安装 flutter_rust_bridge_codegen 1.80.1（版本必须与 pubspec 一致）"
        cargo install flutter_rust_bridge_codegen --version 1.80.1 --features uuid --locked
    }
    & $codegen --rust-input ./src/flutter_ffi.rs --dart-output ./flutter/lib/generated_bridge.dart --c-output ./flutter/macos/Runner/bridge_generated.h
    if (-not (Test-Path "src\bridge_generated.rs")) { throw "codegen 未产出 src/bridge_generated.rs" }
    Write-Host "  生成完成"
}

# ------------------------------------------------------------------ flutter deps
if (-not $SkipFlutter) {
    Step "flutter pub get"
    Push-Location flutter
    & "$FlutterRoot\bin\flutter.bat" pub get --enforce-lockfile
    $rc = $LASTEXITCODE
    Pop-Location
    # pub get 在 --enforce-lockfile 解析失败时 exit 65（lock 与 pubspec.yaml 不同步）；
    # 插件 symlink 建不了（非管理员、无开发者模式）时 exit 1——下一步的 junction
    # 会顶替它们，所以只有 65 是致命错误。
    if ($rc -eq 65) { throw "flutter pub get --enforce-lockfile 失败（exit 65）：pubspec.lock 与 pubspec.yaml 不同步；先手动 flutter pub get 重新生成 lockfile 并提交（见 build-windows.md §2.3）" }
    if ($rc -ne 0) { Write-Host "  pub get 退出码 $rc（大概率是插件 symlink 步骤，下一步 junction 接管）" }
}

# ------------------------------------------------------------------ plugin links
# Flutter's createPluginSymlinks() builds a .plugin_symlinks directory for BOTH
# windows and linux (flutter/linux exists in this repo), and needs symlink
# support. Without Developer Mode a non-admin cannot create symlinks, so use
# directory junctions instead - they satisfy Link.existsSync() and need no rights.
if (-not $SkipFlutter) {
    Step "插件目录联接（非管理员用 junction 顶替 symlink）"
    $depFile = "$Repo\flutter\.flutter-plugins-dependencies"
    if (-not (Test-Path $depFile)) { throw "缺少 flutter\.flutter-plugins-dependencies，先跑 flutter pub get" }
    $dep = ([Text.Encoding]::UTF8.GetString([System.IO.File]::ReadAllBytes($depFile))) | ConvertFrom-Json
    foreach ($platform in @("windows", "linux")) {
        $linkDir = "$Repo\flutter\$platform\flutter\ephemeral\.plugin_symlinks"
        New-Item -ItemType Directory -Force -Path $linkDir | Out-Null
        foreach ($p in $dep.plugins.$platform) {
            $target = $p.path -replace '\\\\', '\'
            $link = Join-Path $linkDir $p.name
            if (-not (Test-Path $target)) { Write-Host ("  SKIP (target missing) {0}" -f $p.name); continue }
            if (Test-Path $link) { continue }
            cmd /c "mklink /J `"$link`" `"$target`"" | Out-Null
        }
        Write-Host ("  {0}: {1} links" -f $platform, (@(Get-ChildItem $linkDir)).Count)
    }
}

# ------------------------------------------------------------------ build
Step "cargo build"
$profile = if ($Debug) { "" } else { "--release" }
Push-Location $Repo
# PS 5.1 下 2>&1 会把 cargo 写到 stderr 的警告变成 NativeCommandError，
# 在 $ErrorActionPreference="Stop" 时直接终止脚本；这里临时降为 Continue，
# 成败判断交给下面的 $rc 检查。
$ErrorActionPreference = "Continue"
cargo build --locked --features flutter --lib $profile 2>&1 | Select-Object -Last 40
$rc = $LASTEXITCODE
$ErrorActionPreference = "Stop"
Pop-Location
if ($rc -ne 0) { throw "cargo build 失败（exit $rc）" }

if (-not $SkipFlutter) {
    Step "libs/virtual_display/dylib"
    Push-Location "$Repo\libs\virtual_display\dylib"
    $ErrorActionPreference = "Continue"
    cargo build --locked $profile 2>&1 | Select-Object -Last 12
    $rc = $LASTEXITCODE
    $ErrorActionPreference = "Stop"
    Pop-Location
    if ($rc -ne 0) { throw "virtual_display 构建失败（exit $rc）" }

    Step "flutter build windows --release"
    Push-Location "$Repo\flutter"
    $ErrorActionPreference = "Continue"
    & "$FlutterRoot\bin\flutter.bat" build windows --release 2>&1 | Select-Object -Last 30
    $rc = $LASTEXITCODE
    $ErrorActionPreference = "Stop"
    Pop-Location
    if ($rc -ne 0) { throw "flutter build 失败（exit $rc）" }

    Step "完成"
    Write-Host "产物目录: $Repo\flutter\build\windows\x64\runner\Release"
    Get-ChildItem "$Repo\flutter\build\windows\x64\runner\Release" -ErrorAction SilentlyContinue |
        Select-Object Name, Length | Format-Table -AutoSize
} else {
    Step "完成"
    Write-Host "可执行文件: $Repo\target\release\librustdesk.dll"
}
