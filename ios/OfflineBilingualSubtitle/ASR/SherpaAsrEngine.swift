import Foundation

struct AsrFinalResult {
    let text: String
    let direction: TranslationDirection
}

/// 第一階段 ASR 引擎（Sherpa-ONNX Silero VAD + 雙模型切換 Moonshine-Medium-EN / SenseVoice-Small）
/// 執行於獨立高優先權序列佇列，每 0.2 秒刷新即時草稿、0.45 秒無聲停頓定稿輸出。
final class SherpaAsrEngine {

    private static let sampleRate: Int32 = 16000
    private static let draftIntervalSec: TimeInterval = 0.20
    private static let minDraftSamples = Int(16000 * 0.35)
    private static let minDecodeSamples = Int(16000 * 0.15)
    private static let preRollCapacity = Int(16000 * 0.25)
    private static let maxDraftSamples = 16000 * 16
    private static let silenceAbortDraftSec: TimeInterval = 0.65

    private let asrQueue = DispatchQueue(label: "com.bilingual.subtitle.asr", qos: .userInitiated)
    private let bridge = SherpaBridge()

    private var currentMode: TranslationMode = .enToZhPro
    private var preRollBuffer: [Float] = []
    private var activeSpeechBuffer: [Float] = []

    private var inSpeech = false
    private var silenceStartTime: TimeInterval = 0
    private var lastDraftDecodeTime: TimeInterval = 0
    private var lastDraftSampleCount = 0
    private var lastDraftText = ""

    private var pendingChunksLock = NSLock()
    private var pendingChunks: [[Float]] = []
    private var drainScheduled = false

    private(set) var isInitialized = false

    func initialize(bundle: AsrModelBundle, mode: TranslationMode) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            asrQueue.async {
                do {
                    guard let vadURL = bundle.sileroVad else {
                        throw NSError(
                            domain: "SherpaAsrEngine",
                            code: -1,
                            userInfo: [NSLocalizedDescriptionKey: "找不到 asr/silero_vad.onnx，請將模型放進「檔案」App 的 asr/ 資料夾"]
                        )
                    }

                    try self.bridge.configureVad(
                        withModelPath: vadURL.path,
                        threshold: 0.35,
                        minSilenceDuration: 0.45,
                        minSpeechDuration: 0.20,
                        maxSpeechDuration: 15.0
                    )

                    let threads = DeviceMemoryProfile.current.cpuThreads
                    switch mode.backend {
                    case .moonshineEn:
                        guard let ms = bundle.moonshine else {
                            throw NSError(
                                domain: "SherpaAsrEngine",
                                code: -2,
                                userInfo: [NSLocalizedDescriptionKey: "找不到 asr/moonshine/ 模型檔案"]
                            )
                        }
                        try self.bridge.configureMoonshine(
                            withPreprocessor: ms.preprocessor.path,
                            encoder: ms.encoder.path,
                            uncachedDecoder: ms.uncachedDecoder.path,
                            cachedDecoder: ms.cachedDecoder.path,
                            tokens: ms.tokens.path,
                            threads: threads
                        )

                    case .senseVoice:
                        guard let sv = bundle.senseVoice else {
                            throw NSError(
                                domain: "SherpaAsrEngine",
                                code: -3,
                                userInfo: [NSLocalizedDescriptionKey: "找不到 asr/sensevoice/ (model.int8.onnx 與 tokens.txt)"]
                            )
                        }
                        try self.bridge.configureSenseVoice(
                            withModel: sv.model.path,
                            tokens: sv.tokens.path,
                            language: mode.senseVoiceLanguage,
                            threads: threads
                        )
                    }

                    self.currentMode = mode
                    self.resetStateInternal()
                    self.isInitialized = true
                    continuation.resume()
                } catch {
                    self.isInitialized = false
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// 供 AVAudioEngine 即時回調呼叫（非阻塞排入批次緩衝，避免阻塞錄音執行緒）
    func enqueueAudioChunk(
        _ chunk: [Float],
        onSpeechStateChanged: @escaping (Bool) -> Void,
        onDraftUpdated: @escaping (String) -> Void,
        onSentenceFinalized: @escaping (AsrFinalResult) -> Void
    ) {
        pendingChunksLock.lock()
        pendingChunks.append(chunk)
        let shouldSchedule = !drainScheduled
        if shouldSchedule {
            drainScheduled = true
        }
        pendingChunksLock.unlock()

        if shouldSchedule {
            asrQueue.async { [weak self] in
                self?.drainAndProcess(
                    onSpeechStateChanged: onSpeechStateChanged,
                    onDraftUpdated: onDraftUpdated,
                    onSentenceFinalized: onSentenceFinalized
                )
            }
        }
    }

    func flushRemaining(
        onDraftCleared: @escaping () -> Void,
        onSentenceFinalized: @escaping (AsrFinalResult) -> Void
    ) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            asrQueue.async {
                self.bridge.vadFlush()
                var emittedFinal = false

                while !self.bridge.vadIsEmpty() {
                    if let segData = self.bridge.vadPopSegmentFloatData(),
                       let decoded = self.decodeFloatData(segData) {
                        emittedFinal = true
                        onSentenceFinalized(decoded)
                    }
                }

                if !emittedFinal && self.activeSpeechBuffer.count >= Self.minDraftSamples {
                    if let decoded = self.decodeSamples(self.activeSpeechBuffer) {
                        onSentenceFinalized(decoded)
                    }
                }

                self.bridge.vadReset()
                self.resetStateInternal()
                onDraftCleared()
                continuation.resume()
            }
        }
    }

    func resetSession() {
        pendingChunksLock.lock()
        pendingChunks.removeAll()
        pendingChunksLock.unlock()

        asrQueue.async {
            self.bridge.vadReset()
            self.resetStateInternal()
        }
    }

    func releaseAll() {
        asrQueue.async {
            self.isInitialized = false
            self.bridge.releaseAll()
            self.resetStateInternal()
        }
    }

    private func drainAndProcess(
        onSpeechStateChanged: @escaping (Bool) -> Void,
        onDraftUpdated: @escaping (String) -> Void,
        onSentenceFinalized: @escaping (AsrFinalResult) -> Void
    ) {
        while true {
            pendingChunksLock.lock()
            let batch = pendingChunks
            pendingChunks.removeAll(keepingCapacity: true)
            if batch.isEmpty {
                drainScheduled = false
                pendingChunksLock.unlock()
                return
            }
            pendingChunksLock.unlock()

            processBatch(
                batch,
                onSpeechStateChanged: onSpeechStateChanged,
                onDraftUpdated: onDraftUpdated,
                onSentenceFinalized: onSentenceFinalized
            )
        }
    }

    private func processBatch(
        _ chunks: [[Float]],
        onSpeechStateChanged: @escaping (Bool) -> Void,
        onDraftUpdated: @escaping (String) -> Void,
        onSentenceFinalized: @escaping (AsrFinalResult) -> Void
    ) {
        guard isInitialized else { return }

        let now = ProcessInfo.processInfo.systemUptime
        var latestSpeechDetected = inSpeech

        for chunk in chunks where !chunk.isEmpty {
            chunk.withUnsafeBufferPointer { ptr in
                if let base = ptr.baseAddress {
                    bridge.vadAcceptWaveform(base, count: Int32(chunk.count))
                }
            }
            let speechDetected = bridge.vadIsSpeechDetected()
            latestSpeechDetected = speechDetected

            if speechDetected {
                if !inSpeech {
                    inSpeech = true
                    silenceStartTime = 0
                    activeSpeechBuffer.removeAll(keepingCapacity: true)
                    if !preRollBuffer.isEmpty {
                        activeSpeechBuffer.append(contentsOf: preRollBuffer)
                    }
                }
                silenceStartTime = 0
                if activeSpeechBuffer.count + chunk.count <= Self.maxDraftSamples {
                    activeSpeechBuffer.append(contentsOf: chunk)
                }
            } else {
                if inSpeech {
                    if activeSpeechBuffer.count + chunk.count <= Self.maxDraftSamples {
                        activeSpeechBuffer.append(contentsOf: chunk)
                    }
                    if silenceStartTime == 0 {
                        silenceStartTime = now
                    }
                } else {
                    appendPreRoll(chunk)
                }
            }
        }

        onSpeechStateChanged(latestSpeechDetected)

        // 1. 優先處理所有已偵測到 0.45 秒無聲停頓的定稿語音段
        var emittedFinal = false
        while !bridge.vadIsEmpty() {
            if let segData = bridge.vadPopSegmentFloatData() {
                let decoded = decodeFloatData(segData)
                clearDraftStateInternal()
                onSpeechStateChanged(false)
                emittedFinal = true

                if let decoded {
                    onSentenceFinalized(decoded)
                } else {
                    onDraftUpdated("")
                }
            }
        }

        if emittedFinal { return }

        if inSpeech && silenceStartTime > 0 && (now - silenceStartTime) >= Self.silenceAbortDraftSec {
            clearDraftStateInternal()
            onDraftUpdated("")
            return
        }

        // 2. 每 0.2 秒刷新即時草稿
        if inSpeech &&
            activeSpeechBuffer.count >= Self.minDraftSamples &&
            activeSpeechBuffer.count > lastDraftSampleCount &&
            (now - lastDraftDecodeTime) >= Self.draftIntervalSec {
            let decoded = decodeSamples(activeSpeechBuffer)
            lastDraftDecodeTime = ProcessInfo.processInfo.systemUptime
            lastDraftSampleCount = activeSpeechBuffer.count

            let draft = decoded?.text ?? ""
            if !draft.isEmpty && draft != lastDraftText {
                lastDraftText = draft
                onDraftUpdated(draft)
            }
        }
    }

    private func decodeFloatData(_ data: Data) -> AsrFinalResult? {
        let count = data.count / MemoryLayout<Float>.size
        guard count >= Self.minDecodeSamples else { return nil }
        return data.withUnsafeBytes { rawBuf -> AsrFinalResult? in
            guard let ptr = rawBuf.bindMemory(to: Float.self).baseAddress else { return nil }
            return decodePointer(ptr, count: count)
        }
    }

    private func decodeSamples(_ samples: [Float]) -> AsrFinalResult? {
        guard samples.count >= Self.minDecodeSamples else { return nil }
        return samples.withUnsafeBufferPointer { ptr -> AsrFinalResult? in
            guard let base = ptr.baseAddress else { return nil }
            return decodePointer(base, count: samples.count)
        }
    }

    private func decodePointer(_ ptr: UnsafePointer<Float>, count: Int) -> AsrFinalResult? {
        guard let res = bridge.decodeFloatSamples(ptr, count: Int32(count), sampleRate: Self.sampleRate) else {
            return nil
        }
        let cleaned = cleanTranscript(res.text)
        guard !cleaned.isEmpty else { return nil }
        let direction = resolveDirection(mode: currentMode, text: cleaned, detectedLang: res.lang)
        return AsrFinalResult(text: cleaned, direction: direction)
    }

    private func resolveDirection(
        mode: TranslationMode,
        text: String,
        detectedLang: String
    ) -> TranslationDirection {
        switch mode {
        case .enToZhPro, .enToZhFast:
            return .enToZh
        case .zhToEn:
            return .zhToEn
        case .autoBidirectional:
            var cjkCount = 0
            var latinCount = 0
            for scalar in text.unicodeScalars {
                if scalar.value >= 0x4E00 && scalar.value <= 0x9FFF {
                    cjkCount += 1
                } else if (scalar.value >= 0x41 && scalar.value <= 0x5A) ||
                          (scalar.value >= 0x61 && scalar.value <= 0x7A) {
                    latinCount += 1
                }
            }
            if cjkCount >= 2 || (cjkCount >= 1 && cjkCount * 2 >= latinCount) {
                return .zhToEn
            }
            if latinCount > 0 {
                return .enToZh
            }
            let lowerLang = detectedLang.lowercased()
            return (lowerLang.contains("zh") || lowerLang.contains("yue")) ? .zhToEn : .enToZh
        }
    }

    private func cleanTranscript(_ raw: String) -> String {
        let withoutTags = raw.replacingOccurrences(of: "<\\|[^|]+\\|>", with: " ", options: .regularExpression)
        return withoutTags
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func appendPreRoll(_ chunk: [Float]) {
        preRollBuffer.append(contentsOf: chunk)
        if preRollBuffer.count > Self.preRollCapacity {
            preRollBuffer.removeFirst(preRollBuffer.count - Self.preRollCapacity)
        }
    }

    private func clearDraftStateInternal() {
        inSpeech = false
        silenceStartTime = 0
        lastDraftSampleCount = 0
        lastDraftText = ""
        activeSpeechBuffer.removeAll(keepingCapacity: true)
    }

    private func resetStateInternal() {
        clearDraftStateInternal()
        lastDraftDecodeTime = 0
        preRollBuffer.removeAll(keepingCapacity: true)
    }
}
