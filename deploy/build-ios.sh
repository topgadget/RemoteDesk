#!/usr/bin/env bash
#
# 一键构建 iOS 控制端（幂等）
#
# 需要的外部准备（脚本只做检查，不负责安装）：
#   - macOS + Xcode（xcode-select --install），iOS 15 SDK
#   - Rust (cargo)         >= 1.75
#   - Flutter 3.24.5       $FLUTTER_ROOT（默认取 which flutter）
#   - vcpkg                $VCPKG_ROOT（默认 $HOME/vcpkg）
#   - CocoaPods (pod)
#
# 用法：
#   bash deploy/build-ios.sh
#   bash deploy/build-ios.sh --skip-codegen
#   bash deploy/build-ios.sh --no-codesign
#   bash deploy/build-ios.sh --debug
#
# 详细说明见 deploy/build-ios.md

set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO"

SKIP_CODEGEN=0
NO_CODESIGN=0
for arg in "$@"; do
    case "$arg" in
        --skip-codegen) SKIP_CODEGEN=1 ;;
        --no-codesign)  NO_CODESIGN=1 ;;
        *) echo "未知参数：$arg" >&2; exit 2 ;;
    esac
done

VCPKG_ROOT="${VCPKG_ROOT:-$HOME/vcpkg}"
VCPKG_TRIPLET="arm64-ios"
VCPKG_BASELINE="9e593bb18ea69cc5095e012465dcd675a822ed0d"
RUST_TARGET="aarch64-apple-ios"

if command -v flutter >/dev/null 2>&1; then
    FLUTTER_ROOT="${FLUTTER_ROOT:-$(dirname "$(dirname "$(command -v flutter)")")}"
else
    FLUTTER_ROOT="${FLUTTER_ROOT:-}"
fi

step() { printf '\n\033[36m=== %s ===\033[0m\n' "$1"; }
fail() { printf '\033[31m错误：%s\033[0m\n' "$1" >&2; exit 1; }

# ------------------------------------------------------------------ 环境
step "环境检查"
[ "$(uname -s)" = "Darwin" ] || fail "iOS 只能在 macOS 上构建"
command -v xcodebuild >/dev/null 2>&1 || fail "缺少 xcodebuild，请先 xcode-select --install"
command -v cargo     >/dev/null 2>&1 || fail "缺少 cargo"
command -v pod       >/dev/null 2>&1 || fail "缺少 CocoaPods：sudo gem install cocoapods"
[ -n "$FLUTTER_ROOT" ] && [ -x "$FLUTTER_ROOT/bin/flutter" ] || fail "找不到 Flutter，请把 $FLUTTER_ROOT/bin 加进 PATH"
[ -d "$VCPKG_ROOT" ] || fail "VCPKG_ROOT 不存在：$VCPKG_ROOT"

export VCPKG_ROOT
export PATH="$FLUTTER_ROOT/bin:$PATH"

printf '  %-14s %s\n' "xcode"    "$(xcodebuild -version | head -1)"
printf '  %-14s %s\n' "cargo"    "$(cargo --version)"
printf '  %-14s %s\n' "flutter"  "$(flutter --version 2>/dev/null | head -1)"
printf '  %-14s %s\n' "pod"      "$(pod --version)"
printf '  %-14s %s\n' "vcpkg"    "$VCPKG_ROOT"

# ------------------------------------------------------------------ vcpkg
step "vcpkg 依赖（triplet $VCPKG_TRIPLET）"
if [ ! -d "$VCPKG_ROOT/installed/$VCPKG_TRIPLET/lib" ]; then
    (cd "$VCPKG_ROOT" && git checkout "$VCPKG_BASELINE")
    "$VCPKG_ROOT/vcpkg" install --triplet "$VCPKG_TRIPLET"
else
    echo "  已安装，跳过"
fi

# ------------------------------------------------------------------ codegen
step "生成 Flutter bridge（src/bridge_generated.rs 是 gitignore 的生成物）"
if [ "$SKIP_CODEGEN" = "1" ]; then
    echo "  --skip-codegen，跳过"
elif [ -f src/bridge_generated.rs ] && [ -f flutter/lib/generated_bridge.dart ]; then
    echo "  已存在，跳过（改了 src/flutter_ffi.rs 才需要重新生成）"
else
    command -v flutter_rust_bridge_codegen >/dev/null 2>&1 || {
        echo "  安装 flutter_rust_bridge_codegen 1.80.1（版本必须与 pubspec 一致）"
        cargo install flutter_rust_bridge_codegen --version 1.80.1 --features uuid --locked
    }
    flutter_rust_bridge_codegen \
        --rust-input ./src/flutter_ffi.rs \
        --dart-output ./flutter/lib/generated_bridge.dart \
        --c-output ./flutter/macos/Runner/bridge_generated.h
    [ -f src/bridge_generated.rs ] || fail "codegen 未产出 src/bridge_generated.rs"
    echo "  生成完成"
fi

# ------------------------------------------------------------------ flutter deps
step "Flutter 依赖"
(cd flutter && flutter pub get --enforce-lockfile)

# 上游那个「Flutter 3.24 下拉框无法输入过滤」的补丁，CI 也打，保持一致
PATCH="$REPO/.github/patches/flutter_3.24.4_dropdown_menu_enableFilter.diff"
FLUTTER_SDK_DIR="$(dirname "$(dirname "$(command -v flutter)")")"
if [ -f "$PATCH" ]; then
    (cd "$FLUTTER_SDK_DIR" && git apply --check "$PATCH" 2>/dev/null \
        && git apply "$PATCH" && echo "  已打上 flutter 3.24 补丁" \
        || echo "  补丁已打过或与本机 Flutter 不匹配，跳过")
fi

# ------------------------------------------------------------------ rust lib
step "Rust 静态库（target $RUST_TARGET）"
rustup target add "$RUST_TARGET"
cargo build --locked --features flutter,hwcodec --release --target "$RUST_TARGET" --lib
LIB="target/$RUST_TARGET/release/liblibrustdesk.a"
[ -f "$LIB" ] || fail "没找到 $LIB"
echo "  $LIB"

# ------------------------------------------------------------------ flutter build
step "构建 ipa"
if [ "$NO_CODESIGN" = "1" ]; then
    (cd flutter && flutter build ipa --release --no-codesign)
    echo "  产物：flutter/build/ios/ipa/*.ipa（未签名）"
else
    (cd flutter && flutter build ipa --release --export-options-plist=ios/exportOptions.plist)
    echo "  产物：flutter/build/ios/ipa/*.ipa"
fi

step "完成"
echo "签名与装机见 deploy/build-ios.md 第 4 节。"
echo "免费账号的 provisioning profile 7 天过期，届时重新 Run 一次即可续签。"
