import Foundation

struct AsrFinalResult {
    let text: String
    let direction: TranslationDirection
}

/// 第一階段 ASR 引擎（Sherpa-ONNX Silero VAD + 雙模型切換 Moonshine-Medium-EN / SenseVoice-Small）
/// 執行於獨立高優先權序列佇列，每 0.2 秒刷新即時草稿、0.55 秒無聲停頓定稿輸出。
final class SherpaAsrEngine {

    /// 除錯開關（預設關閉）：設為 true 後，每個定稿片段（含 pad）會存成 WAV 至 Documents/asr_debug/，
    /// 可在「檔案」App 取出檢查是否掐頭或句首重複。
    static let debugDumpSegments = false
    private static let debugDumpMaxFiles = 200

    private static let sampleRate: Int32 = 16000
    private static let draftIntervalSec: TimeInterval = 0.20
    private static let minDraftSamples = Int(16000 * 0.35)
    private static let minDecodeSamples = Int(16000 * 0.15)
    /// 草稿用前導緩衝 0.35 秒（每塊音訊都寫入，永遠是最新音訊，不會過期）。
    /// 註：定稿不再補前導 —— Silero VAD 段落本身已往前包含句首音訊，再補會造成句首重複。
    private static let preRollCapacity = Int(16000 * 0.35)
    private static let padSilenceSamples = Int(16000 * 0.12)
    private static let maxDraftSamples = 16000 * 16

    private let asrQueue = DispatchQueue(label: "com.bilingual.subtitle.asr", qos: .userInitiated)
    private let bridge = SherpaBridge()

    private var currentMode: TranslationMode = .enToZhPro
    private var preRollBuffer: [Float] = []
    private var activeSpeechBuffer: [Float] = []
    /// 本句觸發時的前導長度（僅供 log）
    private var preRollSizeAtStart = 0
    private var debugDumpCounter = 0

    private var inSpeech = false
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
                        threshold: 0.28,
                        minSilenceDuration: 0.55,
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
                    guard let segData = self.bridge.vadPopSegmentFloatData() else { continue }
                    let padded = self.padSilence(Self.floats(from: segData))
                    NSLog("[SherpaAsrEngine] VAD flush segment: segment=%ld activeBuffer=%ld",
                          padded.count - Self.padSilenceSamples * 2, self.activeSpeechBuffer.count)
                    self.dumpSegmentIfEnabled(padded, tag: "flush")
                    let decoded = self.decodeSamples(padded) ?? self.draftFallback()
                    self.lastDraftText = ""
                    if let decoded {
                        emittedFinal = true
                        onSentenceFinalized(decoded)
                    }
                }

                if !emittedFinal && self.activeSpeechBuffer.count >= Self.minDraftSamples {
                    if let decoded = self.decodeSamples(self.padSilence(self.activeSpeechBuffer)) ?? self.draftFallback() {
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
        var emittedFinal = false

        for chunk in chunks where !chunk.isEmpty {
            chunk.withUnsafeBufferPointer { ptr in
                if let base = ptr.baseAddress {
                    bridge.vadAcceptWaveform(base, count: Int32(chunk.count))
                }
            }
            let speechDetected = bridge.vadIsSpeechDetected()
            latestSpeechDetected = speechDetected

            if speechDetected && !inSpeech {
                inSpeech = true
                activeSpeechBuffer.removeAll(keepingCapacity: true)
                // 前導僅用於草稿顯示（定稿用 Silero 段落本身，已含句首）
                preRollSizeAtStart = preRollBuffer.count
                if !preRollBuffer.isEmpty {
                    activeSpeechBuffer.append(contentsOf: preRollBuffer)
                }
            }
            if inSpeech && activeSpeechBuffer.count + chunk.count <= Self.maxDraftSamples {
                activeSpeechBuffer.append(contentsOf: chunk)
            }
            // 每塊都寫入前導環形緩衝（不論是否在說話），確保下次觸發時前導永遠是最新音訊
            appendPreRoll(chunk)

            while !bridge.vadIsEmpty() {
                if let segData = bridge.vadPopSegmentFloatData() {
                    let segSamples = Self.floats(from: segData)
                    let padded = padSilence(segSamples)
                    NSLog("[SherpaAsrEngine] VAD segment: segment=%ld preRollAtStart=%ld activeBuffer=%ld",
                          segSamples.count, preRollSizeAtStart, activeSpeechBuffer.count)
                    dumpSegmentIfEnabled(padded, tag: "seg")

                    let decoded = decodeSamples(padded) ?? draftFallback()
                    clearDraftStateInternal()
                    latestSpeechDetected = bridge.vadIsSpeechDetected()
                    emittedFinal = true

                    if let decoded {
                        onSentenceFinalized(decoded)
                    } else {
                        onDraftUpdated("")
                    }
                }
            }
        }

        onSpeechStateChanged(latestSpeechDetected)

        if emittedFinal { return }

        // 每 0.2 秒刷新即時草稿
        if inSpeech &&
            activeSpeechBuffer.count >= Self.minDraftSamples &&
            activeSpeechBuffer.count > lastDraftSampleCount &&
            (now - lastDraftDecodeTime) >= Self.draftIntervalSec {
            let decoded = decodeSamples(padSilence(activeSpeechBuffer))
            lastDraftDecodeTime = ProcessInfo.processInfo.systemUptime
            lastDraftSampleCount = activeSpeechBuffer.count

            let draft = decoded?.text ?? ""
            if !draft.isEmpty && draft != lastDraftText {
                lastDraftText = draft
                onDraftUpdated(draft)
            }
        }
    }

    private static func floats(from data: Data) -> [Float] {
        let count = data.count / MemoryLayout<Float>.size
        guard count > 0 else { return [] }
        return data.withUnsafeBytes { rawBuf -> [Float] in
            Array(rawBuf.bindMemory(to: Float.self).prefix(count))
        }
    }

    /// 防蒸發：定稿重新解碼結果為空時，若畫面上已有草稿文字，直接以草稿作為定稿，
    /// 不再呼叫 onDraftUpdated("") 讓已顯示的文字消失。
    private func draftFallback() -> AsrFinalResult? {
        let draft = lastDraftText
        guard !draft.isEmpty else { return nil }
        NSLog("[SherpaAsrEngine] Final decode empty; keeping last draft as final: %@", draft)
        return AsrFinalResult(text: draft, direction: resolveDirection(mode: currentMode, text: draft, detectedLang: ""))
    }

    /// 除錯用：將定稿片段（16kHz mono float）存成 16-bit PCM WAV 至 Documents/asr_debug/
    private func dumpSegmentIfEnabled(_ samples: [Float], tag: String) {
        guard Self.debugDumpSegments, debugDumpCounter < Self.debugDumpMaxFiles else { return }
        let fm = FileManager.default
        let dir = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("asr_debug", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)

        let formatter = DateFormatter()
        formatter.dateFormat = "HHmmss_SSS"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let url = dir.appendingPathComponent("\(formatter.string(from: Date()))_\(tag)_\(debugDumpCounter).wav")
        debugDumpCounter += 1

        var data = Data()
        func appendLE<T: FixedWidthInteger>(_ v: T) {
            withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) }
        }
        let rate = UInt32(Self.sampleRate)
        let dataBytes = UInt32(samples.count * 2)
        data.append(contentsOf: Array("RIFF".utf8)); appendLE(UInt32(36) + dataBytes)
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8)); appendLE(UInt32(16))
        appendLE(UInt16(1)); appendLE(UInt16(1))              // PCM, mono
        appendLE(rate); appendLE(rate * 2)                     // sample rate, byte rate
        appendLE(UInt16(2)); appendLE(UInt16(16))              // block align, bits
        data.append(contentsOf: Array("data".utf8)); appendLE(dataBytes)
        data.reserveCapacity(data.count + samples.count * 2)
        for s in samples {
            appendLE(Int16(max(-1, min(1, s)) * 32767))
        }
        do {
            try data.write(to: url)
        } catch {
            NSLog("[SherpaAsrEngine] Failed to dump debug WAV: %@", error.localizedDescription)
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
        lastDraftSampleCount = 0
        lastDraftText = ""
        preRollSizeAtStart = 0
        activeSpeechBuffer.removeAll(keepingCapacity: true)
    }

    private func padSilence(_ samples: [Float]) -> [Float] {
        let pad = [Float](repeating: 0, count: Self.padSilenceSamples)
        var out: [Float] = []
        out.reserveCapacity(Self.padSilenceSamples * 2 + samples.count)
        out.append(contentsOf: pad)
        out.append(contentsOf: samples)
        out.append(contentsOf: pad)
        return out
    }

    private func resetStateInternal() {
        clearDraftStateInternal()
        lastDraftDecodeTime = 0
        preRollBuffer.removeAll(keepingCapacity: true)
    }
}
