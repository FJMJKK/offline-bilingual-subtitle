import SwiftUI

@main
struct OfflineBilingualSubtitleApp: App {
    @StateObject private var settings: AppSettings
    @StateObject private var viewModel: SubtitleViewModel
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let settings = AppSettings()
        _settings = StateObject(wrappedValue: settings)
        _viewModel = StateObject(wrappedValue: SubtitleViewModel(settings: settings))
        Theme.configureAppearance()
    }

    var body: some Scene {
        WindowGroup {
            BilingualSubtitleView(viewModel: viewModel)
                .environmentObject(settings)
                .environment(\.locale, settings.uiLanguage.locale)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
        }
        .onChange(of: scenePhase) { phase in
            viewModel.handleScenePhaseChange(phase)
        }
    }
}
