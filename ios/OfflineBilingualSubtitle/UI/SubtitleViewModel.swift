import AVFoundation
import Foundation
import SwiftUI
import UIKit

enum EngineLoadState: Equatable {
    case idle
    case loading(String)
    case ready(String)
    case missingModel(String)
    case error(String)
}

private struct TranslationJob {
    let entryId: Int64
    let sourceText: String
    let direction: TranslationDirection
}

@MainActor
final class SubtitleViewModel: ObservableObject {

    @Published var activeMode: TranslationMode = .enToZhPro
    @Published var hasVadModel: Bool = false
    @Published var hasMoonshineModel: Bool = false
    @Published var hasSenseVoiceModel: Bool = false

    @Published var asrState: EngineLoadState = .idle
    @Published var llmState: EngineLoadState = .idle
    @Published var availableLlmModels: [URL] = []
    @Published var activeLlmModelName: String? = nil

    @Published var isListening: Bool = false
    /// 收音被系統中斷（來電、Siri、鬧鐘），中斷結束後自動恢復
    @Published var isAudioInterrupted: Bool = false
    @Published var activeAudioModeLabel: String = ""
    @Published var audioMeter: AudioMeterState = AudioMeterState()
    @Published var isSpeechDetected: Bool = false

    @Published var currentDraftText: String = ""
    @Published var entries: [SubtitleEntry] = []
    @Published var errorBanner: String? = nil
    @Published var toastMessage: String? = nil

    let memoryProfile = DeviceMemoryProfile.current

    private let storage = ModelStorageManager.shared
    private let audioManager = AudioCaptureManager()
    private let asrEngine = SherpaAsrEngine()
    private let llamaTranslator = LlamaTranslator()

    private var cachedBundle: AsrModelBundle?
    private var nextEntryId: Int64 = 1

    private var pendingJobs: [TranslationJob] = []
    private var isLlmWorkerActive = false
    private var recentContextHistory: [ContextPair] = []

    /// App 在背景：iOS 不允許背景 App 使用 Metal GPU，翻譯佇列須暫停
    private var isInBackground = false
    /// 進入背景時正在收音，回到前景後自動恢復
    private var resumeListeningOnForeground = false

    var canStartListening: Bool {
        if case .ready = asrState { return true }
        return false
    }

    var hasTranscript: Bool {
        !entries.isEmpty
    }

    init() {
        storage.ensureDirectoryStructure()
        refreshAndInitializeAll()
    }

    func isModeModelAvailable(_ mode: TranslationMode) -> Bool {
        switch mode.backend {
        case .moonshineEn: return hasMoonshineModel
        case .senseVoice: return hasSenseVoiceModel
        }
    }

    func refreshAndInitializeAll() {
        Task {
            await scanAndLoadAsr()
        }
        Task {
            await scanAndLoadDefaultLlm()
        }
    }

    func scanAndLoadAsr() async {
        asrState = .loading("正在掃描「檔案」App 中的 ASR 模型…")
        let bundle = storage.scanAsrModels()
        cachedBundle = bundle
        hasVadModel = bundle.hasVad
        hasMoonshineModel = bundle.hasMoonshine
        hasSenseVoiceModel = bundle.hasSenseVoice

        if !bundle.hasVad {
            asrState = .missingModel("請透過「檔案」App 將 silero_vad.onnx 放入「我的 iPhone/離線雙語字幕/asr/」")
            return
        }

        if !bundle.hasMoonshine && !bundle.hasSenseVoice {
            asrState = .missingModel("請將 moonshine/ 或 sensevoice/ 模型放入「我的 iPhone/離線雙語字幕/asr/」")
            return
        }

        let initialMode: TranslationMode = bundle.hasMoonshine ? .enToZhPro : .autoBidirectional
        activeMode = initialMode
        await loadAsrForMode(initialMode, bundle: bundle, resumeListening: false)
    }

    func selectTranslationMode(_ mode: TranslationMode) {
        if mode == activeMode, case .ready = asrState { return }
        guard let bundle = cachedBundle else {
            errorBanner = "請先放入 ASR 模型後點右上角重新掃描"
            return
        }
        guard isModeModelAvailable(mode) else {
            errorBanner = switch mode.backend {
            case .senseVoice:
                "此模式需要 SenseVoice-Small：請將 model.int8.onnx 與 tokens.txt 放入「我的 iPhone/離線雙語字幕/asr/sensevoice/」"
            case .moonshineEn:
                "找不到 Moonshine-Medium-EN：請確認「我的 iPhone/離線雙語字幕/asr/moonshine/」5 個檔案完整"
            }
            return
        }

        let wasListening = isListening
        Task {
            if wasListening {
                await stopListeningInternal()
            }
            activeMode = mode
            errorBanner = nil
            await loadAsrForMode(mode, bundle: bundle, resumeListening: wasListening)
        }
    }

    private func loadAsrForMode(_ mode: TranslationMode, bundle: AsrModelBundle, resumeListening: Bool) async {
        let label = mode.backend == .moonshineEn
            ? "Moonshine-Medium-EN"
            : "SenseVoice-Small (\(mode.senseVoiceLanguage))"
        asrState = .loading("正在載入 \(label)…")
        currentDraftText = ""

        do {
            try await asrEngine.initialize(bundle: bundle, mode: mode)
            asrState = .ready("\(label) + Silero VAD")
            if resumeListening {
                startListening()
            }
        } catch {
            asrState = .error("ASR 載入失敗：\(error.localizedDescription)")
        }
    }

    func scanAndLoadDefaultLlm() async {
        let models = storage.scanLlmModels()
        availableLlmModels = models
        // 只從放得進本機 App 記憶體上限的模型中挑選，避免載入後被 iOS 強制關閉
        let loadable = models.filter { canLoadLlmModel($0) }

        // 8GB 以下機型優先挑選 0.6B 或 Q4_K_M 避免 OOM；8GB 以上（15 Pro 及更新）優先挑 Qwen3-1.7B Q4
        let preferred: URL? = if memoryProfile.isCompactMemoryDevice {
            loadable.first { $0.lastPathComponent.localizedCaseInsensitiveContains("0.6B") }
                ?? loadable.first { $0.lastPathComponent.localizedCaseInsensitiveContains("Q4_K_M") }
                ?? loadable.first
        } else {
            loadable.first { $0.lastPathComponent.localizedCaseInsensitiveContains("Qwen3-1.7B") && $0.lastPathComponent.localizedCaseInsensitiveContains("Q4") }
                ?? loadable.first { $0.lastPathComponent.localizedCaseInsensitiveContains("Qwen3-1.7B") }
                ?? loadable.first
        }

        guard let target = preferred else {
            activeLlmModelName = nil
            if models.isEmpty {
                llmState = .missingModel("請匯入 .gguf 模型（8GB 以上機型建議 Qwen3-1.7B-Q4_K_M.gguf，8GB 以下建議 Qwen3-0.6B-Q4_K_M.gguf）")
            } else {
                let budget = DeviceMemoryProfile.gbText(memoryProfile.appMemoryBudgetBytes)
                llmState = .missingModel("找到 \(models.count) 個 .gguf，但都超出 iOS 給本 App 的記憶體上限（約 \(budget)），請匯入較小的模型，例如 Qwen3-1.7B-Q4_K_M.gguf")
            }
            return
        }

        await loadLlmModel(at: target)
    }

    /// 依啟動時量到的 App 記憶體上限，判斷該 GGUF 載入後是否會超出（超出會被 iOS 強制關閉）
    func canLoadLlmModel(_ url: URL) -> Bool {
        memoryProfile.canLoadLlm(modelFileBytes: storage.fileSize(of: url))
    }

    func loadLlmModel(at url: URL) async {
        let fileBytes = storage.fileSize(of: url)
        guard memoryProfile.canLoadLlm(modelFileBytes: fileBytes) else {
            let need = DeviceMemoryProfile.gbText(memoryProfile.requiredBytesForLlm(modelFileBytes: fileBytes))
            let budget = DeviceMemoryProfile.gbText(memoryProfile.appMemoryBudgetBytes)
            let message = "記憶體不足：\(url.lastPathComponent) 連同語音辨識約需 \(need)，超過 iOS 給本 App 的上限（約 \(budget)），載入會被系統強制關閉。請改用較小的模型，例如 Qwen3-1.7B-Q4_K_M。"
            availableLlmModels = storage.scanLlmModels()
            if llamaTranslator.isModelLoaded, let active = activeLlmModelName {
                // 目前的模型仍可正常翻譯，只提示不切換
                llmState = .ready(active)
                errorBanner = message
            } else {
                llmState = .error(message)
            }
            return
        }

        llamaTranslator.cancelCurrentTranslation()
        llmState = .loading("正在以 Metal GPU 載入 \(url.lastPathComponent)…")
        errorBanner = nil

        do {
            try await llamaTranslator.loadModel(at: url, config: .adaptiveDefault())
            availableLlmModels = storage.scanLlmModels()
            activeLlmModelName = url.lastPathComponent
            llmState = .ready(url.lastPathComponent)
        } catch {
            activeLlmModelName = nil
            llmState = .error("LLM 載入失敗：\(error.localizedDescription)")
        }
    }

    func importLlmModel(from url: URL) {
        Task {
            llmState = .loading("正在匯入 \(url.lastPathComponent)…")
            do {
                let dest = try await Task.detached(priority: .userInitiated) {
                    try ModelStorageManager.shared.importLlmModel(from: url)
                }.value
                await loadLlmModel(at: dest)
                if activeLlmModelName == dest.lastPathComponent {
                    showToast("已匯入並載入 \(dest.lastPathComponent)")
                }
            } catch {
                llmState = .error("模型匯入失敗：\(error.localizedDescription)")
            }
        }
    }

    func toggleListening() {
        if isListening {
            Task { await stopListeningInternal() }
        } else {
            requestMicrophonePermissionAndStart()
        }
    }

    private func requestMicrophonePermissionAndStart() {
        let session = AVAudioSession.sharedInstance()
        switch session.recordPermission {
        case .granted:
            startListening()
        case .undetermined:
            session.requestRecordPermission { [weak self] granted in
                Task { @MainActor in
                    if granted {
                        self?.startListening()
                    } else {
                        self?.errorBanner = "需要麥克風權限才能使用即時字幕，請至 iPhone「設定 → 隱私權 → 麥克風」開啟"
                    }
                }
            }
        case .denied:
            errorBanner = "麥克風權限已被拒絕，請至 iPhone「設定 → 離線雙語字幕」開啟麥克風"
        @unknown default:
            break
        }
    }

    private func startListening() {
        guard !isListening else { return }
        guard asrEngine.isInitialized else {
            errorBanner = "ASR 引擎尚未準備完成，請先確認模型檔案"
            return
        }

        asrEngine.resetSession()
        errorBanner = nil
        currentDraftText = ""
        isSpeechDetected = false

        do {
            try audioManager.startCapture(
                onAudioChunk: { [weak self] chunk in
                    guard let self else { return }
                    self.asrEngine.enqueueAudioChunk(
                        chunk,
                        onSpeechStateChanged: { [weak self] speaking in
                            Task { @MainActor in
                                self?.isSpeechDetected = speaking
                            }
                        },
                        onDraftUpdated: { [weak self] draft in
                            Task { @MainActor in
                                self?.currentDraftText = draft
                            }
                        },
                        onSentenceFinalized: { [weak self] result in
                            Task { @MainActor in
                                self?.handleFinalizedSentence(result)
                            }
                        }
                    )
                },
                onMeterUpdated: { [weak self] meter in
                    Task { @MainActor in
                        self?.audioMeter = meter
                    }
                },
                onEvent: { [weak self] event in
                    Task { @MainActor in
                        self?.handleCaptureEvent(event)
                    }
                }
            )
            activeAudioModeLabel = audioManager.activeSessionModeLabel
            isAudioInterrupted = false
            isListening = true
            UIApplication.shared.isIdleTimerDisabled = true // 啟用螢幕常亮
        } catch {
            isListening = false
            UIApplication.shared.isIdleTimerDisabled = false
            errorBanner = "錄音啟動失敗：\(error.localizedDescription)"
        }
    }

    private func stopListeningInternal() async {
        guard isListening else { return }
        audioManager.stopCapture()
        isListening = false
        isAudioInterrupted = false
        isSpeechDetected = false
        audioMeter = AudioMeterState()
        UIApplication.shared.isIdleTimerDisabled = false

        await flushPendingSpeech()
    }

    /// 將 VAD 內尚未定稿的語音解碼輸出，並清空草稿
    private func flushPendingSpeech() async {
        await asrEngine.flushRemaining(
            onDraftCleared: { [weak self] in
                Task { @MainActor in self?.currentDraftText = "" }
            },
            onSentenceFinalized: { [weak self] result in
                Task { @MainActor in self?.handleFinalizedSentence(result) }
            }
        )
    }

    private func handleCaptureEvent(_ event: AudioCaptureEvent) {
        guard isListening else { return }
        switch event {
        case .interrupted:
            isAudioInterrupted = true
            isSpeechDetected = false
            audioMeter = AudioMeterState()
            // 中斷可能持續數分鐘（例如通話）：先把已收到的語音定稿，恢復後從新句子開始
            Task { await flushPendingSpeech() }
        case .resumed:
            isAudioInterrupted = false
            activeAudioModeLabel = audioManager.activeSessionModeLabel
        case .failed(let error):
            Task {
                await stopListeningInternal()
                errorBanner = "收音中斷後無法自動恢復：\(error.localizedDescription)。請再按一次「開始即時字幕」"
            }
        }
    }

    /// 前後台切換：iOS 不允許背景 App 使用 Metal GPU，一般 App 也不能在背景持續收音。
    /// 進入背景時暫停收音（先把已收到的語音定稿）與翻譯佇列；回到前景後自動恢復。
    func handleScenePhaseChange(_ phase: ScenePhase) {
        switch phase {
        case .background:
            guard !isInBackground else { return }
            isInBackground = true
            // 正在翻譯的句子會被取消並放回佇列，回到前景後重新翻譯
            llamaTranslator.cancelCurrentTranslation()
            if isListening {
                resumeListeningOnForeground = true
                Task { await stopListeningInternal() }
            }
        case .active:
            let returningFromBackground = isInBackground
            isInBackground = false
            pumpTranslationQueueIfNeeded()
            if returningFromBackground && resumeListeningOnForeground {
                resumeListeningOnForeground = false
                requestMicrophonePermissionAndStart()
            } else if isListening {
                // 例如 Siri／控制中心關閉後：若系統沒送出中斷結束通知導致收音停住，嘗試恢復
                audioManager.recoverIfNeeded()
            }
        default:
            break
        }
    }

    func clearSubtitles() {
        llamaTranslator.cancelCurrentTranslation()
        pendingJobs.removeAll()
        recentContextHistory.removeAll()
        asrEngine.resetSession()
        currentDraftText = ""
        entries.removeAll()
        errorBanner = nil
    }

    func copyFullTranscriptToClipboard() {
        let text = buildFormattedTranscript()
        guard !text.isEmpty else { return }
        UIPasteboard.general.string = text
        showToast("已複製完整雙語逐字稿")
    }

    func buildFormattedTranscript() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return entries.map { entry in
            let time = formatter.string(from: entry.timestamp)
            switch entry.direction {
            case .enToZh:
                let zh = entry.translatedText.isEmpty ? "（尚未翻譯）" : entry.translatedText
                return "[\(time)] (\(entry.direction.badge))\nEN: \(entry.sourceText)\nZH: \(zh)"
            case .zhToEn:
                let en = entry.translatedText.isEmpty ? "(Not translated)" : entry.translatedText
                return "[\(time)] (\(entry.direction.badge))\nZH: \(entry.sourceText)\nEN: \(en)"
            }
        }.joined(separator: "\n\n")
    }

    func showToast(_ message: String) {
        toastMessage = message
        Task {
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            if toastMessage == message {
                toastMessage = nil
            }
        }
    }

    private func handleFinalizedSentence(_ result: AsrFinalResult) {
        let cleaned = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }

        let id = nextEntryId
        nextEntryId += 1

        let shouldTranslate = llamaTranslator.isModelLoaded
        let entry = SubtitleEntry(
            id: id,
            sourceText: cleaned,
            translatedText: "",
            direction: result.direction,
            isFinalized: true,
            isTranslating: shouldTranslate
        )

        currentDraftText = ""
        entries.append(entry)

        if shouldTranslate {
            pendingJobs.append(TranslationJob(entryId: id, sourceText: cleaned, direction: result.direction))
            pumpTranslationQueueIfNeeded()
        }
    }

    /// 單執行緒循序翻譯排程：逐句送入 LlamaTranslator 的序列佇列，並更新前 1~2 句上下文語境
    private func pumpTranslationQueueIfNeeded() {
        guard !isLlmWorkerActive, !isInBackground else { return }
        isLlmWorkerActive = true

        Task {
            while !pendingJobs.isEmpty && !isInBackground {
                let job = pendingJobs.removeFirst()
                guard llamaTranslator.isModelLoaded else {
                    updateEntry(id: job.entryId, translated: "", isTranslating: false)
                    continue
                }
                guard entries.contains(where: { $0.id == job.entryId }) else {
                    continue
                }

                let historySnapshot = recentContextHistory
                do {
                    let finalTranslation = try await llamaTranslator.translateStreaming(
                        sourceText: job.sourceText,
                        direction: job.direction,
                        recentHistory: historySnapshot
                    ) { [weak self] _, accumulated in
                        Task { @MainActor in
                            self?.updateEntry(id: job.entryId, translated: accumulated, isTranslating: true)
                        }
                    }

                    updateEntry(id: job.entryId, translated: finalTranslation, isTranslating: false)
                    if !finalTranslation.isEmpty {
                        recentContextHistory.append(
                            ContextPair(
                                sourceText: job.sourceText,
                                translatedText: finalTranslation,
                                direction: job.direction
                            )
                        )
                        if recentContextHistory.count > LlamaTranslator.maxContextPairs {
                            recentContextHistory.removeFirst(recentContextHistory.count - LlamaTranslator.maxContextPairs)
                        }
                    }
                } catch {
                    if isInBackground || UIApplication.shared.applicationState == .background {
                        // iOS 不允許背景使用 Metal GPU：被中止（取消或 GPU 失敗）的這句放回佇列，回到前景後重新翻譯
                        updateEntry(id: job.entryId, translated: "", isTranslating: true)
                        pendingJobs.insert(job, at: 0)
                        break
                    }
                    if error is CancellationError {
                        if let existing = entries.first(where: { $0.id == job.entryId }) {
                            updateEntry(id: job.entryId, translated: existing.translatedText, isTranslating: false)
                        }
                    } else {
                        updateEntry(
                            id: job.entryId,
                            translated: "（翻譯失敗：\(error.localizedDescription)）",
                            isTranslating: false
                        )
                    }
                }
            }
            isLlmWorkerActive = false
        }
    }

    private func updateEntry(id: Int64, translated: String, isTranslating: Bool) {
        guard let idx = entries.lastIndex(where: { $0.id == id }) else { return }
        entries[idx].translatedText = translated
        entries[idx].isTranslating = isTranslating
    }
}
