import AVFoundation
import Foundation

@MainActor
final class NativePlayback {
    let player = AVPlayer()
    var onSnapshot: ((PlaybackSnapshot) -> Void)?
    var onFailure: ((Error) -> Void)?
    var onReady: (() -> Void)?

    private var keySession: AVContentKeySession?
    private var keyDelegate: FairPlayAuthorizer?
    private var stream: HLSLoopback?
    private var observers: [NSObjectProtocol] = []
    private var playerStatus: NSKeyValueObservation?
    private var itemStatus: NSKeyValueObservation?
    private var timer: Any?
    private var uri: String?
    private var currentOperation = UUID()
    private var hasEnded = false
    private var hasFailed = false
    private var rate: Float = 1

    func open(_ media: SpotifyMedia, api: SpotifyAPIClient, uri: String,
              position: TimeInterval, playing: Bool, rate: Double, volume: Double) async throws {
        stop()
        let operation = currentOperation
        let asset: AVURLAsset
        switch media.source {
        case .file(let url):
            asset = AVURLAsset(url: url)
        case .hls(let hls):
            let stream = try HLSLoopback(hls)
            self.stream = stream
            let localURL = try await stream.start()
            try Task.checkCancellation()
            guard currentOperation == operation else { throw CancellationError() }
            asset = AVURLAsset(url: localURL)
            if let license = hls.license, let contentID = hls.contentID {
                let delegate = FairPlayAuthorizer(api: api, contentID: contentID, license: license) { [weak self] error in
                    self?.fail(error, operation: operation)
                }
                let session = AVContentKeySession(keySystem: .fairPlayStreaming)
                session.setDelegate(delegate, queue: .main)
                session.addContentKeyRecipient(asset)
                keySession = session
                keyDelegate = delegate
            }
        }
        try Task.checkCancellation()
        guard currentOperation == operation else { throw CancellationError() }
        self.uri = uri
        self.rate = Float(rate)
        let item = AVPlayerItem(asset: asset)
        player.replaceCurrentItem(with: item)
        player.volume = Float(volume)
        player.allowsExternalPlayback = true
        item.audioTimePitchAlgorithm = .timeDomain
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.currentOperation == operation else { return }
                self.hasEnded = true
                self.publish()
            }
        })
        observers.append(center.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main) { [weak self] note in
            let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error ?? MediaFailure.unavailable
            Task { @MainActor in self?.fail(error, operation: operation) }
        })
        itemStatus = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            let status = item.status
            let error = item.error
            Task { @MainActor in
                guard let self, self.currentOperation == operation else { return }
                if status == .readyToPlay { self.onReady?() }
                if status == .failed { self.fail(error ?? MediaFailure.unavailable, operation: operation) }
            }
        }
        playerStatus = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in
                guard let self, self.currentOperation == operation else { return }
                self.publish()
            }
        }
        timer = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.currentOperation == operation else { return }
                self.publish()
            }
        }
        if position > 0 {
            player.seek(to: CMTime(seconds: position, preferredTimescale: 1_000), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.currentOperation == operation, !self.hasFailed else { return }
                    if playing { self.player.playImmediately(atRate: self.rate) }
                    self.publish()
                }
            }
        } else if playing {
            player.playImmediately(atRate: self.rate)
        }
    }

    var readyToPlay: Bool { player.currentItem?.status == .readyToPlay }

    func stop() {
        currentOperation = UUID()
        playerStatus = nil
        itemStatus = nil
        if let timer { player.removeTimeObserver(timer) }
        timer = nil
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
        player.pause()
        if let asset = player.currentItem?.asset as? AVURLAsset { keySession?.removeContentKeyRecipient(asset) }
        player.replaceCurrentItem(with: nil)
        keyDelegate?.cancel()
        keySession?.expire()
        keyDelegate = nil
        keySession = nil
        stream?.stop()
        stream = nil
        uri = nil
        hasEnded = false
        hasFailed = false
    }

    func toggle() {
        if player.timeControlStatus == .paused { player.playImmediately(atRate: rate) }
        else { player.pause() }
    }

    func setPlaying(_ enabled: Bool) {
        if enabled { player.playImmediately(atRate: rate) }
        else { player.pause() }
    }

    func seek(_ seconds: TimeInterval) {
        hasEnded = false
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 1_000), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func setRate(_ value: Double) {
        rate = Float(value)
        if player.timeControlStatus == .playing { player.rate = rate }
    }

    private func fail(_ error: Error, operation: UUID) {
        guard operation == currentOperation, !hasFailed else { return }
        hasFailed = true
        onFailure?(error)
    }

    private func publish() {
        guard let uri, let item = player.currentItem, !hasFailed else { return }
        let position = player.currentTime().seconds
        let length = item.duration.seconds
        onSnapshot?(PlaybackSnapshot(uri: uri, isPlaying: player.timeControlStatus == .playing && !hasEnded,
                                     ended: hasEnded, position: position.isFinite ? position : 0,
                                     duration: length.isFinite ? length : 0, volume: Double(player.volume)))
    }
}

private final class FairPlayAuthorizer: NSObject, AVContentKeySessionDelegate {
    private let api: SpotifyAPIClient
    private let contentID: String
    private let license: URL
    private let onFailure: @MainActor (Error) -> Void
    @MainActor private var jobs: [ObjectIdentifier: Task<Void, Never>] = [:]
    @MainActor private var cancelled = false

    init(api: SpotifyAPIClient, contentID: String, license: URL, onFailure: @escaping @MainActor (Error) -> Void) {
        self.api = api
        self.contentID = contentID
        self.license = license
        self.onFailure = onFailure
    }

    @MainActor func cancel() {
        cancelled = true
        for job in jobs.values { job.cancel() }
        jobs.removeAll()
    }

    func contentKeySession(_ session: AVContentKeySession, didProvide keyRequest: AVContentKeyRequest) {
        Task { @MainActor in authorize(keyRequest) }
    }

    func contentKeySession(_ session: AVContentKeySession, didProvideRenewingContentKeyRequest keyRequest: AVContentKeyRequest) {
        Task { @MainActor in authorize(keyRequest) }
    }

    @MainActor private func authorize(_ keyRequest: AVContentKeyRequest) {
        guard !cancelled else {
            keyRequest.processContentKeyResponseError(CancellationError())
            return
        }
        let id = ObjectIdentifier(keyRequest)
        jobs[id] = Task {
            defer { jobs[id] = nil }
            do {
                let certificate = try await api.applicationCertificate()
                try Task.checkCancellation()
                let requestData: Data = try await withCheckedThrowingContinuation { continuation in
                    keyRequest.makeStreamingContentKeyRequestData(
                        forApp: certificate, contentIdentifier: Data(contentID.utf8), options: nil
                    ) { data, error in
                        if let data { continuation.resume(returning: data) }
                        else { continuation.resume(throwing: error ?? MediaFailure.invalidCertificate) }
                    }
                }
                try Task.checkCancellation()
                let response = try await api.mediaData(license, accept: "application/octet-stream", challenge: requestData)
                try Task.checkCancellation()
                guard !response.isEmpty else { throw MediaFailure.invalidCertificate }
                keyRequest.processContentKeyResponse(.init(fairPlayStreamingKeyResponseData: response))
            } catch {
                if Task.isCancelled {
                    keyRequest.processContentKeyResponseError(CancellationError())
                } else {
                    onFailure(error)
                    keyRequest.processContentKeyResponseError(error)
                }
            }
        }
    }
}
