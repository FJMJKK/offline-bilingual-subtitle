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

    private static let systemPromptEnToZh =
        "你是專業即時口譯員。請將英文口語直接翻譯成自然流暢的台灣繁體中文。" +
        "只輸出翻譯結果，絕對不要加任何解釋、引號或標點以外的符號。/no_think"

    private static let systemPromptZhToEn =
        "你是專業即時口譯員。請將中文口語直接翻譯成自然道地的英文。" +
        "只輸出英文翻譯結果，絕對不要加任何解釋、引號或標點以外的符號。/no_think"

    private let llmQueue = DispatchQueue(label: "com.bilingual.subtitle.LLMThread", qos: .userInitiated)
    private let bridge = LlamaBridge()
    private var activeConfig: LlamaConfig = .adaptiveDefault()
    private var isQwen3Model: Bool = true

    var isModelLoaded: Bool {
        bridge.isLoaded
    }

    static func buildTranslationPrompt(
        sourceText: String,
        direction: TranslationDirection,
        recentHistory: [ContextPair] = [],
        prefillEmptyThink: Bool = true
    ) -> String {
        let cleanedCurrent = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        let validHistory = recentHistory
            .filter { !$0.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                      !$0.translatedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .suffix(maxContextPairs)

        let systemPrompt: String = switch direction {
        case .enToZh: systemPromptEnToZh
        case .zhToEn: systemPromptZhToEn
        }

        var userContent = ""
        if !validHistory.isEmpty {
            userContent += "前文參考：\n"
            for (index, pair) in validHistory.enumerated() {
                if index > 0 { userContent += "\n" }
                switch pair.direction {
                case .enToZh:
                    userContent += "英文：\(pair.sourceText.trimmingCharacters(in: .whitespacesAndNewlines))\n"
                    userContent += "中文：\(pair.translatedText.trimmingCharacters(in: .whitespacesAndNewlines))"
                case .zhToEn:
                    userContent += "中文：\(pair.sourceText.trimmingCharacters(in: .whitespacesAndNewlines))\n"
                    userContent += "英文：\(pair.translatedText.trimmingCharacters(in: .whitespacesAndNewlines))"
                }
            }
            userContent += "\n\n"
        }

        switch direction {
        case .enToZh:
            userContent += "請翻譯這句英文：\n\(cleanedCurrent)"
        case .zhToEn:
            userContent += "請翻譯這句中文：\n\(cleanedCurrent)"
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
