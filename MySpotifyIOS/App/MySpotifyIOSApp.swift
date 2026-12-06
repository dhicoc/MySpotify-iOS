import SwiftUI

@main
struct MySpotifyIOSApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var model: AppModel
    @StateObject private var webPlayer: WebPlayerBridge

    @MainActor
    init() {
        let session = SpotifySession()
        let bridge = WebPlayerBridge(session: session)
        let playback = PlaybackController(webPlayer: bridge)
        _webPlayer = StateObject(wrappedValue: bridge)
        let model = AppModel(session: session, playback: playback)
        model.api.renewMediaSession = { [weak bridge] token in
            await bridge?.renewIdentity(replacing: token) ?? false
        }
        _model = State(initialValue: model)
    }

    var body: some Scene {
        WindowGroup {
            AppRootView()
                .environment(model)
                .environmentObject(webPlayer)
                .preferredColorScheme(preferredColorScheme)
                .environment(\.locale, model.preferences.interfaceLanguage.locale)
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { model.playback.checkSleepTimerDeadline() }
                }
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

