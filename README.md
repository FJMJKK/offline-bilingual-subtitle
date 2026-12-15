# Offline Bilingual Subtitle (Android / HarmonyOS 4.2)

> **iPhone（iOS）版本**在 `ios/` 目錄，編譯與安裝方式見 [ios/README_IOS.md](ios/README_IOS.md)。

100% 本地離線即時英中雙語字幕 Android App，針對 **HUAWEI Pura 70 Ultra（Kirin 9010 / ARMv9 / 16GB RAM）** 最佳化。

## 建置前置準備（本專案已配置完成 Gradle 與 CMake，請補齊外部二進位檔與原始碼）

### 1. 引入 `llama.cpp` 原始碼
在專案根目錄執行：
```bash
git clone --depth 1 https://github.com/ggml-org/llama.cpp.git app/src/main/cpp/llama.cpp
```
（或改用 `git submodule add https://github.com/ggml-org/llama.cpp.git app/src/main/cpp/llama.cpp`）

### 2. 放置官方預編譯 `Sherpa-ONNX` Android `.aar`
1. 前往 [k2-fsa/sherpa-onnx Releases](https://github.com/k2-fsa/sherpa-onnx/releases) 下載官方預編譯 Android `.aar`（例如 `sherpa-onnx-v1.12.x.aar`）。
2. 將該 `.aar` 放入 `app/libs/` 目錄下（`app/build.gradle.kts` 已自動掃描 `app/libs/*.aar`）。

### 3. 放置本地模型檔案
- **第一階段 ASR（`app/src/main/assets/asr/`，首次啟動自動解壓至 `context.filesDir/asr/`）**：
  - `silero_vad.onnx`（必要）
  - **英 → 繁中 專業版（`Moonshine-Medium-EN`）**：
    - `moonshine/preprocess.onnx`
    - `moonshine/encode.int8.onnx`
    - `moonshine/uncached_decode.int8.onnx`
    - `moonshine/cached_decode.int8.onnx`
    - `moonshine/tokens.txt`
  - **英 → 繁中 極速版 / 中 → 英 / 中英自動雙向（選用 `SenseVoice-Small` INT8）**：
    - 下載 `sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17.tar.bz2`（官方 [asr-models](https://github.com/k2-fsa/sherpa-onnx/releases/tag/asr-models)）
    - `sensevoice/model.int8.onnx`
    - `sensevoice/tokens.txt`
- **第二階段 LLM（推送至裝置 `context.filesDir/llm/`，例如透過 `adb push` 或 App 內匯入）**：
  - `Qwen3-1.7B-Instruct-Q4_K_M.gguf`（可隨時切換為 `Qwen2.5-3B-Instruct-Q4_K_M.gguf`）
  ```bash
  adb shell mkdir -p /data/local/tmp/llm
  adb push Qwen3-1.7B-Instruct-Q4_K_M.gguf /sdcard/Download/
  # 或於 debug 版直接推入 App 專屬目錄：
  adb shell run-as com.bilingual.subtitle mkdir -p files/llm
  adb push Qwen3-1.7B-Instruct-Q4_K_M.gguf /data/local/tmp/
  adb shell "run-as com.bilingual.subtitle cp /data/local/tmp/Qwen3-1.7B-Instruct-Q4_K_M.gguf files/llm/"
  ```

## 已完成項目（第一步）
- 完整 Android Studio 專案目錄結構（Min SDK 26 / Target SDK 34 / `arm64-v8a` / Jetpack Compose）
- `app/build.gradle.kts`（Sherpa-ONNX `.aar` 依賴、`libc++_shared.so` 衝突解決、`noCompress`、Kirin 9010 NDK flags）
- `app/src/main/cpp/CMakeLists.txt`（`-O3 -march=armv8.2-a+dotprod+fp16`、`GGML_OPENMP OFF`、靜態連結 `llama`/`ggml` 至 `libllama_jni.so`）
- `app/src/main/cpp/llama_jni.cpp`（純 CPU 4 執行緒、KV Cache 清理、UTF-8 完整邊界緩衝 + `jbyteArray` 防崩潰串流回調、原子取消與資源釋放）
- `app/src/main/java/com/bilingual/subtitle/llm/LlamaTranslator.kt`（獨立 `LLMThread` 單執行緒佇列、前 1~2 句雙語上下文 Prompt 組裝 + `/no_think`、`<think>` 零延遲過濾器、`suspend` 與 `Flow` 雙串流 API）
