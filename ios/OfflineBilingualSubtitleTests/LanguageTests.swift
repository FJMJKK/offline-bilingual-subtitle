import XCTest
@testable import OfflineBilingualSubtitle

/// 語言規則：介面語言、「譯文」自動規則
final class LanguageResolverTests: XCTestCase {
    func testUILanguageFromIdentifier() {
        let cases: [(String, UILanguage)] = [
            ("zh-Hans-CN", .zhHans), ("zh-Hans", .zhHans), ("zh-CN", .zhHans), ("zh", .zhHans), ("zh-SG", .zhHans),
            ("zh-Hant-TW", .zhHant), ("zh-Hant", .zhHant), ("zh-TW", .zhHant), ("zh-HK", .zhHant), ("zh_Hant_HK", .zhHant),
            ("zh-MO", .zhHant), ("zh-Hans-HK", .zhHans), ("yue-Hant-HK", .zhHant), ("yue-Hans-CN", .zhHans), ("yue", .zhHant),
            ("en-US", .en), ("en", .en), ("ja-JP", .en), ("fr-FR", .en), ("zu", .en), ("", .en)
        ]
        for (identifier, expected) in cases {
            XCTAssertEqual(LanguageResolver.uiLanguage(forIdentifier: identifier), expected, identifier)
        }
    }

    func testSystemUILanguageUsesBundleMatchThenFallsBackToChinese() {
        XCTAssertEqual(LanguageResolver.systemUILanguage(preferredLocalizations: ["zh-Hans"], preferredLanguages: ["zh-Hans-CN"]), .zhHans)
        XCTAssertEqual(LanguageResolver.systemUILanguage(preferredLocalizations: ["zh-Hant"], preferredLanguages: ["zh-Hant-TW"]), .zhHant)
        XCTAssertEqual(LanguageResolver.systemUILanguage(preferredLocalizations: ["en"], preferredLanguages: ["ja-JP", "zh-Hans"]), .en)
        // iOS 對不到粵語時退回 en，仍應顯示繁中
        XCTAssertEqual(LanguageResolver.systemUILanguage(preferredLocalizations: ["en"], preferredLanguages: ["yue-Hant-HK"]), .zhHant)
    }

    func testSystemChineseScriptIsFirstChineseInList() {
        XCTAssertEqual(LanguageResolver.systemChineseScript(preferredLanguages: ["en-US", "zh-Hant-TW", "zh-Hans"]), .hant)
        XCTAssertEqual(LanguageResolver.systemChineseScript(preferredLanguages: ["ja", "zh-Hans-CN"]), .hans)
        XCTAssertNil(LanguageResolver.systemChineseScript(preferredLanguages: ["en-US", "fr"]))
    }

    func testChineseScriptRules() {
        typealias R = LanguageResolver
        XCTAssertEqual(R.chineseScript(preference: .auto, uiLanguage: .zhHans, systemChinese: .hant), .hans)
        XCTAssertEqual(R.chineseScript(preference: .auto, uiLanguage: .zhHant, systemChinese: .hans), .hant)
        XCTAssertEqual(R.chineseScript(preference: .auto, uiLanguage: .en, systemChinese: .hant), .hant)
        XCTAssertEqual(R.chineseScript(preference: .auto, uiLanguage: .en, systemChinese: nil), .hans)
        XCTAssertEqual(R.chineseScript(preference: .hant, uiLanguage: .zhHans, systemChinese: .hans), .hant)
        XCTAssertEqual(R.chineseScript(preference: .hans, uiLanguage: .zhHant, systemChinese: .hant), .hans)
    }

    @MainActor
    func testSettingsPersistAndResolve() throws {
        let suite = "LanguageTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults, systemLanguage: .zhHant, systemChinese: .hant)
        XCTAssertEqual(settings.uiLanguagePreference, .system)
        XCTAssertEqual(settings.uiLanguage, .zhHant)
        XCTAssertEqual(settings.chineseScript, .hant)
        XCTAssertEqual(settings.strings.appTitle, Strings.zhHant.appTitle)

        settings.uiLanguagePreference = .en
        XCTAssertEqual(settings.strings.appTitle, Strings.en.appTitle)
        XCTAssertEqual(settings.chineseScript, .hant, "英文介面的譯文看手機語言")
        settings.chineseScriptPreference = .hans
        settings.direction = .zhToEn
        settings.captionSize = .large

        let reloaded = AppSettings(defaults: defaults, systemLanguage: .zhHant, systemChinese: .hant)
        XCTAssertEqual(reloaded.uiLanguagePreference, .en)
        XCTAssertEqual(reloaded.chineseScript, .hans)
        XCTAssertEqual(reloaded.direction, .zhToEn)
        XCTAssertEqual(reloaded.captionSize, .large)
    }
}

/// 簡繁轉換（OpenCC 詞庫，最長詞優先）
final class ChineseConverterTests: XCTestCase {
    private let converter = ChineseConverter.shared

    func testSimplifiedToTaiwanTraditional() {
        let cases: [(String, String)] = [
            ("头发", "頭髮"), ("干净", "乾淨"), ("系统", "系統"), ("后来", "後來"), ("里面", "裡面"),
            ("皇后", "皇后"), ("公里", "公里"), ("发现", "發現"), ("理发", "理髮"), ("一只猫", "一隻貓"),
            ("我们的系统后来升级了，里面的头发样本都很干净。", "我們的系統後來升級了，裡面的頭髮樣本都很乾淨。"),
            ("下周三开会，记得带样品。", "下週三開會，記得帶樣品。")
        ]
        for (input, expected) in cases {
            XCTAssertEqual(converter.convert(input, to: .hant), expected, input)
        }
    }

    func testTraditionalToSimplified() {
        let cases: [(String, String)] = [
            ("頭髮", "头发"), ("乾淨", "干净"), ("後來", "后来"), ("裡面", "里面"),
            ("請問最近的捷運站怎麼走？", "请问最近的捷运站怎么走？"),
            ("我們下週三開會，記得帶樣品。", "我们下周三开会，记得带样品。")
        ]
        for (input, expected) in cases {
            XCTAssertEqual(converter.convert(input, to: .hans), expected, input)
        }
    }

    func testNonChineseTextIsUntouched() {
        for text in ["", "Hello, world!", "Qwen3-1.7B 1.0 GB", "😀 OK"] {
            XCTAssertEqual(converter.convert(text, to: .hant), text)
            XCTAssertEqual(converter.convert(text, to: .hans), text)
        }
        XCTAssertEqual(converter.convert("Beta 版测试", to: .hant), "Beta 版測試")
    }
}

/// 翻譯方向與英文辨識方式 → 實際模式
final class TranslationModeTests: XCTestCase {
    func testResolveWithAllModels() {
        XCTAssertEqual(TranslationMode.resolve(direction: .enToZh, recognition: .accuracy, hasMoonshine: true, hasSenseVoice: true), .enToZhPro)
        XCTAssertEqual(TranslationMode.resolve(direction: .enToZh, recognition: .speed, hasMoonshine: true, hasSenseVoice: true), .enToZhFast)
        XCTAssertEqual(TranslationMode.resolve(direction: .zhToEn, recognition: .accuracy, hasMoonshine: true, hasSenseVoice: true), .zhToEn)
        XCTAssertEqual(TranslationMode.resolve(direction: .auto, recognition: .accuracy, hasMoonshine: true, hasSenseVoice: true), .autoBidirectional)
    }

    func testResolveFallsBackToWhatIsInstalled() {
        // 準確優先但沒有 Moonshine：英文改用 SenseVoice
        XCTAssertEqual(TranslationMode.resolve(direction: .enToZh, recognition: .accuracy, hasMoonshine: false, hasSenseVoice: true), .enToZhFast)
        // 只有 Moonshine：任何方向都只能英翻中
        XCTAssertEqual(TranslationMode.resolve(direction: .enToZh, recognition: .speed, hasMoonshine: true, hasSenseVoice: false), .enToZhPro)
        XCTAssertEqual(TranslationMode.resolve(direction: .auto, recognition: .speed, hasMoonshine: true, hasSenseVoice: false), .enToZhPro)
        XCTAssertNil(TranslationMode.resolve(direction: .zhToEn, recognition: .accuracy, hasMoonshine: false, hasSenseVoice: false))
    }

    func testModeDirection() {
        XCTAssertEqual(TranslationMode.enToZhPro.direction, .enToZh)
        XCTAssertEqual(TranslationMode.enToZhFast.direction, .enToZh)
        XCTAssertEqual(TranslationMode.zhToEn.direction, .zhToEn)
        XCTAssertEqual(TranslationMode.autoBidirectional.direction, .auto)
    }
}

/// 提示詞依「譯文」簡繁切換
final class PromptTests: XCTestCase {
    func testSimplifiedPromptAsksForSimplified() {
        let prompt = LlamaTranslator.buildTranslationPrompt(sourceText: "Hello", direction: .enToZh, script: .hans)
        XCTAssertTrue(prompt.contains("简体中文"))
        XCTAssertFalse(prompt.contains("繁體"))
        XCTAssertTrue(prompt.contains("请翻译这句英文：\nHello"))
        XCTAssertTrue(prompt.hasSuffix("<|im_start|>assistant\n<think>\n\n</think>\n\n"))
    }

    func testTraditionalPromptAsksForTaiwanTraditional() {
        let prompt = LlamaTranslator.buildTranslationPrompt(sourceText: "Hello", direction: .enToZh, script: .hant)
        XCTAssertTrue(prompt.contains("台灣繁體中文"))
        XCTAssertFalse(prompt.contains("简体"))
    }

    func testContextUsesScriptLabelsAndKeepsLastTwoPairs() {
        let history = [
            ContextPair(sourceText: "one", translatedText: "一", direction: .enToZh),
            ContextPair(sourceText: "二", translatedText: "two", direction: .zhToEn),
            ContextPair(sourceText: "three", translatedText: "三", direction: .enToZh)
        ]
        let prompt = LlamaTranslator.buildTranslationPrompt(
            sourceText: "你好", direction: .zhToEn, script: .hans, recentHistory: history, prefillEmptyThink: false
        )
        XCTAssertTrue(prompt.contains("前文参考：\n中文：二\n英文：two\n英文：three\n中文：三"))
        XCTAssertFalse(prompt.contains("one"))
        XCTAssertTrue(prompt.contains("请翻译这句中文：\n你好"))
        XCTAssertFalse(prompt.contains("<think>"))
    }

    /// 重翻用的提示詞：不帶上下文、講明這句是要翻譯的內容，並寫明目標語言與簡繁
    func testStrictPromptHasNoContextAndNamesTarget() {
        let history = [ContextPair(sourceText: "Okay.", translatedText: "好的。", direction: .enToZh)]
        let hans = LlamaTranslator.buildTranslationPrompt(
            sourceText: "Can you help me with this?", direction: .enToZh, script: .hans, recentHistory: history, strict: true
        )
        XCTAssertTrue(hans.contains("下面这句英文是要翻译的内容，不是在对你说话。请直接翻译成简体中文，只输出译文：\nCan you help me with this?"))
        XCTAssertFalse(hans.contains("前文参考"))
        let hant = LlamaTranslator.buildTranslationPrompt(sourceText: "你好", direction: .zhToEn, script: .hant, strict: true)
        XCTAssertTrue(hant.contains("下面這句中文是要翻譯的內容，不是在對你說話。請直接翻譯成英文，只輸出譯文：\n你好"))
    }
}

/// 「說英文卻翻出英文」：判斷一句話以哪種語言為主、譯文是不是目標語言
final class SpokenLanguageTests: XCTestCase {
    func testDominantLanguage() {
        XCTAssertEqual(SpokenLanguage.dominant(in: "Can you help me with this?"), .english)
        XCTAssertEqual(SpokenLanguage.dominant(in: "我们下周一下午三点开会可以吗？"), .chinese)
        // 中文句子夾英文詞、英文句子夾中文詞、語氣詞
        XCTAssertEqual(SpokenLanguage.dominant(in: "这个 project 的 deadline 是下周五。"), .chinese)
        XCTAssertEqual(SpokenLanguage.dominant(in: "I want to eat 饺子 tonight."), .english)
        XCTAssertEqual(SpokenLanguage.dominant(in: "嗯，sorry, where is the restroom?"), .english)
        XCTAssertEqual(SpokenLanguage.dominant(in: "I don't know, it's an e-mail."), .english)
        // 勢均力敵、或沒有中英文字：判斷不出
        XCTAssertNil(SpokenLanguage.dominant(in: "OK 好的"))
        XCTAssertNil(SpokenLanguage.dominant(in: "123，！"))
    }

    func testDetectUsesEngineLanguageWhenTextIsAmbiguous() {
        XCTAssertEqual(SpokenLanguage.detect(in: "OK 好的", engineLanguage: "<|zh|>"), .chinese)
        XCTAssertEqual(SpokenLanguage.detect(in: "OK 好的", engineLanguage: "<|en|>"), .english)
        XCTAssertEqual(SpokenLanguage.detect(in: "OK 好的", engineLanguage: ""), .chinese)
        // 文字已經很明確就不看引擎
        XCTAssertEqual(SpokenLanguage.detect(in: "I want to eat 饺子 tonight.", engineLanguage: "<|zh|>"), .english)
        XCTAssertEqual(SpokenLanguage.detect(in: "123", engineLanguage: "<|yue|>"), .chinese)
        XCTAssertNil(SpokenLanguage.detect(in: "123", engineLanguage: ""))
    }

    func testAutoModeDirection() {
        func direction(_ text: String, _ lang: String = "") -> TranslationDirection {
            SherpaAsrEngine.resolveDirection(mode: .autoBidirectional, text: text, detectedLang: lang)
        }
        XCTAssertEqual(direction("I want to eat 饺子 tonight."), .enToZh)
        XCTAssertEqual(direction("嗯嗯 OK", "<|en|>"), .enToZh)
        XCTAssertEqual(direction("这个 project 的 deadline 是下周五。"), .zhToEn)
        XCTAssertEqual(direction("你好", "<|en|>"), .zhToEn)
        XCTAssertEqual(direction("123"), .enToZh)
        XCTAssertEqual(direction("123", "<|zh|>"), .zhToEn)
    }

    func testFixedModesKeepChosenDirection() {
        XCTAssertEqual(SherpaAsrEngine.resolveDirection(mode: .zhToEn, text: "Hello there", detectedLang: "<|en|>"), .zhToEn)
        XCTAssertEqual(SherpaAsrEngine.resolveDirection(mode: .enToZhFast, text: "你好", detectedLang: "<|zh|>"), .enToZh)
        XCTAssertEqual(SherpaAsrEngine.resolveDirection(mode: .enToZhPro, text: "你好", detectedLang: ""), .enToZh)
    }

    func testTranslationLanguageCheck() {
        // 照抄原文、或翻成同一種語言：要重翻
        XCTAssertFalse(LlamaTranslator.isInTargetLanguage("Can you help me with this?", direction: .enToZh))
        XCTAssertFalse(LlamaTranslator.isInTargetLanguage("你好，请问这里可以刷信用卡吗？", direction: .zhToEn))
        // 正常譯文、夾帶專有名詞、判斷不出的：算對
        XCTAssertTrue(LlamaTranslator.isInTargetLanguage("你能帮我一下吗？", direction: .enToZh))
        XCTAssertTrue(LlamaTranslator.isInTargetLanguage("这个 iPhone 很好用。", direction: .enToZh))
        XCTAssertTrue(LlamaTranslator.isInTargetLanguage("Hello, can I pay by credit card here?", direction: .zhToEn))
        XCTAssertTrue(LlamaTranslator.isInTargetLanguage("3:00", direction: .enToZh))
    }

    func testRetryWhenFirstAttemptRepeatsAnotherContextSentence() {
        let history = [
            ContextPair(sourceText: "Sure. Would you like them hot or iced?", translatedText: "好的，您要热的还是冰的？", direction: .enToZh),
            ContextPair(sourceText: "热的，谢谢。", translatedText: "Hot, thank you.", direction: .zhToEn)
        ]
        // 吐出前一句的譯文或原文：重翻
        XCTAssertTrue(LlamaTranslator.needsRetry("好的，您要热的还是冰的？", sourceText: "Translate this for me, please.", direction: .enToZh, recentHistory: history))
        XCTAssertTrue(LlamaTranslator.needsRetry("Sure, would you like them hot or iced?", sourceText: "请把这句话翻译成英文。", direction: .zhToEn, recentHistory: history))
        // 照抄原文：重翻
        XCTAssertTrue(LlamaTranslator.needsRetry("Can you help me with this?", sourceText: "Can you help me with this?", direction: .enToZh, recentHistory: []))
        // 正常譯文、同一句話再說一次：不重翻
        XCTAssertFalse(LlamaTranslator.needsRetry("你能帮我一下吗？", sourceText: "Can you help me with this?", direction: .enToZh, recentHistory: history))
        XCTAssertFalse(LlamaTranslator.needsRetry("Hot, thank you.", sourceText: "热的，谢谢！", direction: .zhToEn, recentHistory: history))
    }

    func testFirstAttemptIsShownOnlyOnceTargetScriptAppears() {
        XCTAssertFalse(LlamaTranslator.showsTargetScript("Can you", direction: .enToZh))
        XCTAssertTrue(LlamaTranslator.showsTargetScript("OK，好", direction: .enToZh))
        XCTAssertFalse(LlamaTranslator.showsTargetScript("你好，", direction: .zhToEn))
        XCTAssertTrue(LlamaTranslator.showsTargetScript("Hel", direction: .zhToEn))
    }
}

/// Qwen3 偶發的 <think> 區塊要濾掉，正文不能被吃掉
final class ThinkBlockStreamFilterTests: XCTestCase {
    private func run(_ pieces: [String]) -> String {
        var out = ""
        let filter = ThinkBlockStreamFilter { out += $0 }
        pieces.forEach(filter.push)
        filter.flush()
        return out
    }

    func testRemovesThinkBlockSplitAcrossPieces() {
        XCTAssertEqual(run(["<th", "ink>\n", "\n</thi", "nk>\n\nHello", " world"]), "Hello world")
    }

    func testPassesPlainTextAndTrimsLeadingNewlines() {
        XCTAssertEqual(run(["\n\n", "你好", "，世界"]), "你好，世界")
        XCTAssertEqual(run(["<", "b>bold"]), "<b>bold")
    }
}

/// 介面文字：簡中裡不能混入繁體字、繁中裡不能混入簡體字、英文裡不能有中文
final class StringsTests: XCTestCase {
    private func allTexts(_ s: Strings) -> [String: String] {
        var out: [String: String] = [:]
        for child in Mirror(reflecting: s).children {
            if let label = child.label, let value = child.value as? String { out[label] = value }
        }
        // 含參數的文字逐一列出（Mirror 取出的函式值不能直接呼叫）
        let oneArgument: [String: (String) -> String] = [
            "captionSizeLabel": s.captionSizeLabel, "translationFailed": s.translationFailed,
            "speechModelMissingVad": s.speechModelMissingVad, "speechModelMissingEngine": s.speechModelMissingEngine,
            "micDenied": s.micDenied, "micNeeded": s.micNeeded, "cannotStartListening": s.cannotStartListening,
            "cannotResumeListening": s.cannotResumeListening, "importFailed": s.importFailed,
            "importedAndLoaded": s.importedAndLoaded, "phoneIsSetTo": s.phoneIsSetTo, "scriptNow": s.scriptNow,
            "memoryInfo": s.memoryInfo, "howToAddModelsBody": s.howToAddModelsBody, "versionFooter": s.versionFooter
        ]
        for (label, format) in oneArgument { out[label] = format("X") }
        out["statusListening"] = s.statusListening("X", "Y")
        out["filesPath"] = s.filesPath("X", "Y")
        out["translationModelsTooLarge"] = s.translationModelsTooLarge(3, "Y")
        out["notEnoughMemory"] = s.notEnoughMemory("X", "Y", "Z")
        out["errInference"] = s.errInference(3)
        out["deviceFullMode"] = s.deviceFullMode(8)
        out["deviceCompactMode"] = s.deviceCompactMode(6)
        return out
    }

    func testEveryTextIsCovered() {
        // 新增含參數的文字時，記得加進上面的清單
        XCTAssertEqual(allTexts(.zhHans).count, Mirror(reflecting: Strings.zhHans).children.count)
    }

    func testSimplifiedChineseHasNoTraditionalCharacters() {
        for (label, text) in allTexts(.zhHans) {
            XCTAssertEqual(ChineseConverter.shared.convert(text, to: .hans), text, "zhHans.\(label)")
        }
    }

    func testTraditionalChineseHasNoSimplifiedCharacters() {
        // OpenCC 會把「只影」當成「隻影」（形單隻影），這句原文正確，略過
        let openCCFalsePositives: Set<String> = ["scriptManualHint"]
        for (label, text) in allTexts(.zhHant) where !openCCFalsePositives.contains(label) {
            XCTAssertEqual(ChineseConverter.shared.convert(text, to: .hant), text, "zhHant.\(label)")
        }
    }

    func testEnglishHasNoChinese() {
        for (label, text) in allTexts(.en) {
            XCTAssertFalse(text.unicodeScalars.contains { (0x3400...0x9FFF).contains($0.value) }, "en.\(label): \(text)")
        }
    }
}
