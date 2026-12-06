import Foundation

enum AppTab: String, CaseIterable, Identifiable {
    case home
    case search
    case library

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: "首页"
        case .search: "搜索"
        case .library: "资料库"
        }
    }

    var systemImage: String {
        switch self {
        case .home: "house.fill"
        case .search: "magnifyingglass"
        case .library: "books.vertical.fill"
        }
    }
}

enum SpotifyItemKind: String, Codable, Hashable, CaseIterable {
    case track
    case episode
    case playlist
    case album
    case artist
    case show
    case category
    case user
    case section
    case unknown

    init(uri: String) {
        if uri.hasPrefix("spotify:track:") { self = .track }
        else if uri.hasPrefix("spotify:episode:") { self = .episode }
        else if uri.hasPrefix("spotify:playlist:") || uri == "spotify:collection:tracks" { self = .playlist }
        else if uri.hasPrefix("spotify:album:") { self = .album }
        else if uri.hasPrefix("spotify:artist:") { self = .artist }
        else if uri.hasPrefix("spotify:show:") { self = .show }
        else if uri.hasPrefix("spotify:genre:") || uri.hasPrefix("spotify:page:") { self = .category }
        else if uri.hasPrefix("spotify:user:") { self = .user }
        else if uri.hasPrefix("spotify:section:") { self = .section }
        else { self = .unknown }
    }
}

struct SpotifyImage: Codable, Hashable {
    let url: URL
    var width: Int?
    var height: Int?
}

struct ArtistSummary: Codable, Hashable, Identifiable {
    let uri: String
    let name: String
    var imageURL: URL?
    var id: String { uri }
}

struct MediaItem: Codable, Hashable, Identifiable {
    let uri: String
    var name: String
    var subtitle: String
    var kind: SpotifyItemKind
    var imageURL: URL?
    var artists: [ArtistSummary]
    var durationMilliseconds: Int?
    var description: String?
    var ownerName: String?
    var uid: String?
    var playable: Bool
    var explicit: Bool
    var releaseDate: String?
    var accentHex: String?
    var ownerUsername: String? = nil
    var hasVideo: Bool? = nil
    var albumURI: String? = nil
    var playbackRestriction: String? = nil

    var id: String { uid.map { uri + "#" + $0 } ?? uri }
    var spotifyID: String { uri.split(separator: ":").last.map(String.init) ?? uri }
    var isPlayable: Bool { playable && (kind == .track || kind == .episode) }

    init(
        uri: String,
        name: String,
        subtitle: String = "",
        kind: SpotifyItemKind? = nil,
        imageURL: URL? = nil,
        artists: [ArtistSummary] = [],
        durationMilliseconds: Int? = nil,
        description: String? = nil,
        ownerName: String? = nil,
        uid: String? = nil,
        playable: Bool = true,
        explicit: Bool = false,
        releaseDate: String? = nil,
        accentHex: String? = nil
    ) {
        self.uri = uri
        self.name = name
        self.subtitle = subtitle
        self.kind = kind ?? SpotifyItemKind(uri: uri)
        self.imageURL = imageURL
        self.artists = artists
        self.durationMilliseconds = durationMilliseconds
        self.description = description
        self.ownerName = ownerName
        self.uid = uid
        self.playable = playable
        self.explicit = explicit
        self.releaseDate = releaseDate
        self.accentHex = accentHex
    }
}

struct ContentSection: Identifiable, Hashable {
    let id: String
    var title: String
    var items: [MediaItem]
    var totalCount: Int
}

struct SpotifyProfile: Codable, Hashable {
    var username: String
    var displayName: String
    var imageURL: URL?
    var product: String?
    var country: String?
}

struct TimedWord: Codable, Hashable {
    let time: TimeInterval
    let text: String
}

struct LyricsLine: Codable, Hashable, Identifiable {
    let id: UUID
    var time: TimeInterval
    var text: String
    var translation: String?
    var words: [TimedWord] = []
    var isTimed = true

    init(id: UUID = UUID(), time: TimeInterval, text: String, translation: String? = nil) {
        self.id = id
        self.time = time
        self.text = text
        self.translation = translation
    }
}

struct SpotifyDevice: Codable, Hashable, Identifiable {
    let id: String?
    var name: String
    var type: String
    var isActive: Bool
    var isRestricted: Bool
    var volumePercent: Int?
    var supportsVolume: Bool?

    enum CodingKeys: String, CodingKey {
        case id, name, type
        case isActive = "is_active"
        case isRestricted = "is_restricted"
        case volumePercent = "volume_percent"
        case supportsVolume = "supports_volume"
    }
}

struct TrackCredit: Identifiable {
    var name: String
    var role: String
    var group: String
    var artistURI: String?
    var id: String { [group, name, role, artistURI ?? ""].joined(separator: "\u{1f}") }
}

struct RemotePlayback: Decodable {
    struct Item: Decodable {
        struct Artist: Decodable { let name: String }
        let name: String
        let artists: [Artist]?
        let duration_ms: Int
    }
    let device: SpotifyDevice
    let item: Item?
    let is_playing: Bool
    let progress_ms: Int?
    let shuffle_state: Bool
    let repeat_state: String
}

struct PlaybackSnapshot: Equatable {
    var uri: String?
    var isPlaying = false
    var ended = false
    var position: TimeInterval = 0
    var duration: TimeInterval = 0
    var volume: Double = 1
}

enum AppRoute: Hashable {
    case item(MediaItem)
    case category(MediaItem)
    case profile(String)
    case settings
    case recent
    case stats
    case dailyMix
    case homeSection(uri: String, title: String)
    case recognition
}

extension TimeInterval {
    var clockString: String {
        guard isFinite && self >= 0 else { return "0:00" }
        let seconds = Int(self.rounded(.down))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

extension Collection {
    subscript(safe index: Index) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

