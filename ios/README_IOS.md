# iOS（iPhone）版本編譯與安裝指南（Windows / macOS 皆可，不必自己有 Mac 也能出包）

本 iOS 版本（Swift + SwiftUI + **Apple Metal GPU 加速**）與 Android 版功能對齊，僅針對 iPhone，並依裝置記憶體自動調整：
* **實體 RAM 8GB 以上（iPhone 15 Pro、16、17 系列及更新）**：旗艦模式（`n_ctx = 2048`、`n_batch = 512`、Metal GPU），建議 `Qwen3-1.7B-Q4_K_M.gguf`，也可用 `Qwen2.5-3B-Instruct-Q4_K_M.gguf`。
* **8GB 以下（iPhone 15 / 14 系列及更早）**：省記憶體模式（`n_ctx = 1024`、`n_batch = 256`、Metal GPU），建議 `Qwen3-0.6B-Q4_K_M.gguf`（極快）或 `Qwen3-1.7B-Q4_K_M.gguf`。
* iOS 對單一 App 有記憶體上限（遠低於實體 RAM，8GB 機型約 3.5GB 起），超過會被系統直接關閉（看起來像閃退）。App 啟動時會量測實際可用記憶體，**放不下的 `.gguf` 會在模型清單標示「超出本機記憶體上限」並停用**，也不會被自動選用。

---

## iPhone 實機行為（v1.1.0 起）

| 情境 | 行為 |
|---|---|
| 來電、Siri、鬧鐘中斷收音 | 底部狀態列顯示「收音因來電暫停，結束後自動繼續」；已收到的語音先定稿，中斷結束後自動恢復收音 |
| 插拔 AirPods／有線耳機（收音裝置改變） | 依新的硬體格式自動重建收音，不需重按開始 |
| 切到其他 App、鎖定螢幕 | iOS 不允許背景使用 Metal GPU、一般 App 也不能背景收音：自動暫停收音與翻譯（正在翻譯的句子會放回佇列），回到 App 後自動恢復 |
| 自動恢復失敗 | 顯示錯誤提示並停止收音，再按一次麥克風即可 |
| 收音期間 | 螢幕保持常亮 |
| 介面語言 | 預設跟隨手機系統的語言順序（取第一個支援的：簡體中文／繁體中文／English，都沒有時用 English），可在「設定 → App 語言」改；只改介面文字，不影響聽的語言與譯文 |
| 中文用簡體或繁體 | 「設定 → 譯文」：自動／簡體／繁體，同時套用在辨識出的中文與譯文；自動＝跟 App 語言，App 為英文時看手機系統語言，都不是中文則用簡體 |

---

## 步驟一：用 GitHub Actions 雲端編譯 `.ipa`（Windows / macOS 都適用）

完整編譯需要 Xcode（只能在 macOS 上執行）；沒有 Mac 或沒裝 Xcode 時，用 GitHub 提供的雲端 macOS 編譯即可。

1. 準備一個**自己有寫入權限**的 GitHub 倉庫：
   * 若是別人的倉庫：在 GitHub 網頁按 **Fork** 複製到自己帳號，再到 Fork 的 **Actions** 頁按「I understand my workflows, go ahead and enable them」啟用。
   * 若是新專案：建立新倉庫（建議 Private），在專案根目錄執行（macOS zsh 與 Windows PowerShell 指令相同）：
     ```
     git remote add origin https://github.com/<你的帳號>/<倉庫名稱>.git
     git push -u origin main
     ```
   * 大體積模型檔與 `.aar` 已在 `.gitignore` 排除，不會被推上去。
2. 打開 GitHub 網頁 → **Actions** → **Build iOS Unsigned IPA** → **Run workflow**（push 到 `main` 且有改動 `ios/` 時也會自動觸發）。
3. 首次雲端編譯約 4~7 分鐘（之後有快取約 1~2 分鐘）。完成後點進該次執行紀錄，在最下方 **Artifacts** 下載 **`OfflineBilingualSubtitle-iOS-IPA.zip`**，解壓得到 `OfflineBilingualSubtitle-iOS-unsigned.ipa`（約 14 MB）。
   * 已登入 GitHub CLI 時也可用指令下載（兩個系統相同）：`gh run download <run-id> -n OfflineBilingualSubtitle-iOS-IPA -D ios/dist`

---

## 步驟二：用 Sideloadly 簽名並裝進 iPhone

Sideloadly 有 Windows 與 macOS 版，流程相同：

1. 安裝 [Sideloadly](https://sideloadly.io/)。
   * **Windows**：另需 Apple 官網版 iTunes（非 Microsoft Store 版）或「Apple 裝置」App，電腦才認得 iPhone。
   * **macOS**：不需額外驅動，Finder 即可辨識 iPhone。
2. 用傳輸線接上 iPhone，在手機上點「信任這部電腦」。
3. 打開 **Sideloadly**：
   * 把 `OfflineBilingualSubtitle-iOS-unsigned.ipa` 拖進 IPA 框。
   * 輸入你的 Apple ID（免費帳號即可），點 **`Start`** 等待安裝完成。
4. 首次開啟前，在 iPhone 打開：**設定 → 一般 → VPN 與裝置管理 → 點你的 Apple ID → 信任**。
5. iOS 16 以上還需開啟**開發者模式**：**設定 → 隱私權與安全性 → 開發者模式**，開啟後重新開機並確認。

> 免費 Apple ID 簽名的 App **7 天後失效**，需重新用 Sideloadly 安裝（可設定透過 Wi-Fi 自動續簽，或改用 SideStore 在手機上續簽）；同時最多 3 個側載 App。付費開發者帳號為 1 年。

---

## 步驟三：把模型放進 iPhone（與 Android 版通用）

1. 先打開一次 iPhone 上的 **「離線雙語字幕」** App，它會自動建立資料夾結構。
2. 透過 iPhone 內建的 **「檔案」App → 我的 iPhone → 離線雙語字幕**（可用 AirDrop、iCloud 雲碟，或電腦的檔案共享：Windows 用 iTunes／Apple 裝置 App，macOS 用 Finder 的「檔案」分頁）：
   * 將 `silero_vad.onnx` 放進 **`asr/`**
   * 將 `moonshine/` 5 個檔放進 **`asr/moonshine/`**
   * 將 `sensevoice/` 2 個檔（`model.int8.onnx`、`tokens.txt`）放進 **`asr/sensevoice/`**
   * 將 `.gguf` 放進 **`llm/`**（或直接在 App 內點「**匯入**」選取）
3. 回到 App 點右上角晶片圖示 → **「重新掃描檔案 App 模型資料夾」**，即可開始離線雙語口譯。

---

## 開發者：本機檢查與完整編譯

| 項目 | macOS | Windows |
|---|---|---|
| Swift 型別檢查（不需 Xcode，只要 Command Line Tools） | `sh ios/scripts/typecheck.sh` | 無法執行（沒有 Apple SDK） |
| 模擬器自動化測試（單元測試＋用真模型跑一段中英交替對話，確認每句都翻成另一種語言＋三種介面語言實際跑「收音 → 辨識 → 翻譯 → 逐字稿 → 設定 → 橫式」並截圖） | 安裝 Xcode、xcodegen、cmake，把模型照步驟三的 `asr/`、`llm/` 結構放進 `ios/dist/iphone-models/` 後執行 `sh ios/scripts/test_simulator.sh`；指定機型 `SIMULATOR="iPhone 17e" sh ios/scripts/test_simulator.sh`，只跑單元測試 `UNIT_ONLY=1 sh ios/scripts/test_simulator.sh`；截圖在 `ios/build/test-screenshots/` | 無法執行（沒有 iOS 模擬器） |
| 完整編譯 `.ipa`（含 llama.cpp / sherpa-onnx 連結） | 安裝 Xcode（開過一次並同意授權）、xcodegen、cmake 後執行 `sh ios/scripts/build_ipa.sh`，產出 `ios/dist/OfflineBilingualSubtitle-iOS-unsigned.ipa`（步驟與雲端編譯相同；首次約 10 分鐘，之後只重編 App）；或用步驟一的雲端編譯 | 只能用步驟一的雲端編譯 |

型別檢查只涵蓋 Swift 原始碼；Objective-C++ 橋接與第三方函式庫的連結，仍以雲端編譯（或本機 Xcode）結果為準。收音中斷／前後台切換等行為需在 iPhone 實機上測試。
