import SwiftUI

struct HomeView: View {
    @Environment(AppModel.self) private var model
    @Binding var path: [AppRoute]
    @State private var sections: [ContentSection] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var facet = ""

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                filterChips
                if isLoading {
                    LoadingSectionsView()
                } else if let errorMessage {
                    ContentUnavailableView("首页加载失败", systemImage: "wifi.exclamationmark", description: Text(errorMessage))
                        .frame(maxWidth: .infinity)
                } else if sections.isEmpty {
                    ContentUnavailableView("暂无推荐", systemImage: "music.note.house")
                        .frame(maxWidth: .infinity)
                } else {
                    ForEach(sections) { section in
                        SectionCarousel(section: section, path: $path)
                    }
                }
            }
            .padding(.vertical, 12)
        }
        .refreshable { await load() }
        .navigationTitle(greeting)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { path.append(.recent) } label: { Image(systemName: "clock.arrow.circlepath") }
                    .accessibilityLabel("最近播放")
                Button { path.append(.recognition) } label: { Image(systemName: "waveform.badge.magnifyingglass") }
                    .accessibilityLabel("听歌识曲")
                Button { path.append(.settings) } label: {
                    if let imageURL = model.profile?.imageURL {
                        ArtworkView(url: imageURL, kind: .artist).frame(width: 30, height: 30)
                    } else {
                        Image(systemName: "gearshape")
                    }
                }
                .accessibilityLabel("设置")
            }
        }
        .task(id: model.session.accessToken + facet) { await load() }
    }

    private var greeting: String {
        if let name = model.profile?.displayName, !name.isEmpty { return AppLanguage.format("你好，%@", name) }
        let hour = Calendar.current.component(.hour, from: Date())
        if hour < 6 { return AppLanguage.text("夜深了") }
        if hour < 12 { return AppLanguage.text("早上好") }
        if hour < 18 { return AppLanguage.text("下午好") }
        return AppLanguage.text("晚上好")
    }

    private var filterChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip("全部", value: "")
                chip("音乐", value: "music-chip")
                chip("播客", value: "podcasts-chip")
                Button { path.append(.dailyMix) } label: { Label("每日推荐", systemImage: "sparkles") }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                Button {
                    path.append(.category(MediaItem(uri: "spotify:page:0JQ5DAudkNjCgYMM0TZXDw", name: "排行榜")))
                } label: {
                    Label("排行榜", systemImage: "trophy")
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                Button { path.append(.stats) } label: { Label("听歌统计", systemImage: "chart.bar.fill") }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
            }
            .padding(.horizontal)
        }
    }

    private func chip(_ title: LocalizedStringKey, value: String) -> some View {
        Button(title) { facet = value }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .tint(facet == value ? .accentColor : .secondary.opacity(0.22))
            .foregroundStyle(facet == value ? .white : .primary)
    }

    private func load() async {
        guard model.session.hasIdentity else {
            isLoading = false
            errorMessage = AppLanguage.text("Spotify Web Player 正在取得访客身份")
            return
        }
        isLoading = true
        errorMessage = nil
        do {
            sections = try await model.api.home(facet: facet)
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }
}

struct DailyMixView: View {
    @Environment(AppModel.self) private var model
    @Binding var path: [AppRoute]
    @State private var mix: MediaItem?
    @State private var isLoading = false
    @State private var errorMessage: String?

    var body: some View {
        Group {
            if !model.session.isSignedIn {
                SignInPrompt(title: "每日推荐", message: "登录后查看 Spotify 为你生成的歌单。")
            } else if let mix {
                ItemDetailView(item: mix, path: $path)
            } else if isLoading {
                ProgressView()
            } else if let errorMessage {
                ContentUnavailableView("推荐加载失败", systemImage: "exclamationmark.circle", description: Text(errorMessage))
            } else {
                ContentUnavailableView("暂无每日推荐", systemImage: "sparkles")
            }
        }
        .navigationTitle(mix?.name ?? "每日推荐")
        .task(id: model.session.isSignedIn) {
            guard model.session.isSignedIn else { mix = nil; return }
            isLoading = true
            defer { isLoading = false }
            errorMessage = nil
            do {
                let result = try await model.api.dailyMix()
                if !Task.isCancelled { mix = result }
            } catch {
                if !Task.isCancelled { errorMessage = error.localizedDescription }
            }
        }
    }
}

struct HomeSectionView: View {
    @Environment(AppModel.self) private var model
    let uri: String
    let title: String
    @Binding var path: [AppRoute]
    @State private var items: [MediaItem] = []
    @State private var errorMessage: String?
    @State private var isLoading = true

    var body: some View {
        Group {
            if isLoading {
                ProgressView()
            } else if let errorMessage {
                ContentUnavailableView("加载失败", systemImage: "exclamationmark.circle", description: Text(errorMessage))
            } else if items.isEmpty {
                ContentUnavailableView("暂无内容", systemImage: "music.note.list")
            } else {
                List(items) { item in
                    if item.isPlayable {
                        TrackRow(item: item, context: items)
                    } else {
                        NavigationLink(value: item.kind == .category ? AppRoute.category(item) : .item(item)) {
                            HStack {
                                ArtworkView(url: item.imageURL, kind: item.kind).frame(width: 48, height: 48)
                                VStack(alignment: .leading) {
                                    Text(item.name)
                                    if !item.subtitle.isEmpty { Text(item.subtitle).font(.caption).foregroundStyle(.secondary) }
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(title)
        .task(id: uri) {
            defer { isLoading = false }
            do { items = try await model.api.homeSection(uri: uri) }
            catch { if !Task.isCancelled { errorMessage = error.localizedDescription } }
        }
    }
}

