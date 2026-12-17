import AVFoundation
import Combine
import Foundation
import SwiftUI
import UIKit

/// 語音辨識狀態（只存狀態，文字在顯示時依 App 語言產生，切換語言後立即跟著變）
enum AsrStatus: Equatable {
    case idle
    case loading
    case ready
    case missingVad
    case missingEngine
    case failed(AppFailure)
}

/// 翻譯模型狀態
enum LlmStatus: Equatable {
    case idle
    case loading(model: String)
    case ready(model: String)
    case missing
    case allTooLarge(count: Int)
    case notEnoughMemory(model: String, needBytes: Int64)
    case failed(AppFailure)
}

/// 可關閉的提示
enum Notice: Equatable {
    case micDenied
    case micNeeded
    case speechNotReady
    case cannotStartListening(AppFailure)
    case cannotResumeListening(AppFailure)
    case notEnoughMemory(model: String, needBytes: Int64)
    case importFailed(AppFailure)
}

enum Toast: Equatable {
    case copiedTranscript
    case importedAndLoaded(String)
}

/// 收音音量（每 64ms 更新一次）。獨立成一個物件，只有音量條會跟著重畫，整個字幕頁不必每 64ms 重算
@MainActor
final class AudioLevelMonitor: ObservableObject {
    @Published var meter = AudioMeterState()
}

private struct TranslationJob {
    let entryId: Int64
    let direction: TranslationDirection
}

@MainActor
final class SubtitleViewModel: ObservableObject {
    let settings: AppSettings
    let memoryProfile = DeviceMemoryProfile.current
    let level = AudioLevelMonitor()

    @Published private(set) var activeMode: TranslationMode?
    @Published private(set) var hasVadModel = false
    @Published private(set) var hasMoonshineModel = false
    @Published private(set) var hasSenseVoiceModel = false

    @Published private(set) var asrStatus: AsrStatus = .idle
    @Published private(set) var llmStatus: LlmStatus = .idle
    @Published private(set) var availableLlmModels: [URL] = []
    @Published private(set) var activeLlmModelName: String?
    @Published private(set) var importingModelName: String?

    @Published private(set) var isListening = false
    /// 收音被系統中斷（來電、Siri、鬧鐘），中斷結束後自動恢復
    @Published private(set) var isAudioInterrupted = false
    /// 麥克風一直收到全靜音（例如被其他 App 佔用）
    @Published private(set) var isMicSilent = false

    /// 即時草稿（已轉成「譯文」設定的簡繁）
    @Published private(set) var draftText = ""
    @Published private(set) var entries: [SubtitleEntry] = []
    @Published var notice: Notice?
    @Published private(set) var toast: Toast?

    private let storage = ModelStorageManager.shared
    private let converter = ChineseConverter.shared
    private let audioInput: AudioInput
    /// Debug 版用音檔代替麥克風（自動化測試），不需要麥克風權限
    private let usesTestAudio: Bool
    private let asrEngine = SherpaAsrEngine()
    private let llamaTranslator = LlamaTranslator()

    private var cachedBundle: AsrModelBundle?
    private var nextEntryId: Int64 = 1
    private var draftRaw = ""
    /// 目前畫面上的中文用字；設定改了之後，詞庫載好才換過去
    private var appliedScript: ChineseScript
    private var settingsObserver: AnyCancellable?
    private var asrLoadGeneration = 0
    private var llmLoadGeneration = 0
    /// 切換模式前正在收音：新模式載入後自動接著收音
    private var resumeListeningAfterLoad = false
    private var toastTask: Task<Void, Never>?

    private var pendingJobs: [TranslationJob] = []
    private var isLlmWorkerActive = false
    private var recentContextHistory: [ContextPair] = []

    /// App 在背景：iOS 不允許背景 App 使用 Metal GPU，翻譯佇列須暫停
    private var isInBackground = false
    /// 進入背景時正在收音，回到前景後自動恢復
    private var resumeListeningOnForeground = false

    var canStartListening: Bool { asrStatus == .ready }
    var hasTranscript: Bool { !entries.isEmpty }

    /// 翻譯模型已就緒或載入中：新的句子會排進翻譯佇列
    var isTranslationAvailable: Bool {
        switch llmStatus {
        case .ready, .loading: return true
        default: return false
        }
    }

    init(settings: AppSettings) {
        self.settings = settings
        appliedScript = settings.chineseScript
        #if DEBUG
        if let input = FileAudioInput.fromLaunchArguments() {
            audioInput = input
            usesTestAudio = true
        } else {
            audioInput = AudioCaptureManager()
            usesTestAudio = false
        }
        #else
        audioInput = AudioCaptureManager()
        usesTestAudio = false
        #endif

        converter.preload(appliedScript)
        let s = settings.strings
        storage.writeReadmeIfNeeded(
            fileName: s.readmeFileName,
            body: s.readmeBody,
            knownFileNames: [Strings.zhHant, Strings.zhHans, Strings.en].map(\.readmeFileName)
        )
        // objectWillChange 在值改變「之前」送出，排到下一輪主執行緒再讀，才拿得到新值
        settingsObserver = settings.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.applySettings() }
        refreshAndInitializeAll()
    }

    // MARK: - 設定

    private func applySettings() {
        let script = settings.chineseScript
        if script != appliedScript {
            converter.preload(script) { [weak self] in
                Task { @MainActor in self?.applyScript(script) }
            }
        }
        syncModeWithSettings()
    }

    private func applyScript(_ script: ChineseScript) {
        guard script == settings.chineseScript, script != appliedScript else { return }
        appliedScript = script
        for index in entries.indices {
            entries[index].source = display(entries[index].sourceRaw)
            entries[index].translation = display(entries[index].translationRaw)
        }
        draftText = display(draftRaw)
    }

    private func display(_ raw: String) -> String {
        converter.convert(raw, to: appliedScript)
    }

    /// 翻譯方向或英文辨識方式改了：換成對應的模式（收音中會自動接著收）
    private func syncModeWithSettings() {
        guard let bundle = cachedBundle, bundle.hasVad,
              let desired = resolvedMode(for: bundle),
              desired != activeMode else { return }
        if isListening { resumeListeningAfterLoad = true }
        activeMode = desired
        Task {
            await stopListeningInternal()
            await loadAsr(mode: desired, bundle: bundle)
        }
    }

    private func resolvedMode(for bundle: AsrModelBundle) -> TranslationMode? {
        TranslationMode.resolve(
            direction: settings.direction,
            recognition: settings.englishRecognition,
            hasMoonshine: bundle.hasMoonshine,
            hasSenseVoice: bundle.hasSenseVoice
        )
    }

    /// 方向是否能用（中文與自動需要 SenseVoice；英文有 Moonshine 或 SenseVoice 其一即可）
    func isDirectionAvailable(_ direction: TranslationDirectionPreference) -> Bool {
        switch direction {
        case .enToZh: return hasMoonshineModel || hasSenseVoiceModel
        case .zhToEn, .auto: return hasSenseVoiceModel
        }
    }

    /// 交換中英方向（自動模式下不適用）
    func swapDirection() {
        switch activeMode?.direction ?? settings.direction {
        case .zhToEn: settings.direction = .enToZh
        case .enToZh: settings.direction = .zhToEn
        case .auto: break
        }
    }

    // MARK: - 模型

    func refreshAndInitializeAll() {
        Task { await scanAndLoadAsr() }
        Task { await scanAndLoadDefaultLlm() }
    }

    /// 「重新掃描模型」：模型沒變就不重載，避免打斷收音
    func rescanModels() {
        Task {
            await scanAndLoadAsr()
            await scanAndLoadDefaultLlm()
        }
    }

    private func scanAndLoadAsr() async {
        let bundle = storage.scanAsrModels()
        let unchanged = cachedBundle.map {
            $0.hasVad == bundle.hasVad && $0.hasMoonshine == bundle.hasMoonshine && $0.hasSenseVoice == bundle.hasSenseVoice
        } ?? false
        cachedBundle = bundle
        hasVadModel = bundle.hasVad
        hasMoonshineModel = bundle.hasMoonshine
        hasSenseVoiceModel = bundle.hasSenseVoice

        guard bundle.hasVad, let mode = resolvedMode(for: bundle) else {
            asrLoadGeneration += 1
            resumeListeningAfterLoad = false
            await stopListeningInternal()
            activeMode = nil
            asrStatus = bundle.hasVad ? .missingEngine : .missingVad
            return
        }
        if unchanged && mode == activeMode && asrStatus == .ready { return }
        if isListening { resumeListeningAfterLoad = true }
        await stopListeningInternal()
        activeMode = mode
        await loadAsr(mode: mode, bundle: bundle)
    }

    private func loadAsr(mode: TranslationMode, bundle: AsrModelBundle) async {
        asrLoadGeneration += 1
        let generation = asrLoadGeneration
        asrStatus = .loading
        setDraft("")
        do {
            try await asrEngine.initialize(bundle: bundle, mode: mode)
            guard generation == asrLoadGeneration else { return }
            asrStatus = .ready
            if resumeListeningAfterLoad {
                resumeListeningAfterLoad = false
                startListening()
            }
        } catch {
            guard generation == asrLoadGeneration else { return }
            resumeListeningAfterLoad = false
            asrStatus = .failed(AppFailure(error))
        }
    }

    private func scanAndLoadDefaultLlm() async {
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

        // 已載入的模型仍在清單上就不重載（重新掃描不該讓翻譯中斷好幾秒）
        if llamaTranslator.isModelLoaded, let active = activeLlmModelName,
           models.contains(where: { $0.lastPathComponent == active }) {
            llmStatus = .ready(model: active)
            return
        }

        guard let target = preferred else {
            llmLoadGeneration += 1
            activeLlmModelName = nil
            llmStatus = models.isEmpty ? .missing : .allTooLarge(count: models.count)
            stopQueuedTranslations()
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
            let need = memoryProfile.requiredBytesForLlm(modelFileBytes: fileBytes)
            availableLlmModels = storage.scanLlmModels()
            if llamaTranslator.isModelLoaded, let active = activeLlmModelName {
                // 目前的模型仍可正常翻譯，只提示不切換
                llmStatus = .ready(model: active)
                notice = .notEnoughMemory(model: url.lastPathComponent, needBytes: need)
            } else {
                llmStatus = .notEnoughMemory(model: url.lastPathComponent, needBytes: need)
                stopQueuedTranslations()
            }
            return
        }

        llmLoadGeneration += 1
        let generation = llmLoadGeneration
        llamaTranslator.cancelCurrentTranslation()
        llmStatus = .loading(model: url.lastPathComponent)
        do {
            try await llamaTranslator.loadModel(at: url, config: .adaptiveDefault())
            guard generation == llmLoadGeneration else { return }
            availableLlmModels = storage.scanLlmModels()
            activeLlmModelName = url.lastPathComponent
            llmStatus = .ready(model: url.lastPathComponent)
            // 「先顯示原文，載入完成後自動補上翻譯」：把還沒翻的句子排進佇列
            queueUntranslatedEntries()
            pumpTranslationQueueIfNeeded()
        } catch {
            guard generation == llmLoadGeneration else { return }
            activeLlmModelName = nil
            llmStatus = .failed(AppFailure(error))
            stopQueuedTranslations()
        }
    }

    func importLlmModel(from url: URL) {
        importingModelName = url.lastPathComponent
        Task {
            do {
                let dest = try await Task.detached(priority: .userInitiated) {
                    try ModelStorageManager.shared.importLlmModel(from: url)
                }.value
                importingModelName = nil
                await loadLlmModel(at: dest)
                if activeLlmModelName == dest.lastPathComponent {
                    showToast(.importedAndLoaded(dest.lastPathComponent))
                }
            } catch {
                importingModelName = nil
                notice = .importFailed(AppFailure(error))
            }
        }
    }

    // MARK: - 收音

    func toggleListening() {
        if isListening {
            Task { await stopListeningInternal() }
        } else {
            requestMicrophonePermissionAndStart()
        }
    }

    private func requestMicrophonePermissionAndStart() {
        if usesTestAudio {
            startListening()
            return
        }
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
                        self?.notice = .micNeeded
                    }
                }
            }
        case .denied:
            notice = .micDenied
        @unknown default:
            break
        }
    }

    private func startListening() {
        guard !isListening else { return }
        guard asrEngine.isInitialized, asrStatus == .ready else {
            notice = .speechNotReady
            return
        }

        asrEngine.resetSession()
        notice = nil
        setDraft("")

        do {
            try audioInput.startCapture(
                onAudioChunk: { [weak self] chunk in
                    guard let self else { return }
                    self.asrEngine.enqueueAudioChunk(
                        chunk,
                        onSpeechStateChanged: { _ in },
                        onDraftUpdated: { [weak self] draft in
                            Task { @MainActor in self?.setDraft(draft) }
                        },
                        onSentenceFinalized: { [weak self] result in
                            Task { @MainActor in self?.handleFinalizedSentence(result) }
                        }
                    )
                },
                onMeterUpdated: { [weak self] meter in
                    Task { @MainActor in
                        guard let self else { return }
                        self.level.meter = meter
                        if self.isMicSilent != meter.isDeadSilent { self.isMicSilent = meter.isDeadSilent }
                    }
                },
                onEvent: { [weak self] event in
                    Task { @MainActor in self?.handleCaptureEvent(event) }
                }
            )
            isAudioInterrupted = false
            isListening = true
            UIApplication.shared.isIdleTimerDisabled = true // 收音時螢幕常亮
        } catch {
            isListening = false
            UIApplication.shared.isIdleTimerDisabled = false
            notice = .cannotStartListening(AppFailure(error))
        }
    }

    private func stopListeningInternal() async {
        guard isListening else { return }
        audioInput.stopCapture()
        isListening = false
        isAudioInterrupted = false
        isMicSilent = false
        level.meter = AudioMeterState()
        UIApplication.shared.isIdleTimerDisabled = false

        await flushPendingSpeech()
    }

    /// 將 VAD 內尚未定稿的語音解碼輸出，並清空草稿
    private func flushPendingSpeech() async {
        await asrEngine.flushRemaining(
            onDraftCleared: { [weak self] in
                Task { @MainActor in self?.setDraft("") }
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
            level.meter = AudioMeterState()
            // 中斷可能持續數分鐘（例如通話）：先把已收到的語音定稿，恢復後從新句子開始
            Task { await flushPendingSpeech() }
        case .resumed:
            isAudioInterrupted = false
        case .failed(let error):
            Task {
                await stopListeningInternal()
                notice = .cannotResumeListening(AppFailure(error))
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
                audioInput.recoverIfNeeded()
            }
        default:
            break
        }
    }

    // MARK: - 字幕與逐字稿

    func clearSubtitles() {
        llamaTranslator.cancelCurrentTranslation()
        pendingJobs.removeAll()
        recentContextHistory.removeAll()
        asrEngine.resetSession()
        setDraft("")
        entries.removeAll()
        notice = nil
    }

    /// 雙語逐字稿（用畫面上的文字與目前的 App 語言）
    func transcriptText() -> String {
        let s = settings.strings
        return entries.map { entry in
            let translation = entry.translation.isEmpty ? s.notTranslatedYet : entry.translation
            let time = Self.timeFormatter.string(from: entry.timestamp)
            return "[\(time)] \(entry.direction.badge(s))\n\(entry.source)\n\(translation)"
        }.joined(separator: "\n\n")
    }

    func copyTranscriptToClipboard() {
        guard hasTranscript else { return }
        UIPasteboard.general.string = transcriptText()
        showToast(.copiedTranscript)
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    func showToast(_ toast: Toast) {
        self.toast = toast
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            guard !Task.isCancelled else { return }
            self.toast = nil
        }
    }

    private func setDraft(_ raw: String) {
        draftRaw = raw
        draftText = display(raw)
    }

    private func handleFinalizedSentence(_ result: AsrFinalResult) {
        let cleaned = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }

        let id = nextEntryId
        nextEntryId += 1
        let willTranslate = isTranslationAvailable
        setDraft("")
        entries.append(SubtitleEntry(
            id: id,
            sourceRaw: cleaned,
            source: display(cleaned),
            direction: result.direction,
            isTranslating: willTranslate
        ))
        if willTranslate {
            pendingJobs.append(TranslationJob(entryId: id, direction: result.direction))
            pumpTranslationQueueIfNeeded()
        }
    }

    // MARK: - 翻譯佇列

    private func queueUntranslatedEntries() {
        let queued = Set(pendingJobs.map(\.entryId))
        for index in entries.indices
        where entries[index].translationRaw.isEmpty && entries[index].failure == nil && !queued.contains(entries[index].id) {
            entries[index].isTranslating = true
            pendingJobs.append(TranslationJob(entryId: entries[index].id, direction: entries[index].direction))
        }
    }

    /// 翻譯模型沒了（缺檔、載入失敗）：排隊中的句子不再顯示「翻譯中」
    private func stopQueuedTranslations() {
        let queued = Set(pendingJobs.map(\.entryId))
        pendingJobs.removeAll()
        for index in entries.indices where queued.contains(entries[index].id) {
            entries[index].isTranslating = false
        }
    }

    /// 單執行緒循序翻譯：逐句送入 LlamaTranslator 的序列佇列，並帶入前 1~2 句當上下文
    private func pumpTranslationQueueIfNeeded() {
        guard !isLlmWorkerActive, !isInBackground, case .ready = llmStatus else { return }
        isLlmWorkerActive = true

        Task {
            while !pendingJobs.isEmpty && !isInBackground {
                guard case .ready = llmStatus, llamaTranslator.isModelLoaded else { break }
                let job = pendingJobs.removeFirst()
                guard let entry = entries.first(where: { $0.id == job.entryId }) else { continue }

                let script = appliedScript
                // 上下文與要翻的中文都換成目前的簡繁，提示詞前後一致
                let history = recentContextHistory.map {
                    ContextPair(
                        sourceText: converter.convert($0.sourceText, to: script),
                        translatedText: converter.convert($0.translatedText, to: script),
                        direction: $0.direction
                    )
                }
                let sourceText = converter.convert(entry.sourceRaw, to: script)
                do {
                    let finalTranslation = try await llamaTranslator.translateStreaming(
                        sourceText: sourceText,
                        direction: job.direction,
                        script: script,
                        recentHistory: history
                    ) { _, accumulated in
                        Task { @MainActor in self.setStreamingTranslation(id: job.entryId, raw: accumulated) }
                    }
                    finishTranslation(id: job.entryId, raw: finalTranslation)
                    // 翻錯語言的句子（例如英文被照抄）不放進上下文，免得下一句跟著學
                    if !finalTranslation.isEmpty,
                       LlamaTranslator.isInTargetLanguage(finalTranslation, direction: job.direction) {
                        recentContextHistory.append(ContextPair(
                            sourceText: entry.sourceRaw,
                            translatedText: finalTranslation,
                            direction: job.direction
                        ))
                        if recentContextHistory.count > LlamaTranslator.maxContextPairs {
                            recentContextHistory.removeFirst(recentContextHistory.count - LlamaTranslator.maxContextPairs)
                        }
                    }
                } catch {
                    let interruptedByBackground = isInBackground || UIApplication.shared.applicationState == .background
                    let interruptedByModelSwitch: Bool = if case .loading = llmStatus { true } else { false }
                    if interruptedByBackground || interruptedByModelSwitch {
                        // 背景不能用 Metal GPU、或正在換翻譯模型：這句放回佇列，之後重新翻譯
                        resetTranslation(id: job.entryId)
                        pendingJobs.insert(job, at: 0)
                        break
                    }
                    if error is CancellationError {
                        finishTranslation(id: job.entryId, raw: nil)
                    } else {
                        failTranslation(id: job.entryId, failure: AppFailure(error))
                    }
                }
            }
            isLlmWorkerActive = false
            // 換模型期間跳出迴圈的句子：模型就緒後由 loadLlmModel 重新啟動佇列
        }
    }

    /// 串流中的部分譯文；該句已完成（最後結果已寫入）就忽略遲到的更新
    private func setStreamingTranslation(id: Int64, raw: String) {
        guard let index = entries.lastIndex(where: { $0.id == id }), entries[index].isTranslating else { return }
        entries[index].translationRaw = raw
        entries[index].translation = display(raw)
    }

    /// raw 為 nil 表示保留已有的部分譯文（例如被清除或取消）
    private func finishTranslation(id: Int64, raw: String?) {
        guard let index = entries.lastIndex(where: { $0.id == id }) else { return }
        if let raw {
            entries[index].translationRaw = raw
            entries[index].translation = display(raw)
        }
        entries[index].isTranslating = false
    }

    private func resetTranslation(id: Int64) {
        guard let index = entries.lastIndex(where: { $0.id == id }) else { return }
        entries[index].translationRaw = ""
        entries[index].translation = ""
        entries[index].isTranslating = true
    }

    private func failTranslation(id: Int64, failure: AppFailure) {
        guard let index = entries.lastIndex(where: { $0.id == id }) else { return }
        entries[index].isTranslating = false
        entries[index].failure = failure
    }
}
