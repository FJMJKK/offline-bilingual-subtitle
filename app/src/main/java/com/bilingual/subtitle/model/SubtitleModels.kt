package com.bilingual.subtitle.model

/**
 * 實際單句翻譯方向
 */
enum class TranslationDirection(val badge: String) {
    EN_TO_ZH("EN → 繁中"),
    ZH_TO_EN("中 → EN")
}

/**
 * 底層第一階段 ASR 引擎類型
 */
enum class AsrBackend {
    MOONSHINE_EN,
    SENSE_VOICE
}

/**
 * 使用者可於頂部一鍵切換的四種口譯模式
 */
enum class TranslationMode(
    val shortLabel: String,
    val description: String,
    val backend: AsrBackend,
    val senseVoiceLanguage: String = ""
) {
    EN_TO_ZH_PRO(
        shortLabel = "英→繁中 專業",
        description = "Moonshine-Medium-EN 高精度英文辨識 → 台灣繁體中文",
        backend = AsrBackend.MOONSHINE_EN
    ),
    EN_TO_ZH_FAST(
        shortLabel = "英→繁中 極速",
        description = "SenseVoice-Small 鎖定英文極速辨識 → 台灣繁體中文",
        backend = AsrBackend.SENSE_VOICE,
        senseVoiceLanguage = "en"
    ),
    ZH_TO_EN(
        shortLabel = "中→英",
        description = "SenseVoice-Small 中文（含中英夾雜）→ 自然道地英文",
        backend = AsrBackend.SENSE_VOICE,
        senseVoiceLanguage = "zh"
    ),
    AUTO_BIDIRECTIONAL(
        shortLabel = "中英自動",
        description = "SenseVoice-Small 自動偵測語種，中英面對面雙向互譯",
        backend = AsrBackend.SENSE_VOICE,
        senseVoiceLanguage = "auto"
    )
}

/**
 * 供 LLM 翻譯注入前文語境的雙語對照句（支援雙向對話連貫上下文）
 */
data class ContextPair(
    val sourceText: String,
    val translatedText: String,
    val direction: TranslationDirection = TranslationDirection.EN_TO_ZH
)

/**
 * 單筆雙語字幕項目（供 Jetpack Compose 雙語滾動清單使用）
 *
 * @property id 唯一遞增 ID，供 LazyColumn key 穩定追蹤
 * @property sourceText 原文語音定稿（英文或中文，定稿後顯示為白色正體）
 * @property translatedText 目標語言翻譯（台灣繁體中文或英文，僅於定稿後以打字機串流浮現）
 * @property direction 本句實際翻譯方向（EN → 繁中 或 中 → EN）
 * @property isFinalized true 表示原文已定稿（白色正體），false 表示即時草稿（淺灰斜體）
 * @property isTranslating true 表示目前正由 llama.cpp 串流翻譯中
 * @property timestampMs 建立時間戳記
 */
data class SubtitleEntry(
    val id: Long,
    val sourceText: String,
    val translatedText: String = "",
    val direction: TranslationDirection = TranslationDirection.EN_TO_ZH,
    val isFinalized: Boolean = true,
    val isTranslating: Boolean = false,
    val timestampMs: Long = System.currentTimeMillis()
)
