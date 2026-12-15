#!/bin/sh
# 在 macOS 本機用 Xcode 編譯未簽名的 iPhone .ipa，步驟與 .github/workflows/build-ios.yml 相同。
# 第三方版本號直接讀取該 workflow 的 env（唯一來源）；編好的第三方函式庫依版本戳記重複使用，第二次起只編 App。
# 版本不符或上次中斷時，會重新下載／編譯並取代 ios/ThirdParty/ 下對應的資料夾（該目錄已被 .gitignore 排除）。
#
# 需求：macOS + 完整 Xcode（App Store 安裝、開過一次並同意授權、已安裝 iOS 平台）、xcodegen、cmake、git、curl。
#       Windows 沒有 Xcode，請改用 GitHub Actions 雲端編譯（見 ios/README_IOS.md 步驟一）。
# 產出：ios/dist/OfflineBilingualSubtitle-iOS-unsigned.ipa（未簽名，再用 Sideloadly 簽名裝進 iPhone）
#
# 用法（macOS）：sh ios/scripts/build_ipa.sh
#   Xcode 不在「應用程式」資料夾時：DEVELOPER_DIR=<Xcode.app 路徑>/Contents/Developer sh ios/scripts/build_ipa.sh
set -eu

fail() {
  echo "錯誤：$*" >&2
  exit 1
}

[ "$(uname -s)" = "Darwin" ] || fail "只能在 macOS 執行（需要 Xcode）。Windows 請用 GitHub Actions 雲端編譯。"

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
IOS_DIR=$(CDPATH='' cd -- "$SCRIPT_DIR/.." && pwd)
WORKFLOW="$IOS_DIR/../.github/workflows/build-ios.yml"
[ -f "$WORKFLOW" ] || fail "找不到 $WORKFLOW"

# 讀取 workflow 裡 env 區塊的版本號（例如「  SHERPA_ONNX_VERSION: v2.0.4」）
pinned() {
  value=$(sed -n "s/^[[:space:]]*$1:[[:space:]]*//p" "$WORKFLOW" | head -n 1 | tr -d "\"' \r")
  [ -n "$value" ] || fail "無法從 $WORKFLOW 讀取 $1"
  printf '%s' "$value"
}
SHERPA_ONNX_VERSION=$(pinned SHERPA_ONNX_VERSION)
ONNXRUNTIME_VERSION=$(pinned ONNXRUNTIME_VERSION)
LLAMA_CPP_COMMIT=$(pinned LLAMA_CPP_COMMIT)

# --- 環境檢查 ---
# xcode-select 指向 Command Line Tools 時，改用已安裝的 Xcode（只影響本次執行，不需 sudo、不改系統設定）
SELECTED_DEV_DIR=$(xcode-select -p 2>/dev/null || true)
if [ -z "${DEVELOPER_DIR:-}" ] && { [ -z "$SELECTED_DEV_DIR" ] || [ ! -x "$SELECTED_DEV_DIR/usr/bin/xcodebuild" ]; }; then
  XCODE_APP=/Applications/Xcode.app
  if [ ! -d "$XCODE_APP" ]; then
    XCODE_APP=$(mdfind "kMDItemCFBundleIdentifier == 'com.apple.dt.Xcode'" 2>/dev/null | grep -v '/\.Trash/' | head -n 1 || true)
  fi
  [ -n "$XCODE_APP" ] && [ -d "$XCODE_APP/Contents/Developer" ] \
    || fail "找不到 Xcode：請從 App Store 安裝 Xcode，開啟一次並同意授權後再執行。"
  DEVELOPER_DIR="$XCODE_APP/Contents/Developer"
  export DEVELOPER_DIR
fi

if ! XCODE_VERSION=$(xcodebuild -version 2>&1); then
  echo "$XCODE_VERSION" >&2
  fail "Xcode 無法執行，請確認 Xcode 已完整安裝。"
fi
xcodebuild -license check >/dev/null 2>&1 \
  || fail "尚未同意 Xcode 授權：請開啟 Xcode 一次並同意授權（或在終端機執行 sudo xcodebuild -license accept）。"
xcodebuild -checkFirstLaunchStatus >/dev/null 2>&1 \
  || fail "Xcode 首次啟動的元件尚未安裝：請開啟 Xcode 一次並等待完成（或執行 sudo xcodebuild -runFirstLaunch）。"
xcrun --sdk iphoneos --show-sdk-path >/dev/null 2>&1 \
  || fail "缺少 iOS 平台：在 Xcode → Settings → Components 安裝 iOS，或執行 xcodebuild -downloadPlatform iOS。"

for tool in xcodegen cmake git curl unzip zip libtool plutil; do
  command -v "$tool" >/dev/null 2>&1 \
    || fail "缺少 ${tool}（xcodegen、cmake 可用 Homebrew 安裝：brew install xcodegen cmake，或到官方網站下載）。"
done

echo "==> $(echo "$XCODE_VERSION" | tr '\n' ' ')"
echo "==> sherpa-onnx $SHERPA_ONNX_VERSION / ONNX Runtime $ONNXRUNTIME_VERSION / llama.cpp $LLAMA_CPP_COMMIT"

WORK_DIR=$(mktemp -d "${TMPDIR:-/tmp}/obs-build-ipa.XXXXXX")
trap 'rm -rf "$WORK_DIR"' EXIT
trap 'exit 130' INT TERM

THIRD_PARTY="$IOS_DIR/ThirdParty"

# --- 第三方 1：sherpa-onnx + ONNX Runtime 靜態 XCFramework ---
SHERPA_DIR="$THIRD_PARTY/sherpa-onnx"
SHERPA_STAMP="sherpa-onnx-ios-static-$SHERPA_ONNX_VERSION-ort-$ONNXRUNTIME_VERSION-v3"
if [ "$(cat "$SHERPA_DIR/.stamp" 2>/dev/null || true)" = "$SHERPA_STAMP" ]; then
  echo "==> 重用已下載的 sherpa-onnx / ONNX Runtime"
else
  echo "==> 下載 sherpa-onnx / ONNX Runtime"
  rm -rf "$SHERPA_DIR"
  mkdir -p "$SHERPA_DIR" "$WORK_DIR/sherpa"
  SHERPA_URL="https://github.com/k2-fsa/sherpa-onnx/releases/download/xcframework/sherpa-onnx-$SHERPA_ONNX_VERSION-ios-static.xcframework.zip"
  ORT_URL="https://github.com/csukuangfj/onnxruntime-libs/releases/download/v$ONNXRUNTIME_VERSION/onnxruntime-ios-static-xcframework-$ONNXRUNTIME_VERSION.xcframework.zip"
  curl -fL --retry 3 "$SHERPA_URL" -o "$WORK_DIR/sherpa/sherpa-ios.zip"
  unzip -q "$WORK_DIR/sherpa/sherpa-ios.zip" -d "$WORK_DIR/sherpa/sherpa"
  curl -fL --retry 3 "$ORT_URL" -o "$WORK_DIR/sherpa/ort-ios.zip"
  unzip -q "$WORK_DIR/sherpa/ort-ios.zip" -d "$WORK_DIR/sherpa/ort"

  SHERPA_XCF=$(find "$WORK_DIR/sherpa/sherpa" -maxdepth 3 -type d -name "sherpa-onnx.xcframework" | head -n 1)
  ORT_XCF=$(find "$WORK_DIR/sherpa/ort" -maxdepth 3 -type d -name "onnxruntime.xcframework" | head -n 1)
  [ -n "$SHERPA_XCF" ] && [ -n "$ORT_XCF" ] || fail "壓縮檔內找不到 xcframework（sherpa='$SHERPA_XCF' ort='$ORT_XCF'）"
  cp -R "$SHERPA_XCF" "$SHERPA_DIR/sherpa-onnx.xcframework"
  cp -R "$ORT_XCF" "$SHERPA_DIR/onnxruntime.xcframework"

  # 統一 c-api.h 路徑，讓 SherpaBridge.mm 一律用 "sherpa-onnx/c-api/c-api.h" 引入
  C_API_H=$(find "$SHERPA_DIR/sherpa-onnx.xcframework" -name "c-api.h" | head -n 1)
  [ -n "$C_API_H" ] || fail "sherpa-onnx.xcframework 內找不到 c-api.h"
  mkdir -p "$SHERPA_DIR/include/sherpa-onnx/c-api"
  cp "$C_API_H" "$SHERPA_DIR/include/sherpa-onnx/c-api/c-api.h"
  printf '%s\n' "$SHERPA_STAMP" > "$SHERPA_DIR/.stamp"
fi

# --- 第三方 2：llama.cpp iOS arm64 Metal 靜態函式庫 ---
LLAMA_DIR="$THIRD_PARTY/llama"
LLAMA_STAMP="llama-cpp-ios-arm64-metal-$LLAMA_CPP_COMMIT"
if [ "$(cat "$LLAMA_DIR/.stamp" 2>/dev/null || true)" = "$LLAMA_STAMP" ]; then
  echo "==> 重用已編譯的 llama.cpp"
else
  echo "==> 編譯 llama.cpp（首次約數分鐘）"
  rm -rf "$LLAMA_DIR"
  LLAMA_SRC="$WORK_DIR/llama"
  git init -q "$LLAMA_SRC"
  git -C "$LLAMA_SRC" remote add origin https://github.com/ggml-org/llama.cpp.git
  git -C "$LLAMA_SRC" fetch -q --depth 1 origin "$LLAMA_CPP_COMMIT"
  # 固定 LF，避免使用者全域的 core.autocrlf 改動原始碼換行
  git -C "$LLAMA_SRC" -c core.autocrlf=false checkout -q FETCH_HEAD

  cmake -S "$LLAMA_SRC" -B "$LLAMA_SRC/build-ios-device" -G Xcode \
    -DCMAKE_SYSTEM_NAME=iOS \
    -DCMAKE_OSX_SYSROOT=iphoneos \
    -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=16.0 \
    -DCMAKE_XCODE_ATTRIBUTE_SUPPORTED_PLATFORMS=iphoneos \
    -DCMAKE_XCODE_ATTRIBUTE_CODE_SIGNING_ALLOWED=NO \
    -DCMAKE_XCODE_ATTRIBUTE_CODE_SIGNING_REQUIRED=NO \
    -DBUILD_SHARED_LIBS=OFF \
    -DGGML_METAL=ON \
    -DGGML_METAL_EMBED_LIBRARY=ON \
    -DGGML_METAL_TARGET_OS=ios \
    -DGGML_BLAS=ON \
    -DGGML_BLAS_VENDOR=Apple \
    -DGGML_OPENMP=OFF \
    -DGGML_NATIVE=OFF \
    -DLLAMA_BUILD_COMMON=OFF \
    -DLLAMA_BUILD_TESTS=OFF \
    -DLLAMA_BUILD_EXAMPLES=OFF \
    -DLLAMA_BUILD_SERVER=OFF \
    -DLLAMA_BUILD_TOOLS=OFF \
    -DLLAMA_BUILD_MTMD=OFF \
    -DLLAMA_CURL=OFF \
    -DLLAMA_OPENSSL=OFF

  cmake --build "$LLAMA_SRC/build-ios-device" --config Release --target llama -j "$(sysctl -n hw.ncpu)" -- \
    -quiet \
    CODE_SIGNING_ALLOWED=NO \
    CODE_SIGNING_REQUIRED=NO \
    CODE_SIGN_IDENTITY="" \
    PRODUCT_BUNDLE_IDENTIFIER=org.ggml.llama

  mkdir -p "$LLAMA_DIR/include" "$LLAMA_DIR/lib"
  cp "$LLAMA_SRC/include/llama.h" "$LLAMA_DIR/include/"
  cp "$LLAMA_SRC/ggml/include/"*.h "$LLAMA_DIR/include/"
  # 合併成單一靜態庫（project.yml 以 -lllama_ios_combined 連結）
  find "$LLAMA_SRC/build-ios-device" -path "*/Release-iphoneos/*.a" \
    -exec libtool -static -o "$LLAMA_DIR/lib/libllama_ios_combined.a" {} +
  [ -s "$LLAMA_DIR/lib/libllama_ios_combined.a" ] || fail "llama.cpp 靜態庫合併失敗"
  printf '%s\n' "$LLAMA_STAMP" > "$LLAMA_DIR/.stamp"
fi

# --- 產生 Xcode 專案並編譯 App ---
echo "==> 產生 Xcode 專案並編譯 App（Release / arm64 / 未簽名）"
(cd "$IOS_DIR" && xcodegen generate)
(cd "$IOS_DIR" && xcodebuild \
  -project OfflineBilingualSubtitle.xcodeproj \
  -scheme OfflineBilingualSubtitle \
  -configuration Release \
  -sdk iphoneos \
  -arch arm64 \
  -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  build)

# --- 打包 .ipa（只取代同名 .ipa，不動 dist/ 裡的其他檔案，例如模型）---
APP_PATH="$IOS_DIR/build/Build/Products/Release-iphoneos/OfflineBilingualSubtitle.app"
[ -d "$APP_PATH" ] || fail "找不到編譯產物 $APP_PATH"
IPA_PATH="$IOS_DIR/dist/OfflineBilingualSubtitle-iOS-unsigned.ipa"
mkdir -p "$WORK_DIR/ipa/Payload" "$IOS_DIR/dist"
cp -R "$APP_PATH" "$WORK_DIR/ipa/Payload/"
rm -f "$IPA_PATH"
(cd "$WORK_DIR/ipa" && zip -qry "$IPA_PATH" Payload)

PLIST="$APP_PATH/Info.plist"
APP_VERSION=$(plutil -extract CFBundleShortVersionString raw -o - "$PLIST")
APP_BUILD=$(plutil -extract CFBundleVersion raw -o - "$PLIST")
APP_FAMILY=$(plutil -extract UIDeviceFamily json -o - "$PLIST" 2>/dev/null || echo "?")
APP_ICON=$(plutil -extract CFBundleIcons.CFBundlePrimaryIcon.CFBundleIconName raw -o - "$PLIST" 2>/dev/null || echo "無")
echo "==> 完成：${IPA_PATH}（$(du -h "$IPA_PATH" | awk '{print $1}')）"
echo "    版本 ${APP_VERSION}（build ${APP_BUILD}）、UIDeviceFamily ${APP_FAMILY}、App 圖示 ${APP_ICON}"
