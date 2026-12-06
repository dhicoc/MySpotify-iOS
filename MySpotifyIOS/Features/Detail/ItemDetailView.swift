import SwiftUI

struct ItemDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model
    let item: MediaItem
    @Binding var path: [AppRoute]
    @State private var sections: [ContentSection] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var isSaved = false
    @State private var isDevicesPresented = false
    @State private var isRenamePresented = false
    @State private var isDeleteConfirmationPresented = false

    private var playableItems: [MediaItem] {
        sections.flatMap(\.items).filter(\.isPlayable)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                header

                if isLoading {
                    ProgressView().frame(maxWidth: .infinity).padding(.vertical, 60)
                } else if let errorMessage {
                    ContentUnavailableView("加载失败", systemImage: "exclamationmark.triangle", description: Text(errorMessage))
                } else {
                    ForEach(sections) { section in
                        detailSection(section)
                    }
                }
            }
            .padding(.bottom, 32)
        }
        .navigationTitle(item.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbarContent }
        .refreshable { await load() }
        .task(id: item.uri) { await load() }
        .sheet(isPresented: $isDevicesPresented) { DevicesView() }
        .sheet(isPresented: $isRenamePresented) {
            RenamePlaylistView(initialName: item.name) { name in
                try await model.api.renamePlaylist(uri: item.uri, name: name)
            }
        }
        .confirmationDialog("删除歌单“\(item.name)”？", isPresented: $isDeleteConfirmationPresented, titleVisibility: .visible) {
            Button("删除", role: .destructive) { deletePlaylist() }
        }
    }

    private var header: some View {
        VStack(spacing: 16) {
            ArtworkView(url: item.imageURL, cornerRadius: 16, kind: item.kind)
                .frame(width: 240, height: 240)
                .shadow(color: .black.opacity(0.22), radius: 24, y: 10)
            VStack(spacing: 6) {
                Text(item.name).font(.title.bold()).multilineTextAlignment(.center)
                if !item.subtitle.isEmpty { Text(item.subtitle).foregroundStyle(.secondary) }
                if let description = item.description, !description.isEmpty {
                    Text(description).font(.subheadline).foregroundStyle(.secondary).lineLimit(4).padding(.top, 4)
                }
            }
            .padding(.horizontal)

            HStack(spacing: 24) {
                Button { toggleSaved() } label: {
                    Image(systemName: isSaved ? "heart.fill" : "heart").font(.title2)
                }
                .accessibilityLabel(isSaved ? "取消收藏" : "收藏")

                Button {
                    let first = item.isPlayable ? item : playableItems.first
                    if let first { model.playback.play(first, in: playableItems.isEmpty ? [first] : playableItems) }
                } label: {
                    Image(systemName: "play.fill")
                        .font(.title2)
                        .foregroundStyle(.black)
                        .frame(width: 62, height: 62)
                        .background(Color.accentColor, in: Circle())
                }
                .disabled(!item.isPlayable && playableItems.isEmpty)
                .accessibilityLabel("播放")

                Button { isDevicesPresented = true } label: { Image(systemName: "airplayaudio").font(.title2) }
                    .accessibilityLabel("连接设备")
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 24)
    }

    @ViewBuilder
    private func detailSection(_ section: ContentSection) -> some View {
        let tracks = section.items.filter { $0.kind == .track || $0.kind == .episode }
        let cards = section.items.filter { $0.kind != .track && $0.kind != .episode && $0.uri != item.uri }
        if !tracks.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                if !section.title.isEmpty && section.title != item.name {
                    Text(section.title).font(.title2.bold()).padding(.horizontal)
                }
                ForEach(tracks) { track in
                    TrackRow(item: track, context: tracks, playlistURI: item.kind == .playlist ? item.uri : nil)
                        .padding(.horizontal)
                }
            }
        }
        if !cards.isEmpty {
            SectionCarousel(
                section: ContentSection(id: section.id + "-cards", title: section.title, items: cards, totalCount: section.totalCount),
                path: $path
            )
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                if item.isPlayable {
                    Button { model.playback.addToQueue(item) } label: { Label("下一首播放", systemImage: "text.insert") }
                    Button { startRadio() } label: { Label("播放电台", systemImage: "dot.radiowaves.left.and.right") }
                }
                if item.kind == .playlist, item.uri != "spotify:collection:tracks" {
                    Button { isRenamePresented = true } label: { Label("重命名歌单", systemImage: "pencil") }
                    Button(role: .destructive) { isDeleteConfirmationPresented = true } label: { Label("删除歌单", systemImage: "trash") }
                }
                if let url = URL(string: "https://open.spotify.com/\(item.kind.rawValue)/\(item.spotifyID)") {
                    ShareLink(item: url) { Label("分享", systemImage: "square.and.arrow.up") }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
        }
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        do {
            sections = try await model.api.detail(for: item)
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func toggleSaved() {
        isSaved.toggle()
        Task {
            do {
                if item.kind == .playlist, let user = model.profile?.username {
                    try await model.api.followPlaylist(user: user, uri: item.uri, follow: isSaved)
                } else {
                    try await model.api.save(uri: item.uri, saving: isSaved)
                }
            }
            catch {
                isSaved.toggle()
                model.globalError = error.localizedDescription
            }
        }
    }

    private func deletePlaylist() {
        guard let user = model.profile?.username else { return }
        Task {
            do {
                try await model.api.followPlaylist(user: user, uri: item.uri, follow: false)
                dismiss()
            } catch {
                model.globalError = error.localizedDescription
            }
        }
    }

    private func startRadio() {
        Task {
            do {
                let uri = try await model.api.radio(seedURI: item.uri)
                path.append(.item(MediaItem(uri: uri, name: "\(item.name) 电台", kind: .playlist)))
            } catch {
                model.globalError = error.localizedDescription
            }
        }
    }
}

struct CategoryView: View {
    @Environment(AppModel.self) private var model
    let category: MediaItem
    @Binding var path: [AppRoute]
    @State private var sections: [ContentSection] = []
    @State private var isLoading = true

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                if isLoading { LoadingSectionsView() }
                ForEach(sections) { SectionCarousel(section: $0, path: $path) }
            }
            .padding(.vertical)
        }
        .navigationTitle(category.name)
        .task {
            sections = (try? await model.api.category(uri: category.uri)) ?? []
            isLoading = false
        }
    }
}

struct UserProfileView: View {
    @Environment(AppModel.self) private var model
    let username: String
    @Binding var path: [AppRoute]
    @State private var sections: [ContentSection] = []

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 24) {
                Image(systemName: "person.crop.circle.fill")
                    .font(.system(size: 110)).foregroundStyle(.secondary)
                Text(username).font(.title.bold())
                ForEach(sections) { SectionCarousel(section: $0, path: $path) }
            }
            .padding(.vertical, 24)
        }
        .navigationTitle("个人主页")
        .task { sections = (try? await model.api.userProfile(username: username)) ?? [] }
    }
}

private struct RenamePlaylistView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var isSaving = false
    let onSave: (String) async throws -> Void

    init(initialName: String, onSave: @escaping (String) async throws -> Void) {
        _name = State(initialValue: initialName)
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            Form { TextField("歌单名称", text: $name) }
                .navigationTitle("重命名歌单")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(isSaving ? "保存中…" : "保存") {
                            Task {
                                isSaving = true
                                try? await onSave(name.trimmingCharacters(in: .whitespacesAndNewlines))
                                dismiss()
                            }
                        }
                        .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSaving)
                    }
                }
        }
    }
}

