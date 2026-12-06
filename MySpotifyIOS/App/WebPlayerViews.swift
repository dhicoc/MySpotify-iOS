import AVKit
import SwiftUI
import WebKit

struct WebPlayerContainer: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

struct SpotifyLoginSurface: View {
    let store: WKWebsiteDataStore
    let session: SpotifySession
    let onSignedIn: @MainActor () -> Void
    @State private var lastError: String?
    @State private var attempt = UUID()

    var body: some View {
        VStack(spacing: 0) {
            Text("登录 Spotify")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("spotify-login-title")
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 68)
                .frame(minHeight: 48)
                .overlay(alignment: .leading) {
                    Button("关闭") { session.isLoginPresented = false }
                        .padding(.leading)
                        .accessibilityIdentifier("spotify-login-close")
                }
            Divider()
            SpotifyLoginWebView(store: store, session: session, onSignedIn: onSignedIn, lastError: $lastError)
                .id(attempt)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .top) {
                    if let lastError {
                        VStack {
                            Text(lastError).font(.footnote)
                            Button("重新加载登录页") {
                                self.lastError = nil
                                attempt = UUID()
                            }
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity)
                        .background(Color(uiColor: .systemBackground))
                    }
                }
        }
        .background(Color(uiColor: .systemBackground))
    }
}

private struct SpotifyLoginWebView: UIViewRepresentable {
    let store: WKWebsiteDataStore
    let session: SpotifySession
    let onSignedIn: @MainActor () -> Void
    @Binding var lastError: String?

    func makeCoordinator() -> Coordinator {
        Coordinator(session: session, onSignedIn: onSignedIn, lastError: $lastError)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = store
        configuration.userContentController.add(context.coordinator, name: "identity")
        configuration.userContentController.addUserScript(WKUserScript(
            source: WebPlayerBridge.identityScript, injectionTime: .atDocumentStart, forMainFrameOnly: true
        ))
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.accessibilityIdentifier = "spotify-login-webview"
        view.navigationDelegate = context.coordinator
        context.coordinator.view = view
        let url = URL(string: "https://accounts.spotify.com/login?continue=https%3A%2F%2Fopen.spotify.com%2F")!
        view.load(URLRequest(url: url))
        return view
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        coordinator.view = nil
        uiView.navigationDelegate = nil
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "identity")
        uiView.stopLoading()
    }

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        weak var view: WKWebView?
        private let session: SpotifySession
        private let onSignedIn: @MainActor () -> Void
        @Binding private var lastError: String?

        init(session: SpotifySession, onSignedIn: @escaping @MainActor () -> Void, lastError: Binding<String?>) {
            self.session = session
            self.onSignedIn = onSignedIn
            _lastError = lastError
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            let origin = message.frameInfo.securityOrigin
            guard let view, message.webView === view, message.name == "identity",
                  message.frameInfo.isMainFrame, origin.protocol == "https", origin.host == "open.spotify.com",
                  session.isLoginPresented, let payload = message.body as? [String: Any],
                  let token = payload["token"] as? [String: Any],
                  token["isAnonymous"] as? Bool == false,
                  let accessToken = token["accessToken"] as? String, !accessToken.isEmpty else { return }
            session.update(from: payload)
            if session.isSignedIn, session.accessToken == accessToken {
                session.isLoginPresented = false
                onSignedIn()
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            handleFailure(error, from: webView)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            handleFailure(error, from: webView)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            guard webView === view, session.isLoginPresented else { return }
            lastError = String(localized: "登录网页已停止，请重新加载。")
        }

        private func handleFailure(_ error: Error, from webView: WKWebView) {
            guard webView === view, session.isLoginPresented, (error as? URLError)?.code != .cancelled else { return }
            lastError = error.localizedDescription
        }
    }
}

struct FullscreenPlayerView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model
    @State private var subtitles: [LyricsLine] = []
    @State private var showsSubtitles = false
    @State private var hasLoadedSubtitles = false
    @AppStorage("videoSubtitleOffsets") private var offsetsData = Data()

    private var offsets: [String: Double] {
        (try? JSONDecoder().decode([String: Double].self, from: offsetsData)) ?? [:]
    }

    private var offset: Double {
        model.playback.current.flatMap { offsets[$0.uri] } ?? 0
    }

    private var subtitle: LyricsLine? {
        subtitles.last { $0.isTimed && $0.time <= model.playback.position + offset }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                playbackSurface
                    .aspectRatio(model.playback.playingVideo || model.playback.current?.kind == .episode ? 16.0 / 9.0 : 1,
                                 contentMode: .fit)
                    .frame(maxWidth: 600)
                    .overlay(alignment: .bottom) {
                        if showsSubtitles, (subtitle?.text.isEmpty == false || (hasLoadedSubtitles && subtitles.isEmpty)) {
                            VStack(spacing: 4) {
                                if let subtitle {
                                    Text(subtitle.text).bold()
                                    if model.preferences.showTranslations, let translation = subtitle.translation {
                                        Text(translation).font(.caption)
                                    }
                                } else {
                                    Text("没有可同步的歌词").font(.footnote)
                                }
                            }
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.white)
                            .padding(8)
                            .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 8))
                            .padding(.horizontal)
                            .padding(.bottom, 12)
                            .allowsHitTesting(false)
                        }
                    }
                    .frame(maxWidth: .infinity)
                if let current = model.playback.current {
                    VStack(spacing: 4) {
                        Text(current.name).font(.title2.bold())
                        Text(current.subtitle).foregroundStyle(.secondary)
                    }
                    .multilineTextAlignment(.center)
                    PlayerProgressView()
                    PlayerTransportButtons()
                }
            }
            .padding(20)
        }
        .accessibilityIdentifier("fullscreen-player")
        .navigationTitle(model.playback.playingNative && model.playback.playingVideo ? "视频播放" : "播放器")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("完成") { dismiss() }
                    .accessibilityIdentifier("fullscreen-player-done")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if model.playback.playingNative && model.playback.playingVideo {
                        Button("切换到音频") { model.playback.switchVideo(false) }
                    } else if model.playback.canWatchMusicVideo || (model.playback.playingNative && model.playback.videoAvailable) {
                        Button("切换到视频") { model.playback.switchVideo(true) }
                            .disabled(model.playback.isPreparing)
                    }
                    Toggle("显示同步歌词", isOn: $showsSubtitles)
                    if showsSubtitles, !subtitles.isEmpty {
                        Button("字幕提前 0.5 秒") { setOffset(offset + 0.5) }
                        Button("字幕延后 0.5 秒") { setOffset(offset - 0.5) }
                        Button("重置字幕偏移") { setOffset(0) }
                    }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .task(id: showsSubtitles ? model.playback.current?.uri : nil) {
            subtitles = []
            hasLoadedSubtitles = false
            guard showsSubtitles, let current = model.playback.current else { return }
            let result = await model.lyrics.lyrics(for: current)
            if !Task.isCancelled {
                subtitles = result.filter(\.isTimed)
                hasLoadedSubtitles = true
            }
        }
    }

    @ViewBuilder
    private var playbackSurface: some View {
        if model.playback.isPreparing {
            ProgressView("正在准备媒体…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.playback.playingNative && model.playback.playingVideo {
            InlineVideoSurface(player: model.playback.nativePlayer)
                .background(.black)
        } else {
            ArtworkView(url: model.playback.current?.imageURL, cornerRadius: 16,
                        kind: model.playback.current?.kind ?? .track)
        }
    }

    private func setOffset(_ value: Double) {
        guard let uri = model.playback.current?.uri else { return }
        var values = offsets
        values[uri] = value
        if let data = try? JSONEncoder().encode(values) { offsetsData = data }
    }
}

private struct InlineVideoSurface: UIViewRepresentable {
    let player: AVPlayer

    final class PlayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    func makeUIView(context: Context) -> PlayerView {
        let view = PlayerView()
        view.playerLayer.videoGravity = .resizeAspect
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: PlayerView, context: Context) {
        if view.playerLayer.player !== player { view.playerLayer.player = player }
    }

    static func dismantleUIView(_ view: PlayerView, coordinator: ()) {
        view.playerLayer.player = nil
    }
}
