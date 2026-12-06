import SwiftUI

struct SearchView: View {
    @Environment(AppModel.self) private var model
    @Binding var path: [AppRoute]
    @State private var query = ""
    @State private var sections: [ContentSection] = []
    @State private var browseSections: [ContentSection] = []
    @State private var isSearching = false
    @State private var errorMessage: String?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 26) {
                if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    if browseSections.isEmpty {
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
        .task { await loadBrowse() }
        .task(id: query) { await runSearch() }
    }

    @ViewBuilder
    private func searchSection(_ section: ContentSection) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(section.title).font(.title2.bold()).padding(.horizontal)
            if section.items.allSatisfy({ $0.kind == .track || $0.kind == .episode }) {
                LazyVStack(spacing: 2) {
                    ForEach(section.items) { item in
                        TrackRow(item: item, context: section.items)
                            .padding(.horizontal)
                    }
                }
            } else {
                SectionCarousel(section: section, path: $path)
            }
        }
    }

    private func loadBrowse() async {
        guard browseSections.isEmpty, model.session.hasIdentity else { return }
        browseSections = (try? await model.api.browse()) ?? []
    }

    private func runSearch() async {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else {
            sections = []
            errorMessage = nil
            return
        }
        isSearching = true
        try? await Task.sleep(for: .milliseconds(350))
        guard !Task.isCancelled else { return }
        do {
            sections = try await model.api.search(term)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
            sections = []
        }
        isSearching = false
    }
}

