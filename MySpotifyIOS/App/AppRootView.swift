import SwiftUI

struct AppRootView: View {
    @Environment(AppModel.self) private var model
    @EnvironmentObject private var webPlayer: WebPlayerBridge
    @State private var homePath: [AppRoute] = []
    @State private var searchPath: [AppRoute] = []
    @State private var libraryPath: [AppRoute] = []
    @State private var isWebPlayerPresented = false

    var body: some View {
        @Bindable var bindableModel = model

        ZStack {
            TabView(selection: $bindableModel.selectedTab) {
                NavigationStack(path: $homePath) {
                    HomeView(path: $homePath)
                        .withAppRoutes(path: $homePath)
                }
                .tabItem { Label(LocalizedStringKey(AppTab.home.title), systemImage: AppTab.home.systemImage) }
                .tag(AppTab.home)

                NavigationStack(path: $searchPath) {
                    SearchView(path: $searchPath)
                        .withAppRoutes(path: $searchPath)
                }
                .tabItem { Label(LocalizedStringKey(AppTab.search.title), systemImage: AppTab.search.systemImage) }
                .tag(AppTab.search)

                NavigationStack(path: $libraryPath) {
                    LibraryView(path: $libraryPath)
                        .withAppRoutes(path: $libraryPath)
                }
                .tabItem { Label(LocalizedStringKey(AppTab.library.title), systemImage: AppTab.library.systemImage) }
                .tag(AppTab.library)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if model.playback.current != nil {
                    MiniPlayerView()
                }
            }

            if !model.session.isLoginPresented && !isWebPlayerPresented {
                WebPlayerContainer(webView: webPlayer.webView)
                    .frame(width: 1, height: 1)
                    .opacity(0.01)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .tint(Color.accentColor)
        .sheet(isPresented: loginBinding) {
            SpotifyLoginView()
                .environment(model)
                .environmentObject(webPlayer)
        }
        .fullScreenCover(isPresented: nowPlayingBinding) {
            NowPlayingView(showWebPlayer: {
                model.playback.isNowPlayingPresented = false
                Task {
                    try? await Task.sleep(for: .milliseconds(250))
                    isWebPlayerPresented = true
                }
            })
                .environment(model)
                .environmentObject(webPlayer)
        }
        .fullScreenCover(isPresented: $isWebPlayerPresented) {
            WebPlayerFullscreenView()
                .environment(model)
                .environmentObject(webPlayer)
        }
        .alert("MySpotify", isPresented: errorBinding) {
            Button("确定") { model.globalError = nil }
        } message: {
            Text(model.globalError ?? "")
        }
        .task(id: model.session.isSignedIn) {
            await model.loadProfile()
        }
        .task(id: model.preferences.connectReceiverEnabled && model.session.isSignedIn ? model.session.accessToken : "") {
            model.connectReceiver.update(enabled: model.preferences.connectReceiverEnabled)
        }
    }

    private var loginBinding: Binding<Bool> {
        Binding(
            get: { model.session.isLoginPresented },
            set: { model.session.isLoginPresented = $0 }
        )
    }

    private var nowPlayingBinding: Binding<Bool> {
        Binding(
            get: { model.playback.isNowPlayingPresented },
            set: { model.playback.isNowPlayingPresented = $0 }
        )
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { model.globalError != nil },
            set: { if !$0 { model.globalError = nil } }
        )
    }
}

private extension View {
    func withAppRoutes(path: Binding<[AppRoute]>) -> some View {
        navigationDestination(for: AppRoute.self) { route in
            switch route {
            case .item(let item):
                ItemDetailView(item: item, path: path)
            case .category(let item):
                CategoryView(category: item, path: path)
            case .profile(let username):
                UserProfileView(username: username, path: path)
            case .settings:
                SettingsView()
            case .recent:
                RecentView(path: path)
            case .stats:
                ListeningStatsView()
            case .dailyMix:
                DailyMixView(path: path)
            case .homeSection(let uri, let title):
                HomeSectionView(uri: uri, title: title, path: path)
            case .recognition:
                RecognitionView(path: path)
            }
        }
    }
}

