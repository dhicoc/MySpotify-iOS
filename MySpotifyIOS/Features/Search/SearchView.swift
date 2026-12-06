import SwiftUI

struct SearchView: View {
    @Environment(AppModel.self) private var model
    @Binding var path: [AppRoute]
    @State private var query = ""
    @State private var sections: [ContentSection] = []
    @State private var browseSections: [ContentSection] = []
    @State private var isSearching = false
    @State private var errorMessage: String?
    @State private var browseError: String?
    @AppStorage("searchHistory") private var historyData = Data()

    private var history: [String] { (try? JSONDecoder().decode([String].self, from: historyData)) ?? [] }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 26) {
                if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    if !history.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text("最近搜索").font(.headline)
                                Spacer()
                                Button("清除") { historyData = Data() }
                            }
                            ForEach(history, id: \.self) { term in
                                Button { query = term } label: { Label(term, systemImage: "clock") }
                            }
                        }
                        .padding(.horizontal)
                    }
                    if let browseError {
                        ContentUnavailableView("浏览加载失败", systemImage: "wifi.exclamationmark", description: Text(browseError))
                    } else if browseSections.isEmpty {
                        LoadingSectionsView()
                    } else {
                        ForEach(browseSections) { section in
                            SectionCarousel(section: section, path: $path)
                        }
                    }
                } else if isSearching {
                    ProgressView("搜索中…").frame(maxWidth: .infinity).padding(.top, 80)
                } else if let errorMessage {
                    ContentUnavailableView("搜索失败", systemImage: "exclamationmark.magnifyingglass", description: Text(errorMessage))
                } else if sections.isEmpty {
                    ContentUnavailableView.search(text: query)
                } else {
                    ForEach(sections) { section in
                        searchSection(section)
                    }
                }
            }
            .padding(.vertical)
        }
        .navigationTitle("搜索")
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "歌曲、艺人、专辑、歌单或播客")
        .task(id: model.session.accessToken) { await loadBrowse() }
        .task(id: query + model.session.accessToken) { await runSearch() }
        .refreshable { await loadBrowse(force: true) }
        .onSubmit(of: .search) { recordSearch() }
    }

    @ViewBuilder
    private func searchSection(_ section: ContentSection) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(section.title).font(.title2.bold()).padding(.horizontal)
            if section.items.allSatisfy({ $0.kind == .track || $0.kind == .episode }) {
                LazyVStack(spacing: 2) {
                    ForEach(section.items) { item in
                        TrackRow(item: item, context: section.items, onOpenDetail: { path.append(.item(item)); recordSearch() })
                            .padding(.horizontal)
                    }
                }
            } else {
                SectionCarousel(section: section, path: $path)
            }
        }
    }

    private func recordSearch() {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return }
        let updated = [term] + Array(history.filter { $0.caseInsensitiveCompare(term) != .orderedSame }.prefix(9))
        if let data = try? JSONEncoder().encode(updated) { historyData = data }
    }

    private func loadBrowse(force: Bool = false) async {
        guard force || browseSections.isEmpty, model.session.hasIdentity else { return }
        browseError = nil
        do {
            let results = try await model.api.browse()
            if !Task.isCancelled { browseSections = results }
        } catch {
            if !Task.isCancelled { browseError = error.localizedDescription }
        }
    }

    private func runSearch() async {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else {
            sections = []
            errorMessage = nil
            isSearching = false
            return
        }
        guard model.session.hasIdentity else { isSearching = false; return }
        isSearching = true
        try? await Task.sleep(for: .milliseconds(350))
        guard !Task.isCancelled else { return }
        do {
            let result = try await model.api.search(term)
            guard !Task.isCancelled else { return }
            sections = result
            errorMessage = nil
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
            sections = []
        }
        isSearching = false
    }
}

