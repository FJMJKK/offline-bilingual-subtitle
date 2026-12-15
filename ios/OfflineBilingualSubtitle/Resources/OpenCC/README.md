# OpenCC 簡繁轉換詞庫

- 來源：https://github.com/BYVoid/OpenCC 正式版 `ver.1.4.2` 的 `data/dictionary/`（原檔未修改）
- 授權：Apache License 2.0，全文見同目錄 `OpenCC-LICENSE.txt`（隨 App 一起打包）
- 用途：`Localization/ChineseConverter.swift` 依 OpenCC 官方轉換鏈做最長詞優先轉換
  - 簡 → 繁（台灣標準，對應 `s2tw`）：CJK_Compatibility_Ideographs → STPhrases + STCharacters → TWVariantsPhrases + TWVariants
  - 繁 → 簡（對應 `t2s`）：CJK_Compatibility_Ideographs → TSPhrases + TSCharacters
  - 官方 1.4.x 另有建置時才產生的 `STPhrases_GeneratedFromRegionalPhrases`、`TSCharactersExt`，不在原始碼內，這裡不使用
- 更新：換成新版時整批取代這些 `.txt`，再跑 `sh ios/scripts/test_simulator.sh` 確認轉換測試全過
