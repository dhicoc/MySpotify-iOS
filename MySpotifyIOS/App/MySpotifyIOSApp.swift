import SwiftUI

@main
struct MySpotifyIOSApp: App {
    @State private var model: AppModel
    @StateObject private var webPlayer: WebPlayerBridge

    @MainActor
    init() {
        let session = SpotifySession()
        let bridge = WebPlayerBridge(session: session)
        let playback = PlaybackController(webPlayer: bridge)
        _webPlayer = StateObject(wrappedValue: bridge)
        _model = State(initialValue: AppModel(session: session, playback: playback))
    }

    var body: some Scene {
        WindowGroup {
            AppRootView()
                .environment(model)
                .environmentObject(webPlayer)
                .preferredColorScheme(preferredColorScheme)
        }
    }

    private var preferredColorScheme: ColorScheme? {
        switch model.preferences.colorScheme {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

