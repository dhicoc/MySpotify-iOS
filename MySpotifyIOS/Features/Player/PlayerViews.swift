import SwiftUI

struct MiniPlayerView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let item = model.playback.current {
            VStack(spacing: 0) {
                if model.playback.duration > 0 {
                    GeometryReader { proxy in
                        Rectangle()
                            .fill(Color.accentColor)
                            .frame(width: proxy.size.width * min(1, model.playback.position / model.playback.duration))
                    }
                    .frame(height: 2)
                }
                HStack(spacing: 10) {
                    ArtworkView(url: item.imageURL, cornerRadius: 5, kind: item.kind)
                        .frame(width: 46, height: 46)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text(item.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { model.playback.isNowPlayingPresented = true }
                    Spacer()
                    Button { model.playback.togglePlayPause() } label: {
                        Image(systemName: model.playback.isPlaying ? "pause.fill" : "play.fill")
                            .frame(width: 38, height: 38)
                    }
                    .buttonStyle(.plain)
                    Button { model.playback.playNext() } label: {
                        Image(systemName: "forward.end.fill").frame(width: 34, height: 38)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
            }
            .background(.ultraThinMaterial)
            .contentShape(Rectangle())
            .onTapGesture { model.playback.isNowPlayingPresented = true }
        }
    }
}

struct NowPlayingView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model
    @State private var pane: PlayerPane = .lyrics
    @State private var isDevicesPresented = false
    let showWebPlayer: () -> Void

    enum PlayerPane: String, CaseIterable, Identifiable {
        case lyrics = "歌词"
        case queue = "队列"
        var id: String { rawValue }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                background
                ScrollView {
                    VStack(spacing: 24) {
                        artwork
                        metadata
                        progress
                        controls
                        secondaryControls
                        Picker("面板", selection: $pane) {
                            ForEach(PlayerPane.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .padding(.horizontal)

                        switch pane {
                        case .lyrics: LyricsView()
                        case .queue: QueueView()
                        }
                    }
                    .padding(.vertical, 18)
                }
            }
            .navigationTitle("正在播放")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { Image(systemName: "chevron.down") }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: showWebPlayer) { Image(systemName: "play.rectangle.fill") }
                        .accessibilityLabel("打开播放器或 MV")
                }
            }
            .sheet(isPresented: $isDevicesPresented) { DevicesView() }
        }
    }

    private var background: some View {
        LinearGradient(
            colors: [Color.accentColor.opacity(0.28), Color(.systemBackground), Color(.systemBackground)],
            startPoint: .top,
            endPoint: .bottom
        )
        .ignoresSafeArea()
    }

    private var artwork: some View {
        ArtworkView(url: model.playback.current?.imageURL, cornerRadius: 18, kind: model.playback.current?.kind ?? .track)
            .frame(maxWidth: 360)
            .aspectRatio(1, contentMode: .fit)
            .padding(.horizontal, 30)
            .shadow(color: .black.opacity(0.28), radius: 28, y: 14)
    }

    private var metadata: some View {
        VStack(spacing: 5) {
            Text(model.playback.current?.name ?? "未播放")
                .font(.title2.bold()).lineLimit(2).multilineTextAlignment(.center)
            Text(model.playback.current?.subtitle ?? "")
                .foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(.horizontal)
    }

    private var progress: some View {
        VStack(spacing: 2) {
            Slider(value: progressBinding, in: 0...max(1, model.playback.duration), onEditingChanged: { editing in
                if !editing { model.playback.seek(to: model.playback.position) }
            })
            HStack {
                Text(model.playback.position.clockString)
                Spacer()
                Text(model.playback.duration.clockString)
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 24)
    }

    private var controls: some View {
        HStack(spacing: 42) {
            Button { model.playback.playPrevious() } label: { Image(systemName: "backward.end.fill").font(.title) }
            Button { model.playback.togglePlayPause() } label: {
                Image(systemName: model.playback.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 66))
            }
            Button { model.playback.playNext() } label: { Image(systemName: "forward.end.fill").font(.title) }
        }
        .buttonStyle(.plain)
    }

    private var secondaryControls: some View {
        HStack {
            Button { model.playback.shuffle.toggle() } label: {
                Image(systemName: "shuffle").foregroundStyle(model.playback.shuffle ? Color.accentColor : .secondary)
            }
            Spacer()
            Button { isDevicesPresented = true } label: { Image(systemName: "airplayaudio") }
            Spacer()
            Button { model.playback.cycleRepeatMode() } label: {
                Image(systemName: model.playback.repeatMode.systemImage)
                    .foregroundStyle(model.playback.repeatMode == .off ? .secondary : Color.accentColor)
            }
        }
        .font(.title3)
        .padding(.horizontal, 42)
    }

    private var progressBinding: Binding<Double> {
        Binding(
            get: { model.playback.position },
            set: { model.playback.seek(to: $0) }
        )
    }
}

struct LyricsView: View {
    @Environment(AppModel.self) private var model
    @State private var lines: [LyricsLine] = []
    @State private var isLoading = false

    private var currentIndex: Int? {
        lines.lastIndex { $0.time <= model.playback.position + 0.1 }
    }

    var body: some View {
        Group {
            if isLoading {
                ProgressView("正在查找歌词…").frame(maxWidth: .infinity).padding(.vertical, 50)
            } else if lines.isEmpty {
                ContentUnavailableView("暂无歌词", systemImage: "quote.bubble")
                    .frame(maxWidth: .infinity)
            } else {
                ScrollViewReader { proxy in
                    LazyVStack(alignment: .leading, spacing: 18) {
                        ForEach(Array(lines.enumerated()), id: \.element.id) { index, line in
                            Button {
                                model.playback.seek(to: line.time)
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(line.text.isEmpty ? "♪" : line.text)
                                        .font(index == currentIndex ? .title2.bold() : .title3.weight(.semibold))
                                        .foregroundStyle(index == currentIndex ? .primary : .secondary)
                                    if model.preferences.showTranslations, let translation = line.translation {
                                        Text(translation).font(.body).foregroundStyle(.secondary)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                            .id(index)
                        }
                    }
                    .padding(.horizontal, 24)
                    .onChange(of: currentIndex) { _, index in
                        guard let index else { return }
                        withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo(index, anchor: .center) }
                    }
                }
                .frame(minHeight: 360, maxHeight: 560)
            }
        }
        .task(id: model.playback.current?.uri) {
            guard let current = model.playback.current else { lines = []; return }
            isLoading = true
            lines = await model.lyrics.lyrics(for: current)
            isLoading = false
        }
    }
}

struct QueueView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("接下来播放").font(.headline).padding(.horizontal)
            ForEach(Array(model.playback.queue.enumerated()), id: \.element.id) { index, item in
                Button {
                    model.playback.play(item, in: model.playback.queue)
                } label: {
                    HStack(spacing: 10) {
                        Text("\(index + 1)").font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 22)
                        ArtworkView(url: item.imageURL, cornerRadius: 5, kind: item.kind).frame(width: 46, height: 46)
                        VStack(alignment: .leading) {
                            Text(item.name).foregroundStyle(index == model.playback.queueIndex ? Color.accentColor : .primary).lineLimit(1)
                            Text(item.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        if index == model.playback.queueIndex, model.playback.isPlaying {
                            Image(systemName: "waveform").foregroundStyle(Color.accentColor)
                        }
                    }
                    .padding(.horizontal)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical)
    }
}

struct DevicesView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model
    @State private var devices: [SpotifyDevice] = []
    @State private var isLoading = true
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            List {
                if isLoading {
                    ProgressView("正在查找设备…")
                } else if let errorMessage {
                    ContentUnavailableView("设备加载失败", systemImage: "airplayaudio.badge.exclamationmark", description: Text(errorMessage))
                } else if devices.isEmpty {
                    ContentUnavailableView("没有在线设备", systemImage: "airplayaudio")
                } else {
                    ForEach(devices) { device in
                        Button {
                            Task {
                                do {
                                    try await model.api.transferPlayback(to: device.id)
                                    dismiss()
                                } catch { errorMessage = error.localizedDescription }
                            }
                        } label: {
                            HStack {
                                Image(systemName: icon(for: device.type)).frame(width: 30)
                                VStack(alignment: .leading) {
                                    Text(device.name).foregroundStyle(.primary)
                                    Text(device.type).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if device.isActive { Image(systemName: "speaker.wave.2.fill").foregroundStyle(Color.accentColor) }
                            }
                        }
                        .disabled(device.isRestricted)
                    }
                }
            }
            .navigationTitle("连接设备")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
            .task { await load() }
        }
    }

    private func load() async {
        isLoading = true
        do { devices = try await model.api.devices() }
        catch { errorMessage = error.localizedDescription }
        isLoading = false
    }

    private func icon(for type: String) -> String {
        switch type.lowercased() {
        case "smartphone": "iphone"
        case "computer": "laptopcomputer"
        case "speaker": "hifispeaker.fill"
        case "tv": "tv.fill"
        default: "airplayaudio"
        }
    }
}
