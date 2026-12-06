import Charts
import SwiftUI

struct RecentView: View {
    @Environment(AppModel.self) private var model
    @Binding var path: [AppRoute]
    @State private var spotifySections: [ContentSection] = []

    var body: some View {
        List {
            if !model.history.entries.isEmpty {
                Section("本机最近播放") {
                    ForEach(model.history.entries) { entry in
                        TrackRow(item: entry.item, context: model.history.entries.map(\.item))
                    }
                }
            }
            ForEach(spotifySections) { section in
                Section(section.title) {
                    ForEach(section.items) { item in
                        Button { path.append(.item(item)) } label: {
                            HStack {
                                ArtworkView(url: item.imageURL, cornerRadius: 6, kind: item.kind).frame(width: 50, height: 50)
                                VStack(alignment: .leading) {
                                    Text(item.name).foregroundStyle(.primary)
                                    Text(item.subtitle).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("最近播放")
        .task {
            guard let username = model.profile?.username else { return }
            spotifySections = (try? await model.api.recentlyPlayed(username: username)) ?? []
        }
    }
}

struct ListeningStatsView: View {
    @Environment(AppModel.self) private var model

    private var topEntries: [ListeningHistory.Entry] {
        Array(model.history.entries.sorted { $0.playCount > $1.playCount }.prefix(12))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack(spacing: 16) {
                    statCard(title: "播放曲目", value: "\(model.history.entries.count)", icon: "music.note")
                    statCard(title: "累计播放", value: "\(model.history.entries.reduce(0) { $0 + $1.playCount })", icon: "play.fill")
                }
                .padding(.horizontal)

                if topEntries.isEmpty {
                    ContentUnavailableView("还没有播放记录", systemImage: "chart.bar")
                        .frame(maxWidth: .infinity)
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("播放最多").font(.title2.bold())
                        Chart(topEntries) { entry in
                            BarMark(
                                x: .value("次数", entry.playCount),
                                y: .value("歌曲", entry.item.name)
                            )
                            .foregroundStyle(Color.accentColor.gradient)
                            .annotation(position: .trailing) { Text("\(entry.playCount)").font(.caption) }
                        }
                        .frame(height: max(260, CGFloat(topEntries.count) * 34))
                    }
                    .padding()
                }
            }
            .padding(.vertical)
        }
        .navigationTitle("听歌统计")
    }

    private func statCard(title: String, value: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: icon).font(.title2).foregroundStyle(Color.accentColor)
            Text(value).font(.title.bold())
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }
}
