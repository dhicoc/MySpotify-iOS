import AVKit
import SwiftUI
import WebKit

struct WebPlayerContainer: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

struct SpotifyLoginHeader: View {
    @Environment(AppModel.self) private var model
    @EnvironmentObject private var webPlayer: WebPlayerBridge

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
                    Button("关闭") { model.session.isLoginPresented = false }
                        .padding(.leading)
                        .accessibilityIdentifier("spotify-login-close")
                }
                .overlay(alignment: .trailing) {
                    if webPlayer.isLoading {
                        ProgressView().controlSize(.small).padding(.trailing)
                    } else if webPlayer.lastError != nil {
                        Button {
                            webPlayer.loadWebPlayer(login: true)
                        } label: { Image(systemName: "arrow.clockwise") }
                        .accessibilityLabel("重新加载播放器")
                        .padding(.trailing)
                    }
                }
            if let error = webPlayer.lastError {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
                    .padding(.bottom, 8)
            }
            Divider()
        }
        .background(Color(uiColor: .systemBackground))
    }
}

struct WebPlayerFullscreenView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model
    @EnvironmentObject private var webPlayer: WebPlayerBridge
    @State private var subtitles: [LyricsLine] = []
    @State private var showsSubtitles = false
    @State private var message: String?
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
        NavigationStack {
            playbackSurface
                .ignoresSafeArea(edges: .bottom)
                .overlay(alignment: .bottom) {
                    if showsSubtitles, let subtitle, !subtitle.text.isEmpty {
                        VStack(spacing: 4) {
                            Text(subtitle.text).bold()
                            if model.preferences.showTranslations, let translation = subtitle.translation {
                                Text(translation).font(.caption)
                            }
                        }
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.white)
                        .padding(8)
                        .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 8))
                        .padding(.horizontal)
                        .padding(.bottom, 92)
                        .allowsHitTesting(false)
                    }
                }
                .navigationTitle(model.playback.playingVideo ? "视频播放" : "播放器")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("完成") { dismiss() }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            if model.playback.playingNative {
                                if model.playback.playingVideo {
                                    Button("切换到音频") { model.playback.switchVideo(false) }
                                } else if model.playback.videoAvailable {
                                    Button("切换到视频") { model.playback.switchVideo(true) }
                                }
                            } else {
                                Button("切换到视频") { switchMedia(true) }
                                Button("切换到音频") { switchMedia(false) }
                            }
                            Toggle("显示字幕", isOn: $showsSubtitles)
                            if showsSubtitles, model.playback.current != nil {
                                Button("字幕提前 0.5 秒") { setOffset(offset + 0.5) }
                                Button("字幕延后 0.5 秒") { setOffset(offset - 0.5) }
                                Button("重置字幕偏移") { setOffset(0) }
                            }
                        } label: { Image(systemName: "ellipsis.circle") }
                    }
                }
        }
        .task(id: showsSubtitles ? model.playback.current?.uri : nil) {
            subtitles = []
            guard showsSubtitles, let current = model.playback.current else { return }
            let result = await model.lyrics.lyrics(for: current)
            if !Task.isCancelled { subtitles = result }
        }
        .alert("播放模式", isPresented: Binding(
            get: { message != nil }, set: { if !$0 { message = nil } }
        )) {
            Button("确定") { message = nil }
        } message: { Text(message ?? "") }
    }

    @ViewBuilder
    private var playbackSurface: some View {
        if model.playback.isPreparing {
            ProgressView("正在准备媒体…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.playback.playingNative {
            VideoPlayer(player: model.playback.nativePlayer)
                .background(.black)
        } else {
            WebPlayerContainer(webView: webPlayer.webView)
        }
    }

    private func switchMedia(_ video: Bool) {
        Task {
            if !(await webPlayer.switchMedia(toVideo: video)) {
                message = "当前 Spotify 页面没有提供这个切换选项。"
            }
        }
    }

    private func setOffset(_ value: Double) {
        guard let uri = model.playback.current?.uri else { return }
        var values = offsets
        values[uri] = value
        if let data = try? JSONEncoder().encode(values) { offsetsData = data }
    }
}

