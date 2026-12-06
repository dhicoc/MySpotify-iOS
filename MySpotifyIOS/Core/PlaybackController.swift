import AVFoundation
import MediaPlayer
import Observation
import SwiftUI
import UIKit

@MainActor
@Observable
final class PlaybackController {
    private(set) var current: MediaItem?
    private(set) var queue: [MediaItem] = []
    private(set) var queueIndex = 0
    private(set) var isPlaying = false
    private(set) var position: TimeInterval = 0
    private(set) var duration: TimeInterval = 0
    private(set) var volume: Double = 1
    private(set) var shuffle = UserDefaults.standard.bool(forKey: "queueShuffle")
    private(set) var repeatMode = RepeatMode(rawValue: UserDefaults.standard.string(forKey: "queueRepeat") ?? "") ?? .off
    private(set) var rate = UserDefaults.standard.object(forKey: "podcastRate") as? Double ?? 1
    var isNowPlayingPresented = false
    var onTrackStarted: ((MediaItem) -> Void)?
    var recommend: ((MediaItem) async -> [MediaItem])?
    var mediaFailure: ((String) -> Void)?
    var api: SpotifyAPIClient?
    var prefersHighQuality: (() -> Bool)?
    var crossfadeSeconds: (() -> Int)?
    var isConnectQueue: (() -> Bool)?
    var editConnectQueue: ((ConnectReceiver.QueueAction) -> Bool)?
    private(set) var videoAvailable = false
    private(set) var playingVideo = false
    private(set) var playingNative = false
    private(set) var bitrate: Int?
    private(set) var isPreparing = false
    private(set) var sleepTimer: SleepTimer?
    @ObservationIgnored private var sleepTask: Task<Void, Never>?
    var nativePlayer: AVPlayer { native.player }
    var canWatchMusicVideo: Bool {
        current?.kind == .track && videoAvailable && (started || playingVideo)
    }

    enum SleepTimer: Equatable {
        case deadline(Date)
        case endOfItem
    }

    private let webPlayer: WebPlayerBridge
    private var native = NativePlayback()
    private var nextNative: NativePlayback?
    private var previousNative: NativePlayback?
    private var prefetch: Task<Void, Never>?
    private var fade: Task<Void, Never>?
    private var prepared: PreparedTrack?
    private var prefetchTarget: Int?
    private var fadeStart = false
    private var nativeGeneration = UUID()
    private var opening: Task<Void, Never>?
    private var attemptID = UUID()
    private var requestedVideo = false
    private var requestedQuality = false
    private var didDowngrade = false
    private var didRecover = false
    private var desiredPlaying = true
    private var takingHistory = true
    private var attemptedSeek: TimeInterval = 0
    private var started = false
    private var awaitingResume = false
    private var resumePosition: TimeInterval?
    private var seenQueueIndices = Set<Int>()
    private var historyIndices: [Int] = []
    private var lastSavedPosition: TimeInterval = 0
    private var continuation: Task<Void, Never>?
    private var artworkTask: Task<Void, Never>?
    private var artwork: MPMediaItemArtwork?

    private struct PreparedTrack {
        let receiver: NativePlayback
        let media: SpotifyMedia
        let item: MediaItem
        let index: Int
    }

    private struct SavedQueue: Codable {
        let queue: [MediaItem]
        let index: Int
        let position: TimeInterval
    }

    #if DEBUG
    private static var usesUITestPlayerFixture: Bool {
        ProcessInfo.processInfo.arguments.contains("--uitest-player-fixture")
    }
    #endif

    enum RepeatMode: String, CaseIterable {
        case off
        case context
        case track

        var systemImage: String { self == .track ? "repeat.1" : "repeat" }
    }

    init(webPlayer: WebPlayerBridge) {
        self.webPlayer = webPlayer
        webPlayer.onPlaybackSnapshot = { [weak self] snapshot in
            guard self?.playingNative == false, self?.isPreparing == false else { return }
            self?.apply(snapshot)
        }
        observeMain(native)
        var saved = UserDefaults.standard.data(forKey: "savedQueue").flatMap {
            try? JSONDecoder().decode(SavedQueue.self, from: $0)
        }
        #if DEBUG
        if Self.usesUITestPlayerFixture {
            saved = SavedQueue(
                queue: [MediaItem(uri: "spotify:track:ui-test", name: "Player UI Test", durationMilliseconds: 240_000)],
                index: 0, position: 36
            )
        }
        #endif
        if let saved, let item = saved.queue[safe: saved.index] {
            queue = saved.queue
            queueIndex = saved.index
            current = item
            videoAvailable = item.hasVideo == true
            position = saved.position
            duration = max(saved.position, TimeInterval(item.durationMilliseconds ?? 0) / 1_000)
            awaitingResume = true
            seenQueueIndices = [saved.index]
            loadArtwork(for: item)
        }
        configureAudioSession()
        configureRemoteCommands()
    }

    func play(_ item: MediaItem, in context: [MediaItem] = []) {
        guard item.isPlayable else { return }
        queue = context.filter(\.isPlayable)
        if !queue.contains(item) { queue.insert(item, at: 0) }
        historyIndices = []
        seenQueueIndices = []
        playQueueItem(at: queue.firstIndex(of: item) ?? 0)
    }

    func playQueueItem(at index: Int) {
        guard let item = queue[safe: index] else { return }
        if sleepTimer == .endOfItem { cancelSleepTimer() }
        continuation?.cancel()
        if started, queueIndex != index { historyIndices.append(queueIndex) }
        queueIndex = index
        seenQueueIndices.insert(index)
        current = item
        started = false
        awaitingResume = false
        resumePosition = nil
        duration = TimeInterval(item.durationMilliseconds ?? 0) / 1_000
        position = 0
        isPlaying = false
        videoAvailable = item.hasVideo == true
        playingVideo = false
        bitrate = nil
        loadArtwork(for: item)
        persistQueue()
        updateNowPlayingInfo()
        beginPlayback(item, position: 0, video: false, playing: true, trackHistory: true)
    }

    func togglePlayPause() {
        guard let current else { return }
        if isPlaying { cancelTransition() }
        if awaitingResume {
            awaitingResume = false
            beginPlayback(current, position: position, video: false, playing: true, trackHistory: true)
            return
        }
        if isPreparing {
            desiredPlaying.toggle()
            if !desiredPlaying {
                opening?.cancel()
                attemptID = UUID()
                native.stop()
                playingNative = false
                isPreparing = false
                awaitingResume = true
            }
            return
        }
        if playingNative {
            desiredPlaying = !isPlaying
            native.toggle()
            return
        }
        if !started {
            beginPlayback(current, position: position, video: playingVideo, playing: true, trackHistory: true)
            return
        }
        Task { await webPlayer.togglePlayPause() }
    }

    func switchVideo(_ enabled: Bool) {
        guard let current, enabled != playingVideo, !isPreparing, started else { return }
        beginPlayback(current, position: position, video: enabled, playing: isPlaying, trackHistory: false)
    }

    func scheduleSleepTimer(minutes: Int) {
        cancelSleepTimer()
        let delay = TimeInterval(minutes * 60)
        sleepTimer = .deadline(Date().addingTimeInterval(delay))
        sleepTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.pauseForSleepTimer()
        }
    }

    func stopAfterCurrentItem() {
        guard current != nil else { return }
        cancelSleepTimer()
        cancelTransition()
        sleepTimer = .endOfItem
    }

    func cancelSleepTimer() {
        sleepTask?.cancel()
        sleepTask = nil
        sleepTimer = nil
    }

    func checkSleepTimerDeadline() {
        if case .deadline(let deadline)? = sleepTimer, deadline <= Date() {
            pauseForSleepTimer()
        }
    }

    private func pauseForSleepTimer() {
        cancelSleepTimer()
        cancelTransition()
        continuation?.cancel()
        desiredPlaying = false
        if isPreparing {
            opening?.cancel()
            attemptID = UUID()
            native.stop()
            playingNative = false
            isPreparing = false
            awaitingResume = current != nil
        } else if playingNative {
            native.setPlaying(false)
        } else if current != nil {
            Task { await webPlayer.pausePlayback() }
        }
        isPlaying = false
        persistQueue()
        updateNowPlayingInfo()
    }

    func applyConnectQueue(_ tracks: [MediaItem], position remotePosition: TimeInterval?, paused: Bool, options: JSONValue?) {
        guard let first = tracks.first else { return }
        cancelTransition()
        let sameTrack = current?.uri == first.uri
        if !sameTrack, sleepTimer == .endOfItem { cancelSleepTimer() }
        queue = tracks
        queueIndex = 0
        seenQueueIndices = [0]
        historyIndices = []
        if let shuffle = options?["shuffling_context"]?.boolValue { self.shuffle = shuffle }
        if let all = options?["repeating_context"]?.boolValue, let single = options?["repeating_track"]?.boolValue {
            repeatMode = single ? .track : all ? .context : .off
        }
        if sameTrack, playingNative, !isPreparing {
            if let remotePosition { seek(to: remotePosition) }
            desiredPlaying = !paused
            native.setPlaying(!paused)
        } else {
            let at = remotePosition ?? (sameTrack ? position : 0)
            current = first
            if !sameTrack {
                videoAvailable = first.hasVideo == true
                playingVideo = false
            }
            duration = TimeInterval(first.durationMilliseconds ?? 0) / 1_000
            if !sameTrack { loadArtwork(for: first) }
            beginPlayback(first, position: at, video: false, playing: !paused, trackHistory: !sameTrack || !started)
        }
        persistQueue()
    }

    func updateConnectQueue(_ tracks: [MediaItem]) {
        guard let first = tracks.first, first.uri == current?.uri,
              queueIndex != 0 || queue != tracks else { return }
        current = first
        queue = tracks
        queueIndex = 0
        historyIndices = []
        seenQueueIndices = [0]
        persistQueue()
    }

    func loseConnectPlayback() {
        cancelSleepTimer()
        cancelTransition()
        opening?.cancel()
        attemptID = UUID()
        native.stop()
        isPreparing = false
        playingNative = false
        isPlaying = false
        awaitingResume = current != nil
        persistQueue()
        updateNowPlayingInfo()
    }

    private func beginPlayback(_ item: MediaItem, position: TimeInterval, video: Bool, playing: Bool, trackHistory: Bool) {
        cancelTransition()
        requestedVideo = video
        requestedQuality = prefersHighQuality?() == true
        desiredPlaying = playing
        didDowngrade = false
        didRecover = false
        takingHistory = trackHistory
        attempt(item, at: position)
    }

    private func attempt(_ item: MediaItem, at position: TimeInterval, after delay: Duration? = nil) {
        cancelTransition()
        let previousTask = opening
        opening = nil
        previousTask?.cancel()
        native.stop()
        attemptedSeek = position
        let id = UUID()
        attemptID = id
        playingNative = false
        isPreparing = true
        started = false
        isPlaying = false
        self.position = position
        updateNowPlayingInfo()
        guard let api else {
            isPreparing = false
            mediaFailure?(AppLanguage.text("播放器服务尚未就绪。"))
            return
        }
        opening = Task {
            do {
                await webPlayer.pausePlayback()
                if let delay { try await Task.sleep(for: delay) }
                let media = try await api.resolveMedia(item, video: requestedVideo, highQuality: requestedQuality && !didDowngrade)
                try Task.checkCancellation()
                guard attemptID == id else { return }
                videoAvailable = media.videoAvailable
                playingVideo = requestedVideo
                bitrate = media.bitrate
                playingNative = true
                try await native.open(media, api: api, uri: item.uri, position: position,
                                      playing: desiredPlaying, rate: item.kind == .episode ? rate : 1,
                                      volume: volume)
                guard attemptID == id, !Task.isCancelled else { return }
                isPreparing = false
            } catch {
                if attemptID == id, !Task.isCancelled { recover(error) }
            }
        }
    }

    private func recover(_ error: Error) {
        guard let current else { return }
        let at = started ? position : attemptedSeek
        if case SpotifyAPIClient.APIError.status(403, _) = error, requestedQuality,
           !requestedVideo, !didDowngrade, (bitrate ?? 0) > 128_000 {
            didDowngrade = true
            takingHistory = takingHistory && !started
            attempt(current, at: at)
            return
        }
        if !didRecover && shouldRetry(error) {
            didRecover = true
            let seconds: Double
            if case SpotifyAPIClient.APIError.rateLimited(let value) = error {
                seconds = value.flatMap(Double.init) ?? 15
            } else {
                seconds = 2
            }
            if seconds <= 60 {
                takingHistory = takingHistory && !started
                attempt(current, at: at, after: .seconds(max(1, seconds)))
                return
            }
        }
        if requestedVideo, !didRecover, case MediaFailure.noVideo = error {
            requestedVideo = false
            videoAvailable = false
            didRecover = true
            attempt(current, at: at)
            mediaFailure?(error.localizedDescription)
            return
        }
        native.stop()
        opening?.cancel()
        opening = nil
        playingNative = false
        isPreparing = false
        isPlaying = false
        awaitingResume = true
        position = at
        persistQueue()
        updateNowPlayingInfo()
        if case SpotifyAPIClient.APIError.signedOut = error { return }
        mediaFailure?(error.localizedDescription)
    }

    private func shouldRetry(_ error: Error) -> Bool {
        if case SpotifyAPIClient.APIError.rateLimited = error { return true }
        if case SpotifyAPIClient.APIError.status(let code, _) = error, (500...599).contains(code) { return true }
        let error = error as NSError
        return error.domain == NSURLErrorDomain
            || (error.domain == AVFoundationErrorDomain && error.code == AVError.Code.contentIsProtected.rawValue)
    }

    func resetForSignOut() {
        cancelSleepTimer()
        cancelTransition()
        continuation?.cancel()
        opening?.cancel()
        attemptID = UUID()
        native.stop()
        isPreparing = false
        playingNative = false
        playingVideo = false
        videoAvailable = false
        bitrate = nil
        artworkTask?.cancel()
        current = nil
        queue = []
        queueIndex = 0
        isPlaying = false
        started = false
        awaitingResume = false
        resumePosition = nil
        position = 0
        duration = 0
        artwork = nil
        UserDefaults.standard.removeObject(forKey: "savedQueue")
        updateNowPlayingInfo()
    }

    func playNext(ended: Bool = false) {
        guard !queue.isEmpty else { return }
        if ended, repeatMode == .track {
            playQueueItem(at: queueIndex)
            return
        }
        if shuffle {
            if let next = queue.indices.filter({ !seenQueueIndices.contains($0) }).randomElement() {
                playQueueItem(at: next)
            } else if repeatMode == .context {
                seenQueueIndices = [queueIndex]
                playQueueItem(at: queue.indices.filter { $0 != queueIndex }.randomElement() ?? queueIndex)
            } else if ended {
                continueWithRecommendations()
            }
        } else if queueIndex + 1 < queue.count {
            playQueueItem(at: queueIndex + 1)
        } else if repeatMode == .context {
            playQueueItem(at: 0)
        } else if ended {
            continueWithRecommendations()
        }
    }

    private func continueWithRecommendations() {
        guard let current, let recommend else { return }
        continuation?.cancel()
        continuation = Task {
            let items = await recommend(current)
            guard !Task.isCancelled, self.current?.uri == current.uri, !items.isEmpty else { return }
            let next = queue.count
            queue.append(contentsOf: items)
            playQueueItem(at: next)
        }
    }

    func playPrevious() {
        if position > 4 {
            seek(to: 0)
            return
        }
        if shuffle, let previous = historyIndices.popLast() {
            started = false
            playQueueItem(at: previous)
        } else if queueIndex > 0 {
            playQueueItem(at: queueIndex - 1)
        }
    }

    func seek(to seconds: TimeInterval) {
        cancelTransition()
        position = max(0, min(duration, seconds))
        persistQueue()
        updateNowPlayingInfo()
        guard !awaitingResume else { return }
        let position = self.position
        if playingNative { native.seek(position); return }
        Task { await webPlayer.seek(to: position) }
    }

    func setVolume(_ value: Double) {
        volume = max(0, min(1, value))
        if playingNative {
            if fade == nil { native.player.volume = Float(volume) }
            return
        }
        Task { await webPlayer.setVolume(volume) }
    }

    func addToQueue(_ item: MediaItem) {
        guard item.isPlayable else { return }
        if editConnectQueue?(.append(item)) == true { return }
        cancelTransition()
        if queue.isEmpty {
            queue = [item]
            queueIndex = 0
        } else {
            let index = min(queueIndex + 1, queue.count)
            queue.insert(item, at: index)
            seenQueueIndices = Set(seenQueueIndices.map { $0 >= index ? $0 + 1 : $0 })
            historyIndices = historyIndices.map { $0 >= index ? $0 + 1 : $0 }
        }
        persistQueue()
    }

    func moveQueueItem(at index: Int, by delta: Int) {
        let destination = index + delta
        guard queue.indices.contains(index), queue.indices.contains(destination) else { return }
        if editConnectQueue?(.move(index, destination)) == true { return }
        var order = Array(queue.indices)
        order.swapAt(index, destination)
        updateQueue(order: order)
    }

    func moveQueueItems(from source: IndexSet, to destination: Int) {
        var order = Array(queue.indices)
        order.move(fromOffsets: source, toOffset: destination)
        updateQueue(order: order)
    }

    func removeQueueItems(at offsets: IndexSet) {
        guard !offsets.contains(queueIndex) || current == nil else { return }
        if editConnectQueue?(.remove(offsets)) == true { return }
        updateQueue(order: queue.indices.filter { !offsets.contains($0) })
    }

    private func updateQueue(order: [Int]) {
        cancelTransition()
        let updatedIndex = order.firstIndex(of: queueIndex) ?? 0
        seenQueueIndices = Set(seenQueueIndices.compactMap { order.firstIndex(of: $0) })
        historyIndices = historyIndices.compactMap { order.firstIndex(of: $0) }
        queue = order.map { queue[$0] }
        queueIndex = updatedIndex
        persistQueue()
    }

    func toggleShuffle() {
        cancelTransition()
        shuffle.toggle()
        seenQueueIndices = [queueIndex]
        historyIndices = []
        UserDefaults.standard.set(shuffle, forKey: "queueShuffle")
    }

    func setRate(_ value: Double) {
        guard current?.kind == .episode else { return }
        rate = value
        UserDefaults.standard.set(value, forKey: "podcastRate")
        if playingNative {
            native.setRate(value)
            updateNowPlayingInfo()
            return
        }
        Task { await webPlayer.setRate(value) }
        updateNowPlayingInfo()
    }

    func cycleRepeatMode() {
        cancelTransition()
        switch repeatMode {
        case .off: repeatMode = .context
        case .context: repeatMode = .track
        case .track: repeatMode = .off
        }
        UserDefaults.standard.set(repeatMode.rawValue, forKey: "queueRepeat")
    }

    private func apply(_ snapshot: PlaybackSnapshot) {
        guard let current, current.uri == snapshot.uri, !awaitingResume else { return }
        if case .deadline(let deadline)? = sleepTimer, deadline <= Date() {
            if snapshot.ended {
                started = false
                position = 0
                awaitingResume = true
            }
            pauseForSleepTimer()
            return
        }
        if snapshot.isPlaying && !started {
            started = true
            if takingHistory { onTrackStarted?(current) }
            let resume = resumePosition
            resumePosition = nil
            if !playingNative {
                Task {
                    await webPlayer.setRate(current.kind == .episode ? rate : 1)
                    if let resume { await webPlayer.seek(to: resume) }
                }
            }
        }
        if snapshot.ended && started {
            started = false
            isPlaying = false
            position = 0
            persistQueue()
            updateNowPlayingInfo()
            if sleepTimer == .endOfItem {
                awaitingResume = true
                pauseForSleepTimer()
                return
            }
            playNext(ended: true)
            return
        }
        guard started else { return }
        let wasPlaying = isPlaying
        isPlaying = snapshot.isPlaying
        position = snapshot.position
        if snapshot.duration > 0 { duration = snapshot.duration }
        if wasPlaying != isPlaying || abs(position - lastSavedPosition) >= 5 { persistQueue() }
        updateNowPlayingInfo()
        advanceTransition(snapshot)
    }

    private func observeMain(_ engine: NativePlayback) {
        engine.onSnapshot = { [weak self, weak engine] snapshot in
            guard let self, let engine, self.native === engine else { return }
            self.apply(snapshot)
        }
        engine.onFailure = { [weak self, weak engine] error in
            guard let self, let engine, self.native === engine else { return }
            self.recover(error)
        }
    }

    func cancelTransition() {
        nativeGeneration = UUID()
        prefetch?.cancel()
        prefetch = nil
        nextNative?.stop()
        nextNative = nil
        previousNative?.stop()
        previousNative = nil
        fade?.cancel()
        fade = nil
        prepared = nil
        prefetchTarget = nil
        fadeStart = false
        if playingNative { native.player.volume = Float(volume) }
    }

    private func advanceTransition(_ snapshot: PlaybackSnapshot) {
        guard playingNative, !playingVideo, !isPreparing, snapshot.isPlaying, fade == nil,
              sleepTimer != .endOfItem,
              current?.kind == .track, !shuffle, repeatMode != .track, isConnectQueue?() != true,
              let seconds = crossfadeSeconds?(), seconds > 0,
              let api, let index = nextSequentialIndex(), let next = queue[safe: index], next.kind == .track else { return }
        if let album = current?.albumURI, album == next.albumURI { return }
        let remaining = snapshot.duration - snapshot.position
        let length = TimeInterval(seconds)
        guard remaining > 0, remaining <= length + 8 else { return }
        if prefetchTarget != index {
            prefetchTarget = index
            let generation = nativeGeneration
            let engine = NativePlayback()
            nextNative = engine
            engine.onFailure = { [weak self, weak engine] _ in
                guard let self, let engine, self.nextNative === engine else { return }
                self.prepared = nil
                self.nextNative?.stop()
                self.nextNative = nil
            }
            prefetch = Task {
                do {
                    let media = try await api.resolveMedia(next, video: false, highQuality: prefersHighQuality?() == true)
                    try Task.checkCancellation()
                    guard nativeGeneration == generation else { return }
                    try await engine.open(media, api: api, uri: next.uri, position: 0, playing: false, rate: 1, volume: 0)
                    guard nativeGeneration == generation, nextNative === engine, !Task.isCancelled else { return }
                    prepared = PreparedTrack(receiver: engine, media: media, item: next, index: index)
                } catch {
                    if nativeGeneration == generation {
                        nextNative?.stop()
                        nextNative = nil
                    }
                }
            }
        }
        guard remaining <= length, !fadeStart, let prepared, prepared.receiver.readyToPlay else { return }
        fadeStart = true
        let generation = nativeGeneration
        let end = snapshot.duration
        prepared.receiver.onSnapshot = { [weak self, weak nextEngine = prepared.receiver] incoming in
            guard let self, let nextEngine, self.nativeGeneration == generation, incoming.isPlaying,
                  let next = self.prepared, next.receiver === nextEngine else { return }
            self.startFade(next, actualLength: min(length, max(0.2, end - self.position)))
        }
        prepared.receiver.setPlaying(true)
    }

    private func nextSequentialIndex() -> Int? {
        let next = queueIndex + 1
        return queue.indices.contains(next) ? next : (repeatMode == .context && queue.count > 1 ? 0 : nil)
    }

    private func startFade(_ incoming: PreparedTrack, actualLength: TimeInterval) {
        guard prepared?.receiver === incoming.receiver,
              queue[safe: incoming.index] == incoming.item else { cancelTransition(); return }
        let outgoing = native
        outgoing.onSnapshot = nil
        outgoing.onFailure = nil
        previousNative = outgoing
        native = incoming.receiver
        nextNative = nil
        prepared = nil
        prefetchTarget = nil
        fadeStart = false
        observeMain(native)
        historyIndices.append(queueIndex)
        queueIndex = incoming.index
        seenQueueIndices.insert(incoming.index)
        current = incoming.item
        position = max(0, native.player.currentTime().seconds.isFinite ? native.player.currentTime().seconds : 0)
        duration = TimeInterval(incoming.item.durationMilliseconds ?? 0) / 1_000
        videoAvailable = incoming.media.videoAvailable
        bitrate = incoming.media.bitrate
        started = true
        desiredPlaying = true
        takingHistory = false
        requestedQuality = prefersHighQuality?() == true
        didDowngrade = false
        didRecover = false
        attemptedSeek = 0
        onTrackStarted?(incoming.item)
        loadArtwork(for: incoming.item)
        persistQueue()
        updateNowPlayingInfo()
        let clock = ContinuousClock()
        let start = clock.now
        let count = Int(ceil(actualLength / 0.05))
        fade = Task {
            for tick in 0...count {
                try? await clock.sleep(until: start.advanced(by: .seconds(Double(tick) * 0.05)))
                guard !Task.isCancelled else { return }
                let gain = Self.fadeGains(fraction: Double(tick) / Double(count))
                native.player.volume = Float(volume * gain.incoming)
                outgoing.player.volume = Float(volume * gain.outgoing)
            }
            outgoing.stop()
            previousNative = nil
            native.player.volume = Float(volume)
            fade = nil
        }
    }

    static func fadeGains(fraction: Double) -> (outgoing: Double, incoming: Double) {
        let value = max(0, min(1, fraction))
        return (cos(value * .pi / 2), sin(value * .pi / 2))
    }

    private func persistQueue() {
        #if DEBUG
        if Self.usesUITestPlayerFixture { return }
        #endif
        guard current != nil else { return }
        lastSavedPosition = position
        if let data = try? JSONEncoder().encode(SavedQueue(queue: queue, index: queueIndex, position: position)) {
            UserDefaults.standard.set(data, forKey: "savedQueue")
        }
    }

    private func configureAudioSession() {
        do {
            let audioSession = AVAudioSession.sharedInstance()
            try audioSession.setCategory(.playback, mode: .default, options: [.allowAirPlay])
            try audioSession.setActive(true)
        } catch {
            // WebKit reports playback errors in its own surface.
        }
    }

    private func configureRemoteCommands() {
        let commands = MPRemoteCommandCenter.shared()
        commands.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in if self?.isPlaying == false { self?.togglePlayPause() } }
            return .success
        }
        commands.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in if self?.isPlaying == true { self?.togglePlayPause() } }
            return .success
        }
        commands.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePlayPause() }
            return .success
        }
        commands.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.playNext() }
            return .success
        }
        commands.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.playPrevious() }
            return .success
        }
        commands.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            Task { @MainActor in self?.seek(to: event.positionTime) }
            return .success
        }
    }

    private func updateNowPlayingInfo() {
        guard let current else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: current.name,
            MPMediaItemPropertyArtist: current.subtitle,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPMediaItemPropertyPlaybackDuration: max(duration, 0),
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? (current.kind == .episode ? rate : 1.0) : 0.0
        ]
        if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func loadArtwork(for item: MediaItem) {
        artworkTask?.cancel()
        artwork = nil
        guard let imageURL = item.imageURL else { return }
        artworkTask = Task {
            guard let image = try? await ArtworkCache.shared.image(for: imageURL) else { return }
            guard !Task.isCancelled, current?.uri == item.uri else { return }
            artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            updateNowPlayingInfo()
        }
    }
}

