#if DEBUG
import AVFoundation
import Foundation

/// 只在 Debug 版：用音檔代替麥克風，讓模擬器與自動化測試跑完整的「辨識 → 翻譯」流程。
/// 啟動參數 `-testAudioFile <音檔絕對路徑>`；以真實速度送出 16kHz 音訊，播完後持續送靜音（像安靜的房間）。
/// 音檔前面補一小段靜音：真的麥克風在開口前總有一點環境聲，VAD 需要這段才抓得到第一個字。
final class FileAudioInput: AudioInput {
    private static let chunkSamples = 1024 // 64ms
    private static let leadInSamples = 16000 * 6 / 10 // 0.6 秒

    private let samples: [Float]
    private let queue = DispatchQueue(label: "com.bilingual.subtitle.test-audio")
    private var timer: DispatchSourceTimer?
    private var position = 0

    static func fromLaunchArguments() -> FileAudioInput? {
        guard let path = UserDefaults.standard.string(forKey: "testAudioFile"), !path.isEmpty else { return nil }
        do {
            return try FileAudioInput(url: URL(fileURLWithPath: path))
        } catch {
            NSLog("[FileAudioInput] Cannot read %@: %@", path, error.localizedDescription)
            return nil
        }
    }

    init(url: URL) throws {
        samples = [Float](repeating: 0, count: Self.leadInSamples) + (try Self.loadMono16k(url))
    }

    func startCapture(
        onAudioChunk: @escaping ([Float]) -> Void,
        onMeterUpdated: @escaping (AudioMeterState) -> Void,
        onEvent: @escaping (AudioCaptureEvent) -> Void
    ) throws {
        stopCapture()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(64))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let chunk = self.nextChunk()
            var sumSq: Float = 0
            for s in chunk { sumSq += s * s }
            let rms = (sumSq / Float(chunk.count)).squareRoot()
            let db: Float = rms > 1e-6 ? 20 * log10(rms) : -60
            onMeterUpdated(AudioMeterState(level: min(max((db + 60) / 54, 0), 1), db: db, isDeadSilent: false))
            onAudioChunk(chunk)
        }
        self.timer = timer
        timer.resume()
    }

    func stopCapture() {
        timer?.cancel()
        timer = nil
    }

    func recoverIfNeeded() {}

    /// 暫停後再開始會接著播，不會從頭重複
    private func nextChunk() -> [Float] {
        guard position < samples.count else {
            return [Float](repeating: 0, count: Self.chunkSamples)
        }
        let end = min(position + Self.chunkSamples, samples.count)
        var chunk = Array(samples[position..<end])
        position = end
        if chunk.count < Self.chunkSamples {
            chunk += [Float](repeating: 0, count: Self.chunkSamples - chunk.count)
        }
        return chunk
    }

    private static func loadMono16k(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let inFormat = file.processingFormat
        guard let input = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: AVAudioFrameCount(file.length)),
              let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: inFormat, to: outFormat) else {
            throw NSError(domain: "FileAudioInput", code: -1)
        }
        try file.read(into: input)
        let capacity = AVAudioFrameCount(Double(input.frameLength) * 16000 / inFormat.sampleRate) + 1024
        guard let output = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: capacity) else {
            throw NSError(domain: "FileAudioInput", code: -2)
        }
        var consumed = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if consumed {
                status.pointee = .endOfStream
                return nil
            }
            consumed = true
            status.pointee = .haveData
            return input
        }
        if let error { throw error }
        guard let data = output.floatChannelData?[0] else { throw NSError(domain: "FileAudioInput", code: -3) }
        return Array(UnsafeBufferPointer(start: data, count: Int(output.frameLength)))
    }
}
#endif
