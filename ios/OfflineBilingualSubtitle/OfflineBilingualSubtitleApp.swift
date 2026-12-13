import SwiftUI

@main
struct OfflineBilingualSubtitleApp: App {
    @StateObject private var viewModel = SubtitleViewModel()

    var body: some Scene {
        WindowGroup {
            BilingualSubtitleView(viewModel: viewModel)
                .preferredColorScheme(.dark)
        }
    }
}
