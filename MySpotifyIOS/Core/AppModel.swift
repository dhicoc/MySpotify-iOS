import Foundation
import Observation

@MainActor
@Observable
final class AppModel {
    let session: SpotifySession
    let api: SpotifyAPIClient
    let lyrics: LyricsService
    let playback: PlaybackController
    let preferences: AppPreferences
    let history: ListeningHistory
    let connectReceiver: ConnectReceiver

    var selectedTab: AppTab = .home
    var profile: SpotifyProfile?
    var globalError: String?

    init(session: SpotifySession, playback: PlaybackController) {
        let api = SpotifyAPIClient(session: session)
        let preferences = AppPreferences()
        let history = ListeningHistory()
        self.session = session
        self.playback = playback
        self.api = api
        self.lyrics = LyricsService(api: api)
        self.preferences = preferences
        self.history = history
        self.connectReceiver = ConnectReceiver(api: api, session: session, playback: playback)
        let receiver = self.connectReceiver
        playback.editConnectQueue = { [weak receiver] in receiver?.changeQueue($0) == true }
        playback.isConnectQueue = { [weak receiver] in receiver?.managesQueue == true }
        playback.crossfadeSeconds = { [weak preferences] in preferences?.crossfadeSeconds ?? 0 }
        receiver.onQueueError = { [weak self] in self?.globalError = $0 }
        playback.api = api
        playback.prefersHighQuality = { [weak preferences] in preferences?.highQuality == true }
        playback.mediaFailure = { [weak self] in self?.globalError = $0 }
        playback.onTrackStarted = { [weak history] item in
            history?.record(item)
        }
        playback.recommend = { [weak preferences, weak api] item in
            guard preferences?.autoplay == true, item.kind == .track, let api else { return [] }
            return (try? await api.recommendations(for: item.uri)) ?? []
        }
    }

    func loadProfile() async {
        guard session.isSignedIn else {
            profile = nil
            return
        }
        do {
            profile = try await api.profile()
        } catch {
            globalError = error.localizedDescription
        }
    }
}

@MainActor
@Observable
final class ListeningHistory {
    struct Entry: Codable, Hashable, Identifiable {
        var item: MediaItem
        var playCount: Int
        var lastPlayed: Date
        var id: String { item.uri }
    }

    private(set) var entries: [Entry] = []
    private let key = "listeningHistory"

    init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let decoded = try? JSONDecoder().decode([Entry].self, from: data) {
            entries = decoded
        }
    }

    func record(_ item: MediaItem) {
        if let index = entries.firstIndex(where: { $0.item.uri == item.uri }) {
            entries[index].playCount += 1
            entries[index].lastPlayed = Date()
            entries[index].item = item
        } else {
            entries.append(Entry(item: item, playCount: 1, lastPlayed: Date()))
        }
        entries.sort { $0.lastPlayed > $1.lastPlayed }
        if entries.count > 500 { entries.removeLast(entries.count - 500) }
        persist()
    }

    func clear() {
        entries = []
        UserDefaults.standard.removeObject(forKey: key)
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(entries) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

@MainActor
@Observable
final class AppPreferences {
    enum InterfaceLanguage: String, CaseIterable, Identifiable {
        case system, en, ja, it
        case simplified = "zh-Hans"
        case traditional = "zh-Hant"

        var id: String { rawValue }
        var name: String {
            switch self {
            case .system: "跟随系统"
            case .simplified: "简体中文"
            case .traditional: "繁體中文"
            case .en: "English"
            case .ja: "日本語"
            case .it: "Italiano"
            }
        }
        var locale: Locale { self == .system ? .autoupdatingCurrent : Locale(identifier: rawValue) }
    }

    enum ColorSchemeChoice: String, CaseIterable, Identifiable {
        case system
        case light
        case dark
        var id: String { rawValue }
        var title: String {
            switch self {
            case .system: "跟随系统"
            case .light: "浅色"
            case .dark: "深色"
            }
        }
    }

    var colorScheme: ColorSchemeChoice {
        didSet { defaults.set(colorScheme.rawValue, forKey: "colorScheme") }
    }
    var interfaceLanguage: InterfaceLanguage {
        didSet { defaults.set(interfaceLanguage.rawValue, forKey: "interfaceLanguage") }
    }
    var showTranslations: Bool {
        didSet { defaults.set(showTranslations, forKey: "showTranslations") }
    }
    var highQuality: Bool {
        didSet { defaults.set(highQuality, forKey: "highQuality") }
    }
    var connectReceiverEnabled: Bool {
        didSet { defaults.set(connectReceiverEnabled, forKey: "connectReceiverEnabled") }
    }
    var crossfadeSeconds: Int {
        didSet { defaults.set(crossfadeSeconds, forKey: "crossfadeSeconds") }
    }
    var mediaCacheMB: Int {
        didSet {
            defaults.set(mediaCacheMB, forKey: "mediaCacheMB")
            let limit = mediaCacheMB
            Task { await MediaSegmentCache.shared.configure(megabytes: limit) }
        }
    }
    var autoplay: Bool {
        didSet { defaults.set(autoplay, forKey: "autoplay") }
    }
    var cacheLimitMB: Int {
        didSet {
            defaults.set(cacheLimitMB, forKey: "cacheLimitMB")
            ArtworkCache.shared.setLimit(cacheLimitMB)
        }
    }

    private let defaults: UserDefaults

    init() {
        let defaults = UserDefaults.standard
        self.defaults = defaults
        colorScheme = ColorSchemeChoice(rawValue: defaults.string(forKey: "colorScheme") ?? "system") ?? .system
        interfaceLanguage = InterfaceLanguage(rawValue: defaults.string(forKey: "interfaceLanguage") ?? "") ?? .system
        showTranslations = defaults.object(forKey: "showTranslations") as? Bool ?? true
        highQuality = defaults.bool(forKey: "highQuality")
        connectReceiverEnabled = defaults.bool(forKey: "connectReceiverEnabled")
        crossfadeSeconds = min(12, max(0, defaults.integer(forKey: "crossfadeSeconds")))
        mediaCacheMB = defaults.object(forKey: "mediaCacheMB") as? Int ?? 512
        autoplay = defaults.object(forKey: "autoplay") as? Bool ?? true
        cacheLimitMB = defaults.object(forKey: "cacheLimitMB") as? Int ?? 512
    }
}
