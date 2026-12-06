import Compression
import Foundation
import Observation

@MainActor
@Observable
final class ConnectReceiver {
    private(set) var ready = false
    private(set) var errorMessage: String?
    private let api: SpotifyAPIClient
    private let session: SpotifySession
    private let playback: PlaybackController
    private let id: String
    private var lifecycle = UUID()
    private var socket: URLSessionWebSocketTask?
    private var work: Task<Void, Never>?
    private var shutdown: Task<Void, Never>?
    private var sequence = 0
    private var state: ConnectState?
    private var reporting = false
    private var lastReport: Report?

    private struct ConnectState {
        let machine: JSONValue
        let machineID: String
        let stateID: String
        let index: Int
        let uri: String
        let paused: Bool
    }

    private struct Report: Equatable {
        let stateID: String?
        let paused: Bool
        let position: Int
        let duration: Int
        let speed: Double
    }

    init(api: SpotifyAPIClient, session: SpotifySession, playback: PlaybackController) {
        self.api = api
        self.session = session
        self.playback = playback
        let defaults = UserDefaults.standard
        id = defaults.string(forKey: "connectReceiverID") ?? UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        defaults.set(id, forKey: "connectReceiverID")
    }

    var deviceName: String { "MySpotify iOS" }

    func update(enabled: Bool) {
        if enabled, session.isSignedIn {
            start()
        } else {
            stop()
        }
    }

    private func start() {
        guard work == nil else { return }
        let lifecycle = UUID()
        self.lifecycle = lifecycle
        work = Task {
            await shutdown?.value
            defer { if lifecycle == self.lifecycle { work = nil } }
            var delay = 2
            while !Task.isCancelled, lifecycle == self.lifecycle, session.isSignedIn {
                do {
                    try await runSocket(lifecycle: lifecycle)
                } catch {
                    guard !Task.isCancelled, lifecycle == self.lifecycle else { return }
                    errorMessage = error.localizedDescription
                }
                try? await Task.sleep(for: .seconds(delay))
                delay = min(30, delay * 2)
            }
        }
    }

    func stop() {
        let wasReady = ready
        ready = false
        state = nil
        errorMessage = nil
        lifecycle = UUID()
        work?.cancel()
        work = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        if wasReady, session.isSignedIn {
            shutdown = Task {
                _ = try? await api.connectRequest("track-playback/v1/devices/\(id)", method: "DELETE",
                                                  body: ["debug_source": "deregister"])
            }
        }
    }

    func stopForSignOut() async {
        stop()
        await shutdown?.value
    }

    private func runSocket(lifecycle: UUID) async throws {
        var address = URLComponents(string: "wss://dealer.spotify.com/")!
        address.queryItems = [URLQueryItem(name: "access_token", value: session.accessToken)]
        let socket = NetworkSettings.session.webSocketTask(with: address.url!)
        socket.maximumMessageSize = 4 * 1_024 * 1_024
        self.socket = socket
        socket.resume()
        let ticker = Task {
            var polls = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, lifecycle == self.lifecycle else { return }
                polls += 1
                do {
                    if polls % 5 == 0 { try await socket.send(.string(#"{"type":"ping"}"#)) }
                    try await report(lifecycle: lifecycle)
                } catch {
                    if self.lifecycle == lifecycle { errorMessage = error.localizedDescription }
                    socket.cancel(with: .goingAway, reason: nil)
                    return
                }
            }
        }
        defer {
            ticker.cancel()
            socket.cancel(with: .goingAway, reason: nil)
            if self.lifecycle == lifecycle {
                self.socket = nil
                ready = false
            }
        }

        while !Task.isCancelled, lifecycle == self.lifecycle {
            let message = try await socket.receive()
            guard lifecycle == self.lifecycle, !Task.isCancelled else { return }
            let raw: Data
            switch message {
            case .data(let data): raw = data
            case .string(let text): raw = Data(text.utf8)
            @unknown default: continue
            }
            guard let json = try? JSONDecoder().decode(JSONValue.self, from: raw),
                  json["type"]?.stringValue == "message", let uri = json["uri"]?.stringValue else { continue }
            if uri.hasPrefix("hm://pusher/v1/connections/"),
               let connection = json["headers"]?.objectValue?.first(where: {
                   $0.key.caseInsensitiveCompare("Spotify-Connection-Id") == .orderedSame
               })?.value.stringValue {
                try await register(connection, lifecycle: lifecycle)
            } else if uri == "hm://track-playback/v1/command" {
                for payload in json["payloads"]?.arrayValue ?? [] {
                    if let command = Self.decode(payload) { try await apply(command, lifecycle: lifecycle) }
                }
            }
        }
    }

    private func register(_ connection: String, lifecycle: UUID) async throws {
        let response = try await api.connectRequest("track-playback/v1/devices", method: "POST", body: [
            "device": [
                "brand": "spotify", "device_id": id, "device_type": "smartphone", "model": "web_player",
                "name": deviceName, "metadata": [:], "is_group": false,
                "platform_identifier": "web_player ios 17;safari 17.0;mobile",
                "capabilities": [
                    "change_volume": true, "enable_play_token": true, "supports_file_media_type": true,
                    "play_token_lost_behavior": "pause", "disable_connect": false, "audio_podcasts": true,
                    "video_playback": false, "manifest_formats": ["file_ids_mp4_cbcs"]
                ]
            ],
            "outro_endcontent_snooping": false, "connection_id": connection, "client_version": "harmony:4.62.0",
            "volume": Int(playback.volume * 65_535)
        ])
        guard lifecycle == self.lifecycle, !Task.isCancelled else { return }
        let json = try JSONDecoder().decode(JSONValue.self, from: response)
        guard let sequence = json["initial_seq_num"]?.intValue else { throw SpotifyAPIClient.APIError.invalidResponse }
        self.sequence = sequence
        lastReport = nil
        ready = true
        errorMessage = nil
    }

    private func apply(_ command: JSONValue, lifecycle: UUID) async throws {
        let kind = command["type"]?.stringValue
        switch kind {
        case "replace_state":
            guard let index = command["state_ref"]?["state_index"]?.intValue else {
                if state != nil { playback.loseConnectPlayback() }
                state = nil
                try await report(lifecycle: lifecycle, force: true)
                return
            }
            guard let machine = command["state_machine"], let machineID = machine["state_machine_id"]?.stringValue,
                  let states = machine["states"]?.arrayValue, let stateID = states[safe: index]?["state_id"]?.stringValue,
                  let first = Self.track(index, machine: machine) else { return }
            let paused = command["state_ref"]?["paused"]?.boolValue ?? false
            var tracks = [first]
            var seen: Set<Int> = [index]
            var cursor = index
            while let next = states[safe: cursor]?["transitions"]?["advance"]?["state_index"]?.intValue,
                  seen.insert(next).inserted, tracks.count < 50, let track = Self.track(next, machine: machine) {
                tracks.append(track)
                cursor = next
            }
            state = ConnectState(machine: machine, machineID: machineID, stateID: stateID, index: index, uri: first.uri, paused: paused)
            playback.applyConnectQueue(tracks, position: command["seek_to"]?.intValue.map { Double($0) / 1_000 }, paused: paused,
                                       options: machine["attributes"]?["options"])
            try await report(lifecycle: lifecycle, force: true)
        case "set_volume":
            if let value = command["volume"]?.intValue { playback.setVolume(Double(value) / 65_535) }
        case "log_out":
            if state != nil { playback.loseConnectPlayback() }
            state = nil
        case "ping":
            try await report(lifecycle: lifecycle, force: true)
        default:
            break
        }
    }

    private func report(lifecycle: UUID, force: Bool = false) async throws {
        guard ready, !reporting, lifecycle == self.lifecycle else { return }
        var state = self.state
        if let active = state, let uri = playback.current?.uri, uri != active.uri,
           let states = active.machine["states"]?.arrayValue {
            var cursor = active.index
            var seen: Set<Int> = [cursor]
            while let next = states[safe: cursor]?["transitions"]?["advance"]?["state_index"]?.intValue,
                  seen.insert(next).inserted {
                if Self.track(next, machine: active.machine)?.uri == uri,
                   let stateID = states[safe: next]?["state_id"]?.stringValue {
                    state = ConnectState(machine: active.machine, machineID: active.machineID, stateID: stateID,
                                         index: next, uri: uri, paused: !playback.isPlaying)
                    self.state = state
                    break
                }
                cursor = next
            }
            if state?.uri != uri { self.state = nil; state = nil }
        }
        let paused = state == nil || !playback.isPlaying
        let position = state == nil ? 0 : Int(playback.position * 1_000)
        let duration = state == nil ? 0 : Int(playback.duration * 1_000)
        let speed = paused ? 0 : playback.current?.kind == .episode ? playback.rate : 1
        let report = Report(stateID: state?.stateID, paused: paused, position: position, duration: duration, speed: speed)
        guard force || report != lastReport else { return }
        reporting = true
        defer { reporting = false }
        sequence += 1
        let reference: [String: Any]? = state.map {
            ["state_machine_id": $0.machineID, "state_id": $0.stateID, "paused": paused]
        }
        _ = try await api.connectRequest("track-playback/v1/devices/\(id)/state", method: "PUT", body: [
            "seq_num": sequence, "state_ref": reference as Any? ?? NSNull(),
            "sub_state": ["position": position, "duration": duration, "playback_speed": speed, "media_type": "AUDIO"],
            "debug_source": "myspotify-ios"
        ])
        if self.lifecycle == lifecycle { lastReport = report }
    }

    private static func track(_ index: Int, machine: JSONValue) -> MediaItem? {
        guard let row = machine["states"]?.arrayValue?[safe: index]?["track"]?.intValue,
              let metadata = machine["tracks"]?.arrayValue?[safe: row]?["metadata"],
              let uri = metadata["uri"]?.stringValue else { return nil }
        let kind = SpotifyItemKind(uri: uri)
        guard kind == .track || kind == .episode else { return nil }
        let names = metadata["authors"]?.arrayValue?.compactMap { $0["name"]?.stringValue } ?? []
        let imagePath = metadata["images"]?.arrayValue?.first?["url"]?.stringValue
        let image = imagePath.flatMap(URL.init(string:))
        return MediaItem(uri: uri, name: metadata["name"]?.stringValue ?? uri,
                         subtitle: names.joined(separator: "、"), kind: kind, imageURL: image,
                         durationMilliseconds: metadata["duration"]?.intValue)
    }

    private static func decode(_ value: JSONValue) -> JSONValue? {
        if value.objectValue != nil { return value }
        guard let base64 = value.stringValue, let bytes = Data(base64Encoded: base64) else { return nil }
        let data: Data
        if bytes.starts(with: [0x1f, 0x8b]) {
            guard let inflated = inflate(bytes) else { return nil }
            data = inflated
        } else { data = bytes }
        return try? JSONDecoder().decode(JSONValue.self, from: data)
    }

    private static func inflate(_ data: Data) -> Data? {
        let bytes = [UInt8](data)
        guard bytes.count > 18, bytes[2] == 8 else { return nil }
        let flags = bytes[3]
        var start = 10
        let end = bytes.count - 8
        if flags & 4 != 0 {
            guard start + 2 <= end else { return nil }
            start += 2 + Int(bytes[start]) + (Int(bytes[start + 1]) << 8)
        }
        for flag in [UInt8(8), 16] where flags & flag != 0 {
            guard start < end, let stop = bytes[start..<end].firstIndex(of: 0) else { return nil }
            start = stop + 1
        }
        if flags & 2 != 0 { start += 2 }
        let size = bytes.suffix(4).enumerated().reduce(0) { $0 + (Int($1.element) << ($1.offset * 8)) }
        guard start < end, size > 0, size <= 4 * 1_024 * 1_024 else { return nil }
        var output = Data(count: size)
        let received = output.withUnsafeMutableBytes { (destination: UnsafeMutableRawBufferPointer) in
            bytes.withUnsafeBufferPointer { body in
                compression_decode_buffer(destination.bindMemory(to: UInt8.self).baseAddress!, size,
                                          body.baseAddress!.advanced(by: start), end - start, nil, COMPRESSION_ZLIB)
            }
        }
        return received == size ? output : nil
    }
}
