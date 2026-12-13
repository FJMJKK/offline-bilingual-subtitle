# iOS 版本編譯與安裝指南（Windows 免 Mac 完整流程）

本 iOS 版本（Swift + SwiftUI + **Apple Metal GPU 加速**）與 Android 版功能完全對齊，並針對你的 3 台裝置自動調整記憶體策略：
* **iPhone 12 Pro Max / iPhone 13 Pro（6GB RAM）**：自動啟用省記憶體模式（`n_ctx = 1024`、`n_batch = 256`、`Metal GPU`），建議使用 `Qwen3-0.6B-Q4_K_M.gguf`（極快）或 `Qwen3-1.7B-Q4_K_M.gguf`。
* **iPhone 18 Pro（高記憶體旗艦）**：自動啟用旗艦模式（`n_ctx = 2048`、`n_batch = 512`、`Metal GPU`），可全速運行 `Qwen3-1.7B-Q4_K_M.gguf` 或 `Qwen2.5-3B-Q4_K_M.gguf`。

---

## 步驟一：推送程式碼到 GitHub（自動雲端 macOS 編譯 `.ipa`）

1. 在 GitHub 建立一個新的倉庫（建議設為 Private 私人倉庫）。
2. 在專案根目錄 `I:\proj\transfer` 開啟 PowerShell 執行（大體積模型檔與 `.aar` 已在 `.gitignore` 自動排除，不會超標）：
   ```powershell
   git init
   git add .
   git commit -m "Add Android and iOS offline bilingual subtitle apps"
   git branch -M main
   git remote add origin https://github.com/<你的帳號>/<你的倉庫名稱>.git
   git push -u origin main
   ```
3. 打開 GitHub 網頁 → 點上方 **`Actions`** → 選擇 **`Build iOS Unsigned IPA`** → 點 **`Run workflow`**（或 push 後已自動觸發）。
4. 首次雲端編譯約 4~7 分鐘（之後有快取約 1~2 分鐘）；完成後點進該次執行紀錄，在最下方 **Artifacts** 下載 **`OfflineBilingualSubtitle-iOS-IPA.zip`**，解壓取得 `OfflineBilingualSubtitle-iOS-unsigned.ipa`（約 25 MB）。

---

## 步驟二：在 Windows 用 Sideloadly 側載裝進 iPhone

1. 在 Windows 下載並安裝：
   * 官方 [Sideloadly (Windows)](https://sideloadly.io/)
   * 電腦需安裝 Apple 官網版 iTunes（非 Microsoft Store 版）或 Apple Devices 驅動以便辨識 iPhone。
2. 用傳輸線接上你的 iPhone（12 Pro Max / 13 Pro / 18 Pro），在手機點「信任這部電腦」。
3. 打開 **Sideloadly**：
   * 把 `OfflineBilingualSubtitle-iOS-unsigned.ipa` 拖進 IPA 框。
   * 輸入你的 Apple ID（免費個人帳號即可；每 7 天 Sideloadly 會透過 Wi-Fi 自動續簽，若改用 SideStore 可在手機上免電腦續簽）。
   * 點 **`Start`** 等待安裝完成。
4. 首次開啟前，在 iPhone 打開：**設定 → 一般 → VPN 與裝置管理 → 點你的 Apple ID → 信任**。

---

## 步驟三：把你現有的模型放進 iPhone（與 Android 版 100% 通用！）

1. 先打開一次 iPhone 上的 **「離線雙語字幕」** App，它會自動建立資料夾結構。
2. 用傳輸線接上 Windows 電腦（透過 iTunes / Apple 裝置的「檔案共享」功能），或透過 iCloud Drive / AirDrop 打開 iPhone 內建的 **「檔案」App → 我的 iPhone → 離線雙語字幕**：
   * 將 `silero_vad.onnx` 放進 **`asr/`**
   * 將 `moonshine/` 5 個檔放進 **`asr/moonshine/`**
   * 將 `sensevoice/` 2 個檔（`model.int8.onnx`、`tokens.txt`）放進 **`asr/sensevoice/`**
   * 將 `.gguf` 放進 **`llm/`**（或直接在 App 內點「**匯入**」選取）
3. 回到 App 點右上角晶片圖示 → **「重新掃描檔案 App 模型資料夾」**，即刻開始 100% 離線 Metal GPU 雙語口譯！
