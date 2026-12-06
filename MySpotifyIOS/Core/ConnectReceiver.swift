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
    private var observerSocket: URLSessionWebSocketTask?
    private var observerTask: Task<Void, Never>?
    private var observerConnection: String?
    private var submittedQueueRevision: String?
    private var work: Task<Void, Never>?
    private var shutdown: Task<Void, Never>?
    private var sequence = 0
    private var state: ConnectState?
    private var reporting = false
    private var lastReport: Report?
    private var cluster: JSONValue?
    private var applyingReportResponse = false
    private(set) var managesQueue = false
    private(set) var queueEditPending = false
    private(set) var canEditQueue = false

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
        observerTask = Task {
            await shutdown?.value
            while !Task.isCancelled, lifecycle == self.lifecycle, session.isSignedIn {
                do { try await observeCluster(lifecycle: lifecycle) }
                catch { if Task.isCancelled { return } }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    func stop() {
        let wasReady = ready
        let observerConnection = self.observerConnection
        self.observerConnection = nil
        ready = false
        state = nil
        cluster = nil
        managesQueue = false
        canEditQueue = false
        queueEditPending = false
        submittedQueueRevision = nil
        errorMessage = nil
        lifecycle = UUID()
        work?.cancel()
        work = nil
        observerTask?.cancel()
        observerTask = nil
        observerSocket?.cancel(with: .goingAway, reason: nil)
        observerSocket = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        if (wasReady || observerConnection != nil), session.isSignedIn {
            shutdown = Task {
                if wasReady {
                    _ = try? await api.connectRequest("track-playback/v1/devices/\(id)", method: "DELETE",
                                                      body: ["debug_source": "deregister"])
                }
                if let observerConnection {
                    _ = try? await api.connectRequest("connect-state/v1/devices/\(id)-observer", method: "DELETE",
                                                      body: [:], connection: observerConnection)
                }
            }
        }
    }

    private func observeCluster(lifecycle: UUID) async throws {
        var address = URLComponents(string: "wss://dealer.spotify.com/")!
        address.queryItems = [URLQueryItem(name: "access_token", value: session.accessToken)]
        let socket = NetworkSettings.session.webSocketTask(with: address.url!)
        socket.maximumMessageSize = 4 * 1_024 * 1_024
        observerSocket = socket
        socket.resume()
        let ticker = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(25))
                guard !Task.isCancelled else { return }
                do { try await socket.send(.string(#"{"type":"ping"}"#)) }
                catch { socket.cancel(with: .goingAway, reason: nil); return }
            }
        }
        defer {
            ticker.cancel()
            socket.cancel(with: .goingAway, reason: nil)
            if self.lifecycle == lifecycle {
                observerSocket = nil
                observerConnection = nil
                cluster = nil
                canEditQueue = false
            }
        }
        while !Task.isCancelled, lifecycle == self.lifecycle {
            let message = try await socket.receive()
            try Task.checkCancellation()
            guard lifecycle == self.lifecycle, let json = Self.message(message),
                  json["type"]?.stringValue == "message", let uri = json["uri"]?.stringValue else { continue }
            if uri.hasPrefix("hm://pusher/v1/connections/"), let connection = Self.connectionID(json) {
                let response = try await api.connectRequest("connect-state/v1/devices/\(id)-observer", method: "PUT", body: [
                    "member_type": "CONNECT_STATE",
                    "device": ["device_info": ["capabilities": [
                        "hidden": true, "can_be_player": false, "needs_full_player_state": true
                    ]]]
                ], connection: connection)
                if lifecycle == self.lifecycle {
                    observerConnection = connection
                    if let value = try? JSONDecoder().decode(JSONValue.self, from: response) {
                        acceptCluster(value)
                    }
                }
            } else if uri == "hm://connect-state/v1/cluster" {
                for payload in json["payloads"]?.arrayValue ?? [] {
                    if let value = Self.decode(payload) { acceptCluster(value) }
                }
            }
        }
    }

    private static func message(_ message: URLSessionWebSocketTask.Message) -> JSONValue? {
        let raw: Data
        switch message {
        case .data(let data): raw = data
        case .string(let text): raw = Data(text.utf8)
        @unknown default: return nil
        }
        return try? JSONDecoder().decode(JSONValue.self, from: raw)
    }

    private static func connectionID(_ json: JSONValue) -> String? {
        json["headers"]?.objectValue?.first {
            $0.key.caseInsensitiveCompare("Spotify-Connection-Id") == .orderedSame
        }?.value.stringValue
    }

    private func acceptCluster(_ value: JSONValue) {
        let update = value["cluster"] ?? value
        guard let activeID = update["active_device_id"]?.stringValue else { return }
        if let stamp = update["server_timestamp_ms"]?.intValue, let old = cluster?["server_timestamp_ms"]?.intValue, stamp < old { return }
        cluster = update
        guard activeID == id else {
            canEditQueue = false
            return
        }
        refreshQueue()
    }

    private func refreshQueue() {
        guard state != nil, let cluster, cluster["active_device_id"]?.stringValue == id,
              let player = cluster["player_state"], let reference = player["track"], let current = Self.clusterItem(reference),
              current.uri == playback.current?.uri, let next = player["next_tracks"]?.arrayValue else {
            canEditQueue = false
            return
        }
        let tracks = [current] + next.compactMap(Self.clusterItem)
        playback.updateConnectQueue(tracks)
        let revision = player["queue_revision"]?.stringValue
        if queueEditPending, let submittedQueueRevision, revision != submittedQueueRevision {
            self.submittedQueueRevision = nil
            queueEditPending = false
        }
        canEditQueue = !(revision ?? "").isEmpty
    }

    enum QueueAction {
        case move(Int, Int), remove(IndexSet), append(MediaItem)
    }

    func changeQueue(_ action: QueueAction) -> Bool {
        guard managesQueue else { return false }
        guard ready, canEditQueue, !queueEditPending, playback.queueIndex == 0,
              let player = cluster?["player_state"],
              let revision = player["queue_revision"]?.stringValue,
              let next = player["next_tracks"]?.arrayValue else {
            if !queueEditPending { onQueueError?(AppLanguage.text("Spotify 队列尚未同步。")) }
            return true
        }
        let endpoint: String
        var body: [String: Any]
        switch action {
        case .append(let item):
            endpoint = "add_to_queue"
            body = ["track": ["uri": item.uri, "provider": "queue", "metadata": ["is_queued": "true"]]]
        default:
            let serial = Self.reviseQueue(next, matching: Array(playback.queue.dropFirst()), action: action)
            guard let serial else { onQueueError?(AppLanguage.text("队列发生变化，等待 Spotify 刷新后再编辑。")); return true }
            endpoint = "set_queue"
            body = ["next_tracks": serial.map(\.foundationValue),
                    "prev_tracks": player["prev_tracks"]?.arrayValue?.map(\.foundationValue) ?? [],
                    "queue_revision": revision,
                    "logging_params": ["command_id": UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()]]
        }
        body["endpoint"] = endpoint
        queueEditPending = true
        submittedQueueRevision = revision
        let generation = lifecycle
        let command = body
        Task {
            do {
                _ = try await api.connectRequest("connect-state/v1/player/command/from/\(id)-observer/to/\(id)",
                                                 method: "POST", body: ["command": command])
                try? await Task.sleep(for: .seconds(6))
                if lifecycle == generation, submittedQueueRevision == revision {
                    submittedQueueRevision = nil
                    queueEditPending = false
                    canEditQueue = false
                }
            } catch {
                if lifecycle == generation, submittedQueueRevision == revision {
                    submittedQueueRevision = nil
                    queueEditPending = false
                    onQueueError?(error.localizedDescription)
                }
            }
        }
        return true
    }

    var onQueueError: ((String) -> Void)?

    static func reviseQueue(_ tracks: [JSONValue], matching displayed: [MediaItem], action: QueueAction) -> [JSONValue]? {
        let shown = tracks.indices.filter { clusterItem(tracks[$0]) != nil }
        guard shown.count == displayed.count,
              zip(shown, displayed).allSatisfy({ index, item in
                  tracks[index]["uri"]?.stringValue == item.uri
                    && tracks[index]["uid"]?.stringValue == item.uid
              }) else { return nil }
        var updated = tracks
        switch action {
        case .move(let from, let to):
            guard from > 0, to > 0, shown.indices.contains(from - 1), shown.indices.contains(to - 1) else { return nil }
            var visible = shown.map { tracks[$0] }
            var moved = visible.remove(at: from - 1)
            if moved["provider"]?.stringValue == "context", visible.indices.contains(to - 1),
               visible[to - 1]["provider"]?.stringValue == "queue", var fields = moved.objectValue {
                var metadata = fields["metadata"]?.objectValue ?? [:]
                metadata["is_queued"] = .string("true")
                fields["metadata"] = .object(metadata)
                fields["provider"] = .string("queue")
                moved = .object(fields)
            }
            visible.insert(moved, at: to - 1)
            for (index, row) in zip(shown, visible) { updated[index] = row }
        case .remove(let offsets):
            guard offsets.allSatisfy({ $0 > 0 && shown.indices.contains($0 - 1) }) else { return nil }
            let deleting = Set(offsets.map { shown[$0 - 1] })
            updated = tracks.enumerated().filter { !deleting.contains($0.offset) }.map(\.element)
        case .append: return nil
        }
        return updated
    }

    private static func clusterItem(_ track: JSONValue) -> MediaItem? {
        guard track["metadata"]?["hidden"]?.stringValue != "true", let uri = track["uri"]?.stringValue else { return nil }
        let kind = SpotifyItemKind(uri: uri)
        guard kind == .track || kind == .episode else { return nil }
        let meta = track["metadata"]
        let cover = meta?.firstString(at: [["image_large_url"], ["image_url"]])
        let image = cover.flatMap { value in
            URL(string: value.hasPrefix("spotify:image:") ? "https://i.scdn.co/image/" + value.dropFirst("spotify:image:".count) : value)
        }
        return MediaItem(uri: uri, name: meta?["title"]?.stringValue ?? uri, subtitle: meta?["artist_name"]?.stringValue ?? "",
                         kind: kind, imageURL: image, durationMilliseconds: meta?["duration"]?.intValue, uid: track["uid"]?.stringValue)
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
                managesQueue = false
                canEditQueue = false
                try await report(lifecycle: lifecycle, force: true)
                return
            }
            guard let machine = command["state_machine"], let machineID = machine["state_machine_id"]?.stringValue,
                  let states = machine["states"]?.arrayValue, let stateID = states[safe: index]?["state_id"]?.stringValue,
                  let first = Self.track(index, machine: machine) else { return }
            let paused = command["state_ref"]?["paused"]?.boolValue ?? false
            if let active = state, let previous = command["prev_state_ref"], previous.objectValue != nil,
               Self.previousConflicts(previous, machine: active.machineID, state: active.stateID, paused: active.paused) {
                try await reject(machine: machineID, stateID: stateID, paused: paused, active: active, lifecycle: lifecycle)
                return
            }
            var tracks = [first]
            var seen: Set<Int> = [index]
            var cursor = index
            while let next = states[safe: cursor]?["transitions"]?["advance"]?["state_index"]?.intValue,
                  seen.insert(next).inserted, tracks.count < 50, let track = Self.track(next, machine: machine) {
                tracks.append(track)
                cursor = next
            }
            state = ConnectState(machine: machine, machineID: machineID, stateID: stateID, index: index, uri: first.uri, paused: paused)
            managesQueue = true
            playback.applyConnectQueue(tracks, position: command["seek_to"]?.intValue.map { Double($0) / 1_000 }, paused: paused,
                                       options: machine["attributes"]?["options"])
            refreshQueue()
            try await report(lifecycle: lifecycle, force: true)
        case "set_volume":
            if let value = command["volume"]?.intValue { playback.setVolume(Double(value) / 65_535) }
        case "log_out":
            if state != nil { playback.loseConnectPlayback() }
            state = nil
            managesQueue = false
            canEditQueue = false
        case "ping":
            try await report(lifecycle: lifecycle, force: true)
        default:
            break
        }
    }

    static func previousConflicts(_ previous: JSONValue, machine: String, state: String, paused: Bool) -> Bool {
        guard let previousMachine = previous["state_machine_id"]?.stringValue,
              let previousState = previous["state_id"]?.stringValue,
              let previousPaused = previous["paused"]?.boolValue else { return false }
        return previousMachine != machine || previousState != state || previousPaused != paused
    }

    private func reject(machine: String, stateID: String, paused: Bool, active: ConnectState, lifecycle: UUID) async throws {
        sequence += 1
        let response = try await api.connectRequest("track-playback/v1/devices/\(id)/state_conflict", method: "POST", body: [
            "seq_nums": [sequence],
            "state_ref": ["state_machine_id": active.machineID, "state_id": active.stateID, "paused": active.paused],
            "sub_state": ["position": Int(playback.position * 1_000), "duration": Int(playback.duration * 1_000),
                          "playback_speed": playback.isPlaying ? (playback.current?.kind == .episode ? playback.rate : 1) : 0,
                          "media_type": "AUDIO"],
            "rejected_state_refs": [["state_machine_id": machine, "state_id": stateID, "paused": paused]],
            "debug_source": "state_conflict"
        ])
        guard lifecycle == self.lifecycle, !applyingReportResponse,
              let value = try? JSONDecoder().decode(JSONValue.self, from: response) else { return }
        applyingReportResponse = true
        defer { applyingReportResponse = false }
        for command in value["commands"]?.arrayValue ?? [] {
            try await apply(command, lifecycle: lifecycle)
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
            if state?.uri != uri {
                self.state = nil
                state = nil
                managesQueue = false
                canEditQueue = false
            }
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
        let response = try await api.connectRequest("track-playback/v1/devices/\(id)/state", method: "PUT", body: [
            "seq_num": sequence, "state_ref": reference as Any? ?? NSNull(),
            "sub_state": ["position": position, "duration": duration, "playback_speed": speed, "media_type": "AUDIO"],
            "debug_source": "myspotify-ios"
        ])
        guard self.lifecycle == lifecycle else { return }
        lastReport = report
        if let active = self.state, active.stateID == state?.stateID, active.machineID == state?.machineID {
            var updated = ConnectState(machine: active.machine, machineID: active.machineID, stateID: active.stateID,
                                       index: active.index, uri: active.uri, paused: paused)
            if let value = try? JSONDecoder().decode(JSONValue.self, from: response),
               let machine = value["state_machine"], let machineID = machine["state_machine_id"]?.stringValue,
               let states = machine["states"]?.arrayValue,
               let index = value["updated_state_ref"]?["state_index"]?.intValue
                   ?? states.firstIndex(where: { $0["state_id"]?.stringValue == active.stateID }),
               let stateID = states[safe: index]?["state_id"]?.stringValue,
               Self.track(index, machine: machine)?.uri == playback.current?.uri {
                updated = ConnectState(machine: machine, machineID: machineID, stateID: stateID,
                                       index: index, uri: active.uri, paused: paused)
            }
            self.state = updated
            refreshQueue()
        }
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
