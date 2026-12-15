import Foundation

/// App 全部介面文字。三種語言共用同一個結構，漏翻任何一條都無法編譯。
/// 規則：介面文字跟 App 語言；語言選單裡的語言名稱用各自的寫法（見 UILanguage.endonym）。
struct Strings {
    // MARK: 標題列
    let appTitle: String
    let offlineBadge: String
    let settings: String

    // MARK: 翻譯方向
    let captionFrom: String
    let captionTo: String
    let chinese: String
    let english: String
    let autoSource: String
    let autoTarget: String
    let directionMenu: String
    let directionZhToEn: String
    let directionEnToZh: String
    let directionAuto: String
    let swapLanguages: String
    let needsSenseVoice: String
    let badgeZhToEn: String
    let badgeEnToZh: String

    // MARK: 狀態列
    let statusListening: (_ from: String, _ to: String) -> String
    let statusListeningAuto: String
    let statusReady: String
    let statusPaused: String
    let statusInterrupted: String
    let statusNoInput: String
    let statusLoading: String
    let statusNeedsModel: String

    // MARK: 控制列
    let micStart: String
    let micStop: String
    let captionSizeLabel: (_ size: String) -> String
    let sizeSmall: String
    let sizeMedium: String
    let sizeLarge: String
    let transcript: String
    let copyAll: String
    let share: String
    let clearCaptions: String
    let clearConfirmTitle: String
    let clearConfirmMessage: String
    let cancel: String
    let copiedTranscript: String
    let jumpToLatest: String

    // MARK: 字幕
    let translating: String
    let noTranslationModel: String
    let translationFailed: (_ reason: String) -> String
    let emptyTitle: String
    let emptyListeningTitle: String
    let emptyLine1: String
    let emptyLine2: String
    let draftBadge: String

    // MARK: 提示橫幅
    let loadingSpeechModel: String
    let loadingTranslationModel: String
    let loadingTranslationDetail: String
    let importingModel: String
    let speechModelMissing: String
    let speechModelMissingVad: (_ path: String) -> String
    let speechModelMissingEngine: (_ path: String) -> String
    let speechModelFailed: String
    let translationModelMissing: String
    let translationModelMissingDetail: String
    let translationModelsTooLarge: (_ count: Int, _ budget: String) -> String
    let translationModelFailed: String
    let rescan: String
    let importModel: String
    let retry: String
    let dismiss: String
    let openSettings: String

    // MARK: 錯誤訊息
    let micDenied: (_ appName: String) -> String
    let micNeeded: (_ appName: String) -> String
    let speechNotReady: String
    let cannotStartListening: (_ reason: String) -> String
    let cannotResumeListening: (_ reason: String) -> String
    let notEnoughMemory: (_ model: String, _ need: String, _ budget: String) -> String
    let importFailed: (_ reason: String) -> String
    let importedAndLoaded: (_ model: String) -> String
    let errInvalidModelPath: String
    let errGgufLoad: String
    let errLlamaContext: String
    let errVadInit: String
    let errMoonshineInit: String
    let errSenseVoiceInit: String
    let errMissingVad: String
    let errMissingMoonshine: String
    let errMissingSenseVoice: String
    let errMicFormat: String
    let errAudioConverter: String
    let errTranslatorNotLoaded: String
    let errInference: (_ code: Int) -> String

    // MARK: 設定
    let settingsTitle: String
    let done: String
    let sectionLanguage: String
    let appLanguage: String
    let followSystem: String
    let phoneIsSetTo: (_ language: String) -> String
    let appLanguageFooter: String
    let chineseScript: String
    let scriptAuto: String
    let scriptHans: String
    let scriptHant: String
    let scriptNow: (_ script: String) -> String
    let scriptAutoHint: String
    let scriptManualHint: String
    let preview: String
    let sectionPreferences: String
    let englishRecognition: String
    let accuracyFirst: String
    let speedFirst: String
    let accuracyHint: String
    let accuracyHintMissing: String
    let speedHint: String
    let sectionModels: String
    let memoryInfo: (_ budget: String) -> String
    let deviceFullMode: (_ ramGB: Int) -> String
    let deviceCompactMode: (_ ramGB: Int) -> String
    let modelVad: String
    let modelVadSub: String
    let modelSenseVoice: String
    let modelSenseVoiceSub: String
    let modelMoonshine: String
    let modelMoonshineSub: String
    let translationModels: String
    let noTranslationModelFile: String
    let statusReadyBadge: String
    let statusInUse: String
    let statusMissing: String
    let statusTooLarge: String
    let importGguf: String
    let rescanModels: String
    let howToAddModels: String
    let howToAddModelsBody: (_ path: String) -> String
    let versionFooter: (_ version: String) -> String

    // MARK: 逐字稿與說明檔
    let notTranslatedYet: String
    let filesPath: (_ appName: String, _ folder: String) -> String
    let readmeFileName: String
    let readmeBody: String
}

extension Strings {
    static func `for`(_ language: UILanguage) -> Strings {
        switch language {
        case .zhHant: return .zhHant
        case .zhHans: return .zhHans
        case .en: return .en
        }
    }

    static let zhHant = Strings(
        appTitle: "離線雙語字幕",
        offlineBadge: "離線運作",
        settings: "設定",
        captionFrom: "聽",
        captionTo: "翻成",
        chinese: "中文",
        english: "英文",
        autoSource: "中英自動",
        autoTarget: "互相翻譯",
        directionMenu: "選擇翻譯方向",
        directionZhToEn: "中文 → 英文",
        directionEnToZh: "英文 → 中文",
        directionAuto: "自動辨識中英，互相翻譯",
        swapLanguages: "交換語言方向",
        needsSenseVoice: "需要 SenseVoice 語音模型",
        badgeZhToEn: "中 → 英",
        badgeEnToZh: "英 → 中",
        statusListening: { "正在聽 · \($0) → \($1)" },
        statusListeningAuto: "正在聽 · 中英自動",
        statusReady: "準備好了 · 點麥克風開始",
        statusPaused: "已暫停 · 點麥克風繼續",
        statusInterrupted: "收音因來電暫停，結束後自動繼續",
        statusNoInput: "麥克風沒有收到聲音",
        statusLoading: "模型載入中…",
        statusNeedsModel: "需要先放入語音模型",
        micStart: "開始收音",
        micStop: "暫停收音",
        captionSizeLabel: { "字幕字級：\($0)" },
        sizeSmall: "小",
        sizeMedium: "中",
        sizeLarge: "大",
        transcript: "逐字稿",
        copyAll: "複製全部",
        share: "分享",
        clearCaptions: "清除字幕",
        clearConfirmTitle: "要清除所有字幕嗎？",
        clearConfirmMessage: "清除後無法復原。",
        cancel: "取消",
        copiedTranscript: "已複製雙語逐字稿",
        jumpToLatest: "回到最新",
        translating: "翻譯中…",
        noTranslationModel: "放入翻譯模型後就會顯示譯文",
        translationFailed: { "翻譯失敗：\($0)" },
        emptyTitle: "按下麥克風，開始即時字幕",
        emptyListeningTitle: "正在聽，請開始說話",
        emptyLine1: "聽到的話先出原文，接著出譯文。",
        emptyLine2: "全程在手機上運算，聲音不會離開手機。",
        draftBadge: "聽",
        loadingSpeechModel: "正在載入語音辨識模型",
        loadingTranslationModel: "正在載入翻譯模型",
        loadingTranslationDetail: "先顯示原文，載入完成後自動補上翻譯",
        importingModel: "正在匯入翻譯模型",
        speechModelMissing: "還沒有語音模型",
        speechModelMissingVad: { "請用「檔案」App 把 silero_vad.onnx 放進「\($0)」，再按重新掃描。" },
        speechModelMissingEngine: { "請把 sensevoice 或 moonshine 模型資料夾放進「\($0)」，再按重新掃描。" },
        speechModelFailed: "語音辨識載入失敗",
        translationModelMissing: "還沒有翻譯模型",
        translationModelMissingDetail: "請匯入 .gguf 翻譯模型（建議 Qwen3-1.7B-Q4_K_M）。",
        translationModelsTooLarge: { "找到 \($0) 個 .gguf，但都超出這支手機給 App 的記憶體（約 \($1)）。請改用較小的模型，例如 Qwen3-1.7B-Q4_K_M。" },
        translationModelFailed: "翻譯模型載入失敗",
        rescan: "重新掃描",
        importModel: "匯入",
        retry: "重試",
        dismiss: "關閉",
        openSettings: "前往設定",
        micDenied: { "麥克風權限已關閉。請到 iPhone「設定 › \($0)」開啟麥克風。" },
        micNeeded: { "需要麥克風權限才能顯示即時字幕。可以到 iPhone「設定 › \($0)」開啟。" },
        speechNotReady: "語音辨識還沒準備好，請先確認模型檔案。",
        cannotStartListening: { "無法開始收音：\($0)" },
        cannotResumeListening: { "收音中斷後無法自動恢復：\($0)。請再按一次麥克風。" },
        notEnoughMemory: { "記憶體不足：\($0) 連同語音辨識約需 \($1)，超過這支手機給 App 的上限（約 \($2)），載入會被系統關閉。請改用較小的模型，例如 Qwen3-1.7B-Q4_K_M。" },
        importFailed: { "模型匯入失敗：\($0)" },
        importedAndLoaded: { "已匯入並載入 \($0)" },
        errInvalidModelPath: "模型路徑無效",
        errGgufLoad: "無法載入這個 GGUF 模型（請確認檔案完整、記憶體足夠）",
        errLlamaContext: "無法建立翻譯環境（可能記憶體不足）",
        errVadInit: "語音偵測模型初始化失敗",
        errMoonshineInit: "Moonshine 模型初始化失敗",
        errSenseVoiceInit: "SenseVoice 模型初始化失敗",
        errMissingVad: "找不到 silero_vad.onnx",
        errMissingMoonshine: "找不到完整的 Moonshine 模型檔",
        errMissingSenseVoice: "找不到 SenseVoice 的 model.int8.onnx 與 tokens.txt",
        errMicFormat: "無法讀取麥克風，請確認麥克風沒有被其他 App 佔用",
        errAudioConverter: "無法建立 16kHz 音訊轉換",
        errTranslatorNotLoaded: "翻譯模型尚未載入",
        errInference: { "翻譯推論失敗（代碼 \($0)）" },
        settingsTitle: "設定",
        done: "完成",
        sectionLanguage: "語言",
        appLanguage: "App 語言",
        followSystem: "跟隨系統",
        phoneIsSetTo: { "手機目前是：\($0)" },
        appLanguageFooter: "只改 App 介面文字，不影響聽和翻譯的語言。",
        chineseScript: "譯文",
        scriptAuto: "自動",
        scriptHans: "簡體",
        scriptHant: "繁體",
        scriptNow: { "目前：\($0)" },
        scriptAutoHint: "自動：跟著 App 語言；英文介面則看手機系統語言。",
        scriptManualHint: "只影響字幕和翻譯裡的中文，不改介面文字。",
        preview: "預覽：",
        sectionPreferences: "翻譯偏好",
        englishRecognition: "英文辨識方式",
        accuracyFirst: "準確優先",
        speedFirst: "速度優先",
        accuracyHint: "英文用高精度辨識（Moonshine），反應稍慢。",
        accuracyHintMissing: "還沒有 Moonshine 模型，目前先用 SenseVoice 辨識英文。",
        speedHint: "一律用 SenseVoice，反應最快、最省電。",
        sectionModels: "離線模型",
        memoryInfo: { "這支手機可給 App 使用約 \($0) 記憶體，放不下的模型會自動停用。" },
        deviceFullMode: { "Metal GPU · 完整模式（\($0)GB RAM）" },
        deviceCompactMode: { "Metal GPU · 省記憶體模式（\($0)GB RAM）" },
        modelVad: "語音偵測 · Silero VAD",
        modelVadSub: "必要",
        modelSenseVoice: "語音辨識 · SenseVoice",
        modelSenseVoiceSub: "中英日韓粵 · 中文和自動模式必要",
        modelMoonshine: "英文高精度辨識 · Moonshine",
        modelMoonshineSub: "選用 · 準確優先時用於英文",
        translationModels: "翻譯模型",
        noTranslationModelFile: "還沒有 .gguf 翻譯模型。",
        statusReadyBadge: "已就緒",
        statusInUse: "使用中",
        statusMissing: "未放入",
        statusTooLarge: "超出記憶體",
        importGguf: "從「檔案」匯入 .gguf",
        rescanModels: "重新掃描模型",
        howToAddModels: "如何放入模型",
        howToAddModelsBody: { "用「檔案」App 打開「\($0)」，把語音模型放進 asr 資料夾、翻譯模型放進 llm 資料夾，再按「重新掃描模型」。" },
        versionFooter: { "版本 \($0) · 全程離線，不收集資料" },
        notTranslatedYet: "（尚未翻譯）",
        filesPath: { app, folder in "我的 iPhone › \(app)" + (folder.isEmpty ? "" : " › \(folder)") },
        readmeFileName: "模型放置說明.txt",
        readmeBody: """
        請將模型檔案放入對應資料夾（與 Android 版通用）：

        1. asr/silero_vad.onnx（必要）
        2. asr/sensevoice/（中文、英文與中英自動）：model.int8.onnx、tokens.txt
        3. asr/moonshine/（選用，英文準確優先）：preprocess.onnx、encode.int8.onnx、uncached_decode.int8.onnx、cached_decode.int8.onnx、tokens.txt
        4. llm/（翻譯模型 .gguf）：8GB 以上 iPhone 建議 Qwen3-1.7B-Q4_K_M.gguf；8GB 以下建議 Qwen3-0.6B-Q4_K_M.gguf

        放好後回到 App，在「設定 › 離線模型」按「重新掃描模型」。
        """
    )

    static let zhHans = Strings(
        appTitle: "离线双语字幕",
        offlineBadge: "离线运作",
        settings: "设置",
        captionFrom: "听",
        captionTo: "翻译成",
        chinese: "中文",
        english: "英文",
        autoSource: "中英自动",
        autoTarget: "互相翻译",
        directionMenu: "选择翻译方向",
        directionZhToEn: "中文 → 英文",
        directionEnToZh: "英文 → 中文",
        directionAuto: "自动识别中英，互相翻译",
        swapLanguages: "交换语言方向",
        needsSenseVoice: "需要 SenseVoice 语音模型",
        badgeZhToEn: "中 → 英",
        badgeEnToZh: "英 → 中",
        statusListening: { "正在听 · \($0) → \($1)" },
        statusListeningAuto: "正在听 · 中英自动",
        statusReady: "准备好了 · 点麦克风开始",
        statusPaused: "已暂停 · 点麦克风继续",
        statusInterrupted: "收音因来电暂停，结束后自动继续",
        statusNoInput: "麦克风没有收到声音",
        statusLoading: "模型加载中…",
        statusNeedsModel: "需要先放入语音模型",
        micStart: "开始收音",
        micStop: "暂停收音",
        captionSizeLabel: { "字幕字号：\($0)" },
        sizeSmall: "小",
        sizeMedium: "中",
        sizeLarge: "大",
        transcript: "逐字稿",
        copyAll: "复制全部",
        share: "分享",
        clearCaptions: "清除字幕",
        clearConfirmTitle: "要清除所有字幕吗？",
        clearConfirmMessage: "清除后无法恢复。",
        cancel: "取消",
        copiedTranscript: "已复制双语逐字稿",
        jumpToLatest: "回到最新",
        translating: "翻译中…",
        noTranslationModel: "放入翻译模型后就会显示译文",
        translationFailed: { "翻译失败：\($0)" },
        emptyTitle: "按下麦克风，开始即时字幕",
        emptyListeningTitle: "正在听，请开始说话",
        emptyLine1: "听到的话先出原文，接着出译文。",
        emptyLine2: "全程在手机上运算，声音不会离开手机。",
        draftBadge: "听",
        loadingSpeechModel: "正在加载语音识别模型",
        loadingTranslationModel: "正在加载翻译模型",
        loadingTranslationDetail: "先显示原文，加载完成后自动补上翻译",
        importingModel: "正在导入翻译模型",
        speechModelMissing: "还没有语音模型",
        speechModelMissingVad: { "请用“文件”App 把 silero_vad.onnx 放进“\($0)”，再点重新扫描。" },
        speechModelMissingEngine: { "请把 sensevoice 或 moonshine 模型文件夹放进“\($0)”，再点重新扫描。" },
        speechModelFailed: "语音识别加载失败",
        translationModelMissing: "还没有翻译模型",
        translationModelMissingDetail: "请导入 .gguf 翻译模型（建议 Qwen3-1.7B-Q4_K_M）。",
        translationModelsTooLarge: { "找到 \($0) 个 .gguf，但都超出这部手机给 App 的内存（约 \($1)）。请改用较小的模型，例如 Qwen3-1.7B-Q4_K_M。" },
        translationModelFailed: "翻译模型加载失败",
        rescan: "重新扫描",
        importModel: "导入",
        retry: "重试",
        dismiss: "关闭",
        openSettings: "前往设置",
        micDenied: { "麦克风权限已关闭。请到 iPhone“设置 › \($0)”打开麦克风。" },
        micNeeded: { "需要麦克风权限才能显示即时字幕。可以到 iPhone“设置 › \($0)”打开。" },
        speechNotReady: "语音识别还没准备好，请先确认模型文件。",
        cannotStartListening: { "无法开始收音：\($0)" },
        cannotResumeListening: { "收音中断后无法自动恢复：\($0)。请再点一次麦克风。" },
        notEnoughMemory: { "内存不足：\($0) 连同语音识别约需 \($1)，超过这部手机给 App 的上限（约 \($2)），加载会被系统关闭。请改用较小的模型，例如 Qwen3-1.7B-Q4_K_M。" },
        importFailed: { "模型导入失败：\($0)" },
        importedAndLoaded: { "已导入并加载 \($0)" },
        errInvalidModelPath: "模型路径无效",
        errGgufLoad: "无法加载这个 GGUF 模型（请确认文件完整、内存足够）",
        errLlamaContext: "无法建立翻译环境（可能内存不足）",
        errVadInit: "语音检测模型初始化失败",
        errMoonshineInit: "Moonshine 模型初始化失败",
        errSenseVoiceInit: "SenseVoice 模型初始化失败",
        errMissingVad: "找不到 silero_vad.onnx",
        errMissingMoonshine: "找不到完整的 Moonshine 模型文件",
        errMissingSenseVoice: "找不到 SenseVoice 的 model.int8.onnx 和 tokens.txt",
        errMicFormat: "无法读取麦克风，请确认麦克风没有被其他 App 占用",
        errAudioConverter: "无法建立 16kHz 音频转换",
        errTranslatorNotLoaded: "翻译模型尚未加载",
        errInference: { "翻译推理失败（代码 \($0)）" },
        settingsTitle: "设置",
        done: "完成",
        sectionLanguage: "语言",
        appLanguage: "App 语言",
        followSystem: "跟随系统",
        phoneIsSetTo: { "手机目前是：\($0)" },
        appLanguageFooter: "只改 App 界面文字，不影响听和翻译的语言。",
        chineseScript: "译文",
        scriptAuto: "自动",
        scriptHans: "简体",
        scriptHant: "繁体",
        scriptNow: { "当前：\($0)" },
        scriptAutoHint: "自动：跟着 App 语言；英文界面则看手机系统语言。",
        scriptManualHint: "只影响字幕和翻译里的中文，不改界面文字。",
        preview: "预览：",
        sectionPreferences: "翻译偏好",
        englishRecognition: "英文识别方式",
        accuracyFirst: "准确优先",
        speedFirst: "速度优先",
        accuracyHint: "英文用高精度识别（Moonshine），反应稍慢。",
        accuracyHintMissing: "还没有 Moonshine 模型，目前先用 SenseVoice 识别英文。",
        speedHint: "一律用 SenseVoice，反应最快、最省电。",
        sectionModels: "离线模型",
        memoryInfo: { "这部手机可给 App 使用约 \($0) 内存，放不下的模型会自动停用。" },
        deviceFullMode: { "Metal GPU · 完整模式（\($0)GB RAM）" },
        deviceCompactMode: { "Metal GPU · 省内存模式（\($0)GB RAM）" },
        modelVad: "语音检测 · Silero VAD",
        modelVadSub: "必要",
        modelSenseVoice: "语音识别 · SenseVoice",
        modelSenseVoiceSub: "中英日韩粤 · 中文和自动模式必要",
        modelMoonshine: "英文高精度识别 · Moonshine",
        modelMoonshineSub: "可选 · 准确优先时用于英文",
        translationModels: "翻译模型",
        noTranslationModelFile: "还没有 .gguf 翻译模型。",
        statusReadyBadge: "已就绪",
        statusInUse: "使用中",
        statusMissing: "未放入",
        statusTooLarge: "超出内存",
        importGguf: "从“文件”导入 .gguf",
        rescanModels: "重新扫描模型",
        howToAddModels: "如何放入模型",
        howToAddModelsBody: { "用“文件”App 打开“\($0)”，把语音模型放进 asr 文件夹、翻译模型放进 llm 文件夹，再点“重新扫描模型”。" },
        versionFooter: { "版本 \($0) · 全程离线，不收集数据" },
        notTranslatedYet: "（尚未翻译）",
        filesPath: { app, folder in "我的 iPhone › \(app)" + (folder.isEmpty ? "" : " › \(folder)") },
        readmeFileName: "模型放置说明.txt",
        readmeBody: """
        请将模型文件放入对应文件夹（与 Android 版通用）：

        1. asr/silero_vad.onnx（必要）
        2. asr/sensevoice/（中文、英文与中英自动）：model.int8.onnx、tokens.txt
        3. asr/moonshine/（可选，英文准确优先）：preprocess.onnx、encode.int8.onnx、uncached_decode.int8.onnx、cached_decode.int8.onnx、tokens.txt
        4. llm/（翻译模型 .gguf）：8GB 以上 iPhone 建议 Qwen3-1.7B-Q4_K_M.gguf；8GB 以下建议 Qwen3-0.6B-Q4_K_M.gguf

        放好后回到 App，在“设置 › 离线模型”点“重新扫描模型”。
        """
    )

    static let en = Strings(
        appTitle: "Offline Captions",
        offlineBadge: "Offline",
        settings: "Settings",
        captionFrom: "From",
        captionTo: "To",
        chinese: "Chinese",
        english: "English",
        autoSource: "Auto",
        autoTarget: "Both ways",
        directionMenu: "Choose translation direction",
        directionZhToEn: "Chinese → English",
        directionEnToZh: "English → Chinese",
        directionAuto: "Auto-detect Chinese and English",
        swapLanguages: "Swap languages",
        needsSenseVoice: "Requires the SenseVoice speech model",
        badgeZhToEn: "ZH → EN",
        badgeEnToZh: "EN → ZH",
        statusListening: { "Listening · \($0) → \($1)" },
        statusListeningAuto: "Listening · Auto (Chinese/English)",
        statusReady: "Ready · tap the mic to start",
        statusPaused: "Paused · tap the mic to resume",
        statusInterrupted: "Paused for a call. Resumes automatically.",
        statusNoInput: "The mic isn't picking up any sound",
        statusLoading: "Loading models…",
        statusNeedsModel: "Add a speech model first",
        micStart: "Start listening",
        micStop: "Pause listening",
        captionSizeLabel: { "Caption size: \($0)" },
        sizeSmall: "S",
        sizeMedium: "M",
        sizeLarge: "L",
        transcript: "Transcript",
        copyAll: "Copy all",
        share: "Share",
        clearCaptions: "Clear captions",
        clearConfirmTitle: "Clear all captions?",
        clearConfirmMessage: "This can't be undone.",
        cancel: "Cancel",
        copiedTranscript: "Copied the bilingual transcript",
        jumpToLatest: "Jump to latest",
        translating: "Translating…",
        noTranslationModel: "Add a translation model to see translations",
        translationFailed: { "Translation failed: \($0)" },
        emptyTitle: "Tap the mic to start live captions",
        emptyListeningTitle: "Listening. Start speaking.",
        emptyLine1: "See the original first, then the translation.",
        emptyLine2: "Everything runs on your phone. Audio never leaves it.",
        draftBadge: "Live",
        loadingSpeechModel: "Loading speech recognition",
        loadingTranslationModel: "Loading translation model",
        loadingTranslationDetail: "Original text shows first; translations fill in once loaded",
        importingModel: "Importing translation model",
        speechModelMissing: "Speech model missing",
        speechModelMissingVad: { "Use the Files app to put silero_vad.onnx in “\($0)”, then tap Rescan." },
        speechModelMissingEngine: { "Put the sensevoice or moonshine model folder in “\($0)”, then tap Rescan." },
        speechModelFailed: "Couldn't load speech recognition",
        translationModelMissing: "Translation model missing",
        translationModelMissingDetail: "Import a .gguf translation model (Qwen3-1.7B-Q4_K_M recommended).",
        translationModelsTooLarge: { "Found \($0) .gguf file(s), but none fit in the memory this phone gives the app (about \($1)). Use a smaller model, such as Qwen3-1.7B-Q4_K_M." },
        translationModelFailed: "Couldn't load the translation model",
        rescan: "Rescan",
        importModel: "Import",
        retry: "Retry",
        dismiss: "Dismiss",
        openSettings: "Open Settings",
        micDenied: { "Microphone access is off. Turn it on in Settings › \($0)." },
        micNeeded: { "Live captions need microphone access. You can turn it on in Settings › \($0)." },
        speechNotReady: "Speech recognition isn't ready yet. Check the model files first.",
        cannotStartListening: { "Couldn't start listening: \($0)" },
        cannotResumeListening: { "Listening couldn't resume after the interruption: \($0). Tap the mic again." },
        notEnoughMemory: { "Not enough memory: \($0) needs about \($1) together with speech recognition, more than this phone gives the app (about \($2)). iOS would close the app. Use a smaller model, such as Qwen3-1.7B-Q4_K_M." },
        importFailed: { "Couldn't import the model: \($0)" },
        importedAndLoaded: { "Imported and loaded \($0)" },
        errInvalidModelPath: "The model path isn't valid",
        errGgufLoad: "Couldn't load this GGUF model (check that the file is complete and there's enough memory)",
        errLlamaContext: "Couldn't set up translation (possibly out of memory)",
        errVadInit: "Couldn't start the voice detection model",
        errMoonshineInit: "Couldn't start the Moonshine model",
        errSenseVoiceInit: "Couldn't start the SenseVoice model",
        errMissingVad: "silero_vad.onnx is missing",
        errMissingMoonshine: "Some Moonshine model files are missing",
        errMissingSenseVoice: "SenseVoice's model.int8.onnx and tokens.txt are missing",
        errMicFormat: "Couldn't read the microphone. Make sure no other app is using it.",
        errAudioConverter: "Couldn't set up 16 kHz audio conversion",
        errTranslatorNotLoaded: "The translation model isn't loaded",
        errInference: { "Translation failed (code \($0))" },
        settingsTitle: "Settings",
        done: "Done",
        sectionLanguage: "Language",
        appLanguage: "App language",
        followSystem: "Follow system",
        phoneIsSetTo: { "Phone is set to: \($0)" },
        appLanguageFooter: "Changes the app's interface only, not the languages it hears and translates.",
        chineseScript: "Chinese script",
        scriptAuto: "Auto",
        scriptHans: "Simplified",
        scriptHant: "Traditional",
        scriptNow: { "Now: \($0)" },
        scriptAutoHint: "Auto follows the app language; with English, it follows the phone's system language.",
        scriptManualHint: "Only changes Chinese in captions and translations, not the interface.",
        preview: "Preview: ",
        sectionPreferences: "Preferences",
        englishRecognition: "English recognition",
        accuracyFirst: "Accuracy",
        speedFirst: "Speed",
        accuracyHint: "High-accuracy English recognition (Moonshine). Slightly slower.",
        accuracyHintMissing: "Moonshine isn't installed, so SenseVoice recognizes English for now.",
        speedHint: "Always uses SenseVoice: fastest response, lowest battery use.",
        sectionModels: "Offline models",
        memoryInfo: { "This phone gives the app about \($0) of memory. Models that don't fit are turned off automatically." },
        deviceFullMode: { "Metal GPU · Full mode (\($0)GB RAM)" },
        deviceCompactMode: { "Metal GPU · Memory saver (\($0)GB RAM)" },
        modelVad: "Voice detection · Silero VAD",
        modelVadSub: "Required",
        modelSenseVoice: "Speech · SenseVoice",
        modelSenseVoiceSub: "ZH, EN, JA, KO, Cantonese · needed for Chinese and Auto",
        modelMoonshine: "Accurate English · Moonshine",
        modelMoonshineSub: "Optional · for English in Accuracy mode",
        translationModels: "Translation models",
        noTranslationModelFile: "No .gguf translation model yet.",
        statusReadyBadge: "Ready",
        statusInUse: "In use",
        statusMissing: "Not added",
        statusTooLarge: "Too large",
        importGguf: "Import .gguf from Files",
        rescanModels: "Rescan models",
        howToAddModels: "How to add models",
        howToAddModelsBody: { "Open “\($0)” in the Files app. Put speech models in the asr folder and translation models in the llm folder, then tap Rescan models." },
        versionFooter: { "Version \($0) · Fully offline, no data collected" },
        notTranslatedYet: "(not translated yet)",
        filesPath: { app, folder in "On My iPhone › \(app)" + (folder.isEmpty ? "" : " › \(folder)") },
        readmeFileName: "Model setup guide.txt",
        readmeBody: """
        Put the model files in these folders (same layout as the Android app):

        1. asr/silero_vad.onnx (required)
        2. asr/sensevoice/ (Chinese, English and Auto): model.int8.onnx, tokens.txt
        3. asr/moonshine/ (optional, accurate English): preprocess.onnx, encode.int8.onnx, uncached_decode.int8.onnx, cached_decode.int8.onnx, tokens.txt
        4. llm/ (translation model .gguf): Qwen3-1.7B-Q4_K_M.gguf for iPhones with 8GB or more; Qwen3-0.6B-Q4_K_M.gguf below 8GB

        Then open the app and tap Settings › Offline models › Rescan models.
        """
    )
}
