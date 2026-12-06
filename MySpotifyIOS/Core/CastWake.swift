import Foundation
import GoogleCastDynamic

enum CastWakeError: LocalizedError, Equatable {
    case notDiscovered, launchRejected, channelUnavailable, denied, timeout, notOnline

    var errorDescription: String? {
        let key = switch self {
        case .notDiscovered: "Google Cast 尚未识别到这台设备。"
        case .launchRejected: "无法启动音箱上的 Spotify 接收器。"
        case .channelUnavailable: "Spotify Cast 授权频道不可用。"
        case .denied: "音箱未接受 Spotify 授权。"
        case .timeout: "等待 Cast 音箱响应超时。"
        case .notOnline: "音箱已授权，但还未在 Spotify 设备列表上线。"
        }
        return AppLanguage.text(key)
    }
}

@MainActor
final class CastWake {
    private static let appID = "CC32E753"
    private static let clientID = "d7df0887fb71494ea994202cb473eae7"
    private static let namespace = "urn:x-cast:com.spotify.chromecast.secure.v1"
    private var context: GCKCastContext?
    private var operation: UUID?
    private var session: GCKCastSession?
    private var startedDevice: String?
    private var channel: AuthorizationChannel?

    enum Phase: String {
        case launching = "正在启动音箱上的 Spotify…"
        case authorizing = "正在验证 Cast 音箱…"
        case awaitingDevice = "正在等待音箱上线…"
    }

    func startDiscovery() {
        if context == nil {
            let options = GCKCastOptions(discoveryCriteria: GCKDiscoveryCriteria(applicationID: Self.appID))
            options.disableDiscoveryAutostart = true
            options.startDiscoveryAfterFirstTapOnCastButton = false
            options.stopReceiverApplicationWhenEndingSession = false
            options.disableAnalyticsLogging = true
            GCKCastContext.setSharedInstanceWith(options)
            context = GCKCastContext.sharedInstance()
        }
        context?.discoveryManager.startDiscovery()
    }

    func stopDiscovery() {
        context?.discoveryManager.stopDiscovery()
        if let operation { finish(operation) }
    }

    func wake(_ speaker: CastDiscovery.Speaker, api: SpotifyAPIClient, local: () -> LocalPlayback?, phase: (Phase) -> Void) async throws -> String {
        startDiscovery()
        guard let context, operation == nil else { throw CastWakeError.launchRejected }
        let generation = UUID()
        operation = generation
        defer { finish(generation) }
        let manager = context.sessionManager
        phase(.launching)
        let device = try await discover(speaker, context: context, generation: generation)
        let cast: GCKCastSession
        if let active = manager.currentCastSession, active.device.uniqueID == device.uniqueID, active.connectionState == .connected {
            cast = active
        } else {
            if manager.currentSession != nil { _ = manager.endSessionAndStopCasting(false) }
            for _ in 0..<12 where manager.currentSession != nil {
                try await wait(generation)
            }
            guard manager.currentSession == nil else { throw CastWakeError.launchRejected }
            guard manager.startSession(with: device) else { throw CastWakeError.launchRejected }
            startedDevice = device.uniqueID
            var connected: GCKCastSession?
            for _ in 0..<55 {
                try await wait(generation)
                if let active = manager.currentCastSession, active.device.uniqueID == device.uniqueID, active.connectionState == .connected {
                    connected = active
                    break
                }
            }
            guard let connected else { throw CastWakeError.timeout }
            cast = connected
        }
        session = cast
        phase(.authorizing)
        let channel = AuthorizationChannel(namespace: Self.namespace)
        guard cast.add(channel) else { throw CastWakeError.channelUnavailable }
        self.channel = channel
        for _ in 0..<20 where !channel.isConnected || !channel.isWritable { try await wait(generation) }
        guard channel.isConnected, channel.isWritable else { throw CastWakeError.channelUnavailable }
        try channel.send(type: "getInfo", payload: [
            "remoteName": speaker.name, "deviceID": speaker.id,
            "deviceAPI_isGroup": device.modelName?.localizedCaseInsensitiveContains("group") == true
        ])
        let info = try await response(on: channel, expecting: .info, generation: generation)
        guard case let .info(deviceID, clientID) = info else { throw CastWakeError.denied }
        let token = try await api.castDeviceToken(clientID: clientID ?? Self.clientID, deviceID: deviceID)
        try check(generation)
        try channel.send(type: "addUser", payload: ["tokenType": "accesstoken", "blob": token])
        _ = try await response(on: channel, expecting: .authorized, generation: generation)
        phase(.awaitingDevice)
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(15))
        repeat {
            try check(generation)
            do {
                let devices = try await api.devices()
                try check(generation)
                if let id = Self.authorizedTarget(deviceID, devices: devices)?.id {
                    if let local = local() { try await api.startCastPlayback(on: id, local: local) }
                    else { try await api.transferPlayback(to: id) }
                    startedDevice = nil
                    return id
                }
            } catch SpotifyAPIClient.APIError.status(let status, _) where [403, 404].contains(status) {
                // The signed-in Connect transfer can work when the public Web API is unavailable.
                try check(generation)
            }
            if try await api.transferToAuthorizedCast(deviceID, local: local()) {
                startedDevice = nil
                return deviceID
            }
            try await Task.sleep(for: .seconds(1))
        } while clock.now < deadline
        throw CastWakeError.notOnline
    }

    struct LocalPlayback {
        let uris: [String]
        let position: Int
    }

    static func authorizedTarget(_ deviceID: String, devices: [SpotifyDevice]) -> SpotifyDevice? {
        devices.first { !$0.isRestricted && $0.id?.caseInsensitiveCompare(deviceID) == .orderedSame }
    }

    private func discover(_ speaker: CastDiscovery.Speaker, context: GCKCastContext, generation: UUID) async throws -> GCKDevice {
        let discovery = context.discoveryManager
        let target = CastDiscovery.normalizedID(speaker.id)
        for _ in 0..<28 {
            try check(generation)
            let devices = (0..<discovery.deviceCount).map { discovery.device(at: $0) }
            if let exact = devices.first(where: { CastDiscovery.normalizedID($0.deviceID) == target }) { return exact }
            try await wait(generation)
        }
        throw CastWakeError.notDiscovered
    }

    private func response(on channel: AuthorizationChannel, expecting step: AuthorizationStep, generation: UUID) async throws -> CastReply {
        for _ in 0..<32 {
            try check(generation)
            if let reply = channel.dequeue(expect: step) { return try reply.get() }
            if !channel.isConnected { throw CastWakeError.channelUnavailable }
            try await wait(generation)
        }
        throw CastWakeError.timeout
    }

    private func wait(_ generation: UUID) async throws {
        try await Task.sleep(for: .milliseconds(250))
        try check(generation)
    }

    private func check(_ generation: UUID) throws {
        try Task.checkCancellation()
        guard generation == operation else { throw CancellationError() }
    }

    private func finish(_ generation: UUID) {
        guard generation == operation else { return }
        operation = nil
        if let session, let channel { _ = session.remove(channel) }
        channel = nil
        if let startedDevice, let manager = context?.sessionManager,
           manager.currentSession?.device.uniqueID == startedDevice {
            _ = manager.endSessionAndStopCasting(false)
        }
        session = nil
        startedDevice = nil
    }
}

enum AuthorizationStep {
    case info, authorized
}

enum CastReply: Equatable {
    case info(deviceID: String, clientID: String?)
    case authorized

    static func decode(_ text: String, expecting step: AuthorizationStep) -> Result<Self, CastWakeError>? {
        struct Message: Decodable {
            struct Payload: Decodable {
                let deviceID: String?
                let clientID: String?
                let status: Int?
            }
            let type: String
            let payload: Payload?
        }
        guard let response = try? JSONDecoder().decode(Message.self, from: Data(text.utf8)) else { return nil }
        switch (step, response.type) {
        case (.info, "getInfoResponse"):
            guard let id = response.payload?.deviceID, !id.isEmpty,
                  (response.payload?.status ?? 101) == 101 else { return .failure(.denied) }
            let client = response.payload?.clientID.flatMap { $0.isEmpty ? nil : $0 }
            return .success(.info(deviceID: id, clientID: client))
        case (.authorized, "addUserResponse"):
            return (response.payload?.status ?? 101) == 101 ? .success(.authorized) : .failure(.denied)
        case (.info, "getInfoError"), (.authorized, "addUserError"):
            return .failure(.denied)
        default: return nil
        }
    }
}

private final class AuthorizationChannel: GCKCastChannel {
    private let lock = NSLock()
    private var messages: [String] = []

    override func didReceiveTextMessage(_ message: String) {
        lock.lock()
        defer { lock.unlock() }
        guard message.utf8.count <= 65_536 else { return }
        if messages.count == 24 { messages.removeFirst() }
        messages.append(message)
    }

    func dequeue(expect step: AuthorizationStep) -> Result<CastReply, CastWakeError>? {
        lock.lock()
        defer { lock.unlock() }
        while !messages.isEmpty {
            if let parsed = CastReply.decode(messages.removeFirst(), expecting: step) { return parsed }
        }
        return nil
    }

    func send(type: String, payload: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: ["type": type, "payload": payload])
        let text = String(decoding: data, as: UTF8.self)
        var error: GCKError?
        guard sendTextMessage(text, error: &error) else { throw CastWakeError.channelUnavailable }
    }
}
