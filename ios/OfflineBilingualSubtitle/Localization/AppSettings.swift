import Foundation
import SwiftUI

/// App 介面語言（只支援這三種；其他系統語言一律用英文）
enum UILanguage: String, CaseIterable, Identifiable {
    case zhHans = "zh-Hans"
    case zhHant = "zh-Hant"
    case en = "en"

    var id: String { rawValue }
    var locale: Locale { Locale(identifier: rawValue) }

    /// 語言選單裡各語言用自己的寫法（iOS／Android 慣例：切到看不懂的語言時也找得回來）
    var endonym: String {
        switch self {
        case .zhHans: return "简体中文"
        case .zhHant: return "繁體中文"
        case .en: return "English"
        }
    }
}

/// 介面語言設定：預設跟隨系統，也可在 App 內自選
enum UILanguagePreference: String, CaseIterable, Identifiable {
    case system
    case zhHans = "zh-Hans"
    case zhHant = "zh-Hant"
    case en

    var id: String { rawValue }

    var fixedLanguage: UILanguage? {
        switch self {
        case .system: return nil
        case .zhHans: return .zhHans
        case .zhHant: return .zhHant
        case .en: return .en
        }
    }
}

/// 中文用字：簡體或繁體（台灣標準）
enum ChineseScript: String {
    case hans
    case hant

    var locale: Locale { Locale(identifier: self == .hans ? "zh-Hans" : "zh-Hant") }
}

/// 「譯文」設定：App 產生的中文（語音辨識結果與譯文）要用簡體還是繁體
enum ChineseScriptPreference: String, CaseIterable, Identifiable {
    case auto
    case hans
    case hant

    var id: String { rawValue }
}

/// 翻譯方向：聽中文翻英文、聽英文翻中文、自動辨識中英互譯
enum TranslationDirectionPreference: String, CaseIterable, Identifiable {
    case zhToEn
    case enToZh
    case auto

    var id: String { rawValue }
}

/// 英文辨識方式：準確優先（Moonshine，需另外放模型）或速度優先（SenseVoice）
enum EnglishRecognitionPreference: String, CaseIterable, Identifiable {
    case accuracy
    case speed

    var id: String { rawValue }
}

/// 字幕字級
enum CaptionSize: String, CaseIterable, Identifiable {
    case small
    case medium
    case large

    var id: String { rawValue }

    /// 譯文字級（pt）；原文固定比譯文小
    var translationPointSize: CGFloat {
        switch self {
        case .small: return 22
        case .medium: return 26
        case .large: return 31
        }
    }

    var sourcePointSize: CGFloat {
        switch self {
        case .small: return 15
        case .medium: return 17
        case .large: return 20
        }
    }

    var next: CaptionSize {
        switch self {
        case .small: return .medium
        case .medium: return .large
        case .large: return .small
        }
    }
}

/// 語言規則（純函式，方便單元測試）
enum LanguageResolver {
    /// 語言代碼 → 介面語言：繁體（Hant，或台灣／香港／澳門地區，或粵語）→ 繁中；其他中文 → 簡中；其餘一律英文
    static func uiLanguage(forIdentifier identifier: String) -> UILanguage {
        let parts = identifier.lowercased().replacingOccurrences(of: "_", with: "-")
            .split(separator: "-").map(String.init)
        guard let language = parts.first, language == "zh" || language == "yue" else { return .en }
        if parts.contains("hant") { return .zhHant }
        if parts.contains("hans") { return .zhHans }
        if language == "yue" { return .zhHant }
        if parts.contains(where: { ["tw", "hk", "mo"].contains($0) }) { return .zhHant }
        return .zhHans
    }

    /// 跟隨系統時的介面語言：用 iOS 為本 App 選定的在地化（已考慮「設定 → App → 語言」與系統偏好語言順序）。
    /// iOS 對應不到（例如粵語 yue-Hant）會退回英文，此時改看手機第一語言是不是中文。
    static func systemUILanguage(
        preferredLocalizations: [String] = Bundle.main.preferredLocalizations,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> UILanguage {
        let chosen = uiLanguage(forIdentifier: preferredLocalizations.first ?? "en")
        guard chosen == .en, let first = preferredLanguages.first else { return chosen }
        return uiLanguage(forIdentifier: first)
    }

    /// 手機偏好語言清單裡第一個中文的寫法；清單裡沒有中文則為 nil
    static func systemChineseScript(preferredLanguages: [String] = Locale.preferredLanguages) -> ChineseScript? {
        for identifier in preferredLanguages {
            switch uiLanguage(forIdentifier: identifier) {
            case .zhHans: return .hans
            case .zhHant: return .hant
            case .en: continue
            }
        }
        return nil
    }

    static func uiLanguage(preference: UILanguagePreference, system: UILanguage) -> UILanguage {
        preference.fixedLanguage ?? system
    }

    /// 「譯文：自動」：中文介面跟介面；英文介面看手機語言清單裡的中文；都沒有中文就用簡體
    static func chineseScript(
        preference: ChineseScriptPreference,
        uiLanguage: UILanguage,
        systemChinese: ChineseScript?
    ) -> ChineseScript {
        switch preference {
        case .hans: return .hans
        case .hant: return .hant
        case .auto:
            switch uiLanguage {
            case .zhHans: return .hans
            case .zhHant: return .hant
            case .en: return systemChinese ?? .hans
            }
        }
    }
}

/// 使用者設定（存在 UserDefaults）。測試可用啟動參數覆寫，例如 `-uiLanguage zh-Hans`
@MainActor
final class AppSettings: ObservableObject {
    enum Key {
        static let uiLanguage = "uiLanguage"
        static let chineseScript = "chineseScript"
        static let direction = "translationDirection"
        static let englishRecognition = "englishRecognition"
        static let captionSize = "captionSize"
    }

    private let defaults: UserDefaults
    private let systemLanguage: UILanguage
    private let systemChinese: ChineseScript?

    @Published var uiLanguagePreference: UILanguagePreference {
        didSet { defaults.set(uiLanguagePreference.rawValue, forKey: Key.uiLanguage) }
    }
    @Published var chineseScriptPreference: ChineseScriptPreference {
        didSet { defaults.set(chineseScriptPreference.rawValue, forKey: Key.chineseScript) }
    }
    @Published var direction: TranslationDirectionPreference {
        didSet { defaults.set(direction.rawValue, forKey: Key.direction) }
    }
    @Published var englishRecognition: EnglishRecognitionPreference {
        didSet { defaults.set(englishRecognition.rawValue, forKey: Key.englishRecognition) }
    }
    @Published var captionSize: CaptionSize {
        didSet { defaults.set(captionSize.rawValue, forKey: Key.captionSize) }
    }

    init(
        defaults: UserDefaults = .standard,
        systemLanguage: UILanguage = LanguageResolver.systemUILanguage(),
        systemChinese: ChineseScript? = LanguageResolver.systemChineseScript()
    ) {
        self.defaults = defaults
        self.systemLanguage = systemLanguage
        self.systemChinese = systemChinese
        uiLanguagePreference = UILanguagePreference(rawValue: defaults.string(forKey: Key.uiLanguage) ?? "") ?? .system
        chineseScriptPreference = ChineseScriptPreference(rawValue: defaults.string(forKey: Key.chineseScript) ?? "") ?? .auto
        direction = TranslationDirectionPreference(rawValue: defaults.string(forKey: Key.direction) ?? "") ?? .auto
        englishRecognition = EnglishRecognitionPreference(rawValue: defaults.string(forKey: Key.englishRecognition) ?? "") ?? .accuracy
        captionSize = CaptionSize(rawValue: defaults.string(forKey: Key.captionSize) ?? "") ?? .medium
    }

    /// 手機系統（含單一 App 語言設定）目前對應的介面語言，供「跟隨系統」顯示
    var systemUILanguage: UILanguage { systemLanguage }

    var uiLanguage: UILanguage {
        LanguageResolver.uiLanguage(preference: uiLanguagePreference, system: systemLanguage)
    }

    var strings: Strings { Strings.for(uiLanguage) }

    var chineseScript: ChineseScript {
        LanguageResolver.chineseScript(
            preference: chineseScriptPreference,
            uiLanguage: uiLanguage,
            systemChinese: systemChinese
        )
    }
}
