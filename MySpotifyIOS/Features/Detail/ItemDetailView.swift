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
    @State private var isCreditsPresented = false
    @State private var isEditingPlaylist = false
    @State private var titleOverride: String?

    private var title: String { titleOverride ?? item.name }
    private var ownsPlaylist: Bool {
        guard item.kind == .playlist, let owner = item.ownerUsername else { return false }
        return owner == model.profile?.username
    }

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
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbarContent }
        .refreshable { await load() }
        .task(id: item.uri) { await load() }
        .sheet(isPresented: $isDevicesPresented) { DevicesView() }
        .sheet(isPresented: $isRenamePresented) {
            RenamePlaylistView(initialName: title) { name in
                try await model.api.renamePlaylist(uri: item.uri, name: name)
                titleOverride = name
            }
        }
        .sheet(isPresented: $isCreditsPresented) {
            TrackCreditsView(uri: item.uri)
        }
        .sheet(isPresented: $isEditingPlaylist, onDismiss: { Task { await load() } }) {
            PlaylistEditorView(playlist: item, tracks: sections.flatMap(\.items))
        }
        .confirmationDialog(AppLanguage.format("删除歌单“%@”？", title), isPresented: $isDeleteConfirmationPresented, titleVisibility: .visible) {
            Button("删除", role: .destructive) { deletePlaylist() }
        }
    }

    private var header: some View {
        VStack(spacing: 16) {
            ArtworkView(url: item.imageURL, cornerRadius: 16, kind: item.kind)
                .frame(width: 240, height: item.kind == .episode ? 135 : 240)
                .shadow(color: .black.opacity(0.22), radius: 24, y: 10)
            VStack(spacing: 6) {
                Text(title).font(.title.bold()).multilineTextAlignment(.center)
                if !item.subtitle.isEmpty { Text(item.subtitle).foregroundStyle(.secondary) }
                if let description = item.description, !description.isEmpty {
                    Text(description).font(.subheadline).foregroundStyle(.secondary).lineLimit(4).padding(.top, 4)
                }
            }
            .padding(.horizontal)

            HStack(spacing: 24) {
                if !ownsPlaylist && item.uri != "spotify:collection:tracks" {
                    Button { toggleSaved() } label: {
                        Image(systemName: isSaved ? "heart.fill" : "heart").font(.title2)
                    }
                    .accessibilityLabel(isSaved ? "取消收藏" : "收藏")
                }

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
                    TrackRow(
                        item: track, context: tracks, playlistURI: ownsPlaylist ? item.uri : nil,
                        onPlaylistChange: load,
                        onOpenDetail: track.uri == item.uri ? nil : { path.append(.item(track)) }
                    )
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
                if item.kind == .track {
                    Button { isCreditsPresented = true } label: { Label("制作人员", systemImage: "person.2") }
                }
                if ownsPlaylist {
                    Button { isEditingPlaylist = true } label: { Label("调整歌曲顺序", systemImage: "list.number") }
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
                path.append(.item(MediaItem(uri: uri, name: AppLanguage.format("%@ 电台", item.name), kind: .playlist)))
            } catch {
                model.globalError = error.localizedDescription
            }
        }
    }
}

private struct PlaylistEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model
    let playlist: MediaItem
    @State var tracks: [MediaItem]
    @State private var busy = false
    @State private var errorMessage: String?

    init(playlist: MediaItem, tracks: [MediaItem]) {
        self.playlist = playlist
        _tracks = State(initialValue: tracks)
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(tracks) { track in
                    VStack(alignment: .leading) {
                        Text(track.name)
                        Text(track.subtitle).font(.caption).foregroundStyle(.secondary)
                    }
                    .moveDisabled(track.uid == nil)
                    .deleteDisabled(track.uid == nil)
                }
                .onMove(perform: move)
                .onDelete(perform: delete)
            }
            .environment(\.editMode, .constant(.active))
            .disabled(busy)
            .navigationTitle("编辑歌单")
            .toolbar { Button("完成") { dismiss() }.disabled(busy) }
            .alert("歌单更新失败", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("确定") { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
        }
        .interactiveDismissDisabled(busy)
    }

    private func move(from source: IndexSet, to destination: Int) {
        guard !busy, source.count == 1, let index = source.first, let uid = tracks[index].uid else { return }
        var updated = tracks
        updated.move(fromOffsets: source, toOffset: destination)
        guard let newIndex = updated.firstIndex(where: { $0.uid == uid }) else { return }
        let predecessor = newIndex > 0 ? updated[newIndex - 1].uid : nil
        guard newIndex == 0 || predecessor != nil else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                try await model.api.move(uid: uid, in: playlist.uri, after: predecessor)
                tracks = updated
            } catch { errorMessage = error.localizedDescription }
        }
    }

    private func delete(at offsets: IndexSet) {
        guard !busy, offsets.count == 1, let index = offsets.first, let uid = tracks[index].uid else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                try await model.api.remove(uid: uid, from: playlist.uri)
                tracks.remove(at: index)
            } catch { errorMessage = error.localizedDescription }
        }
    }
}

private struct TrackCreditsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model
    let uri: String
    @State private var credits: [TrackCredit] = []
    @State private var isLoading = true
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Group {
                if isLoading { ProgressView() }
                else if let errorMessage {
                    ContentUnavailableView("加载失败", systemImage: "exclamationmark.circle", description: Text(errorMessage))
                } else if credits.isEmpty {
                    ContentUnavailableView("暂无制作信息", systemImage: "person.2")
                } else {
                    List {
                        ForEach(Array(Set(credits.map(\.group))).sorted(), id: \.self) { group in
                            Section(group) {
                                ForEach(credits.filter { $0.group == group }) { credit in
                                    LabeledContent(credit.name, value: credit.role)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("制作人员")
            .toolbar { Button("完成") { dismiss() } }
            .task {
                defer { isLoading = false }
                do { credits = try await model.api.credits(for: uri) }
                catch { if !Task.isCancelled { errorMessage = error.localizedDescription } }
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
    @State private var errorMessage: String?
    let onSave: (String) async throws -> Void

    init(initialName: String, onSave: @escaping (String) async throws -> Void) {
        _name = State(initialValue: initialName)
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("歌单名称", text: $name)
                if let errorMessage { Text(errorMessage).foregroundStyle(.red) }
            }
                .navigationTitle("重命名歌单")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(isSaving ? "保存中…" : "保存") {
                            Task {
                                isSaving = true
                                defer { isSaving = false }
                                do {
                                    try await onSave(name.trimmingCharacters(in: .whitespacesAndNewlines))
                                    dismiss()
                                } catch { errorMessage = error.localizedDescription }
                            }
                        }
                        .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSaving)
                    }
                }
        }
    }
}

