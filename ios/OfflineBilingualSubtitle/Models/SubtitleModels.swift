import Foundation

enum TranslationDirection: String, Codable, Hashable {
    case enToZh
    case zhToEn

    var badge: String {
        switch self {
        case .enToZh: return "EN → 繁中"
        case .zhToEn: return "中 → EN"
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

    var shortLabel: String {
        switch self {
        case .enToZhPro: return "英→繁中 專業"
        case .enToZhFast: return "英→繁中 極速"
        case .zhToEn: return "中→英"
        case .autoBidirectional: return "中英自動"
        }
    }

    var description: String {
        switch self {
        case .enToZhPro: return "Moonshine-Medium-EN 高精度英文辨識 → 台灣繁體中文"
        case .enToZhFast: return "SenseVoice-Small 鎖定英文極速辨識 → 台灣繁體中文"
        case .zhToEn: return "SenseVoice-Small 中文（含中英夾雜）→ 自然道地英文"
        case .autoBidirectional: return "SenseVoice-Small 自動偵測語種，中英面對面雙向互譯"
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

struct SubtitleEntry: Identifiable, Hashable {
    let id: Int64
    let sourceText: String
    var translatedText: String = ""
    let direction: TranslationDirection
    var isFinalized: Bool = true
    var isTranslating: Bool = false
    let timestamp: Date = Date()
}

struct AudioMeterState: Equatable {
    var level: Float = 0
    var db: Float = -60
    var isDeadSilent: Bool = false
}

/// 依 iPhone 實體 RAM 自動調整 llama.cpp 參數：
/// - iPhone 12 Pro Max / 13 Pro (6GB RAM)：縮減 KV Cache 防 OOM，維持 Metal GPU 全速
/// - iPhone 18 Pro (12GB+ RAM)：完整 2048 context 與 512 batch
struct DeviceMemoryProfile {
    let physicalRamGB: Double
    let isCompactMemoryDevice: Bool
    let contextSize: Int32
    let batchSize: Int32
    let cpuThreads: Int32
    let gpuLayers: Int32

    static let current: DeviceMemoryProfile = {
        let bytes = Double(ProcessInfo.processInfo.physicalMemory)
        let gb = bytes / (1024.0 * 1024.0 * 1024.0)
        let isCompact = gb < 7.5
        return DeviceMemoryProfile(
            physicalRamGB: gb,
            isCompactMemoryDevice: isCompact,
            contextSize: isCompact ? 1024 : 2048,
            batchSize: isCompact ? 256 : 512,
            cpuThreads: 4,
            gpuLayers: 99
        )
    }()

    var summaryLabel: String {
        let ramText = String(format: "%.0fGB RAM", physicalRamGB)
        return isCompactMemoryDevice
            ? "Metal GPU · 省記憶體模式 (\(ramText))"
            : "Metal GPU · 旗艦模式 (\(ramText))"
    }
}
