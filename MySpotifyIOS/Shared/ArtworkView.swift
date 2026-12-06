import SwiftUI

struct ArtworkView: View {
    let url: URL?
    var cornerRadius: CGFloat = 10
    var kind: SpotifyItemKind = .unknown
    @State private var image: UIImage?
    @State private var imageURL: URL?

    var body: some View {
        placeholder.overlay {
            if let image, imageURL == url {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: kind == .episode ? .fit : .fill)
            }
        }
        .task(id: url) {
            guard let url else { image = nil; imageURL = nil; return }
            let result = try? await ArtworkCache.shared.image(for: url)
            guard !Task.isCancelled else { return }
            image = result
            imageURL = url
        }
        .clipped()
        .clipShape(RoundedRectangle(cornerRadius: kind == .artist ? 999 : cornerRadius, style: .continuous))
        .accessibilityHidden(true)
    }

    private var placeholder: some View {
        ZStack {
            LinearGradient(colors: [.gray.opacity(0.35), .gray.opacity(0.15)], startPoint: .topLeading, endPoint: .bottomTrailing)
            Image(systemName: symbol)
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(.secondary)
        }
    }

    private var symbol: String {
        switch kind {
        case .artist: "person.crop.circle"
        case .show, .episode: "mic.fill"
        case .playlist: "music.note.list"
        default: "music.note"
        }
    }
}

struct SectionCarousel: View {
    let section: ContentSection
    @Binding var path: [AppRoute]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(section.title).font(.title2.bold())
                Spacer()
                if section.id.hasPrefix("spotify:section:"), section.totalCount > min(20, section.items.count) {
                    Button("查看全部") { path.append(.homeSection(uri: section.id, title: section.title)) }
                        .font(.caption)
                } else if section.totalCount > section.items.count {
                    Text(AppLanguage.format("共 %lld 项", Int64(section.totalCount))).font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(section.items.prefix(20)) { item in
                        Button {
                            path.append(item.kind == .category ? .category(item) : .item(item))
                        } label: {
                            MediaCard(item: item)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal)
            }
        }
    }
}

struct MediaCard: View {
    let item: MediaItem

    static func artworkSize(for kind: SpotifyItemKind) -> CGSize {
        kind == .episode ? CGSize(width: 240, height: 135) : CGSize(width: 150, height: 150)
    }

    var body: some View {
        let size = Self.artworkSize(for: item.kind)
        VStack(alignment: .leading, spacing: 7) {
            ArtworkView(url: item.imageURL, kind: item.kind)
                .frame(width: size.width, height: size.height)
                .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
            Text(item.name)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(2)
            Text(item.subtitle.isEmpty ? item.kind.rawValue.capitalized : item.subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(width: size.width, alignment: .leading)
        .contentShape(Rectangle())
    }
}

struct TrackRow: View {
    @Environment(AppModel.self) private var model
    let item: MediaItem
    var context: [MediaItem]
    var playlistURI: String? = nil
    var onPlaylistChange: (() async -> Void)? = nil
    var onOpenDetail: (() -> Void)? = nil
    @State private var isAddToPlaylistPresented = false

    var body: some View {
        Button {
            if item.isPlayable { model.playback.play(item, in: context) }
        } label: {
            HStack(spacing: 12) {
                ArtworkView(url: item.imageURL, cornerRadius: 6, kind: item.kind)
                    .frame(width: 52, height: 52)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        if item.explicit { Text("E").font(.caption2.bold()).padding(.horizontal, 3).background(.secondary.opacity(0.2), in: RoundedRectangle(cornerRadius: 2)) }
                        Text(item.name).font(.body.weight(.medium)).lineLimit(1)
                        if item.hasVideo == true {
                            Text("MV").font(.caption2.bold()).padding(.horizontal, 3)
                                .background(.secondary.opacity(0.2), in: RoundedRectangle(cornerRadius: 2))
                        }
                    }
                    Text(item.subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    if !item.playable {
                        Text(LocalizedStringKey(item.playbackRestriction?.lowercased() == "explicit"
                             ? "Spotify 内容设置限制播放"
                             : "Spotify 标记为不可播放"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if let milliseconds = item.durationMilliseconds {
                    Text((TimeInterval(milliseconds) / 1_000).clockString)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Image(systemName: "ellipsis")
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!item.playable)
        .contextMenu {
            if let onOpenDetail {
                Button(action: onOpenDetail) { Label("查看详情", systemImage: "info.circle") }
            }
            if item.isPlayable {
                Button { model.playback.addToQueue(item) } label: { Label("下一首播放", systemImage: "text.insert") }
                Button { isAddToPlaylistPresented = true } label: { Label("添加到歌单", systemImage: "text.badge.plus") }
            }
            Button {
                Task {
                    do { try await model.api.save(uri: item.uri, saving: true) }
                    catch { model.globalError = error.localizedDescription }
                }
            } label: { Label("收藏", systemImage: "heart") }
            if let url = URL(string: "https://open.spotify.com/\(item.kind.rawValue)/\(item.spotifyID)") {
                ShareLink(item: url) { Label("分享", systemImage: "square.and.arrow.up") }
            }
            if let playlistURI, let uid = item.uid {
                Button(role: .destructive) {
                    Task {
                        do {
                            try await model.api.remove(uid: uid, from: playlistURI)
                            await onPlaylistChange?()
                        } catch { model.globalError = error.localizedDescription }
                    }
                } label: { Label("从歌单移除", systemImage: "trash") }
            }
        }
        .sheet(isPresented: $isAddToPlaylistPresented) {
            AddToPlaylistView(track: item)
        }
    }
}

private struct AddToPlaylistView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model
    let track: MediaItem
    @State private var playlists: [MediaItem] = []
    @State private var isLoading = true

    var body: some View {
        NavigationStack {
            List {
                if isLoading {
                    ProgressView("正在加载歌单…")
                } else if playlists.isEmpty {
                    ContentUnavailableView("没有可编辑的歌单", systemImage: "music.note.list")
                } else {
                    ForEach(playlists) { playlist in
                        Button {
                            Task {
                                do {
                                    try await model.api.add(trackURI: track.uri, to: playlist.uri)
                                    dismiss()
                                } catch {
                                    model.globalError = error.localizedDescription
                                }
                            }
                        } label: {
                            HStack {
                                ArtworkView(url: playlist.imageURL, cornerRadius: 6, kind: .playlist).frame(width: 48, height: 48)
                                Text(playlist.name).foregroundStyle(.primary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("添加到歌单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
            .task {
                let sections = (try? await model.api.library()) ?? []
                if let username = model.profile?.username {
                    playlists = SpotifyJSONMapper.unique(sections.flatMap(\.items).filter {
                        $0.kind == .playlist && $0.ownerUsername == username
                    })
                }
                isLoading = false
            }
        }
    }
}

struct LoadingSectionsView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            ForEach(0..<3, id: \.self) { _ in
                VStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 5).frame(width: 140, height: 22)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            ForEach(0..<3, id: \.self) { _ in
                                RoundedRectangle(cornerRadius: 12).frame(width: 150, height: 190)
                            }
                        }
                    }
                }
            }
        }
        .padding()
        .foregroundStyle(.gray.opacity(0.25))
        .redacted(reason: .placeholder)
    }
}

struct SignInPrompt: View {
    @Environment(AppModel.self) private var model
    let title: String
    let message: String

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: "person.crop.circle.badge.plus")
        } description: {
            Text(message)
        } actions: {
            Button("登录 Spotify") { model.session.requireLogin() }
                .accessibilityIdentifier("spotify-sign-in")
                .buttonStyle(.borderedProminent)
        }
    }
}
