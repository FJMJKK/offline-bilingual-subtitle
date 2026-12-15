import Foundation
import os

enum TranslationDirection: String, Codable, Hashable {
    case enToZh
    case zhToEn

    func badge(_ s: Strings) -> String {
        switch self {
        case .enToZh: return s.badgeEnToZh
        case .zhToEn: return s.badgeZhToEn
        }
    }
}

enum AsrBackend: String, Hashable {
    case moonshineEn
    case senseVoice
}

enum TranslationMode: String, CaseIterable, Identifiable {
    case enToZhPro
    case enToZhFast
    case zhToEn
    case autoBidirectional

    var id: String { rawValue }

    /// 畫面上顯示的翻譯方向
    var direction: TranslationDirectionPreference {
        switch self {
        case .enToZhPro, .enToZhFast: return .enToZh
        case .zhToEn: return .zhToEn
        case .autoBidirectional: return .auto
        }
    }

    /// 依使用者設定與手機上有的模型決定實際模式；連一種都用不了時回傳 nil。
    /// - 英文：準確優先且有 Moonshine 時用 Moonshine，否則用 SenseVoice（沒有 SenseVoice 才退回 Moonshine）
    /// - 中文、自動：需要 SenseVoice；沒有時只能退回英文（Moonshine）
    static func resolve(
        direction: TranslationDirectionPreference,
        recognition: EnglishRecognitionPreference,
        hasMoonshine: Bool,
        hasSenseVoice: Bool
    ) -> TranslationMode? {
        switch direction {
        case .enToZh:
            if hasMoonshine && (recognition == .accuracy || !hasSenseVoice) { return .enToZhPro }
            return hasSenseVoice ? .enToZhFast : nil
        case .zhToEn:
            if hasSenseVoice { return .zhToEn }
            return hasMoonshine ? .enToZhPro : nil
        case .auto:
            if hasSenseVoice { return .autoBidirectional }
            return hasMoonshine ? .enToZhPro : nil
        }
    }

    var backend: AsrBackend {
        switch self {
        case .enToZhPro: return .moonshineEn
        case .enToZhFast, .zhToEn, .autoBidirectional: return .senseVoice
        }
    }

    var senseVoiceLanguage: String {
        switch self {
        case .enToZhPro: return ""
        case .enToZhFast: return "en"
        case .zhToEn: return "zh"
        case .autoBidirectional: return "auto"
        }
    }
}

struct ContextPair: Hashable {
    let sourceText: String
    let translatedText: String
    let direction: TranslationDirection
}

/// 一句字幕。`*Raw` 是辨識／翻譯的原始輸出；`source`、`translation` 是依「譯文」設定轉好簡繁、直接顯示的文字
struct SubtitleEntry: Identifiable, Equatable {
    let id: Int64
    let sourceRaw: String
    var translationRaw: String = ""
    var source: String
    var translation: String = ""
    let direction: TranslationDirection
    var isTranslating: Bool = false
    var failure: AppFailure? = nil
    let timestamp: Date = Date()
}

struct AudioMeterState: Equatable {
    var level: Float = 0
    var db: Float = -60
    var isDeadSilent: Bool = false
}

/// 依 iPhone 記憶體自動調整 llama.cpp 參數，並擋下會超出 App 記憶體上限的模型：
/// - 實體 RAM 8GB 以上（iPhone 15 Pro 及更新）：旗艦模式，完整 2048 context 與 512 batch
/// - 8GB 以下（iPhone 15 / 14 系列及更早）：省記憶體模式，縮減 KV Cache 防 OOM，維持 Metal GPU 全速
/// - iOS 對單一前景 App 另有記憶體上限（遠低於實體 RAM），超過會被系統直接關閉（看起來像閃退），
///   因此啟動時以 os_proc_available_memory() 量測實際可用記憶體，作為 GGUF 能否載入的依據。
struct DeviceMemoryProfile {
    let physicalRamGB: Double
    /// 啟動時 iOS 允許本 App 再使用的記憶體（bytes）；0 表示無法取得（例如模擬器），此時不做限制
    let appMemoryBudgetBytes: Int64
    let isCompactMemoryDevice: Bool
    let contextSize: Int32
    let batchSize: Int32
    let cpuThreads: Int32
    let gpuLayers: Int32

    /// 預留給 ASR（ONNX Runtime 模型與緩衝）與介面的記憶體
    static let asrAndUiReserveBytes: Int64 = 600 * 1024 * 1024
    /// Metal 計算緩衝等 llama.cpp 執行期配置（粗估）
    static let llmRuntimeOverheadBytes: Int64 = 300 * 1024 * 1024
    /// 每個 context token 的 KV Cache（粗估；Qwen3-0.6B / 1.7B 為 28 層 × 8 KV heads × 128 維 × K/V × FP16 ≈ 112KB）
    static let kvCacheBytesPerToken: Int64 = 128 * 1024

    static let current = DeviceMemoryProfile(
        physicalMemoryBytes: ProcessInfo.processInfo.physicalMemory,
        appMemoryBudgetBytes: Int64(os_proc_available_memory())
    )

    init(physicalMemoryBytes: UInt64, appMemoryBudgetBytes: Int64) {
        let gb = Double(physicalMemoryBytes) / (1024.0 * 1024.0 * 1024.0)
        // 實體 RAM 回報值會略低於標稱容量：以 7GB 為界，避免 8GB 機型被誤判為省記憶體模式
        let isCompact = gb < 7.0
        self.physicalRamGB = gb
        self.appMemoryBudgetBytes = max(0, appMemoryBudgetBytes)
        self.isCompactMemoryDevice = isCompact
        self.contextSize = isCompact ? 1024 : 2048
        self.batchSize = isCompact ? 256 : 512
        self.cpuThreads = 4
        self.gpuLayers = 99
    }

    /// 估算載入 GGUF 後連同 ASR 預留所需的記憶體：權重（約等於檔案大小）+ KV Cache + 執行期緩衝 + ASR／介面預留
    func requiredBytesForLlm(modelFileBytes: Int64) -> Int64 {
        modelFileBytes
            + Int64(contextSize) * Self.kvCacheBytesPerToken
            + Self.llmRuntimeOverheadBytes
            + Self.asrAndUiReserveBytes
    }

    /// 該 GGUF 是否放得進本 App 的記憶體上限；量不到上限時一律允許
    func canLoadLlm(modelFileBytes: Int64) -> Bool {
        guard appMemoryBudgetBytes > 0 else { return true }
        return requiredBytesForLlm(modelFileBytes: modelFileBytes) <= appMemoryBudgetBytes
    }

    static func gbText(_ bytes: Int64) -> String {
        String(format: "%.1f GB", Double(bytes) / (1024.0 * 1024.0 * 1024.0))
    }
}
