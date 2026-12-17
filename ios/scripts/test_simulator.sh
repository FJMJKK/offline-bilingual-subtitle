#!/bin/sh
# 在 macOS 的 iOS 模擬器上跑自動化測試：
#   - 單元測試：語言規則、簡繁轉換、模式選擇、提示詞、介面文字的簡繁一致性
#   - 介面測試：簡中／繁中／英文介面各實際跑一次「收音 → 辨識 → 翻譯 → 逐字稿 → 設定 → 橫式」，並截圖
#
# 需求：macOS + 完整 Xcode（含 iOS 模擬器）、xcodegen、cmake、git；
#       先跑過一次 sh ios/scripts/build_ipa.sh（下載 sherpa-onnx / ONNX Runtime，內含模擬器版本）。
#       Windows 沒有 Xcode 與 iOS 模擬器，無法執行。
# 介面測試另需：
#   - 模型：ios/dist/iphone-models/asr、ios/dist/iphone-models/llm（與放進 iPhone 的相同）；沒有就只跑單元測試
#   - macOS 內建語音（say）的中文（中國大陸）、中文（台灣）、英文語音，用來產生測試音檔
# 第一次會用與 iPhone 版相同的 llama.cpp 版本編一份模擬器用（只用 CPU）的函式庫，放在 ios/ThirdParty/llama-sim/。
# 截圖輸出：ios/build/test-screenshots/（每次執行前清空）
#
# 用法（macOS）：sh ios/scripts/test_simulator.sh
#   指定模擬器：SIMULATOR="iPhone 17e" sh ios/scripts/test_simulator.sh
#   只跑單元測試：UNIT_ONLY=1 sh ios/scripts/test_simulator.sh
set -eu

fail() {
  echo "錯誤：$*" >&2
  exit 1
}

[ "$(uname -s)" = "Darwin" ] || fail "只能在 macOS 執行（需要 Xcode 與 iOS 模擬器）。"

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
IOS_DIR=$(CDPATH='' cd -- "$SCRIPT_DIR/.." && pwd)
WORKFLOW="$IOS_DIR/../.github/workflows/build-ios.yml"
BUNDLE_ID=com.bilingual.subtitle

# --- 環境檢查（與 build_ipa.sh 相同：xcode-select 指向 Command Line Tools 時改用已安裝的 Xcode，只影響本次執行）---
SELECTED_DEV_DIR=$(xcode-select -p 2>/dev/null || true)
if [ -z "${DEVELOPER_DIR:-}" ] && { [ -z "$SELECTED_DEV_DIR" ] || [ ! -x "$SELECTED_DEV_DIR/usr/bin/xcodebuild" ]; }; then
  XCODE_APP=/Applications/Xcode.app
  if [ ! -d "$XCODE_APP" ]; then
    XCODE_APP=$(mdfind "kMDItemCFBundleIdentifier == 'com.apple.dt.Xcode'" 2>/dev/null | grep -v '/\.Trash/' | head -n 1 || true)
  fi
  [ -n "$XCODE_APP" ] && [ -d "$XCODE_APP/Contents/Developer" ] || fail "找不到 Xcode：請從 App Store 安裝 Xcode。"
  DEVELOPER_DIR="$XCODE_APP/Contents/Developer"
  export DEVELOPER_DIR
fi
xcrun --sdk iphonesimulator --show-sdk-path >/dev/null 2>&1 \
  || fail "缺少 iOS 模擬器平台：在 Xcode → Settings → Components 安裝 iOS。"
for tool in xcodegen cmake git libtool; do
  command -v "$tool" >/dev/null 2>&1 || fail "缺少 ${tool}（xcodegen、cmake 可用 Homebrew 安裝：brew install xcodegen cmake）。"
done
[ -d "$IOS_DIR/ThirdParty/sherpa-onnx/sherpa-onnx.xcframework" ] \
  || fail "缺少 sherpa-onnx：請先執行一次 sh ios/scripts/build_ipa.sh。"

# --- 模擬器用 llama.cpp（只用 CPU；iPhone 版用 Metal，不能在模擬器執行）---
LLAMA_CPP_COMMIT=$(sed -n 's/^[[:space:]]*LLAMA_CPP_COMMIT:[[:space:]]*//p' "$WORKFLOW" | head -n 1 | tr -d "\"' \r")
[ -n "$LLAMA_CPP_COMMIT" ] || fail "無法從 $WORKFLOW 讀取 LLAMA_CPP_COMMIT"
SIM_LLAMA_DIR="$IOS_DIR/ThirdParty/llama-sim"
if [ "$(cat "$SIM_LLAMA_DIR/.stamp" 2>/dev/null || true)" != "$LLAMA_CPP_COMMIT" ]; then
  echo "==> 編譯模擬器用 llama.cpp（首次約數分鐘）"
  WORK_DIR=$(mktemp -d "${TMPDIR:-/tmp}/obs-llama-sim.XXXXXX")
  trap 'rm -rf "$WORK_DIR"' EXIT
  trap 'exit 130' INT TERM
  rm -rf "$SIM_LLAMA_DIR"
  git init -q "$WORK_DIR/src"
  git -C "$WORK_DIR/src" remote add origin https://github.com/ggml-org/llama.cpp.git
  git -C "$WORK_DIR/src" fetch -q --depth 1 origin "$LLAMA_CPP_COMMIT"
  git -C "$WORK_DIR/src" -c core.autocrlf=false checkout -q FETCH_HEAD
  cmake -S "$WORK_DIR/src" -B "$WORK_DIR/src/build-sim" -G Xcode \
    -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT=iphonesimulator -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=16.0 -DCMAKE_XCODE_ATTRIBUTE_SUPPORTED_PLATFORMS=iphonesimulator \
    -DCMAKE_XCODE_ATTRIBUTE_CODE_SIGNING_ALLOWED=NO -DCMAKE_XCODE_ATTRIBUTE_CODE_SIGNING_REQUIRED=NO \
    -DBUILD_SHARED_LIBS=OFF -DGGML_METAL=OFF -DGGML_BLAS=ON -DGGML_BLAS_VENDOR=Apple -DGGML_OPENMP=OFF -DGGML_NATIVE=OFF \
    -DLLAMA_BUILD_COMMON=OFF -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_EXAMPLES=OFF -DLLAMA_BUILD_SERVER=OFF \
    -DLLAMA_BUILD_TOOLS=OFF -DLLAMA_BUILD_MTMD=OFF -DLLAMA_CURL=OFF -DLLAMA_OPENSSL=OFF >/dev/null
  cmake --build "$WORK_DIR/src/build-sim" --config Release --target llama -j "$(sysctl -n hw.ncpu)" -- -quiet \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" PRODUCT_BUNDLE_IDENTIFIER=org.ggml.llama
  mkdir -p "$SIM_LLAMA_DIR/lib"
  find "$WORK_DIR/src/build-sim" -path "*/Release-iphonesimulator/*.a" \
    -exec libtool -static -o "$SIM_LLAMA_DIR/lib/libllama_ios_combined.a" {} +
  [ -s "$SIM_LLAMA_DIR/lib/libllama_ios_combined.a" ] || fail "模擬器用 llama.cpp 合併失敗"
  printf '%s\n' "$LLAMA_CPP_COMMIT" > "$SIM_LLAMA_DIR/.stamp"
fi

# --- 選模擬器並開機 ---
SIMULATOR=${SIMULATOR:-}
DEVICES=$(xcrun simctl list devices available | grep -E '^[[:space:]]+iPhone' || true)
[ -n "$DEVICES" ] || fail "沒有可用的 iPhone 模擬器：在 Xcode → Settings → Components 安裝 iOS 模擬器。"
if [ -n "$SIMULATOR" ]; then
  LINE=$(printf '%s\n' "$DEVICES" | grep -F "    $SIMULATOR (" | head -n 1 || true)
  [ -n "$LINE" ] || fail "找不到模擬器「$SIMULATOR」。可用的有：
$DEVICES"
else
  LINE=$(printf '%s\n' "$DEVICES" | head -n 1)
fi
UDID=$(printf '%s\n' "$LINE" | sed -E 's/.*\(([0-9A-F-]{36})\).*/\1/')
echo "==> 模擬器：$(printf '%s' "$LINE" | sed -E 's/^[[:space:]]+//')"
xcrun simctl boot "$UDID" 2>/dev/null || true
xcrun simctl bootstatus "$UDID" -b >/dev/null

# --- 編譯 App 與測試（模擬器改連 CPU 版 llama.cpp）---
echo "==> 產生 Xcode 專案並編譯（Debug / 模擬器）"
(cd "$IOS_DIR" && xcodegen generate --quiet)
DERIVED="$IOS_DIR/build/sim"
LOG="$IOS_DIR/build/test-simulator.log"
mkdir -p "$IOS_DIR/build"
(cd "$IOS_DIR" && xcodebuild build-for-testing \
  -project OfflineBilingualSubtitle.xcodeproj \
  -scheme OfflineBilingualSubtitle \
  -destination "id=$UDID" \
  -derivedDataPath "$DERIVED" \
  'LIBRARY_SEARCH_PATHS=$(SRCROOT)/ThirdParty/llama-sim/lib' >"$LOG" 2>&1) \
  || { grep -E 'error:' "$LOG" | head -n 30 >&2; fail "編譯失敗，完整記錄：$LOG"; }

# --- 介面測試的模型與音檔 ---
MODELS="$IOS_DIR/dist/iphone-models"
ONLY_TESTING="-only-testing:OfflineBilingualSubtitleTests"
AUDIO_DIR="$IOS_DIR/build/test-audio"
SHOT_DIR="$IOS_DIR/build/test-screenshots"
if [ "${UNIT_ONLY:-0}" = "1" ]; then
  echo "==> 只跑單元測試（UNIT_ONLY=1）"
elif [ ! -s "$MODELS/asr/silero_vad.onnx" ] || [ -z "$(find "$MODELS/llm" -name '*.gguf' 2>/dev/null | head -n 1)" ]; then
  echo "==> 找不到 $MODELS 的模型，只跑單元測試"
else
  echo "==> 安裝 App 並放入模型（APFS 複製，不佔額外空間）"
  xcrun simctl install "$UDID" "$DERIVED/Build/Products/Debug-iphonesimulator/OfflineBilingualSubtitle.app"
  CONTAINER=$(xcrun simctl get_app_container "$UDID" "$BUNDLE_ID" data)
  (cd "$MODELS" && find asr llm -type f ! -name '.*') | while IFS= read -r rel; do
    dest="$CONTAINER/Documents/$rel"
    if [ ! -f "$dest" ] || [ "$(stat -f %z "$MODELS/$rel")" != "$(stat -f %z "$dest")" ]; then
      mkdir -p "$(dirname "$dest")"
      cp -c "$MODELS/$rel" "$dest" 2>/dev/null || cp "$MODELS/$rel" "$dest"
    fi
  done

  echo "==> 用 macOS 語音產生測試音檔"
  mkdir -p "$AUDIO_DIR"
  # 依語系找語音：優先用常見的語音，沒有就用該語系第一個
  voice_for() {
    preferred=$1
    locale=$2
    if say -v '?' | grep -q "^$preferred "; then
      printf '%s' "$preferred"
    else
      say -v '?' | sed -nE "s/^(.*[^ ]) +$locale +#.*/\\1/p" | head -n 1
    fi
  }
  make_audio() {
    voice=$(voice_for "$1" "$2")
    [ -n "$voice" ] || fail "macOS 缺少 $2 語音：到「系統設定 → 輔助使用 → 朗讀內容 → 系統語音」加入後再執行。"
    say -v "$voice" -o "$AUDIO_DIR/$3.aiff" "$4"
    afconvert -f WAVE -d LEI16@16000 -c 1 "$AUDIO_DIR/$3.aiff" "$AUDIO_DIR/$3.wav"
    rm -f "$AUDIO_DIR/$3.aiff"
  }
  make_audio Tingting zh_CN zh_cn "大家好，今天主要讨论新产品的上市时间。我们的系统后来升级了，里面的头发样本都很干净。"
  make_audio Meijia zh_TW zh_tw "不好意思，請問最近的捷運站怎麼走？走路大概要多久？"
  make_audio Samantha en_US en "Thanks for joining. The beta build is now running on twenty test devices. Let's aim to finalize the design by Friday."
  # 中英交替的對話（ConversationTranslationTests 用）：檔名 -zh / -en 是說的語言；
  # 用中文語音念英文模擬中國口音，另含很短的英文、語氣詞、像在問 AI 的問句、中英夾雜
  rm -f "$AUDIO_DIR"/conv-*.wav
  make_audio Tingting zh_CN conv-01-zh "你好，请问这里可以刷信用卡吗？"
  make_audio Samantha en_US conv-02-en "Yes, we accept all major credit cards."
  make_audio Tingting zh_CN conv-03-zh "好的，那我要两杯拿铁，一杯不要糖。"
  make_audio Samantha en_US conv-04-en "Sure. Would you like them hot or iced?"
  make_audio Tingting zh_CN conv-05-en "Hot, please. And can I get a receipt?"
  make_audio Samantha en_US conv-06-en "Okay."
  make_audio Daniel en_GB conv-07-en "Thank you so much."
  make_audio Meijia zh_TW conv-08-zh "不客氣，祝你有美好的一天。"
  make_audio Tingting zh_CN conv-09-en "Um, sorry, where is the restroom?"
  make_audio Aman en_IN conv-10-en "It's down the hall, on your left."
  make_audio Meijia zh_TW conv-11-en "Got it, thanks."
  make_audio Tingting zh_CN conv-12-zh "这个 project 的 deadline 是下周五。"
  make_audio Tingting zh_CN conv-13-en "I want to eat 饺子 tonight."
  make_audio Samantha en_US conv-14-en "Can you help me with this?"
  make_audio Daniel en_GB conv-15-en "What time is it now?"
  make_audio Tingting zh_CN conv-16-zh "我们下周一下午三点开会可以吗？"
  make_audio Samantha en_US conv-17-en "That works for me. See you then."

  rm -rf "$SHOT_DIR"
  mkdir -p "$SHOT_DIR"
  ONLY_TESTING=""
fi

echo "==> 執行測試"
set +e
# shellcheck disable=SC2086
(cd "$IOS_DIR" && TEST_RUNNER_OBS_TEST_AUDIO_DIR="$AUDIO_DIR" TEST_RUNNER_OBS_SCREENSHOT_DIR="$SHOT_DIR" \
  xcodebuild test-without-building \
  -project OfflineBilingualSubtitle.xcodeproj \
  -scheme OfflineBilingualSubtitle \
  -destination "id=$UDID" \
  -derivedDataPath "$DERIVED" \
  $ONLY_TESTING >>"$LOG" 2>&1)
status=$?
set -e
grep -E "Test Case .*(passed|failed)|error:|Executed [0-9]+ tests" "$LOG" | tail -n 60
if [ "$status" -ne 0 ]; then
  fail "測試未通過（exit ${status}），完整記錄：$LOG"
fi
echo "==> 全部通過。"
[ -z "$ONLY_TESTING" ] && echo "    截圖：$SHOT_DIR"
exit 0
