import SwiftUI
import UIKit

/// 字幕首頁：上方選翻譯方向，中間是雙語字幕（新的在下面），下方是麥克風與字級、逐字稿
struct BilingualSubtitleView: View {
    @ObservedObject var viewModel: SubtitleViewModel
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    @State private var showSettings = false
    @State private var showImporter = false
    @State private var showClearConfirm = false
    @State private var followLatest = true

    private var s: Strings { settings.strings }
    private var isLandscape: Bool { verticalSizeClass == .compact }

    var body: some View {
        ZStack(alignment: .bottom) {
            Theme.background.ignoresSafeArea()

            if isLandscape {
                landscapeLayout
            } else {
                portraitLayout
            }

            if let toast = viewModel.toast {
                ToastView(text: toastText(toast))
                    .padding(.bottom, isLandscape ? 16 : 132)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: viewModel.toast)
        .foregroundColor(Theme.textPrimary)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .chineseTypesetting(settings.uiLanguage.locale)
        .onChange(of: viewModel.toast) { toast in
            if let toast { UIAccessibility.post(notification: .announcement, argument: toastText(toast)) }
        }
        .sheet(isPresented: $showSettings) {
            SettingsView(viewModel: viewModel)
                .environmentObject(settings)
                .environment(\.locale, settings.uiLanguage.locale)
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.data, .item], allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first {
                viewModel.importLlmModel(from: url)
            }
        }
        .confirmationDialog(s.clearConfirmTitle, isPresented: $showClearConfirm, titleVisibility: .visible) {
            Button(s.clearCaptions, role: .destructive) {
                viewModel.clearSubtitles()
                followLatest = true
            }
            Button(s.cancel, role: .cancel) {}
        } message: {
            Text(s.clearConfirmMessage)
        }
    }

    // MARK: - 版面

    private var portraitLayout: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(s.appTitle)
                    .font(.title3.weight(.bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .accessibilityAddTraits(.isHeader)
                OfflineBadge(text: s.offlineBadge)
                Spacer(minLength: 8)
                settingsButton
            }
            .padding(.leading, 20)
            .padding(.trailing, 8)
            .padding(.top, 4)

            DirectionCard(viewModel: viewModel, s: s)
                .padding(.horizontal, 16)
                .padding(.top, 6)

            bannerStack
                .padding(.horizontal, 16)

            captionArea(showIllustration: true)

            StatusRow(viewModel: viewModel, s: s)
                .padding(.horizontal, 20)
                .frame(minHeight: 28)

            HStack(spacing: 0) {
                sizeButton
                Spacer(minLength: 12)
                micButton(diameter: 80)
                Spacer(minLength: 12)
                transcriptButton
            }
            .padding(.horizontal, 28)
            .padding(.top, 8)
            .padding(.bottom, 10)
        }
    }

    private var landscapeLayout: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                DirectionCard(viewModel: viewModel, s: s)
                    .frame(maxWidth: 480)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                bannerStack
                    .padding(.horizontal, 16)
                captionArea(showIllustration: false)
                StatusRow(viewModel: viewModel, s: s)
                    .padding(.horizontal, 20)
                    .frame(minHeight: 28)
                    .padding(.bottom, 4)
            }

            VStack(spacing: 0) {
                settingsButton
                    .padding(.top, 4)
                Spacer(minLength: 8)
                micButton(diameter: 72)
                Spacer(minLength: 8)
                VStack(spacing: 12) {
                    sizeButton
                    transcriptButton
                }
                .padding(.bottom, 8)
            }
            .frame(width: 96)
        }
    }

    // MARK: - 按鈕

    private var settingsButton: some View {
        Button {
            showSettings = true
        } label: {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: 20, weight: .semibold))
                .foregroundColor(Theme.icon)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(s.settings)
        .accessibilityIdentifier("settingsButton")
    }

    private var sizeName: String {
        switch settings.captionSize {
        case .small: return s.sizeSmall
        case .medium: return s.sizeMedium
        case .large: return s.sizeLarge
        }
    }

    private var sizeButton: some View {
        Button {
            settings.captionSize = settings.captionSize.next
        } label: {
            VStack(spacing: 1) {
                Text(verbatim: "Aa")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundColor(Theme.icon)
                Text(sizeName)
                    .font(.system(size: 11))
                    .foregroundColor(Theme.textSecondary)
            }
            .squareControl()
        }
        .accessibilityLabel(s.captionSizeLabel(sizeName))
        .accessibilityIdentifier("captionSizeButton")
    }

    private func micButton(diameter: CGFloat) -> some View {
        MicButton(
            isListening: viewModel.isListening,
            isEnabled: viewModel.isListening || viewModel.canStartListening,
            label: viewModel.isListening ? s.micStop : s.micStart,
            diameter: diameter
        ) {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            viewModel.toggleListening()
        }
    }

    private var transcriptButton: some View {
        Menu {
            Button {
                viewModel.copyTranscriptToClipboard()
            } label: {
                Label(s.copyAll, systemImage: "doc.on.doc")
            }
            Button {
                ShareSheet.present(text: viewModel.transcriptText())
            } label: {
                Label(s.share, systemImage: "square.and.arrow.up")
            }
            Divider()
            Button(role: .destructive) {
                showClearConfirm = true
            } label: {
                Label(s.clearCaptions, systemImage: "trash")
            }
        } label: {
            VStack(spacing: 2) {
                Image(systemName: "doc.text")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundColor(Theme.icon)
                Text(s.transcript)
                    .font(.system(size: 11))
                    .foregroundColor(Theme.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .squareControl()
        }
        .disabled(!viewModel.hasTranscript)
        .opacity(viewModel.hasTranscript ? 1 : 0.4)
        .accessibilityLabel(s.transcript)
        .accessibilityIdentifier("transcriptMenu")
    }

    // MARK: - 提示橫幅

    @ViewBuilder
    private var bannerStack: some View {
        let banners = currentBanners
        if !banners.isEmpty {
            VStack(spacing: 8) {
                ForEach(banners) { banner in
                    BannerView(banner: banner, dismissLabel: s.dismiss)
                }
            }
            .padding(.top, 10)
        }
    }

    /// 「檔案」App 裡看到的資料夾路徑
    private func filesPath(_ folder: String) -> String {
        s.filesPath(appName, folder)
    }

    private var memoryBudgetText: String {
        DeviceMemoryProfile.gbText(viewModel.memoryProfile.appMemoryBudgetBytes)
    }

    private var currentBanners: [Banner] {
        var list: [Banner] = []
        let rescan = { viewModel.rescanModels() }
        let importModel = { showImporter = true }

        switch viewModel.asrStatus {
        case .loading:
            list.append(Banner(id: "asr", kind: .progress, title: s.loadingSpeechModel))
        case .missingVad:
            list.append(Banner(id: "asr", kind: .warning, title: s.speechModelMissing,
                               detail: s.speechModelMissingVad(filesPath("asr")), actionTitle: s.rescan, action: rescan))
        case .missingEngine:
            list.append(Banner(id: "asr", kind: .warning, title: s.speechModelMissing,
                               detail: s.speechModelMissingEngine(filesPath("asr")), actionTitle: s.rescan, action: rescan))
        case .failed(let failure):
            list.append(Banner(id: "asr", kind: .error, title: s.speechModelFailed,
                               detail: failure.message(s), actionTitle: s.retry, action: rescan))
        case .idle, .ready:
            break
        }

        if let importing = viewModel.importingModelName {
            list.append(Banner(id: "import", kind: .progress, title: s.importingModel, trailing: importing))
        }
        switch viewModel.llmStatus {
        case .loading(let model):
            list.append(Banner(id: "llm", kind: .progress, title: s.loadingTranslationModel,
                               detail: s.loadingTranslationDetail, trailing: model))
        case .missing:
            list.append(Banner(id: "llm", kind: .warning, title: s.translationModelMissing,
                               detail: s.translationModelMissingDetail, actionTitle: s.importModel, action: importModel))
        case .allTooLarge(let count):
            list.append(Banner(id: "llm", kind: .warning, title: s.translationModelMissing,
                               detail: s.translationModelsTooLarge(count, memoryBudgetText),
                               actionTitle: s.importModel, action: importModel))
        case .notEnoughMemory(let model, let need):
            list.append(Banner(id: "llm", kind: .warning, title: s.translationModelMissing,
                               detail: s.notEnoughMemory(model, DeviceMemoryProfile.gbText(need), memoryBudgetText),
                               actionTitle: s.importModel, action: importModel))
        case .failed(let failure):
            list.append(Banner(id: "llm", kind: .error, title: s.translationModelFailed,
                               detail: failure.message(s), actionTitle: s.importModel, action: importModel))
        case .idle, .ready:
            break
        }

        if let notice = viewModel.notice {
            var banner = Banner(id: "notice", kind: .error, title: noticeText(notice))
            banner.dismiss = { viewModel.notice = nil }
            if notice == .micDenied || notice == .micNeeded {
                banner.actionTitle = s.openSettings
                banner.action = {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
            }
            list.append(banner)
        }
        return list
    }

    /// 手機上顯示的 App 名稱（「檔案」App 的資料夾名稱與 iPhone 設定裡的名稱都依手機語言）
    private var appName: String {
        let info = Bundle.main.localizedInfoDictionary ?? Bundle.main.infoDictionary ?? [:]
        return (info["CFBundleDisplayName"] as? String) ?? s.appTitle
    }

    private func noticeText(_ notice: Notice) -> String {
        switch notice {
        case .micDenied: return s.micDenied(appName)
        case .micNeeded: return s.micNeeded(appName)
        case .speechNotReady: return s.speechNotReady
        case .cannotStartListening(let failure): return s.cannotStartListening(failure.message(s))
        case .cannotResumeListening(let failure): return s.cannotResumeListening(failure.message(s))
        case .notEnoughMemory(let model, let need):
            return s.notEnoughMemory(model, DeviceMemoryProfile.gbText(need), memoryBudgetText)
        case .importFailed(let failure): return s.importFailed(failure.message(s))
        }
    }

    private func toastText(_ toast: Toast) -> String {
        switch toast {
        case .copiedTranscript: return s.copiedTranscript
        case .importedAndLoaded(let name): return s.importedAndLoaded(name)
        }
    }

    // MARK: - 字幕

    private func captionArea(showIllustration: Bool) -> some View {
        GeometryReader { geo in
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        if viewModel.entries.isEmpty && viewModel.draftText.isEmpty {
                            EmptyCaptionsView(
                                title: viewModel.isListening ? s.emptyListeningTitle : s.emptyTitle,
                                lines: [s.emptyLine1, s.emptyLine2],
                                showIllustration: showIllustration
                            )
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: max(0, geo.size.height - 24))
                        }
                        ForEach(viewModel.entries) { entry in
                            CaptionRow(
                                entry: entry,
                                isNewest: entry.id == viewModel.entries.last?.id,
                                showDirectionBadge: viewModel.activeMode == .autoBidirectional,
                                size: settings.captionSize,
                                script: settings.chineseScript,
                                translationAvailable: viewModel.isTranslationAvailable,
                                s: s
                            )
                            .id(entry.id)
                        }
                        if !viewModel.draftText.isEmpty {
                            DraftRow(text: viewModel.draftText, badge: s.draftBadge,
                                     size: settings.captionSize, script: settings.chineseScript)
                                .id("draft")
                        }
                        Color.clear
                            .frame(height: 1)
                            .id("bottom")
                            .onAppear { followLatest = true }
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .frame(minHeight: geo.size.height, alignment: .bottom)
                }
                .simultaneousGesture(
                    DragGesture(minimumDistance: 10).onChanged { value in
                        // 往下拖＝往回看舊字幕：暫停自動捲到最新
                        if value.translation.height > 12 { followLatest = false }
                    }
                )
                .onChange(of: viewModel.entries.count) { _ in scrollToLatest(proxy, animated: true) }
                .onChange(of: viewModel.entries.last?.translation) { _ in scrollToLatest(proxy, animated: false) }
                .onChange(of: viewModel.draftText) { _ in scrollToLatest(proxy, animated: false) }
                .onChange(of: settings.captionSize) { _ in scrollToLatest(proxy, animated: false) }
                .overlay(alignment: .bottomTrailing) {
                    if !followLatest && viewModel.hasTranscript {
                        Button {
                            followLatest = true
                            withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("bottom", anchor: .bottom) }
                        } label: {
                            Label(s.jumpToLatest, systemImage: "arrow.down")
                                .font(.footnote.weight(.bold))
                                .foregroundColor(Theme.onAccent)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 9)
                                .background(Capsule().fill(Theme.accent))
                        }
                        .padding(.trailing, 16)
                        .padding(.bottom, 10)
                        .accessibilityIdentifier("jumpToLatest")
                    }
                }
            }
        }
    }

    private func scrollToLatest(_ proxy: ScrollViewProxy, animated: Bool) {
        guard followLatest else { return }
        if animated {
            withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo("bottom", anchor: .bottom) }
        } else {
            proxy.scrollTo("bottom", anchor: .bottom)
        }
    }
}

// MARK: - 翻譯方向

private struct DirectionCard: View {
    @ObservedObject var viewModel: SubtitleViewModel
    let s: Strings

    private var direction: TranslationDirectionPreference {
        viewModel.activeMode?.direction ?? viewModel.settings.direction
    }

    private func names(_ direction: TranslationDirectionPreference) -> (from: String, to: String) {
        switch direction {
        case .zhToEn: return (s.chinese, s.english)
        case .enToZh: return (s.english, s.chinese)
        case .auto: return (s.autoSource, s.autoTarget)
        }
    }

    private func optionTitle(_ direction: TranslationDirectionPreference) -> String {
        switch direction {
        case .zhToEn: return s.directionZhToEn
        case .enToZh: return s.directionEnToZh
        case .auto: return s.directionAuto
        }
    }

    var body: some View {
        let current = names(direction)
        HStack(spacing: 0) {
            directionMenu {
                column(caption: s.captionFrom, value: current.from, highlighted: false)
            }
            .accessibilityIdentifier("directionFrom")
            centerControl
            directionMenu {
                column(caption: s.captionTo, value: current.to, highlighted: true)
            }
            .accessibilityIdentifier("directionTo")
        }
        .frame(minHeight: 60)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.cardBorder, lineWidth: 1))
    }

    private func directionMenu<Content: View>(@ViewBuilder label: () -> Content) -> some View {
        Menu {
            ForEach([TranslationDirectionPreference.zhToEn, .enToZh, .auto]) { option in
                Button {
                    viewModel.settings.direction = option
                } label: {
                    if option == direction {
                        Label(optionTitle(option), systemImage: "checkmark")
                    } else {
                        Text(optionTitle(option))
                        if !viewModel.isDirectionAvailable(option) {
                            Text(s.needsSenseVoice)
                        }
                    }
                }
                .disabled(!viewModel.isDirectionAvailable(option))
            }
        } label: {
            label()
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(s.directionMenu)
        .accessibilityValue(optionTitle(direction))
    }

    private func column(caption: String, value: String, highlighted: Bool) -> some View {
        VStack(spacing: 1) {
            Text(caption)
                .font(.caption)
                .foregroundColor(Theme.textTertiary)
            Text(value)
                .font(.headline.weight(.bold))
                .foregroundColor(highlighted ? Theme.accent : Theme.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 6)
    }

    @ViewBuilder
    private var centerControl: some View {
        if direction == .auto {
            Image(systemName: "arrow.left.arrow.right")
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(Theme.textSecondary)
                .frame(width: 56, height: 44)
                .accessibilityHidden(true)
        } else {
            let opposite: TranslationDirectionPreference = direction == .zhToEn ? .enToZh : .zhToEn
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                viewModel.swapDirection()
            } label: {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(Theme.accent)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(Theme.control))
                    .overlay(Circle().stroke(Theme.controlBorder, lineWidth: 1))
            }
            .frame(width: 56)
            .disabled(!viewModel.isDirectionAvailable(opposite))
            .accessibilityLabel(s.swapLanguages)
            .accessibilityIdentifier("swapButton")
        }
    }
}

// MARK: - 字幕列

private struct CaptionRow: View {
    let entry: SubtitleEntry
    let isNewest: Bool
    let showDirectionBadge: Bool
    let size: CaptionSize
    let script: ChineseScript
    let translationAvailable: Bool
    let s: Strings

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if showDirectionBadge {
                Text(entry.direction.badge(s))
                    .font(.caption2.weight(.bold))
                    .foregroundColor(Theme.accent)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Theme.accent.opacity(0.14)))
            }
            Text(entry.source)
                .font(.system(size: size.sourcePointSize))
                .foregroundColor(Theme.captionSource)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
            translation
        }
        .chineseTypesetting(script.locale)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("captionRow")
    }

    @ViewBuilder
    private var translation: some View {
        let font = Font.system(size: size.translationPointSize, weight: .medium)
        if !entry.translation.isEmpty {
            if entry.isTranslating {
                StreamingText(text: entry.translation, font: font, color: isNewest ? Theme.captionNewest : Theme.captionOlder)
            } else {
                Text(entry.translation)
                    .font(font)
                    .foregroundColor(isNewest ? Theme.captionNewest : Theme.captionOlder)
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        } else if entry.isTranslating {
            Text(s.translating)
                .font(.system(size: size.sourcePointSize))
                .foregroundColor(Theme.textSecondary)
        } else if let failure = entry.failure {
            Text(s.translationFailed(failure.message(s)))
                .font(.footnote)
                .foregroundColor(Theme.warning)
        } else if !translationAvailable {
            Text(s.noTranslationModel)
                .font(.footnote)
                .foregroundColor(Theme.textSecondary)
        }
    }
}

/// 串流中的譯文，結尾有閃爍游標（開啟「減少動態效果」時不閃）
private struct StreamingText: View {
    let text: String
    let font: Font
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let caretOn = reduceMotion || Int(context.date.timeIntervalSinceReferenceDate * 2) % 2 == 0
            (Text(text).foregroundColor(color) + Text(verbatim: " ▍").foregroundColor(caretOn ? Theme.accent : .clear))
                .font(font)
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct DraftRow: View {
    let text: String
    let badge: String
    let size: CaptionSize
    let script: ChineseScript

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(badge)
                .font(.caption.weight(.bold))
                .foregroundColor(Theme.onAccent)
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.accent))
            Text(text)
                .font(.system(size: size.sourcePointSize + 1))
                .foregroundColor(Theme.draft)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .chineseTypesetting(script.locale)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("draftRow")
    }
}

private struct EmptyCaptionsView: View {
    let title: String
    let lines: [String]
    let showIllustration: Bool

    var body: some View {
        VStack(spacing: 16) {
            if showIllustration {
                BubblesIllustration()
                    .frame(width: 96, height: 80)
                    .accessibilityHidden(true)
            }
            Text(title)
                .font(.title2.weight(.bold))
                .multilineTextAlignment(.center)
            Text(lines.joined(separator: "\n"))
                .font(.subheadline)
                .foregroundColor(Theme.textSecondary)
                .multilineTextAlignment(.center)
                .lineSpacing(5)
        }
        .padding(.horizontal, 12)
        .accessibilityElement(children: .combine)
    }
}

/// 兩個對話泡泡（原文白、譯文青），與互動原型相同
private struct BubblesIllustration: View {
    var body: some View {
        Canvas { context, _ in
            func rounded(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> Path {
                Path(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: r)
            }
            func triangle(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint) -> Path {
                var path = Path()
                path.move(to: a)
                path.addLine(to: b)
                path.addLine(to: c)
                path.closeSubpath()
                return path
            }
            let light = Color(hex: 0xE8EEF7)
            context.fill(rounded(6, 6, 56, 40, 12), with: .color(light))
            context.fill(triangle(CGPoint(x: 18, y: 44), CGPoint(x: 16, y: 58), CGPoint(x: 30, y: 46)), with: .color(light))
            context.fill(rounded(34, 26, 56, 40, 12), with: .color(Theme.accent))
            context.fill(triangle(CGPoint(x: 78, y: 64), CGPoint(x: 80, y: 76), CGPoint(x: 68, y: 66)), with: .color(Theme.accent))
            let lineDark = Color(hex: 0x1C2538)
            context.fill(rounded(16, 18, 30, 5, 2.5), with: .color(lineDark))
            context.fill(rounded(16, 28, 20, 5, 2.5), with: .color(lineDark))
            context.fill(rounded(44, 38, 34, 5, 2.5), with: .color(Theme.background))
            context.fill(rounded(44, 48, 24, 5, 2.5), with: .color(Theme.background))
        }
    }
}

// MARK: - 狀態列

private struct StatusRow: View {
    @ObservedObject var viewModel: SubtitleViewModel
    let s: Strings

    private var direction: TranslationDirectionPreference {
        viewModel.activeMode?.direction ?? viewModel.settings.direction
    }

    private var status: (text: String, dot: Color) {
        if viewModel.isListening {
            if viewModel.isAudioInterrupted { return (s.statusInterrupted, Theme.warning) }
            if viewModel.isMicSilent { return (s.statusNoInput, Theme.warning) }
            switch direction {
            case .zhToEn: return (s.statusListening(s.chinese, s.english), Theme.accent)
            case .enToZh: return (s.statusListening(s.english, s.chinese), Theme.accent)
            case .auto: return (s.statusListeningAuto, Theme.accent)
            }
        }
        switch viewModel.asrStatus {
        case .ready: return (viewModel.hasTranscript ? s.statusPaused : s.statusReady, Theme.idleDot)
        case .idle, .loading: return (s.statusLoading, Theme.idleDot)
        case .missingVad, .missingEngine: return (s.statusNeedsModel, Theme.warning)
        case .failed: return (s.speechModelFailed, Theme.warning)
        }
    }

    var body: some View {
        let status = status
        HStack(spacing: 8) {
            Circle()
                .fill(status.dot)
                .frame(width: 8, height: 8)
            Text(status.text)
                .font(.footnote)
                .foregroundColor(Theme.textMuted)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .accessibilityIdentifier("statusText")
            Spacer(minLength: 8)
            LevelBars(level: viewModel.level, isActive: viewModel.isListening && !viewModel.isAudioInterrupted)
        }
    }
}

/// 五格音量條（只有它跟著每 64ms 的音量更新重畫）
private struct LevelBars: View {
    @ObservedObject var level: AudioLevelMonitor
    let isActive: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let weights: [CGFloat] = [0.55, 0.85, 1.0, 0.8, 0.6]

    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<5, id: \.self) { index in
                Capsule()
                    .fill(isActive ? Theme.accent : Theme.meterIdle)
                    .frame(width: 4, height: isActive ? 4 + CGFloat(level.meter.level) * 20 * Self.weights[index] : 4)
            }
        }
        .frame(height: 24)
        .animation(reduceMotion ? nil : .linear(duration: 0.08), value: level.meter.level)
        .accessibilityHidden(true)
    }
}

// MARK: - 共用元件

private struct OfflineBadge: View {
    let text: String

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(Theme.okDot)
                .frame(width: 6, height: 6)
            Text(text)
                .font(.caption.weight(.medium))
                .lineLimit(1)
        }
        .foregroundColor(Theme.okText)
        .padding(.horizontal, 10)
        .padding(.vertical, 3)
        .background(Capsule().fill(Theme.okBackground))
        .fixedSize()
    }
}

private struct MicButton: View {
    let isListening: Bool
    let isEnabled: Bool
    let label: String
    let diameter: CGFloat
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            ZStack {
                if isListening && !reduceMotion {
                    PulseRing()
                }
                Circle()
                    .fill(isListening ? Theme.accent : Theme.card)
                Circle()
                    .stroke(Theme.accent, lineWidth: 2)
                Image(systemName: isListening ? "pause.fill" : "mic.fill")
                    .font(.system(size: diameter * 0.36, weight: .semibold))
                    .foregroundColor(isListening ? Theme.onAccent : Theme.accent)
            }
            .frame(width: diameter, height: diameter)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.4)
        .accessibilityLabel(label)
        .accessibilityIdentifier("micButton")
    }
}

/// 收音中麥克風外圈的擴散光環（最多放大 1.3 倍：直式不壓到上方狀態列文字，橫式不超出 96pt 側欄）
private struct PulseRing: View {
    @State private var expanded = false

    var body: some View {
        Circle()
            .stroke(Theme.accent, lineWidth: 2)
            .scaleEffect(expanded ? 1.3 : 1)
            .opacity(expanded ? 0 : 0.6)
            .onAppear {
                withAnimation(.easeOut(duration: 1.6).repeatForever(autoreverses: false)) {
                    expanded = true
                }
            }
            .accessibilityHidden(true)
    }
}

private struct ToastView: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.footnote.weight(.semibold))
            .foregroundColor(Theme.textPrimary)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Capsule().fill(Color(hex: 0x1E293B)))
            .overlay(Capsule().stroke(Theme.controlBorder, lineWidth: 1))
            .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
            .padding(.horizontal, 24)
            .accessibilityIdentifier("toast")
    }
}

struct Banner: Identifiable {
    enum Kind {
        case progress
        case warning
        case error
    }

    let id: String
    let kind: Kind
    let title: String
    var detail: String? = nil
    var trailing: String? = nil
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil
    var dismiss: (() -> Void)? = nil
}

struct BannerView: View {
    let banner: Banner
    let dismissLabel: String

    private var style: Theme.BannerStyle {
        switch banner.kind {
        case .progress: return Theme.infoBanner
        case .warning: return Theme.warningBanner
        case .error: return Theme.errorBanner
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            icon
                .frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(banner.title)
                        .font(.subheadline.weight(banner.detail == nil && banner.kind == .error ? .regular : .bold))
                        .foregroundColor(banner.detail == nil && banner.kind == .error ? style.text : style.title)
                        .fixedSize(horizontal: false, vertical: true)
                    if let trailing = banner.trailing {
                        Spacer(minLength: 4)
                        Text(trailing)
                            .font(.caption)
                            .foregroundColor(style.text)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                if let detail = banner.detail {
                    Text(detail)
                        .font(.footnote)
                        .foregroundColor(style.text)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let actionTitle = banner.actionTitle, let action = banner.action {
                    Button(actionTitle, action: action)
                        .font(.footnote.weight(.bold))
                        .foregroundColor(style.title)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 30)
                        .background(Capsule().fill(style.title.opacity(0.16)))
                        .padding(.top, 6)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let dismiss = banner.dismiss {
                Button(action: dismiss) {
                    Image(systemName: "xmark")
                        .font(.footnote.weight(.bold))
                        .foregroundColor(style.text)
                        .frame(width: 30, height: 30)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(dismissLabel)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(style.background))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(style.border, lineWidth: 1))
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var icon: some View {
        switch banner.kind {
        case .progress:
            ProgressView()
                .tint(style.title)
        case .warning:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(style.title)
        case .error:
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundColor(style.title)
        }
    }
}

private extension View {
    /// 56×56 圓角方形按鈕底；內容左右各留 4pt，較長的英文標籤（如 Transcript）會自動縮小而不貼邊
    func squareControl() -> some View {
        padding(.horizontal, 4)
            .frame(width: 56, height: 56)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.cardBorder, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// 系統分享面板（在按下時才產生逐字稿，避免每次畫面更新都重算）
enum ShareSheet {
    @MainActor
    static func present(text: String) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let window = scenes.flatMap(\.windows).first(where: \.isKeyWindow),
              var top = window.rootViewController else { return }
        while let presented = top.presentedViewController { top = presented }
        let controller = UIActivityViewController(activityItems: [text], applicationActivities: nil)
        controller.popoverPresentationController?.sourceView = top.view
        controller.popoverPresentationController?.sourceRect = CGRect(
            x: top.view.bounds.midX, y: top.view.bounds.maxY - 80, width: 0, height: 0
        )
        top.present(controller, animated: true)
    }
}
