import AVKit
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
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityIdentifier("mini-player-open")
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
    @State private var showsFullscreenPlayer = false

    enum PlayerPane: String, CaseIterable, Identifiable {
        case lyrics = "歌词"
        case queue = "队列"
        case stage = "舞台"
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
                        PlayerProgressView()
                        PlayerTransportButtons()
                        secondaryControls
                        sleepTimerControl
                        Picker("面板", selection: $pane) {
                            ForEach(PlayerPane.allCases) { tab in
                                Text(LocalizedStringKey(tab == .lyrics && model.playback.current?.kind == .episode ? "逐字稿" : tab.rawValue)).tag(tab)
                            }
                        }
                        .pickerStyle(.segmented)
                        .padding(.horizontal)

                        switch pane {
                        case .lyrics: LyricsView()
                        case .queue: QueueView()
                        case .stage: LyricsView(stage: true)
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
                    Button {
                        showsFullscreenPlayer = true
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                    }
                    .accessibilityLabel("打开全屏播放器")
                    .accessibilityIdentifier("now-playing-expand")
                }
            }
            .navigationDestination(isPresented: $showsFullscreenPlayer) {
                FullscreenPlayerView()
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
            .aspectRatio(model.playback.current?.kind == .episode ? 16.0 / 9.0 : 1, contentMode: .fit)
            .padding(.horizontal, 30)
            .shadow(color: .black.opacity(0.28), radius: 28, y: 14)
    }

    private var metadata: some View {
        VStack(spacing: 5) {
            Text(model.playback.current?.name ?? "未播放")
                .font(.title2.bold()).lineLimit(2).multilineTextAlignment(.center)
            Text(model.playback.current?.subtitle ?? "")
                .foregroundStyle(.secondary).lineLimit(1)
            if model.playback.canWatchMusicVideo {
                Button {
                    if !model.playback.playingVideo { model.playback.switchVideo(true) }
                    showsFullscreenPlayer = true
                } label: {
                    Label("看 MV", systemImage: "play.rectangle.fill")
                }
                .buttonStyle(.bordered)
                .disabled(model.playback.isPreparing)
            }
            if let bitrate = model.playback.bitrate, bitrate > 0 {
                Text("\(bitrate / 1_000) kbps").font(.caption).foregroundStyle(.secondary)
            }
            if model.playback.isPreparing { ProgressView("正在准备媒体…").controlSize(.small) }
        }
        .padding(.horizontal)
    }

    private var secondaryControls: some View {
        HStack {
            if model.playback.current?.kind == .episode {
                Menu {
                    ForEach([0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 2.5, 3], id: \.self) { rate in
                        Button { model.playback.setRate(rate) } label: {
                            if model.playback.rate == rate {
                                Label(String(format: "%g×", rate), systemImage: "checkmark")
                            } else {
                                Text(String(format: "%g×", rate))
                            }
                        }
                    }
                } label: {
                    Text(String(format: "%g×", model.playback.rate)).monospacedDigit()
                }
                .accessibilityLabel("播客倍速")
            } else {
                Button { model.playback.toggleShuffle() } label: {
                    Image(systemName: "shuffle").foregroundStyle(model.playback.shuffle ? Color.accentColor : .secondary)
                }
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

    private var sleepTimerControl: some View {
        Menu {
            ForEach([5, 15, 30, 45, 60], id: \.self) { minutes in
                Button {
                    model.playback.scheduleSleepTimer(minutes: minutes)
                } label: {
                    Text("\(minutes) 分钟")
                }
            }
            Button("播完当前曲目后停止") { model.playback.stopAfterCurrentItem() }
            if model.playback.sleepTimer != nil {
                Button("取消定时", role: .cancel) { model.playback.cancelSleepTimer() }
            }
        } label: {
            HStack(spacing: 6) {
                Label("睡眠定时", systemImage: "moon")
                if let timer = model.playback.sleepTimer {
                    switch timer {
                    case .deadline(let deadline):
                        Text(deadline, style: .timer).monospacedDigit()
                    case .endOfItem:
                        Text("当前曲目结束")
                    }
                }
            }
            .font(.footnote)
        }
        .disabled(model.playback.current == nil)
    }
}

struct PlayerProgressView: View {
    @Environment(AppModel.self) private var model
    @State private var seekPosition: Double?

    var body: some View {
        VStack(spacing: 2) {
            Slider(value: progressBinding, in: 0...max(1, model.playback.duration), onEditingChanged: { editing in
                if editing {
                    seekPosition = model.playback.position
                } else if let seekPosition {
                    model.playback.seek(to: seekPosition)
                    self.seekPosition = nil
                }
            })
            .accessibilityIdentifier("player-progress")
            HStack {
                Text((seekPosition ?? model.playback.position).clockString)
                Spacer()
                Text(model.playback.duration.clockString)
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 24)
        .onChange(of: model.playback.current?.uri) { _, _ in seekPosition = nil }
    }

    private var progressBinding: Binding<Double> {
        Binding(
            get: { min(seekPosition ?? model.playback.position, max(1, model.playback.duration)) },
            set: { value in
                if seekPosition == nil { model.playback.seek(to: value) }
                else { seekPosition = value }
            }
        )
    }
}

struct PlayerTransportButtons: View {
    @Environment(AppModel.self) private var model

    var body: some View {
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
}

struct LyricsView: View {
    @Environment(AppModel.self) private var model
    @State private var lines: [LyricsLine] = []
    @State private var isLoading = false
    let stage: Bool

    init(stage: Bool = false) {
        self.stage = stage
    }

    private var currentIndex: Int? {
        lines.lastIndex { $0.isTimed && $0.time <= model.playback.position + 0.1 }
    }

    var body: some View {
        Group {
            if isLoading {
                ProgressView("正在查找歌词…").frame(maxWidth: .infinity).padding(.vertical, 50)
            } else if lines.isEmpty {
                ContentUnavailableView(model.playback.current?.kind == .episode ? "暂无逐字稿" : "暂无歌词", systemImage: "quote.bubble")
                    .frame(maxWidth: .infinity)
            } else if stage {
                let index = currentIndex ?? 0
                let line = lines[index]
                VStack(spacing: 16) {
                    Text(lineText(line, isCurrent: true))
                        .font(.system(.largeTitle, design: .rounded, weight: .bold))
                        .multilineTextAlignment(.center)
                        .contentTransition(.opacity)
                    if model.preferences.showTranslations, let translation = line.translation {
                        Text(translation).font(.title3).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                    if let next = lines[safe: index + 1] {
                        Text(next.text).font(.headline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, minHeight: 220)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                .padding(.horizontal)
            } else {
                ScrollViewReader { proxy in
                    LazyVStack(alignment: .leading, spacing: 18) {
                        ForEach(Array(lines.enumerated()), id: \.element.id) { index, line in
                            Button {
                                model.playback.seek(to: line.time)
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(lineText(line, isCurrent: index == currentIndex))
                                        .font(index == currentIndex ? .title2.bold() : .title3.weight(.semibold))
                                        .foregroundStyle(index == currentIndex ? .primary : .secondary)
                                    if model.preferences.showTranslations, let translation = line.translation {
                                        Text(translation).font(.body).foregroundStyle(.secondary)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                            .disabled(!line.isTimed)
                            .id(index)
                        }
                    }
                    .padding(.horizontal, 24)
                    .onChange(of: currentIndex) { _, index in
                        guard let index else { return }
                        withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo(index, anchor: .center) }
                    }
                }
            }
        }
        .task(id: model.playback.current?.uri) {
            guard let current = model.playback.current else { lines = []; return }
            isLoading = true
            lines = []
            let result = await model.lyrics.lyrics(for: current)
            guard !Task.isCancelled else { return }
            lines = result
            isLoading = false
        }
    }

    private func lineText(_ line: LyricsLine, isCurrent: Bool) -> AttributedString {
        guard isCurrent, !line.words.isEmpty else { return AttributedString(line.text.isEmpty ? "♪" : line.text) }
        var result = AttributedString()
        let activeIndex = line.words.lastIndex { $0.time <= model.playback.position + 0.1 }
        for (index, word) in line.words.enumerated() {
            var part = AttributedString(word.text)
            if index == activeIndex { part.foregroundColor = .accentColor }
            result.append(part)
        }
        return result
    }
}

struct QueueView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("接下来播放").font(.headline).padding(.horizontal)
            ForEach(Array(model.playback.queue.enumerated()), id: \.offset) { index, item in
                Button {
                    model.playback.playQueueItem(at: index)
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
                .contextMenu {
                    Button { model.playback.moveQueueItem(at: index, by: -1) } label: {
                        Label("上移", systemImage: "arrow.up")
                    }
                    .disabled(index == 0)
                    Button { model.playback.moveQueueItem(at: index, by: 1) } label: {
                        Label("下移", systemImage: "arrow.down")
                    }
                    .disabled(index + 1 >= model.playback.queue.count)
                    Button(role: .destructive) {
                        model.playback.removeQueueItems(at: IndexSet(integer: index))
                    } label: {
                        Label("移出队列", systemImage: "trash")
                    }
                    .disabled(index == model.playback.queueIndex && model.playback.current != nil)
                }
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
    @State private var remote: RemotePlayback?
    @State private var busy = false
    @State private var cast = CastDiscovery()
    @State private var castWake = CastWake()
    @State private var castTask: Task<Void, Never>?
    @State private var castPhase: CastWake.Phase?
    @State private var castError: String?
    @State private var showsCast = false

    var body: some View {
        NavigationStack {
            List {
                Section("系统音频输出") {
                    HStack {
                        Text("AirPlay")
                        Spacer()
                        AirPlayPicker().frame(width: 42, height: 42)
                    }
                }
                if isLoading {
                    ProgressView("正在查找设备…")
                } else if let errorMessage {
                    ContentUnavailableView("设备加载失败", systemImage: "airplayaudio.badge.exclamationmark", description: Text(errorMessage))
                } else if devices.isEmpty {
                    ContentUnavailableView("没有在线设备", systemImage: "airplayaudio")
                } else {
                    ForEach(devices.filter { $0.id != nil }) { device in
                        Button {
                            guard let id = device.id else { return }
                            Task {
                                busy = true
                                defer { busy = false }
                                do {
                                    try await model.api.transferPlayback(to: id)
                                    await load()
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
                        .disabled(device.isRestricted || busy || device.isActive)
                    }
                }
                if let remote, let id = remote.device.id, !remote.device.isRestricted {
                    remoteControls(remote, id: id)
                }
                Section("Google Cast") {
                    if !showsCast {
                        Button("查找局域网设备") {
                            showsCast = true
                            cast.start()
                            castWake.startDiscovery()
                        }
                    } else if let errorMessage = cast.errorMessage {
                        Text(errorMessage).foregroundStyle(.secondary)
                    } else if cast.speakers.isEmpty {
                        ProgressView("正在查找 Cast 设备…")
                    } else {
                        ForEach(cast.speakers) { speaker in
                            if let target = CastDiscovery.target(for: speaker, devices: devices), let id = target.id {
                                Button { transfer(to: id) } label: {
                                    Label(speaker.name, systemImage: "hifispeaker")
                                }
                                .disabled(busy || target.isActive)
                            } else {
                                Button {
                                    wake(speaker)
                                } label: {
                                    LabeledContent {
                                        Text("唤醒并连接")
                                    } label: {
                                        Label(speaker.name, systemImage: "hifispeaker")
                                    }
                                }
                                .disabled(busy)
                            }
                        }
                        Button("刷新 Spotify 设备") { Task { await load() } }.disabled(busy)
                    }
                    if let castPhase {
                        ProgressView(LocalizedStringKey(castPhase.rawValue))
                    }
                    if let castError {
                        Text(castError).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("连接设备")
            .onDisappear {
                castTask?.cancel()
                castWake.stopDiscovery()
                cast.stop()
                showsCast = false
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
            .refreshable { await load() }
            .task {
                await load()
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(5))
                    guard !Task.isCancelled, errorMessage == nil else { return }
                    if !busy { await refreshRemote() }
                    if !model.session.isSignedIn { return }
                }
            }
        }
    }

    private func wake(_ speaker: CastDiscovery.Speaker) {
        guard !busy else { return }
        guard model.session.isSignedIn else {
            castError = AppLanguage.text("请先登录 Spotify")
            return
        }
        busy = true
        castError = nil
        castTask = Task {
            defer { busy = false; castPhase = nil; castTask = nil }
            do {
                _ = try await castWake.wake(speaker, api: model.api, local: { localPlayback }) { castPhase = $0 }
                model.playback.loseConnectPlayback()
                await load()
            } catch {
                if !Task.isCancelled {
                    castError = AppLanguage.format("无法连接 %@：%@", speaker.name, error.localizedDescription)
                }
            }
        }
    }

    private var localPlayback: CastWake.LocalPlayback? {
        let player = model.playback
        guard player.isPlaying, player.playingNative, !model.connectReceiver.managesQueue,
              let current = player.current else { return nil }
        let following = player.queue.dropFirst(player.queueIndex + 1).prefix(49).map(\.uri)
        return .init(uris: [current.uri] + following, position: Int(player.position * 1_000))
    }

    private func transfer(to id: String) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                if let localPlayback { try await model.api.startCastPlayback(on: id, local: localPlayback) }
                else { try await model.api.transferPlayback(to: id) }
                model.playback.loseConnectPlayback()
                await load()
            } catch { errorMessage = error.localizedDescription }
        }
    }

    @ViewBuilder
    private func remoteControls(_ status: RemotePlayback, id: String) -> some View {
        Section(AppLanguage.format("遥控 %@", status.device.name)) {
            if let item = status.item {
                LabeledContent(item.name, value: item.artists?.map(\.name).joined(separator: "、") ?? "")
            }
            HStack {
                Button { send(.previous, to: id) } label: { Image(systemName: "backward.end.fill") }
                    .accessibilityLabel("上一首")
                Spacer()
                Button { send(status.is_playing ? .pause : .play, to: id) } label: {
                    Image(systemName: status.is_playing ? "pause.fill" : "play.fill")
                }
                .accessibilityLabel(LocalizedStringKey(status.is_playing ? "暂停" : "播放"))
                Spacer()
                Button { send(.next, to: id) } label: { Image(systemName: "forward.end.fill") }
                    .accessibilityLabel("下一首")
            }
            .buttonStyle(.borderless)
            Menu("播放选项") {
                Button(LocalizedStringKey(status.shuffle_state ? "关闭随机" : "打开随机")) {
                    send(.shuffle(!status.shuffle_state), to: id)
                }
                Button("关闭循环") { send(.repeatMode("off"), to: id) }
                Button("列表循环") { send(.repeatMode("context"), to: id) }
                Button("单曲循环") { send(.repeatMode("track"), to: id) }
            }
            if let time = status.progress_ms, let length = status.item?.duration_ms, length > 0 {
                RemoteSlider(label: "进度", value: min(time, length), maximum: length) { send(.seek($0), to: id) }
            }
            if let volume = status.device.volumePercent, status.device.supportsVolume != false {
                RemoteSlider(label: "音量", value: volume, maximum: 100) { send(.volume($0), to: id) }
            }
        }
        .disabled(busy)
    }

    private func send(_ command: SpotifyAPIClient.RemoteCommand, to id: String) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                try await model.api.remoteControl(command, deviceID: id)
                await refreshRemote()
            } catch { errorMessage = error.localizedDescription }
        }
    }

    private func refreshRemote() async {
        do { remote = try await model.api.currentPlayback() }
        catch { if !Task.isCancelled { errorMessage = error.localizedDescription } }
    }

    private func load() async {
        errorMessage = nil
        isLoading = devices.isEmpty
        defer { isLoading = false }
        do {
            devices = try await model.api.devices()
            await refreshRemote()
        }
        catch { errorMessage = error.localizedDescription }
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

private struct AirPlayPicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = .label
        view.accessibilityLabel = "AirPlay 输出设备"
        return view
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

private struct RemoteSlider: View {
    let label: String
    let value: Int
    let maximum: Int
    let commit: (Int) -> Void
    @State private var changed: Double?

    var body: some View {
        LabeledContent(label) {
            Slider(value: Binding(
                get: { changed ?? Double(value) },
                set: { changed = $0 }
            ), in: 0...Double(maximum), onEditingChanged: { editing in
                if !editing, let changed {
                    commit(Int(changed))
                    self.changed = nil
                }
            })
            .accessibilityLabel(label)
        }
    }
}
