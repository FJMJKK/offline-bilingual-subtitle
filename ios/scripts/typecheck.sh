#!/bin/sh
# 在 macOS 上對 iOS App 的 Swift 原始碼做編譯級型別檢查，只需 Command Line Tools（不必安裝完整 Xcode）。
#
# 原理：以 Mac Catalyst 目標（arm64-apple-ios16.0-macabi）搭配 macOS SDK 內建的 iOSSupport（UIKit / SwiftUI）檢查。
# Command Line Tools 不含 SwiftUI 巨集外掛，所以在暫存副本中把 @State 換成等價的屬性包裝器別名，原始碼不受影響。
#
# 限制：只檢查 Swift；Objective-C++ 橋接（.mm）與 llama.cpp / sherpa-onnx 的連結，
#       仍需完整 Xcode 或 GitHub Actions（.github/workflows/build-ios.yml）建置才能驗證。
#       Windows 沒有 Apple SDK，無法執行此檢查。
#
# 用法（macOS）：sh ios/scripts/typecheck.sh
set -eu

if [ "$(uname -s)" != "Darwin" ]; then
  echo "此檢查只能在 macOS 執行（需要 Apple SDK）。" >&2
  exit 2
fi

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
SRC_DIR=$(CDPATH='' cd -- "$SCRIPT_DIR/../OfflineBilingualSubtitle" && pwd)
SDK=$(xcrun --sdk macosx --show-sdk-path)

WORK_DIR=$(mktemp -d "${TMPDIR:-/tmp}/obs-typecheck.XXXXXX")
trap 'rm -rf "$WORK_DIR"' EXIT
trap 'exit 130' INT TERM
# macOS 的 $TMPDIR 以 / 結尾會產生 //，編譯器輸出時會正規化；先正規化才能把路徑換回原始碼
WORK_DIR=$(CDPATH='' cd -- "$WORK_DIR" && pwd)

# 依原相對路徑複製 Swift 原始碼（行號不變，錯誤可對應回原檔），並套用 @State 替身
(cd "$SRC_DIR" && find . -name '*.swift') | while IFS= read -r rel; do
  mkdir -p "$WORK_DIR/$(dirname "$rel")"
  sed 's/@State /@TypecheckStateShim /g' "$SRC_DIR/$rel" > "$WORK_DIR/$rel"
done
printf 'import SwiftUI\ntypealias TypecheckStateShim<Value> = SwiftUI.State<Value>\n' > "$WORK_DIR/TypecheckStateShim.swift"

# 本專案 Swift 檔名不含空白，且 $WORK_DIR 由 mktemp 產生，可安全以 $(find) 展開
status=0
# shellcheck disable=SC2046
xcrun swiftc -typecheck \
  -target arm64-apple-ios16.0-macabi \
  -sdk "$SDK" \
  -Fsystem "$SDK/System/iOSSupport/System/Library/Frameworks" \
  -I "$SDK/System/iOSSupport/usr/include" \
  -import-objc-header "$SRC_DIR/Bridging/OfflineBilingualSubtitle-Bridging-Header.h" \
  -swift-version 5 \
  $(find "$WORK_DIR" -name '*.swift') > "$WORK_DIR/swiftc.log" 2>&1 || status=$?

# 把暫存路徑換回原始碼路徑再輸出
sed "s#$WORK_DIR#$SRC_DIR#g" "$WORK_DIR/swiftc.log"

if [ "${status}" -ne 0 ]; then
  # 變數一律加大括號：緊接全形標點時，sh 可能把多位元組字元當成變數名稱的一部分
  echo "Swift 型別檢查失敗（exit ${status}）。" >&2
  exit "${status}"
fi
echo "Swift 型別檢查通過（Mac Catalyst 目標）。"
