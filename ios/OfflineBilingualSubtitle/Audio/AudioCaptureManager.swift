import AVFoundation
import Foundation

/// 收音中斷／恢復事件（於主執行緒回呼）
enum AudioCaptureEvent {
    /// 系統中斷收音（來電、Siri、鬧鐘等）；中斷結束後會自動恢復
    case interrupted
    /// 中斷結束，或音訊路由變更（如插拔 AirPods）後已自動重啟收音
    case resumed
    /// 自動恢復失敗，收音已停止
    case failed(Error)
}

/// 收音來源：正式版是麥克風；Debug 版可改用音檔做自動測試
protocol AudioInput: AnyObject {
    func startCapture(
        onAudioChunk: @escaping ([Float]) -> Void,
        onMeterUpdated: @escaping (AudioMeterState) -> Void,
        onEvent: @escaping (AudioCaptureEvent) -> Void
    ) throws
    func stopCapture()
    func recoverIfNeeded()
}

/// iOS 即時音訊採集管理器（AVAudioEngine + AVAudioConverter）：
/// - 優先啟用 AVAudioSession `.measurement` 模式（等同 Android UNPROCESSED，關閉通話降噪以提升桌面收音）
/// - 若裝置拒絕 `.measurement` 自動降級 `.default`
/// - 即時重採樣為 16000 Hz / Mono / Float32 PCM，並回傳即時 dB 音量與靜音狀態
/// - 來電／Siri 中斷結束、插拔耳機（硬體格式改變）、媒體服務重置後，依當下硬體格式重建 tap 並自動恢復收音
final class AudioCaptureManager: AudioInput {

    static let targetSampleRate: Double = 16000.0

    private var engine = AVAudioEngine()
    private var isRunning = false
    /// 使用者仍在收音（startCapture 之後、stopCapture 之前；系統中斷期間也是 true）
    private var wantsCapture = false
    private var isInterrupted = false
    private var consecutiveZeroBuffers = 0
    private var hasEverSeenNonZero = false

    private var onAudioChunk: (([Float]) -> Void)?
    private var onMeterUpdated: ((AudioMeterState) -> Void)?
    private var onEvent: ((AudioCaptureEvent) -> Void)?
    private var observers: [NSObjectProtocol] = []

    init() {
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()
        observers.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: session,
            queue: .main
        ) { [weak self] note in
            self?.handleInterruption(note)
        })
        // 插拔耳機／藍牙使硬體取樣率或聲道數改變時，AVAudioEngine 會自行停止並發出此通知，原本的 tap 不再有資料
        observers.append(center.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self, let changed = note.object as? AVAudioEngine, changed === self.engine else { return }
            self.handleConfigurationChange()
        })
        // 媒體服務重置後所有音訊物件失效，需重建 AVAudioEngine
        observers.append(center.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: session,
            queue: .main
        ) { [weak self] _ in
            self?.handleMediaServicesReset()
        })
    }

    deinit {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    func startCapture(
        onAudioChunk: @escaping ([Float]) -> Void,
        onMeterUpdated: @escaping (AudioMeterState) -> Void,
        onEvent: @escaping (AudioCaptureEvent) -> Void
    ) throws {
        stopCapture()

        self.onAudioChunk = onAudioChunk
        self.onMeterUpdated = onMeterUpdated
        self.onEvent = onEvent
        do {
            try activateSessionAndStartEngine()
            wantsCapture = true
        } catch {
            stopCapture()
            throw error
        }
    }

    func stopCapture() {
        wantsCapture = false
        isInterrupted = false
        stopEngine()
        onAudioChunk = nil
        onMeterUpdated = nil
        onEvent = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// App 回到前景時呼叫：若應在收音卻已停止（例如系統沒送出中斷結束通知），嘗試重新啟動
    func recoverIfNeeded() {
        guard wantsCapture, !isRunning else { return }
        // 中斷尚未結束（例如仍在通話中）時重啟失敗是預期內的，繼續等待中斷結束通知
        restartCapture(reportFailure: !isInterrupted)
    }

    // MARK: - Session / Engine

    private func activateSessionAndStartEngine() throws {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(
                .playAndRecord,
                mode: .measurement,
                options: [.defaultToSpeaker, .allowBluetooth, .mixWithOthers]
            )
        } catch {
            try session.setCategory(
                .playAndRecord,
                mode: .default,
                options: [.defaultToSpeaker, .allowBluetooth, .mixWithOthers]
            )
        }

        try? session.setPreferredSampleRate(Self.targetSampleRate)
        try? session.setPreferredIOBufferDuration(0.032) // 32ms 低延遲
        try session.setActive(true, options: .notifyOthersOnDeactivation)

        try installTapAndStartEngine()
    }

    /// 依「目前」硬體輸入格式建立重採樣器並安裝 tap（路由變更後格式可能不同，因此每次重啟都重建）
    private func installTapAndStartEngine() throws {
        guard let onAudioChunk, let onMeterUpdated else { return }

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

        consecutiveZeroBuffers = 0
        hasEverSeenNonZero = false

        let tapBufferFrames: AVAudioFrameCount = AVAudioFrameCount(hwFormat.sampleRate * 0.064) // ~64ms
        inputNode.installTap(onBus: 0, bufferSize: tapBufferFrames, format: hwFormat) { [weak self] buffer, _ in
            self?.handleInputBuffer(
                buffer,
                converter: audioConverter,
                dstFormat: outFormat,
                onAudioChunk: onAudioChunk,
                onMeterUpdated: onMeterUpdated
            )
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            throw error
        }
        isRunning = true
    }

    private func stopEngine() {
        if isRunning {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            isRunning = false
        }
    }

    /// 拆掉舊 tap 後依目前硬體格式重建並啟動。成功時回報 .resumed；
    /// 失敗時若 reportFailure 為 true 則停止收音並回報 .failed，否則維持中斷狀態等待下一次恢復。
    private func restartCapture(reportFailure: Bool) {
        stopEngine()
        do {
            try activateSessionAndStartEngine()
            isInterrupted = false
            onEvent?(.resumed)
        } catch {
            NSLog("[AudioCaptureManager] Restart capture failed: %@", error.localizedDescription)
            guard reportFailure else { return }
            let callback = onEvent
            stopCapture()
            callback?(.failed(error))
        }
    }

    // MARK: - System Notifications

    private func handleInterruption(_ note: Notification) {
        guard wantsCapture,
              let rawType = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: rawType) else {
            return
        }

        switch type {
        case .began:
            guard !isInterrupted else { return }
            // 系統已停止音訊 I/O：先拆掉 tap，待中斷結束後依當時的硬體格式重建
            stopEngine()
            isInterrupted = true
            onEvent?(.interrupted)
        case .ended:
            // 本 App 為收音用途：不論是否帶 shouldResume 都嘗試恢復，失敗才停止收音
            guard isInterrupted else { return }
            restartCapture(reportFailure: true)
        @unknown default:
            break
        }
    }

    private func handleConfigurationChange() {
        // 中斷期間的格式變更，等中斷結束重啟時一併套用；
        // engine 仍在執行代表是重啟前就排入的過時通知，忽略以免重複重啟
        guard wantsCapture, !isInterrupted, !engine.isRunning else { return }
        NSLog("[AudioCaptureManager] Audio hardware configuration changed; rebuilding input tap")
        restartCapture(reportFailure: true)
    }

    private func handleMediaServicesReset() {
        // 舊 engine 已失效：不再對它 removeTap / stop，直接換新
        isRunning = false
        engine = AVAudioEngine()
        guard wantsCapture else { return }
        isInterrupted = false
        restartCapture(reportFailure: true)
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
