# 一键构建 Windows x64 客户端（幂等）
#
# 需要的外部准备（脚本只做检查，不负责安装）：
#   - Rust (cargo)         >= 1.75
#   - Visual Studio Build Tools 2022 + Windows SDK
#   - Flutter 3.24.5       $FLUTTER_ROOT
#   - vcpkg                $VCPKG_ROOT，已装好 libvpx/libyuv/aom/opus (x64-windows-static)
#   - LLVM (提供 libclang.dll 给 bindgen)  $LLVM_ROOT
#   - nasm / ninja / cmake  在 PATH 上
#
# 用法：
#   powershell -ExecutionPolicy Bypass -File deploy\build-windows.ps1
#
# 详细说明见 deploy\build-windows.md

param(
    [switch]$SkipCodegen,
    [switch]$SkipFlutter,
    [switch]$Release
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
$env:PATH = "$ToolsDir\ninja;$ToolsDir\nasm;$env:PATH"
$env:FLUTTER_STORAGE_BASE_URL = "https://storage.flutter-io.cn"
$env:PUB_HOSTED_URL = "https://pub.flutter-io.cn"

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
    Pop-Location
}

# ------------------------------------------------------------------ build
Step "cargo build"
$features = if ($Release) { "--release" } else { "" }
$flutterFeature = if ($SkipFlutter) { "" } else { "--features flutter" }
Push-Location $Repo
cargo build $features $flutterFeature 2>&1 | Select-Object -Last 40
$rc = $LASTEXITCODE
Pop-Location
if ($rc -ne 0) { throw "cargo build 失败（exit $rc）" }

Step "完成"
if ($SkipFlutter) {
    Write-Host "可执行文件: $Repo\target\release\rustdesk.exe"
} else {
    Write-Host "下一步：flutter build windows --release"
    Write-Host "产物目录: $Repo\flutter\build\windows\x64\runner\Release"
}
