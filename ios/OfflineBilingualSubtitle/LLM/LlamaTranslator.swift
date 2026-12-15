import Foundation

struct LlamaConfig {
    let contextSize: Int32
    let batchSize: Int32
    let threads: Int32
    let gpuLayers: Int32
    let maxTokens: Int32
    let temperature: Float
    let topP: Float
    let topK: Int32
    let repeatPenalty: Float

    static func adaptiveDefault() -> LlamaConfig {
        let profile = DeviceMemoryProfile.current
        return LlamaConfig(
            contextSize: profile.contextSize,
            batchSize: profile.batchSize,
            threads: profile.cpuThreads,
            gpuLayers: profile.gpuLayers,
            maxTokens: 128,
            temperature: 0.0,
            topP: 0.8,
            topK: 20,
            repeatPenalty: 1.08
        )
    }
}

/// 第二階段本地 LLM 翻譯引擎（llama.cpp + Apple Metal GPU 加速）
/// 所有模型載入與推論嚴格在獨立序列佇列 `LLMThread` 循序執行，避免搶佔 ASR 執行緒。
final class LlamaTranslator {

    static let maxContextPairs = 2

    /// 提示詞依「譯文」用字分成簡體、繁體兩套：模型照提示詞的寫法輸出，簡體使用者才不會拿到繁體譯文
    struct PromptText {
        let systemEnToZh: String
        let systemZhToEn: String
        let contextHeader: String
        let englishLabel: String
        let chineseLabel: String
        let translateEnglish: String
        let translateChinese: String

        static func `for`(_ script: ChineseScript) -> PromptText {
            script == .hans ? .hans : .hant
        }

        static let hant = PromptText(
            systemEnToZh: "你是專業即時口譯員。請將英文口語直接翻譯成自然流暢的台灣繁體中文。" +
                "只輸出翻譯結果，絕對不要加任何解釋、引號或標點以外的符號。/no_think",
            systemZhToEn: "你是專業即時口譯員。請將中文口語直接翻譯成自然道地的英文。" +
                "只輸出英文翻譯結果，絕對不要加任何解釋、引號或標點以外的符號。/no_think",
            contextHeader: "前文參考：",
            englishLabel: "英文：",
            chineseLabel: "中文：",
            translateEnglish: "請翻譯這句英文：",
            translateChinese: "請翻譯這句中文："
        )

        static let hans = PromptText(
            systemEnToZh: "你是专业即时口译员。请将英文口语直接翻译成自然流畅的简体中文。" +
                "只输出翻译结果，绝对不要加任何解释、引号或标点以外的符号。/no_think",
            systemZhToEn: "你是专业即时口译员。请将中文口语直接翻译成自然地道的英文。" +
                "只输出英文翻译结果，绝对不要加任何解释、引号或标点以外的符号。/no_think",
            contextHeader: "前文参考：",
            englishLabel: "英文：",
            chineseLabel: "中文：",
            translateEnglish: "请翻译这句英文：",
            translateChinese: "请翻译这句中文："
        )
    }

    private let llmQueue = DispatchQueue(label: "com.bilingual.subtitle.LLMThread", qos: .userInitiated)
    private let bridge = LlamaBridge()
    private var activeConfig: LlamaConfig = .adaptiveDefault()
    private var isQwen3Model: Bool = true

    var isModelLoaded: Bool {
        bridge.isLoaded
    }

    /// recentHistory 的中文須已轉成 script 的寫法，提示詞前後才一致
    static func buildTranslationPrompt(
        sourceText: String,
        direction: TranslationDirection,
        script: ChineseScript,
        recentHistory: [ContextPair] = [],
        prefillEmptyThink: Bool = true
    ) -> String {
        let text = PromptText.for(script)
        let cleanedCurrent = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        let validHistory = recentHistory
            .filter { !$0.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                      !$0.translatedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .suffix(maxContextPairs)

        let systemPrompt: String = switch direction {
        case .enToZh: text.systemEnToZh
        case .zhToEn: text.systemZhToEn
        }

        var userContent = ""
        if !validHistory.isEmpty {
            userContent += "\(text.contextHeader)\n"
            for (index, pair) in validHistory.enumerated() {
                if index > 0 { userContent += "\n" }
                let source = pair.sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
                let translated = pair.translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
                switch pair.direction {
                case .enToZh:
                    userContent += "\(text.englishLabel)\(source)\n\(text.chineseLabel)\(translated)"
                case .zhToEn:
                    userContent += "\(text.chineseLabel)\(source)\n\(text.englishLabel)\(translated)"
                }
            }
            userContent += "\n\n"
        }

        switch direction {
        case .enToZh:
            userContent += "\(text.translateEnglish)\n\(cleanedCurrent)"
        case .zhToEn:
            userContent += "\(text.translateChinese)\n\(cleanedCurrent)"
        }
        if prefillEmptyThink {
            userContent += " /no_think"
        }

        let assistantPrefix = prefillEmptyThink ? "<think>\n\n</think>\n\n" : ""
        return "<|im_start|>system\n\(systemPrompt)<|im_end|>\n" +
            "<|im_start|>user\n\(userContent)<|im_end|>\n" +
            "<|im_start|>assistant\n\(assistantPrefix)"
    }

    func loadModel(at url: URL, config: LlamaConfig = .adaptiveDefault()) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            llmQueue.async {
                do {
                    try self.bridge.loadModel(
                        atPath: url.path,
                        contextSize: config.contextSize,
                        batchSize: config.batchSize,
                        threads: config.threads,
                        nGpuLayers: config.gpuLayers
                    )
                    self.activeConfig = config
                    self.isQwen3Model = url.lastPathComponent.localizedCaseInsensitiveContains("qwen3")
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func translateStreaming(
        sourceText: String,
        direction: TranslationDirection,
        script: ChineseScript,
        recentHistory: [ContextPair],
        onToken: @escaping (_ delta: String, _ accumulated: String) -> Void
    ) async throws -> String {
        let cleaned = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty { return "" }

        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
            llmQueue.async {
                guard self.bridge.isLoaded else {
                    continuation.resume(throwing: NSError(
                        domain: "LlamaTranslator",
                        code: -1,
                        userInfo: [NSLocalizedDescriptionKey: "LLM 模型尚未載入"]
                    ))
                    return
                }

                let prompt = Self.buildTranslationPrompt(
                    sourceText: cleaned,
                    direction: direction,
                    script: script,
                    recentHistory: recentHistory,
                    prefillEmptyThink: self.isQwen3Model
                )
                let cfg = self.activeConfig
                var accumulated = ""

                let filter = ThinkBlockStreamFilter { cleanDelta in
                    if !cleanDelta.isEmpty {
                        accumulated += cleanDelta
                        onToken(cleanDelta, accumulated)
                    }
                }

                let status = self.bridge.generateStream(
                    withPrompt: prompt,
                    maxTokens: cfg.maxTokens,
                    temperature: cfg.temperature,
                    topP: cfg.topP,
                    topK: cfg.topK,
                    repeatPenalty: cfg.repeatPenalty
                ) { piece in
                    filter.push(piece)
                }

                filter.flush()

                switch status {
                case .OK:
                    continuation.resume(returning: accumulated.trimmingCharacters(in: .whitespacesAndNewlines))
                case .cancelled:
                    continuation.resume(throwing: CancellationError())
                default:
                    continuation.resume(throwing: NSError(
                        domain: "LlamaTranslator",
                        code: Int(status.rawValue),
                        userInfo: [NSLocalizedDescriptionKey: "llama.cpp 翻譯推論失敗 (code=\(status.rawValue))"]
                    ))
                }
            }
        }
    }

    func cancelCurrentTranslation() {
        bridge.cancelCurrentGeneration()
    }

    func releaseModel() {
        bridge.cancelCurrentGeneration()
        llmQueue.async {
            self.bridge.releaseModel()
        }
    }
}

/// 零延遲過濾器：濾除 Qwen3 量化模型偶發的開頭 `<think>\n\n</think>\n\n` 與前置空行
final class ThinkBlockStreamFilter {
    private enum State {
        case checkingPrefix
        case insideThink
        case passthrough
    }

    private static let openTag = "<think>"
    private static let closeTag = "</think>"

    private var state: State = .checkingPrefix
    private var pending = ""
    private let onEmit: (String) -> Void

    init(onEmit: @escaping (String) -> Void) {
        self.onEmit = onEmit
    }

    func push(_ chunk: String) {
        guard !chunk.isEmpty else { return }
        switch state {
        case .passthrough:
            onEmit(chunk)
        case .checkingPrefix:
            handleCheckingPrefix(chunk)
        case .insideThink:
            handleInsideThink(chunk)
        }
    }

    func flush() {
        if state == .checkingPrefix && !pending.isEmpty {
            let trimmed = trimLeadingWhitespace(pending)
            pending = ""
            state = .passthrough
            if !trimmed.isEmpty {
                onEmit(trimmed)
            }
        }
    }

    private func handleCheckingPrefix(_ chunk: String) {
        pending += chunk
        let trimmed = trimLeadingWhitespace(pending)
        if trimmed.isEmpty {
            pending = ""
            return
        }
        pending = trimmed

        if trimmed.hasPrefix(Self.openTag) {
            let afterOpen = String(trimmed.dropFirst(Self.openTag.count))
            pending = ""
            state = .insideThink
            if !afterOpen.isEmpty {
                handleInsideThink(afterOpen)
            }
        } else if Self.openTag.hasPrefix(trimmed) {
            // 等待收齊 "<think>"
        } else {
            let out = pending
            pending = ""
            state = .passthrough
            onEmit(out)
        }
    }

    private func handleInsideThink(_ chunk: String) {
        pending += chunk
        if let range = pending.range(of: Self.closeTag) {
            let afterClose = trimLeadingWhitespace(String(pending[range.upperBound...]))
            pending = ""
            state = .passthrough
            if !afterClose.isEmpty {
                onEmit(afterClose)
            }
        }
    }

    private func trimLeadingWhitespace(_ str: String) -> String {
        var idx = str.startIndex
        while idx < str.endIndex && (str[idx] == "\r" || str[idx] == "\n" || str[idx] == " ") {
            idx = str.index(after: idx)
        }
        return String(str[idx...])
    }
}
