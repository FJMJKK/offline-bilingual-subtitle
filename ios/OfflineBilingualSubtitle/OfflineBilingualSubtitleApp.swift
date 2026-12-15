import SwiftUI

@main
struct OfflineBilingualSubtitleApp: App {
    @StateObject private var viewModel = SubtitleViewModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            BilingualSubtitleView(viewModel: viewModel)
                .preferredColorScheme(.dark)
        }
        .onChange(of: scenePhase) { phase in
            viewModel.handleScenePhaseChange(phase)
        }
    }
}
