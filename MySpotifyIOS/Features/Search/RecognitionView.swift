import AVFoundation
import ShazamKit
import SwiftUI

struct RecognitionView: View {
    @Environment(AppModel.self) private var model
    @Binding var path: [AppRoute]
    @State private var session: SHManagedSession?
    @State private var job: Task<Void, Never>?
    @State private var isListening = false
    @State private var matchTitle: String?
    @State private var matchArtist: String?
    @State private var artwork: URL?
    @State private var tracks: [MediaItem] = []
    @State private var message: String?

    var body: some View {
        List {
            Section {
                if isListening {
                    ProgressView("正在识别…")
                    Button("停止识别", role: .cancel) { stop() }
                } else {
                    Button { start() } label: { Label("开始识曲", systemImage: "mic.fill") }
                }
                if let message { Text(message).foregroundStyle(.secondary) }
            }
            Section {
                Text("也可以在 iPhone 控制中心使用「音乐识别」，然后回到 MySpotify 搜索歌名。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Link("查看系统识曲用法", destination: URL(string: "https://support.apple.com/zh-cn/118570")!)
            }
            if let matchTitle {
                Section("识别结果") {
                    HStack {
                        ArtworkView(url: artwork, kind: .track).frame(width: 60, height: 60)
                        VStack(alignment: .leading) {
                            Text(matchTitle).font(.headline)
                            if let matchArtist { Text(matchArtist).foregroundStyle(.secondary) }
                        }
                    }
                }
            }
            if !tracks.isEmpty {
                Section("Spotify 版本") {
                    ForEach(tracks) { track in
                        TrackRow(item: track, context: tracks)
                        NavigationLink(AppLanguage.format("查看 %@", track.name), value: AppRoute.item(track))
                            .font(.caption)
                    }
                }
            }
        }
        .navigationTitle("听歌识曲")
        .onDisappear(perform: stop)
    }

    private func start() {
        let attempt = SHManagedSession()
        session = attempt
        isListening = true
        matchTitle = nil
        matchArtist = nil
        artwork = nil
        tracks = []
        message = nil
        job = Task {
            defer {
                attempt.cancel()
                if !Task.isCancelled {
                    isListening = false
                    job = nil
                    session = nil
                }
            }
            guard await AVAudioApplication.requestRecordPermission() else {
                if !Task.isCancelled { message = "麦克风权限未授权。" }
                return
            }
            guard !Task.isCancelled else { return }
            let result = await attempt.result()
            guard !Task.isCancelled else { return }
            switch result {
            case .match(let match):
                guard let item = match.mediaItems.first, let title = item.title else {
                    message = "没有匹配到曲目。"
                    return
                }
                matchTitle = title
                matchArtist = item.artist
                artwork = item.artworkURL
                do {
                    let hits = try await model.api.search([title, item.artist ?? ""].joined(separator: " "))
                    if !Task.isCancelled { tracks = hits.flatMap(\.items).filter { $0.kind == .track } }
                } catch {
                    if !Task.isCancelled { message = AppLanguage.format("已识别曲目，Spotify 搜索失败：%@", error.localizedDescription) }
                }
            case .noMatch:
                message = "没有匹配到曲目。"
            case .error(let error, _):
                message = Self.recognitionErrorMessage(error)
            @unknown default:
                message = "识别服务返回了未知结果。"
            }
        }
    }

    private func stop() {
        job?.cancel()
        job = nil
        session?.cancel()
        session = nil
        isListening = false
    }

    static func recognitionErrorMessage(_ error: Error) -> String {
        let cause = error as NSError
        if cause.domain == "com.apple.ShazamKit", cause.code == 202 {
            return AppLanguage.text("Shazam 匹配请求失败（202）。请检查网络；侧载时也需确认实际签名的 App ID 已启用 ShazamKit。")
        }
        return error.localizedDescription
    }
}
