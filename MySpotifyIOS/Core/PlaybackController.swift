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
    var shuffle = false
    var repeatMode: RepeatMode = .off
    var isNowPlayingPresented = false
    var onTrackStarted: ((MediaItem) -> Void)?

    private let webPlayer: WebPlayerBridge

    enum RepeatMode: String, CaseIterable {
        case off
        case context
        case track

        var systemImage: String { self == .track ? "repeat.1" : "repeat" }
    }

    init(webPlayer: WebPlayerBridge) {
        self.webPlayer = webPlayer
        webPlayer.onPlaybackSnapshot = { [weak self] snapshot in
            self?.apply(snapshot)
        }
        configureAudioSession()
        configureRemoteCommands()
    }

    func play(_ item: MediaItem, in context: [MediaItem] = []) {
        if context.isEmpty {
            queue = [item]
            queueIndex = 0
        } else {
            queue = context.filter(\.isPlayable)
            queueIndex = queue.firstIndex(where: { $0.id == item.id }) ?? 0
        }
        current = item
        onTrackStarted?(item)
        duration = TimeInterval(item.durationMilliseconds ?? 0) / 1_000
        position = 0
        isPlaying = true
        updateNowPlayingInfo()
        Task { await webPlayer.play(uri: item.uri) }
    }

    func togglePlayPause() {
        isPlaying.toggle()
        updateNowPlayingInfo()
        Task { await webPlayer.togglePlayPause() }
    }

    func playNext() {
        guard !queue.isEmpty else { return }
        if repeatMode == .track, let current {
            play(current, in: queue)
            return
        }
        if shuffle, queue.count > 1 {
            var next = queueIndex
            while next == queueIndex { next = Int.random(in: queue.indices) }
            queueIndex = next
        } else if queueIndex + 1 < queue.count {
            queueIndex += 1
        } else if repeatMode == .context {
            queueIndex = 0
        } else {
            return
        }
        play(queue[queueIndex], in: queue)
    }

    func playPrevious() {
        if position > 4 {
            seek(to: 0)
            return
        }
        guard queueIndex > 0 else { return }
        queueIndex -= 1
        play(queue[queueIndex], in: queue)
    }

    func seek(to seconds: TimeInterval) {
        position = max(0, min(duration, seconds))
        updateNowPlayingInfo()
        Task { await webPlayer.seek(to: position) }
    }

    func setVolume(_ value: Double) {
        volume = max(0, min(1, value))
        Task { await webPlayer.setVolume(volume) }
    }

    func addToQueue(_ item: MediaItem) {
        guard item.isPlayable else { return }
        if queue.isEmpty {
            queue = [item]
            queueIndex = 0
        } else {
            queue.insert(item, at: min(queueIndex + 1, queue.count))
        }
    }

    func moveQueueItems(from source: IndexSet, to destination: Int) {
        queue.move(fromOffsets: source, toOffset: destination)
        if let current, let index = queue.firstIndex(where: { $0.id == current.id }) {
            queueIndex = index
        }
    }

    func removeQueueItems(at offsets: IndexSet) {
        let currentID = current?.id
        queue.remove(atOffsets: offsets)
        if let currentID, let index = queue.firstIndex(where: { $0.id == currentID }) {
            queueIndex = index
        }
    }

    func cycleRepeatMode() {
        switch repeatMode {
        case .off: repeatMode = .context
        case .context: repeatMode = .track
        case .track: repeatMode = .off
        }
    }

    private func apply(_ snapshot: PlaybackSnapshot) {
        isPlaying = snapshot.isPlaying
        position = snapshot.position
        if snapshot.duration > 0 { duration = snapshot.duration }
        volume = snapshot.volume
        updateNowPlayingInfo()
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
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0
        ]
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        guard let imageURL = current.imageURL else { return }
        Task {
            guard let (data, _) = try? await URLSession.shared.data(from: imageURL), let image = UIImage(data: data) else { return }
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        }
    }
}

