import SwiftUI

@main
struct PlaylistBridgeApp: App {
    @State private var container = AppContainer()

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .environment(container)
                .environment(container.localization)
                .environment(\.locale, container.localization.effectiveLocale)
                .onOpenURL { _ in
                    // Reserved for OAuth redirect / deep link fallback handling.
                }
        }
    }
}
