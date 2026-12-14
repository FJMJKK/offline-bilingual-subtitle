import AVFoundation
import Foundation

/// iOS 即時音訊採集管理器（AVAudioEngine + AVAudioConverter）：
/// - 優先啟用 AVAudioSession `.measurement` 模式（等同 Android UNPROCESSED，關閉通話降噪以提升桌面收音）
/// - 若裝置拒絕 `.measurement` 自動降級 `.default`
/// - 即時重採樣為 16000 Hz / Mono / Float32 PCM，並回傳即時 dB 音量與靜音狀態
final class AudioCaptureManager {

    static let targetSampleRate: Double = 16000.0

    private let engine = AVAudioEngine()
    private var converter: AVAudioConverter?
    private var targetFormat: AVAudioFormat?
    private var isRunning = false
    private var consecutiveZeroBuffers = 0
    private var hasEverSeenNonZero = false

    private(set) var activeSessionModeLabel: String = "MEASUREMENT"

    func startCapture(
        onAudioChunk: @escaping ([Float]) -> Void,
        onMeterUpdated: @escaping (AudioMeterState) -> Void
    ) throws {
        stopCapture()

        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(
                .playAndRecord,
                mode: .measurement,
                options: [.defaultToSpeaker, .allowBluetooth, .mixWithOthers]
            )
            activeSessionModeLabel = "MEASUREMENT"
        } catch {
            try session.setCategory(
                .playAndRecord,
                mode: .default,
                options: [.defaultToSpeaker, .allowBluetooth, .mixWithOthers]
            )
            activeSessionModeLabel = "DEFAULT"
        }

        try? session.setPreferredSampleRate(Self.targetSampleRate)
        try? session.setPreferredIOBufferDuration(0.032) // 32ms 低延遲
        try session.setActive(true, options: .notifyOthersOnDeactivation)

        let inputNode = engine.inputNode
        let hwFormat = inputNode.outputFormat(forBus: 0)
        guard hwFormat.sampleRate > 0 && hwFormat.channelCount > 0 else {
            throw NSError(
                domain: "AudioCaptureManager",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "無法讀取麥克風硬體格式，請確認麥克風未被其他 App 佔用"]
            )
        }

        guard let outFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Self.targetSampleRate,
            channels: 1,
            interleaved: false
        ) else {
            throw NSError(
                domain: "AudioCaptureManager",
                code: -2,
                userInfo: [NSLocalizedDescriptionKey: "無法建立 16kHz 目標音訊格式"]
            )
        }

        guard let audioConverter = AVAudioConverter(from: hwFormat, to: outFormat) else {
            throw NSError(
                domain: "AudioCaptureManager",
                code: -3,
                userInfo: [NSLocalizedDescriptionKey: "無法建立 16kHz 重採樣轉換器"]
            )
        }

        converter = audioConverter
        targetFormat = outFormat
        consecutiveZeroBuffers = 0
        hasEverSeenNonZero = false

        let tapBufferFrames: AVAudioFrameCount = AVAudioFrameCount(hwFormat.sampleRate * 0.064) // ~64ms
        inputNode.installTap(onBus: 0, bufferSize: tapBufferFrames, format: hwFormat) { [weak self] buffer, _ in
            guard let self, let converter = self.converter, let dstFormat = self.targetFormat else { return }
            self.handleInputBuffer(
                buffer,
                converter: converter,
                dstFormat: dstFormat,
                onAudioChunk: onAudioChunk,
                onMeterUpdated: onMeterUpdated
            )
        }

        engine.prepare()
        try engine.start()
        isRunning = true
    }

    func stopCapture() {
        if isRunning {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            isRunning = false
        }
        converter = nil
        targetFormat = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func handleInputBuffer(
        _ inputBuffer: AVAudioPCMBuffer,
        converter: AVAudioConverter,
        dstFormat: AVAudioFormat,
        onAudioChunk: @escaping ([Float]) -> Void,
        onMeterUpdated: @escaping (AudioMeterState) -> Void
    ) {
        let ratio = dstFormat.sampleRate / inputBuffer.format.sampleRate
        let outCapacity = AVAudioFrameCount(Double(inputBuffer.frameLength) * ratio) + 64
        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: dstFormat, frameCapacity: outCapacity) else {
            return
        }

        var consumed = false
        var convError: NSError?
        converter.convert(to: outputBuffer, error: &convError) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return inputBuffer
        }

        guard convError == nil,
              outputBuffer.frameLength > 0,
              let channelData = outputBuffer.floatChannelData?[0] else {
            return
        }

        let count = Int(outputBuffer.frameLength)
        // 註：Android 對 UNPROCESSED 音源加了 +6dB 增益 + tanh 軟限幅（因關閉 AGC 後電平偏低）。
        // iOS `.measurement` 模式同樣關閉 AGC，曾考慮比照加增益，但目前刻意不加：
        // 先在 Android 實機驗證增益對句首收音與雜訊幻覺的影響，再決定是否同步到 iOS。
        let samples = Array(UnsafeBufferPointer(start: channelData, count: count))

        var sumSq: Double = 0
        var peak: Float = 0
        for s in samples {
            sumSq += Double(s * s)
            let a = abs(s)
            if a > peak { peak = a }
        }

        let rms = Float(sqrt(sumSq / Double(count)))
        let db: Float = rms > 1e-6 ? Float(20.0 * log10(Double(rms))) : -60.0
        let normalized = min(max((db + 60.0) / 54.0, 0.0), 1.0)

        if peak > 1e-5 {
            hasEverSeenNonZero = true
            consecutiveZeroBuffers = 0
        } else {
            consecutiveZeroBuffers += 1
        }

        let isDeadSilent = !hasEverSeenNonZero && consecutiveZeroBuffers >= 24
        onMeterUpdated(AudioMeterState(level: normalized, db: db, isDeadSilent: isDeadSilent))
        onAudioChunk(samples)
    }
}
