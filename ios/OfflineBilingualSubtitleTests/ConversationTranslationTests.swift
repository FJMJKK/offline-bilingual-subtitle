import XCTest
@testable import OfflineBilingualSubtitle

/// 真模型整合測試：一段中英交替的對話（含中國口音英文、很短的英文、語氣詞），
/// 逐句走「SenseVoice 自動辨識 → 判斷方向 → Qwen3 翻譯（帶前兩句上下文，和 App 相同）」，
/// 確認每句都翻成另一種語言：英文句的譯文要是中文，中文句的譯文要是英文。
/// 需要 App 容器裡的模型，以及 scripts/test_simulator.sh 產生的 conv-NN-zh.wav / conv-NN-en.wav；缺了就略過。
final class ConversationTranslationTests: XCTestCase {
    private struct Row {
        let clip: String
        let expected: TranslationDirection
        let result: AsrFinalResult
        let translation: String
    }

    func testEverySentenceIsTranslatedIntoTheOtherLanguage() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["OBS_TEST_AUDIO_DIR"], !dir.isEmpty else {
            throw XCTSkip("沒有 OBS_TEST_AUDIO_DIR（請用 scripts/test_simulator.sh 執行）")
        }
        let clips = try FileManager.default.contentsOfDirectory(atPath: dir)
            .filter { $0.hasPrefix("conv-") && $0.hasSuffix(".wav") }
            .sorted()
        guard !clips.isEmpty else { throw XCTSkip("沒有 conv-*.wav 對話音檔") }

        let storage = ModelStorageManager.shared
        let asrModels = storage.scanAsrModels()
        guard asrModels.hasSenseVoice, let llmURL = storage.scanLlmModels().first else {
            throw XCTSkip("App 容器裡沒有 SenseVoice 或翻譯模型")
        }

        let asr = SherpaAsrEngine()
        try await asr.initialize(bundle: asrModels, mode: .autoBidirectional)
        let translator = LlamaTranslator()
        try await translator.loadModel(at: llmURL)
        defer {
            asr.releaseAll()
            translator.releaseModel()
        }

        let script = ChineseScript.hans
        let converter = ChineseConverter.shared
        var history: [ContextPair] = []
        var rows: [Row] = []

        for clip in clips {
            let expected: TranslationDirection = clip.contains("-zh") ? .zhToEn : .enToZh
            let samples = try FileAudioInput.loadMono16k(URL(fileURLWithPath: dir).appendingPathComponent(clip))
            let results = await recognize(asr, samples)
            XCTAssertFalse(results.isEmpty, "\(clip)：沒有辨識出文字")

            for result in results {
                // 和 SubtitleViewModel 相同：上下文與原文先轉成目前的簡繁再翻譯；譯文語言對了才加入上下文（最多兩句）
                let context = history.map {
                    ContextPair(sourceText: converter.convert($0.sourceText, to: script),
                                translatedText: converter.convert($0.translatedText, to: script),
                                direction: $0.direction)
                }
                let translation = try await translator.translateStreaming(
                    sourceText: converter.convert(result.text, to: script),
                    direction: result.direction,
                    script: script,
                    recentHistory: context
                ) { _, _ in }
                rows.append(Row(clip: clip, expected: expected, result: result, translation: translation))
                if !translation.isEmpty && LlamaTranslator.isInTargetLanguage(translation, direction: result.direction) {
                    history.append(ContextPair(sourceText: result.text, translatedText: translation, direction: result.direction))
                    history = Array(history.suffix(LlamaTranslator.maxContextPairs))
                }
            }
        }

        var problems: [String] = []
        for row in rows {
            let line = "[conv] \(row.clip) 判斷=\(row.result.direction.rawValue) 原文=\(row.result.text) → 譯文=\(row.translation)"
            print(line)
            if row.result.direction != row.expected {
                problems.append("方向判斷錯（應為 \(row.expected.rawValue)）：\(line)")
            }
            let translationIsChinese = Self.hanCount(row.translation) > 0
            switch row.expected {
            case .enToZh where !translationIsChinese:
                problems.append("英文句的譯文不是中文：\(line)")
            case .zhToEn where translationIsChinese:
                problems.append("中文句的譯文不是英文：\(line)")
            default:
                break
            }
        }
        XCTAssertTrue(problems.isEmpty, "\n" + problems.joined(separator: "\n"))
    }

    /// 小模型最容易照抄回來的英文：像在問 AI 的問句、很短的回應、辨識不完整的片段。
    /// 修正前這些句子（帶前文）會被原樣輸出成英文，或吐出前一句的譯文；現在每句都要翻成這句的中文
    func testEchoProneEnglishIsTranslatedIntoChinese() async throws {
        guard let llmURL = ModelStorageManager.shared.scanLlmModels().first else {
            throw XCTSkip("App 容器裡沒有翻譯模型")
        }
        let translator = LlamaTranslator()
        try await translator.loadModel(at: llmURL)
        defer { translator.releaseModel() }

        let context = [
            ContextPair(sourceText: "Sure. Would you like them hot or iced?", translatedText: "好的，您要热的还是冰的？", direction: .enToZh),
            ContextPair(sourceText: "热的，谢谢。", translatedText: "Hot, thank you.", direction: .zhToEn)
        ]
        let sentences = [
            "Can you help me with this?", "Could you repeat that?", "Translate this for me, please.",
            "Okay.", "Hello?", "Where is.", "And then.", ", please. And can I get."
        ]
        var problems: [String] = []
        for sentence in sentences {
            let translation = try await translator.translateStreaming(
                sourceText: sentence, direction: .enToZh, script: .hans, recentHistory: context
            ) { _, _ in }
            print("[echo] \(sentence) → \(translation)")
            // 不能是英文，也不能是前文別句的譯文（Translate this for me 曾被翻成前一句「好的，您要热的还是冰的？」）
            if Self.hanCount(translation) == 0 || context.contains(where: { $0.translatedText == translation }) {
                problems.append("\(sentence) → \(translation)")
            }
        }
        XCTAssertTrue(problems.isEmpty, "英文沒翻成這句的中文：\n" + problems.joined(separator: "\n"))
    }

    // MARK: - 工具

    private final class ResultBox: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [AsrFinalResult] = []
        func append(_ item: AsrFinalResult) { lock.lock(); items.append(item); lock.unlock() }
        var all: [AsrFinalResult] { lock.lock(); defer { lock.unlock() }; return items }
    }

    /// 像麥克風一樣逐塊送入（前後補靜音），收集所有定稿句
    private func recognize(_ asr: SherpaAsrEngine, _ samples: [Float]) async -> [AsrFinalResult] {
        let box = ResultBox()
        let audio = [Float](repeating: 0, count: 9_600) + samples + [Float](repeating: 0, count: 16_000)
        var start = 0
        while start < audio.count {
            let end = min(start + 1_024, audio.count)
            asr.enqueueAudioChunk(Array(audio[start..<end]),
                                  onSpeechStateChanged: { _ in },
                                  onDraftUpdated: { _ in },
                                  onSentenceFinalized: { box.append($0) })
            start = end
        }
        await asr.flushRemaining(onDraftCleared: {}, onSentenceFinalized: { box.append($0) })
        return box.all
    }

    private static func hanCount(_ text: String) -> Int {
        text.unicodeScalars.filter { (0x4E00...0x9FFF).contains($0.value) || (0x3400...0x4DBF).contains($0.value) }.count
    }
}
