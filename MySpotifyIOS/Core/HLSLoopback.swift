import CryptoKit
import Foundation
import Network

actor MediaSegmentCache {
    static let shared = MediaSegmentCache()

    struct Segment: Codable {
        let status: Int
        let headers: [String: String]
        let data: Data
    }

    private let folder = URL.cachesDirectory.appending(path: "MySpotifyEncryptedSegments", directoryHint: .isDirectory)
    private var limit = (UserDefaults.standard.object(forKey: "mediaCacheMB") as? Int ?? 512) * 1_024 * 1_024

    func configure(megabytes: Int) {
        limit = megabytes * 1_024 * 1_024
        prune()
    }

    func segment(for key: String) -> Segment? {
        guard limit > 0 else { return nil }
        let url = path(for: key)
        guard let data = try? Data(contentsOf: url),
              let segment = try? PropertyListDecoder().decode(Segment.self, from: data) else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return segment
    }

    func store(_ segment: Segment, key: String) {
        guard limit > 0, !segment.data.isEmpty, segment.data.count <= min(limit, 16 * 1_024 * 1_024) else { return }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            try encoder.encode(segment).write(to: path(for: key), options: .atomic)
            prune()
        } catch {
            // A full/locked Caches directory must not interrupt media delivery.
        }
    }

    func clear() {
        try? FileManager.default.removeItem(at: folder)
    }

    func size() -> Int {
        files().reduce(0) { $0 + $1.bytes }
    }

    private func path(for key: String) -> URL {
        let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return folder.appending(path: digest)
    }

    private func files() -> [(url: URL, bytes: Int, used: Date)] {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? []
        return urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true,
                  let size = values.fileSize else { return nil }
            return (url, size, values.contentModificationDate ?? .distantPast)
        }
    }

    private func prune() {
        let entries = files().sorted { $0.used < $1.used }
        var total = entries.reduce(0) { $0 + $1.bytes }
        for entry in entries where total > limit {
            if (try? FileManager.default.removeItem(at: entry.url)) != nil { total -= entry.bytes }
        }
    }
}

@MainActor
final class HLSLoopback {
    private let listener: NWListener
    private let prefix = "/\(UUID().uuidString.lowercased())/"
    private let entry: String
    private let protected: Bool
    private var playlists: [String: Data] = [:]
    private var segments: [String: URL] = [:]
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var transfers: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var startContinuation: CheckedContinuation<URL, Error>?

    init(_ media: SpotifyMedia.HLS) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        entry = media.entry
        protected = media.license != nil
        let uri = try NSRegularExpression(pattern: #"URI="([^"]+)""#)
        var lookup: [URL: String] = [:]
        func route(_ value: String) throws -> String {
            if value.hasPrefix("skd://") { return value }
            if media.playlists[value] != nil { return prefix + value }
            guard let url = URL(string: value, relativeTo: media.base)?.absoluteURL,
                  url.scheme == "https", url.host != nil, url.user == nil, url.password == nil else {
                throw MediaFailure.invalidManifest
            }
            if let existing = lookup[url] { return existing }
            let name = "segment-\(lookup.count)"
            let path = prefix + name
            lookup[url] = path
            segments[path] = url
            return path
        }
        for (name, source) in media.playlists {
            let lines = try source.components(separatedBy: .newlines).map { line -> String in
                if line.isEmpty { return line }
                if !line.hasPrefix("#") { return try route(line) }
                var value = line
                for match in uri.matches(in: line, range: NSRange(line.startIndex..., in: line)).reversed() {
                    guard let range = Range(match.range(at: 1), in: line),
                          let targetRange = Range(match.range(at: 1), in: value) else { continue }
                    let target = try route(String(line[range]))
                    value.replaceSubrange(targetRange, with: target)
                }
                return value
            }
            playlists[prefix + name] = Data(lines.joined(separator: "\n").utf8)
        }
        guard playlists[prefix + entry] != nil else { throw MediaFailure.invalidManifest }
    }

    func start() async throws -> URL {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                startContinuation = continuation
                listener.stateUpdateHandler = { [weak self] state in
                    Task { @MainActor in self?.listenerUpdated(state) }
                }
                listener.newConnectionHandler = { [weak self] connection in
                    Task { @MainActor in
                        guard let self else { connection.cancel(); return }
                        self.accept(connection)
                    }
                }
                listener.start(queue: .main)
            }
        } onCancel: {
            Task { @MainActor in self.stop() }
        }
    }

    func stop() {
        listener.cancel()
        if let continuation = startContinuation {
            startContinuation = nil
            continuation.resume(throwing: CancellationError())
        }
        for transfer in transfers.values { transfer.cancel() }
        for connection in connections.values { connection.cancel() }
        transfers = [:]
        connections = [:]
    }

    private func listenerUpdated(_ state: NWListener.State) {
        guard let continuation = startContinuation else { return }
        switch state {
        case .ready:
            guard let port = listener.port,
                  let url = URL(string: "http://127.0.0.1:\(port.rawValue)\(prefix)\(entry)") else { return }
            startContinuation = nil
            continuation.resume(returning: url)
        case .failed(let error), .waiting(let error):
            startContinuation = nil
            continuation.resume(throwing: error)
        case .cancelled:
            startContinuation = nil
            continuation.resume(throwing: CancellationError())
        default:
            break
        }
    }

    private func accept(_ connection: NWConnection) {
        let id = ObjectIdentifier(connection)
        connections[id] = connection
        connection.start(queue: .main)
        receive(connection, buffered: Data())
    }

    private func receive(_ connection: NWConnection, buffered: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8_192) { [weak self] data, _, complete, error in
            Task { @MainActor in
                guard let self else { connection.cancel(); return }
                let buffer = buffered + (data ?? Data())
                if let end = buffer.range(of: Data([13, 10, 13, 10])), end.lowerBound <= 16_384 {
                    self.handle(connection, headers: String(decoding: buffer[..<end.lowerBound], as: UTF8.self))
                } else if complete || error != nil || buffer.count > 16_384 {
                    self.send(connection, status: 400)
                } else {
                    self.receive(connection, buffered: buffer)
                }
            }
        }
    }

    private func handle(_ connection: NWConnection, headers: String) {
        let lines = headers.components(separatedBy: "\r\n")
        let request = lines.first?.split(separator: " ") ?? []
        guard request.count == 3, request[0] == "GET" || request[0] == "HEAD" else {
            send(connection, status: 405)
            return
        }
        let head = request[0] == "HEAD"
        let path = String(request[1])
        if let body = playlists[path] {
            send(connection, status: 200, headers: ["Content-Type": "application/vnd.apple.mpegurl"], body: body, head: head)
            return
        }
        guard let target = segments[path] else { send(connection, status: 404); return }
        let range = lines.dropFirst().first(where: { $0.lowercased().hasPrefix("range:") })?
            .dropFirst(6).trimmingCharacters(in: .whitespaces)
        if let range, range.range(of: #"^bytes=(\d+-\d*|-\d+)$"#, options: .regularExpression) == nil {
            send(connection, status: 416)
            return
        }
        let id = ObjectIdentifier(connection)
        transfers[id] = Task {
            let key = target.absoluteString + "\n" + (range ?? "")
            if protected, !head, let hit = await MediaSegmentCache.shared.segment(for: key) {
                guard !Task.isCancelled else { return }
                send(connection, status: hit.status, headers: hit.headers, body: hit.data)
                return
            }
            do {
                var request = URLRequest(url: target, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
                if head { request.httpMethod = "HEAD" }
                if let range { request.setValue(range, forHTTPHeaderField: "Range") }
                let (body, response) = try await NetworkSettings.session.data(for: request)
                guard let response = response as? HTTPURLResponse else { throw MediaFailure.invalidManifest }
                try Task.checkCancellation()
                var fields: [String: String] = [:]
                for name in ["Content-Type", "Content-Range", "Accept-Ranges", "Content-Length"] {
                    fields[name] = response.value(forHTTPHeaderField: name)
                }
                if protected, !head, [200, 206].contains(response.statusCode) {
                    await MediaSegmentCache.shared.store(.init(status: response.statusCode, headers: fields, data: body), key: key)
                }
                guard !Task.isCancelled else { return }
                send(connection, status: response.statusCode, headers: fields, body: body, head: head)
            } catch {
                if !Task.isCancelled { send(connection, status: 502) }
            }
        }
    }

    private func send(_ connection: NWConnection, status: Int, headers: [String: String] = [:],
                      body: Data = Data(), head: Bool = false) {
        let reason = HTTPURLResponse.localizedString(forStatusCode: status)
        var fields = headers.filter { !$0.value.contains("\r") && !$0.value.contains("\n") }
        if !head || fields["Content-Length"] == nil { fields["Content-Length"] = String(body.count) }
        fields["Connection"] = "close"
        let raw = "HTTP/1.1 \(status) \(reason)\r\n" + fields.map { "\($0.key): \($0.value)\r\n" }.joined() + "\r\n"
        connection.send(content: Data(raw.utf8) + (head ? Data() : body), completion: .contentProcessed { [weak self] _ in
            connection.cancel()
            Task { @MainActor in
                let id = ObjectIdentifier(connection)
                self?.connections[id] = nil
                self?.transfers[id] = nil
            }
        })
    }
}
