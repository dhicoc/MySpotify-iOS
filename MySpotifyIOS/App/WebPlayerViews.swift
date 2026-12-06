import SwiftUI
import WebKit

struct WebPlayerContainer: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

struct SpotifyLoginView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model
    @EnvironmentObject private var webPlayer: WebPlayerBridge

    var body: some View {
        NavigationStack {
            WebPlayerContainer(webView: webPlayer.webView)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle("登录 Spotify")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭") { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        if model.session.isSignedIn {
                            Button("完成") { dismiss() }
                        }
                    }
                }
                .overlay(alignment: .top) {
                    if webPlayer.isLoading { ProgressView().padding(8).background(.thinMaterial, in: Capsule()) }
                }
        }
        .onAppear { webPlayer.loadWebPlayer(login: true) }
    }
}

struct WebPlayerFullscreenView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var webPlayer: WebPlayerBridge

    var body: some View {
        NavigationStack {
            WebPlayerContainer(webView: webPlayer.webView)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle("播放器 / MV")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("完成") { dismiss() }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { webPlayer.webView.reload() } label: { Image(systemName: "arrow.clockwise") }
                    }
                }
        }
    }
}

