import SwiftUI
import UniformTypeIdentifiers

struct BilingualSubtitleView: View {
    @ObservedObject var viewModel: SubtitleViewModel

    @State private var showModelSheet = false
    @State private var showFileImporter = false
    @State private var autoScrollEnabled = true

    private let bgColor = Color(red: 13/255, green: 15/255, blue: 20/255)
    private let barColor = Color(red: 17/255, green: 21/255, blue: 30/255)
    private let cardColor = Color(red: 21/255, green: 26/255, blue: 36/255)
    private let dividerColor = Color(red: 35/255, green: 42/255, blue: 56/255)
    private let zhColor = Color(red: 125/255, green: 211/255, blue: 252/255)
    private let enColor = Color(red: 134/255, green: 239/255, blue: 172/255)
    private let draftColor = Color(red: 154/255, green: 164/255, blue: 178/255)

    var body: some View {
        ZStack(alignment: .bottom) {
            bgColor.ignoresSafeArea()

            VStack(spacing: 0) {
                topBar
                modeSelectorBar
                statusBanners
                subtitleListArea
                bottomControlBar
            }

            if let toast = viewModel.toastMessage {
                Text(toast)
                    .font(.footnote.weight(.medium))
                    .foregroundColor(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Color.black.opacity(0.85), in: Capsule())
                    .padding(.bottom, 104)
                    .transition(.opacity)
            }
        }
        .sheet(isPresented: $showModelSheet) {
            ModelManagerSheet(
                viewModel: viewModel,
                onImportLlm: {
                    showModelSheet = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        showFileImporter = true
                    }
                }
            )
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.data, .item],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let first = urls.first {
                viewModel.importLlmModel(from: first)
            }
        }
    }

    // MARK: - Top Bar

    private var topBar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("離線即時雙語字幕")
                        .font(.headline.bold())
                        .foregroundColor(.white)
                    Text(topBarSubtitle)
                        .font(.caption)
                        .foregroundColor(Color(white: 0.62))
                        .lineLimit(1)
                }
                Spacer()

                Button {
                    showModelSheet = true
                } label: {
                    Image(systemName: "cpu")
                        .font(.system(size: 17))
                        .foregroundColor(.white.opacity(0.85))
                        .frame(width: 34, height: 34)
                }

                Button {
                    viewModel.copyFullTranscriptToClipboard()
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 16))
                        .foregroundColor(viewModel.hasTranscript ? .white.opacity(0.85) : .gray.opacity(0.4))
                        .frame(width: 34, height: 34)
                }
                .disabled(!viewModel.hasTranscript)

                if viewModel.hasTranscript {
                    ShareLink(item: viewModel.buildFormattedTranscript()) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 16))
                            .foregroundColor(.white.opacity(0.85))
                            .frame(width: 34, height: 34)
                    }
                } else {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 16))
                        .foregroundColor(.gray.opacity(0.4))
                        .frame(width: 34, height: 34)
                }

                Button {
                    viewModel.clearSubtitles()
                    autoScrollEnabled = true
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 16))
                        .foregroundColor((viewModel.hasTranscript || !viewModel.currentDraftText.isEmpty) ? .white.opacity(0.85) : .gray.opacity(0.4))
                        .frame(width: 34, height: 34)
                }
                .disabled(!viewModel.hasTranscript && viewModel.currentDraftText.isEmpty)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(barColor)

            dividerColor.frame(height: 1)
        }
    }

    private var topBarSubtitle: String {
        var parts: [String] = []
        switch viewModel.llmState {
        case .ready(let name): parts.append(name)
        case .loading: parts.append("LLM 載入中")
        case .missingModel: parts.append("未匯入 GGUF")
        case .error: parts.append("LLM 錯誤")
        case .idle: parts.append("準備中")
        }
        parts.append(viewModel.memoryProfile.summaryLabel)
        return parts.joined(separator: " · ")
    }

    // MARK: - 4-Mode Selector Bar

    private var modeSelectorBar: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(TranslationMode.allCases) { mode in
                        let selected = viewModel.activeMode == mode
                        let available = viewModel.isModeModelAvailable(mode)
                        Button {
                            viewModel.selectTranslationMode(mode)
                        } label: {
                            Text(available ? mode.shortLabel : "\(mode.shortLabel) (缺模型)")
                                .font(.caption.weight(selected ? .semibold : .regular))
                                .foregroundColor(selected ? zhColor : (available ? Color(white: 0.78) : Color(white: 0.42)))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(
                                    RoundedRectangle(cornerRadius: 10)
                                        .fill(selected ? zhColor.opacity(0.18) : Color(red: 23/255, green: 29/255, blue: 41/255))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10)
                                        .stroke(selected ? zhColor.opacity(0.7) : dividerColor, lineWidth: 1)
                                )
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .background(Color(red: 15/255, green: 19/255, blue: 28/255))

            dividerColor.frame(height: 1)
        }
    }

    // MARK: - Status Banners

    @ViewBuilder
    private var statusBanners: some View {
        VStack(spacing: 8) {
            if case .loading(let msg) = viewModel.asrState {
                progressBanner(title: "第一階段 ASR 準備中", message: msg)
            } else if case .missingModel(let msg) = viewModel.asrState {
                actionBanner(
                    title: "尚未放入 ASR 語音模型",
                    message: msg,
                    buttonTitle: "重新掃描",
                    tint: .orange
                ) {
                    viewModel.refreshAndInitializeAll()
                }
            } else if case .error(let msg) = viewModel.asrState {
                actionBanner(title: "ASR 錯誤", message: msg, buttonTitle: "重試", tint: .red) {
                    viewModel.refreshAndInitializeAll()
                }
            }

            if case .loading(let msg) = viewModel.llmState {
                progressBanner(title: "第二階段 LLM 翻譯引擎準備中", message: msg)
            } else if case .missingModel(let msg) = viewModel.llmState {
                actionBanner(
                    title: "尚未載入本地翻譯模型 (.gguf)",
                    message: msg,
                    buttonTitle: "匯入",
                    tint: .yellow
                ) {
                    showFileImporter = true
                }
            } else if case .error(let msg) = viewModel.llmState {
                actionBanner(title: "LLM 錯誤", message: msg, buttonTitle: "匯入模型", tint: .red) {
                    showFileImporter = true
                }
            }

            if let err = viewModel.errorBanner {
                actionBanner(title: "提示", message: err, buttonTitle: "關閉", tint: .red) {
                    viewModel.errorBanner = nil
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
    }

    private func progressBanner(title: String, message: String) -> some View {
        HStack(spacing: 12) {
            ProgressView().tint(zhColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption.bold()).foregroundColor(.white)
                Text(message).font(.caption2).foregroundColor(draftColor)
            }
            Spacer()
        }
        .padding(12)
        .background(cardColor, in: RoundedRectangle(cornerRadius: 12))
    }

    private func actionBanner(
        title: String,
        message: String,
        buttonTitle: String,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.caption.bold()).foregroundColor(tint)
                Text(message).font(.caption2).foregroundColor(Color(white: 0.78))
            }
            Spacer()
            Button(buttonTitle, action: action)
                .font(.caption.bold())
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(tint.opacity(0.22), in: RoundedRectangle(cornerRadius: 8))
                .foregroundColor(tint)
        }
        .padding(12)
        .background(cardColor, in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - Subtitle List

    private var subtitleListArea: some View {
        ZStack(alignment: .bottomTrailing) {
            if viewModel.entries.isEmpty && viewModel.currentDraftText.isEmpty {
                emptyPlaceholder
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 12) {
                            ForEach(viewModel.entries) { entry in
                                finalizedSubtitleCard(entry)
                                    .id(entry.id)
                            }

                            if !viewModel.currentDraftText.isEmpty {
                                liveDraftCard(viewModel.currentDraftText)
                                    .id("live_draft")
                            }

                            Color.clear
                                .frame(height: 1)
                                .id("bottom_anchor")
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 12)
                        .padding(.bottom, 72)
                    }
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 12).onChanged { value in
                            // 使用者向上滑動查看歷史記錄時暫停自動捲動
                            if value.translation.height > 15 {
                                autoScrollEnabled = false
                            }
                        }
                    )
                    .onChange(of: viewModel.entries.count) { _ in
                        if autoScrollEnabled {
                            withAnimation(.easeOut(duration: 0.15)) {
                                proxy.scrollTo("bottom_anchor", anchor: .bottom)
                            }
                        }
                    }
                    .onChange(of: viewModel.entries.last?.translatedText ?? "") { _ in
                        if autoScrollEnabled {
                            proxy.scrollTo("bottom_anchor", anchor: .bottom)
                        }
                    }
                    .onChange(of: viewModel.currentDraftText) { _ in
                        if autoScrollEnabled {
                            proxy.scrollTo("bottom_anchor", anchor: .bottom)
                        }
                    }

                    if !autoScrollEnabled {
                        Button {
                            autoScrollEnabled = true
                            withAnimation(.easeOut(duration: 0.25)) {
                                proxy.scrollTo("bottom_anchor", anchor: .bottom)
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "arrow.down")
                                Text("回到底部")
                            }
                            .font(.caption.bold())
                            .foregroundColor(.black)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(zhColor, in: Capsule())
                            .shadow(radius: 6)
                        }
                        .padding(.trailing, 16)
                        .padding(.bottom, 16)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func finalizedSubtitleCard(_ entry: SubtitleEntry) -> some View {
        let transColor = entry.direction == .enToZh ? zhColor : enColor
        return VStack(alignment: .leading, spacing: 8) {
            if viewModel.activeMode == .autoBidirectional {
                Text(entry.direction.badge)
                    .font(.caption2.bold())
                    .foregroundColor(transColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(transColor.opacity(0.15), in: RoundedRectangle(cornerRadius: 6))
            }

            // 上排：原文定稿（白色正體）
            Text(entry.sourceText)
                .font(.system(size: 19, weight: .regular))
                .foregroundColor(.white)
                .fixedSize(horizontal: false, vertical: true)

            dividerColor.frame(height: 1)

            // 下排：打字機串流翻譯
            if !entry.translatedText.isEmpty {
                Text(entry.isTranslating ? "\(entry.translatedText) ▍" : entry.translatedText)
                    .font(.system(size: 21, weight: .medium))
                    .foregroundColor(transColor)
                    .fixedSize(horizontal: false, vertical: true)
            } else if entry.isTranslating {
                HStack(spacing: 8) {
                    ProgressView().scaleEffect(0.8).tint(transColor)
                    Text("口譯翻譯中…")
                        .font(.subheadline.italic())
                        .foregroundColor(draftColor)
                }
            } else {
                Text("（請匯入本地 .gguf 模型以啟用翻譯）")
                    .font(.footnote)
                    .foregroundColor(Color(white: 0.45))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(cardColor, in: RoundedRectangle(cornerRadius: 14))
    }

    private func liveDraftCard(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle().fill(zhColor).frame(width: 8, height: 8)
                Text("即時語音草稿")
                    .font(.caption2)
                    .foregroundColor(Color(white: 0.52))
            }
            Text(text)
                .font(.system(size: 19).italic())
                .foregroundColor(draftColor)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(Color(red: 18/255, green: 22/255, blue: 32/255), in: RoundedRectangle(cornerRadius: 14))
    }

    private var emptyPlaceholder: some View {
        VStack(spacing: 10) {
            Text(viewModel.isListening ? "正在聆聽（\(viewModel.activeMode.shortLabel)）…" : "離線雙語字幕 (Apple Metal)")
                .font(.title3.bold())
                .foregroundColor(.white)
            Text(viewModel.activeMode.description)
                .font(.footnote)
                .foregroundColor(zhColor)
                .multilineTextAlignment(.center)
            Text("上排即時顯示淺灰斜體草稿，停頓約 0.45 秒定稿後，下排以 Metal GPU 逐字串流翻譯。")
                .font(.footnote)
                .foregroundColor(draftColor)
                .multilineTextAlignment(.center)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Bottom Control Bar + Live Mic Meter

    private var bottomControlBar: some View {
        VStack(spacing: 0) {
            dividerColor.frame(height: 1)

            if viewModel.isListening {
                VStack(spacing: 6) {
                    HStack {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(isMicWarning ? Color.orange : (viewModel.isSpeechDetected ? Color.green : zhColor))
                                .frame(width: 8, height: 8)
                            Text(listeningStatusText)
                                .font(.caption.weight(.medium))
                                .foregroundColor(isMicWarning ? .orange : (viewModel.isSpeechDetected ? enColor : draftColor))
                        }
                        Spacer()
                        Text("\(viewModel.activeAudioModeLabel) \(Int(viewModel.audioMeter.db)) dB")
                            .font(.caption2)
                            .foregroundColor(Color(white: 0.55))
                    }

                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color(red: 31/255, green: 39/255, blue: 54/255))
                            Capsule()
                                .fill(viewModel.isSpeechDetected ? enColor : zhColor)
                                .frame(width: max(4, geo.size.width * CGFloat(viewModel.audioMeter.level)))
                                .animation(.linear(duration: 0.06), value: viewModel.audioMeter.level)
                        }
                    }
                    .frame(height: 6)
                }
                .padding(.horizontal, 20)
                .padding(.top, 10)
            }

            Button {
                viewModel.toggleListening()
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: viewModel.isListening ? "stop.fill" : "mic.fill")
                        .font(.system(size: 18, weight: .bold))
                    Text(viewModel.isListening ? "停止收音" : "開始即時字幕")
                        .font(.headline.bold())
                }
                .foregroundColor(viewModel.isListening ? .white : .black)
                .frame(maxWidth: .infinity)
                .frame(height: 52)
                .background(
                    viewModel.isListening ? Color.red : (viewModel.canStartListening ? zhColor : Color.gray.opacity(0.4)),
                    in: Capsule()
                )
            }
            .disabled(!viewModel.canStartListening && !viewModel.isListening)
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .background(barColor)
    }

    private var isMicWarning: Bool {
        viewModel.isAudioInterrupted || viewModel.audioMeter.isDeadSilent
    }

    private var listeningStatusText: String {
        if viewModel.isAudioInterrupted {
            return "收音被來電／Siri 中斷，結束後自動恢復"
        }
        if viewModel.audioMeter.isDeadSilent {
            return "麥克風無輸入訊號（全靜音）"
        }
        return viewModel.isSpeechDetected ? "偵測到人聲，辨識中…" : "收音中（等待說話）"
    }
}

// MARK: - Model Manager Sheet

private struct ModelManagerSheet: View {
    @ObservedObject var viewModel: SubtitleViewModel
    let onImportLlm: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("裝置硬體與自動配置") {
                    Text(viewModel.memoryProfile.summaryLabel)
                        .font(.subheadline)
                    Text(
                        viewModel.memoryProfile.isCompactMemoryDevice
                            ? "偵測為 8GB 以下 RAM 機型（如 iPhone 15 / 14 系列及更早），已自動優化 KV Cache，建議搭配 Qwen3-0.6B-Q4_K_M 或 Qwen3-1.7B-Q4_K_M。"
                            : "偵測為 8GB 以上 RAM 機型（如 iPhone 15 Pro 及更新），已啟用完整 Metal GPU 與 2048 Context，建議 Qwen3-1.7B-Q4_K_M。"
                    )
                    .font(.caption)
                    .foregroundColor(.secondary)
                    if viewModel.memoryProfile.appMemoryBudgetBytes > 0 {
                        Text("iOS 給本 App 的記憶體上限約 \(DeviceMemoryProfile.gbText(viewModel.memoryProfile.appMemoryBudgetBytes))，超過會被系統強制關閉；放不下的模型會標示並停用。")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }

                Section("第一階段 ASR（我的 iPhone → 離線雙語字幕 → asr/）") {
                    rowStatus("Silero VAD (silero_vad.onnx)", ready: viewModel.hasVadModel)
                    rowStatus("Moonshine-Medium-EN (英→繁中 專業)", ready: viewModel.hasMoonshineModel)
                    rowStatus("SenseVoice-Small (極速 / 中→英 / 自動)", ready: viewModel.hasSenseVoiceModel)
                    Button("重新掃描「檔案」App 模型資料夾") {
                        viewModel.refreshAndInitializeAll()
                        dismiss()
                    }
                }

                Section("第二階段 LLM（llm/*.gguf）") {
                    if viewModel.availableLlmModels.isEmpty {
                        Text("尚未發現 .gguf 模型檔，請點下方匯入或直接放進「檔案」App 的 llm/ 資料夾。")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(viewModel.availableLlmModels, id: \.self) { url in
                            let selected = url.lastPathComponent == viewModel.activeLlmModelName
                            let fits = viewModel.canLoadLlmModel(url)
                            Button {
                                Task {
                                    await viewModel.loadLlmModel(at: url)
                                    dismiss()
                                }
                            } label: {
                                HStack {
                                    VStack(alignment: .leading) {
                                        Text(url.lastPathComponent).foregroundColor(fits ? .primary : .secondary)
                                        Text(fits ? fileSizeLabel(url) : "\(fileSizeLabel(url)) · 超出本機記憶體上限")
                                            .font(.caption2)
                                            .foregroundColor(fits ? .secondary : .orange)
                                    }
                                    Spacer()
                                    if selected {
                                        Image(systemName: "checkmark.circle.fill").foregroundColor(.green)
                                    }
                                }
                            }
                            .disabled(!fits)
                        }
                    }

                    Button {
                        onImportLlm()
                    } label: {
                        Label("從「檔案」匯入 .gguf 模型", systemImage: "folder.badge.plus")
                    }
                }
            }
            .navigationTitle("本地模型管理")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private func rowStatus(_ name: String, ready: Bool) -> some View {
        HStack {
            Text(name).font(.subheadline)
            Spacer()
            Text(ready ? "已就緒" : "未放置")
                .font(.caption.bold())
                .foregroundColor(ready ? .green : .orange)
        }
    }

    private func fileSizeLabel(_ url: URL) -> String {
        let bytes = ModelStorageManager.shared.fileSize(of: url)
        return "\(bytes / (1024 * 1024)) MB"
    }
}
