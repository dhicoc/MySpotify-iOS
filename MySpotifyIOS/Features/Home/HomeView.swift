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
        if let name = model.profile?.displayName, !name.isEmpty { return "你好，\(name)" }
        let hour = Calendar.current.component(.hour, from: Date())
        if hour < 6 { return "夜深了" }
        if hour < 12 { return "早上好" }
        if hour < 18 { return "下午好" }
        return "晚上好"
    }

    private var filterChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip("全部", value: "")
                chip("音乐", value: "music-chip")
                chip("播客", value: "podcasts-chip")
                Button { path.append(.stats) } label: { Label("听歌统计", systemImage: "chart.bar.fill") }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
            }
            .padding(.horizontal)
        }
    }

    private func chip(_ title: String, value: String) -> some View {
        Button(title) { facet = value }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .tint(facet == value ? .accentColor : .secondary.opacity(0.22))
            .foregroundStyle(facet == value ? .white : .primary)
    }

    private func load() async {
        guard model.session.hasIdentity else {
            isLoading = false
            errorMessage = "Spotify Web Player 正在取得访客身份"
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

