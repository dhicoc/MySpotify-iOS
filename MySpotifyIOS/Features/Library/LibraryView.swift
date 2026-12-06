import SwiftUI

struct LibraryView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @Binding var path: [AppRoute]
    @State private var sections: [ContentSection] = []
    @State private var isLoading = false
    @State private var selectedFilter: LibraryFilter = .all
    @State private var isCreatePlaylistPresented = false

    enum LibraryFilter: String, CaseIterable, Identifiable {
        case all = "全部"
        case playlists = "歌单"
        case albums = "专辑"
        case artists = "艺人"
        case podcasts = "播客"
        var id: String { rawValue }
    }

    var body: some View {
        Group {
            if !model.session.isSignedIn {
                SignInPrompt(title: "登录后查看资料库", message: "喜欢的歌曲、收藏、关注和自建歌单会同步到这里。")
            } else if isLoading && sections.isEmpty {
                LoadingSectionsView()
            } else {
                List {
                    Section {
                        filterBar
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                    }
                    ForEach(filteredSections) { section in
                        Section(section.title) {
                            ForEach(section.items) { item in
                                Button { path.append(.item(item)) } label: {
                                    HStack(spacing: 12) {
                                        ArtworkView(url: item.imageURL, cornerRadius: 7, kind: item.kind).frame(width: 58, height: 58)
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(item.name).foregroundStyle(.primary).lineLimit(1)
                                            Text(item.subtitle.isEmpty ? localizedKind(item.kind) : item.subtitle)
                                                .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                .listStyle(.plain)
                .refreshable { await load() }
            }
        }
        .navigationTitle("你的资料库")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { isCreatePlaylistPresented = true } label: { Image(systemName: "plus") }
                    .disabled(!model.session.isSignedIn)
                    .accessibilityLabel("新建歌单")
            }
        }
        .sheet(isPresented: $isCreatePlaylistPresented) {
            CreatePlaylistView { name in
                guard let user = model.profile?.username else { return }
                do {
                    _ = try await model.api.createPlaylist(user: user, name: name)
                    await load()
                } catch {
                    model.globalError = error.localizedDescription
                }
            }
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            await load()
            guard model.session.isSignedIn else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(90))
                guard !Task.isCancelled, model.session.isSignedIn else { return }
                await load()
            }
        }
        .onChange(of: model.session.isSignedIn) { _, _ in Task { await load() } }
    }

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(LibraryFilter.allCases) { filter in
                    Button(LocalizedStringKey(filter.rawValue)) { selectedFilter = filter }
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)
                        .tint(selectedFilter == filter ? .accentColor : .secondary.opacity(0.2))
                        .foregroundStyle(selectedFilter == filter ? .white : .primary)
                }
            }
            .padding(.horizontal)
        }
        .padding(.vertical, 6)
    }

    private var filteredSections: [ContentSection] {
        guard selectedFilter != .all else { return sections }
        return sections.compactMap { section in
            let items = section.items.filter { item in
                switch selectedFilter {
                case .all: true
                case .playlists: item.kind == .playlist
                case .albums: item.kind == .album
                case .artists: item.kind == .artist
                case .podcasts: item.kind == .show
                }
            }
            return items.isEmpty ? nil : ContentSection(id: section.id, title: section.title, items: items, totalCount: items.count)
        }
    }

    private func load() async {
        guard model.session.isSignedIn else { sections = []; return }
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let result = try await model.api.library()
            if model.session.isSignedIn, !Task.isCancelled { sections = result }
        } catch {
            if !Task.isCancelled { model.globalError = error.localizedDescription }
        }
    }

    private func localizedKind(_ kind: SpotifyItemKind) -> String {
        switch kind {
        case .playlist: "歌单"
        case .album: "专辑"
        case .artist: "艺人"
        case .show: "播客"
        default: kind.rawValue
        }
    }
}

private struct CreatePlaylistView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var isSaving = false
    let onSave: (String) async -> Void

    var body: some View {
        NavigationStack {
            Form {
                TextField("歌单名称", text: $name)
                    .textInputAutocapitalization(.sentences)
            }
            .navigationTitle("新建歌单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "正在创建…" : "创建") {
                        Task {
                            isSaving = true
                            await onSave(name.trimmingCharacters(in: .whitespacesAndNewlines))
                            dismiss()
                        }
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSaving)
                }
            }
        }
    }
}
