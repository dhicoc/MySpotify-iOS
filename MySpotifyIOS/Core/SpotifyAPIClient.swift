import Foundation

@MainActor
final class SpotifyAPIClient {
    enum APIError: LocalizedError {
        case signedOut
        case missingOperation(String)
        case invalidResponse
        case status(Int, String)
        case graphql(String)

        var errorDescription: String? {
            switch self {
            case .signedOut: "请先登录 Spotify"
            case .missingOperation(let operation): "缺少 Spotify 查询：\(operation)"
            case .invalidResponse: "Spotify 返回了无法识别的数据"
            case .status(let code, let message): "Spotify 请求失败（\(code)）：\(message)"
            case .graphql(let message): message
            }
        }
    }

    private let session: SpotifySession
    private let urlSession: URLSession
    private let pathfinderURL = URL(string: "https://api-partner.spotify.com/pathfinder/v2/query")!
    private let spclientURL = URL(string: "https://spclient.wg.spotify.com")!
    private let webAPIURL = URL(string: "https://api.spotify.com/v1")!

    init(session: SpotifySession) {
        self.session = session
        let configuration = URLSessionConfiguration.default
        configuration.waitsForConnectivity = true
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 60
        configuration.requestCachePolicy = .returnCacheDataElseLoad
        self.urlSession = URLSession(configuration: configuration)
    }

    func home(facet: String = "") async throws -> [ContentSection] {
        let data = try await query("home", variables: [
            "timeZone": TimeZone.current.identifier,
            "sp_t": "",
            "facet": facet,
            "sectionItemsLimit": 20,
            "homeEndUserIntegration": "INTEGRATION_WEB_PLAYER"
        ])
        return SpotifyJSONMapper.sections(from: data, fallbackTitle: "为你推荐")
    }

    func browse() async throws -> [ContentSection] {
        let data = try await query("browseAll", variables: [
            "pagePagination": ["offset": 0, "limit": 10],
            "sectionPagination": ["offset": 0, "limit": 99],
            "browseEndUserIntegration": "INTEGRATION_WEB_PLAYER"
        ])
        return SpotifyJSONMapper.sections(from: data, fallbackTitle: "浏览全部")
    }

    func category(uri: String) async throws -> [ContentSection] {
        let data = try await query("browsePage", variables: [
            "uri": uri,
            "pagePagination": ["offset": 0, "limit": 10],
            "sectionPagination": ["offset": 0, "limit": 50],
            "browseEndUserIntegration": "INTEGRATION_WEB_PLAYER"
        ])
        return SpotifyJSONMapper.sections(from: data, fallbackTitle: "分类")
    }

    func search(_ term: String, limit: Int = 30) async throws -> [ContentSection] {
        let variables: [String: Any] = [
            "searchTerm": term,
            "offset": 0,
            "limit": limit,
            "numberOfTopResults": 5,
            "includeAudiobooks": false,
            "includePreReleases": false,
            "includeAuthors": false
        ]
        let operations = [
            ("searchTracks", "歌曲"),
            ("searchArtists", "艺人"),
            ("searchAlbums", "专辑"),
            ("searchPlaylists", "歌单"),
            ("searchPodcasts", "播客")
        ]
        var sections: [ContentSection] = []
        for (operation, title) in operations {
            let data = try await query(operation, variables: variables)
            let items = SpotifyJSONMapper.mediaItems(from: data)
            if !items.isEmpty {
                sections.append(ContentSection(id: operation, title: title, items: items, totalCount: items.count))
            }
        }
        return sections
    }

    func library() async throws -> [ContentSection] {
        let data = try await query("libraryV3", variables: [
            "filters": [],
            "order": NSNull(),
            "textFilter": "",
            "features": ["LIKED_SONGS"],
            "limit": 100,
            "offset": 0,
            "flatten": true,
            "expandedFolders": [],
            "folderUri": NSNull(),
            "includeFoldersWhenFlattening": false
        ])
        let all = SpotifyJSONMapper.mediaItems(from: data)
        let playlists = all.filter { [.playlist, .album, .show].contains($0.kind) }
        let artists = all.filter { $0.kind == .artist }
        return [
            ContentSection(id: "library-lists", title: "歌单、专辑和播客", items: playlists, totalCount: playlists.count),
            ContentSection(id: "library-artists", title: "关注的艺人", items: artists, totalCount: artists.count)
        ].filter { !$0.items.isEmpty }
    }

    func likedSongs(limit: Int = 200) async throws -> [MediaItem] {
        var output: [MediaItem] = []
        var offset = 0
        while offset < limit {
            let data = try await query("fetchLibraryTracks", variables: ["offset": offset, "limit": min(50, limit - offset)])
            let page = SpotifyJSONMapper.mediaItems(from: data).filter { $0.kind == .track }
            output.append(contentsOf: page)
            if page.count < 50 { break }
            offset += page.count
        }
        return SpotifyJSONMapper.unique(output)
    }

    func detail(for item: MediaItem) async throws -> [ContentSection] {
        let operation: String
        let variables: [String: Any]
        switch item.kind {
        case .album:
            operation = "getAlbum"
            variables = ["uri": item.uri, "locale": "", "offset": 0, "limit": 100]
        case .playlist:
            if item.uri == "spotify:collection:tracks" {
                return [ContentSection(id: item.uri, title: item.name, items: try await likedSongs(), totalCount: 0)]
            }
            operation = "fetchPlaylist"
            variables = ["uri": item.uri, "offset": 0, "limit": 100, "enableWatchFeedEntrypoint": false]
        case .artist:
            operation = "queryArtistOverview"
            variables = ["uri": item.uri, "locale": ""]
        case .track:
            operation = "getTrack"
            variables = ["uri": item.uri]
        case .show:
            operation = "queryShowMetadataV2"
            variables = ["uri": item.uri, "includeContentCapabilityTrait": false, "includeEpisodeContentRatingsV2": false]
        case .episode:
            operation = "decorateContextTracks"
            variables = ["uris": [item.uri]]
        case .category:
            return try await category(uri: item.uri)
        default:
            return []
        }
        let data = try await query(operation, variables: variables)
        var sections = SpotifyJSONMapper.sections(from: data, fallbackTitle: item.name)
        if item.kind == .show {
            let episodes = try await query("queryPodcastEpisodes", variables: [
                "uri": item.uri,
                "offset": 0,
                "limit": 100,
                "includeEpisodeContentRatingsV2": false
            ])
            let items = SpotifyJSONMapper.mediaItems(from: episodes).filter { $0.kind == .episode }
            if !items.isEmpty {
                sections.append(ContentSection(id: item.uri + ":episodes", title: "节目", items: items, totalCount: items.count))
            }
        }
        return sections
    }

    func profile() async throws -> SpotifyProfile {
        let data = try await query("profileAttributes", variables: [:])
        let username = data.firstString(at: [["me", "profile", "username"], ["me", "username"], ["profile", "username"]]) ?? ""
        let name = data.firstString(at: [["me", "profile", "name"], ["me", "name"], ["profile", "name"]]) ?? username
        let image = SpotifyJSONMapper.bestImageURL(in: data)
        let product = data.firstString(at: [["me", "account", "product"], ["me", "product"]])
        let country = data.firstString(at: [["me", "account", "country"], ["me", "country"]])
        return SpotifyProfile(username: username, displayName: name, imageURL: image, product: product, country: country)
    }

    func userProfile(username: String) async throws -> [ContentSection] {
        let encoded = username.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? username
        let data = try await request(
            url: spclientURL.appending(path: "user-profile-view/v3/profile/\(encoded)")
                .addingQueryItems([
                    URLQueryItem(name: "playlist_limit", value: "50"),
                    URLQueryItem(name: "artist_limit", value: "10"),
                    URLQueryItem(name: "episode_limit", value: "10"),
                    URLQueryItem(name: "market", value: "from_token")
                ]),
            method: "GET"
        )
        let json = try JSONDecoder().decode(JSONValue.self, from: data)
        let items = SpotifyJSONMapper.mediaItems(from: json)
        return [ContentSection(id: "profile-\(username)", title: "公开内容", items: items, totalCount: items.count)]
    }

    func recentlyPlayed(username: String) async throws -> [ContentSection] {
        let encoded = username.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? username
        let data = try await request(
            url: spclientURL.appending(path: "recently-played/v3/user/\(encoded)/recently-played")
                .addingQueryItems([
                    URLQueryItem(name: "format", value: "json"),
                    URLQueryItem(name: "offset", value: "0"),
                    URLQueryItem(name: "limit", value: "50"),
                    URLQueryItem(name: "filter", value: "default,collection-new-episodes")
                ]),
            method: "GET"
        )
        let json = try JSONDecoder().decode(JSONValue.self, from: data)
        let uris = SpotifyJSONMapper.mediaItems(from: json).map(\.uri)
        guard !uris.isEmpty else { return [] }
        let decorated = try await query("fetchEntitiesForRecentlyPlayed", variables: ["uris": uris])
        let items = SpotifyJSONMapper.mediaItems(from: decorated)
        return [ContentSection(id: "recently-played", title: "Spotify 最近播放", items: items, totalCount: items.count)]
    }

    func save(uri: String, saving: Bool) async throws {
        _ = try await query(saving ? "addToLibrary" : "removeFromLibrary", variables: ["libraryItemUris": [uri]])
    }

    func add(trackURI: String, to playlistURI: String) async throws {
        _ = try await query("addToPlaylist", variables: [
            "playlistUri": playlistURI,
            "playlistItemUris": [trackURI],
            "interactionId": NSNull(),
            "newPosition": ["moveType": "BOTTOM_OF_PLAYLIST", "fromUid": NSNull()]
        ])
    }

    func remove(uid: String, from playlistURI: String) async throws {
        _ = try await query("removeFromPlaylist", variables: ["playlistUri": playlistURI, "uids": [uid]])
    }

    func createPlaylist(user: String, name: String) async throws -> String {
        let payload: [String: Any] = ["ops": [[
            "kind": "UPDATE_LIST_ATTRIBUTES",
            "updateListAttributes": ["newAttributes": ["values": ["name": name]]]
        ]]]
        let raw = try await request(
            url: spclientURL.appending(path: "playlist/v2/playlist"),
            method: "POST",
            json: payload
        )
        let object = try JSONSerialization.jsonObject(with: raw) as? [String: Any]
        guard let uri = object?["uri"] as? String else { throw APIError.invalidResponse }
        try await followPlaylist(user: user, uri: uri, follow: true)
        return uri
    }

    func renamePlaylist(uri: String, name: String) async throws {
        let operation: [String: Any] = [
            "kind": "UPDATE_LIST_ATTRIBUTES",
            "updateListAttributes": ["newAttributes": ["values": ["name": name]]]
        ]
        _ = try await request(
            url: spclientURL.appending(path: "playlist/v2/playlist/\(spotifyID(uri))/changes"),
            method: "POST",
            json: ["deltas": [["ops": [operation], "info": ["source": ["client": "WEBPLAYER"]]]]]
        )
    }

    func followPlaylist(user: String, uri: String, follow: Bool) async throws {
        let operation: [String: Any]
        if follow {
            operation = [
                "kind": "ADD",
                "add": [
                    "addFirst": true,
                    "items": [["uri": uri, "attributes": ["timestamp": String(Int(Date().timeIntervalSince1970 * 1_000))]]]
                ]
            ]
        } else {
            operation = ["kind": "REM", "rem": ["itemsAsKey": true, "items": [["uri": uri]]]]
        }
        let encodedUser = user.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? user
        _ = try await request(
            url: spclientURL.appending(path: "playlist/v2/user/\(encodedUser)/rootlist/changes"),
            method: "POST",
            json: ["deltas": [["ops": [operation], "info": ["source": ["client": "WEBPLAYER"]]]]]
        )
    }

    func lyrics(trackID: String) async throws -> Data {
        try await request(
            url: spclientURL.appending(path: "color-lyrics/v2/track/\(trackID)")
                .addingQueryItems([
                    URLQueryItem(name: "format", value: "json"),
                    URLQueryItem(name: "vocalRemoval", value: "false"),
                    URLQueryItem(name: "market", value: "from_token")
                ]),
            method: "GET"
        )
    }

    func devices() async throws -> [SpotifyDevice] {
        let data = try await request(url: webAPIURL.appending(path: "me/player/devices"), method: "GET")
        struct Response: Decodable { let devices: [SpotifyDevice] }
        return try JSONDecoder().decode(Response.self, from: data).devices
    }

    func transferPlayback(to deviceID: String) async throws {
        _ = try await request(
            url: webAPIURL.appending(path: "me/player"),
            method: "PUT",
            json: ["device_ids": [deviceID], "play": true],
            acceptedStatusCodes: [200, 202, 204]
        )
    }

    func radio(seedURI: String) async throws -> String {
        let encoded = seedURI.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? seedURI
        let data = try await request(
            url: spclientURL.appending(path: "inspiredby-mix/v2/seed_to_playlist/\(encoded)")
                .addingQueryItems([URLQueryItem(name: "response-format", value: "json")]),
            method: "GET"
        )
        let json = try JSONDecoder().decode(JSONValue.self, from: data)
        guard let uri = SpotifyJSONMapper.mediaItems(from: json).first?.uri else { throw APIError.invalidResponse }
        return uri
    }

    func query(_ operation: String, variables: [String: Any]) async throws -> JSONValue {
        guard let hash = Self.operationHashes[operation] else { throw APIError.missingOperation(operation) }
        let payload: [String: Any] = [
            "variables": variables,
            "operationName": operation,
            "extensions": ["persistedQuery": ["version": 1, "sha256Hash": hash]]
        ]
        let raw = try await request(url: pathfinderURL, method: "POST", json: payload)
        let envelope = try JSONDecoder().decode(GraphQLEnvelope.self, from: raw)
        if let message = envelope.errors?.first?.message, envelope.data == nil {
            throw APIError.graphql("\(operation)：\(message)")
        }
        guard let data = envelope.data else { throw APIError.invalidResponse }
        return data
    }

    private func request(
        url: URL,
        method: String,
        json: [String: Any]? = nil,
        acceptedStatusCodes: Set<Int> = [200]
    ) async throws -> Data {
        guard session.hasIdentity else {
            session.requireLogin()
            throw APIError.signedOut
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 30
        request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
        if !session.clientToken.isEmpty {
            request.setValue(session.clientToken, forHTTPHeaderField: "client-token")
        }
        request.setValue("WebPlayer", forHTTPHeaderField: "app-platform")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(Locale.preferredLanguages.first ?? "zh-CN", forHTTPHeaderField: "Accept-Language")
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        if let json {
            request.httpBody = try JSONSerialization.data(withJSONObject: json)
            request.setValue("application/json;charset=UTF-8", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await urlSession.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
        guard acceptedStatusCodes.contains(http.statusCode) else {
            let message = String(data: data.prefix(512), encoding: .utf8) ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            if http.statusCode == 401 { session.requireLogin() }
            throw APIError.status(http.statusCode, message)
        }
        return data
    }

    private func spotifyID(_ uri: String) -> String {
        uri.split(separator: ":").last.map(String.init) ?? uri
    }

    private struct GraphQLEnvelope: Decodable {
        let data: JSONValue?
        let errors: [GraphQLError]?
    }

    private struct GraphQLError: Decodable { let message: String }

    private static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    private static let operationHashes: [String: String] = [
        "profileAttributes": "08ffb4730af3746e04a8301396f20875dbbce10c75243803091a9274eacc8ac0",
        "home": "5fb7da7a03ee2776c0670856609cb85a189a3cecc36cc160b91cde79063b9cf1",
        "homeSection": "5fb7da7a03ee2776c0670856609cb85a189a3cecc36cc160b91cde79063b9cf1",
        "browsePage": "f5c4e6d668f5716464a231c1cc8b22c1cbf6ad68b09929fd7de813a30581298b",
        "fetchPlaylist": "21ea11a6ac75a5f3e01fd365d29c18e0a4a8b7dc09f89bbb5d73910190c6acaf",
        "getAlbum": "0b6ce3511e1b02e4a40fa95440f992acbe85080eb308af9194322d708fc1914f",
        "searchTracks": "b02683192a98dde7966b5e6655a79eeb62713eab703eda9902c932818dd52751",
        "libraryV3": "390c78e5b951029bad359785e69b07b536a509c581cbcd0aded5e5067f187455",
        "fetchLibraryTracks": "087278b20b743578a6262c2b0b4bcd20d879c503cc359a2285baf083ef944240",
        "addToLibrary": "896ebcb47815681340860d121cb5d494e157e2a78d3950385cd54e0393c67148",
        "removeFromLibrary": "896ebcb47815681340860d121cb5d494e157e2a78d3950385cd54e0393c67148",
        "queryArtistOverview": "1ac33ddab5d39a3a9c27802774e6d78b9405cc188c6f75aed007df2a32737c72",
        "queryArtistDiscographyAlbums": "5e07d323febb57b4a56a42abbf781490e58764aa45feb6e3dc0591564fc56599",
        "queryArtistDiscographySingles": "5e07d323febb57b4a56a42abbf781490e58764aa45feb6e3dc0591564fc56599",
        "queryArtistDiscographyCompilations": "5e07d323febb57b4a56a42abbf781490e58764aa45feb6e3dc0591564fc56599",
        "searchArtists": "7bf95d754fdbe32c8b161fbbe54d1ae50974900df4dce4c8f1afcbcad153224d",
        "addToPlaylist": "b907ad6b088d5bf7680fa81198996d58398c2d55dfcdf59fcc959e0be98a418a",
        "removeFromPlaylist": "b907ad6b088d5bf7680fa81198996d58398c2d55dfcdf59fcc959e0be98a418a",
        "moveItemsInPlaylist": "b907ad6b088d5bf7680fa81198996d58398c2d55dfcdf59fcc959e0be98a418a",
        "fetchEntitiesForRecentlyPlayed": "cf5d2e94ffd82788470788ae1f6090cc3e9e774fb8fd383580634c6e6f50f7be",
        "searchAlbums": "202cb3305e31e5a0767ba7925f28bd728cf8f8b0217e6da43909056071cd70e9",
        "searchPlaylists": "d520014e748f9ea44f7707d8df1819867ac1205e8b7f3e28f22fe5fc858921b1",
        "getTrack": "fe16b8083eec2305854db612ca75589bcb71e009dc7a4d014f29bd534a4c01f5",
        "decorateContextTracks": "383de00240775c39a6afe0b1055dc562b2a3930894201f9762f3fc32a74971c7",
        "internalLinkRecommenderTrack": "642923b2e705fceb9984697c1620fecd42615fd8b116b8a9faf2786b389d3e4a",
        "queryTrackCreditsGroupedModal": "f135fb9be58a72d041ab5d214d817021a272405d883860468e2627afb01a3ca9",
        "browseAll": "dbd8b55e09a58afc52eab438bc228ba28fd72ac2f2148c6c26354980e4579001",
        "queryShowMetadataV2": "b475447846f37cc426add800b995a7859c169c53c72b62de6338c0c40a5dacea",
        "queryPodcastEpisodes": "3539d746cf882f3909660de40b4ef472b3f5893a0761d617c282541de5d412c5",
        "searchPodcasts": "0195d9f61b43606d490bca64c3456e3593528cea6cc05c7e822c7c42beed0f4e"
    ]
}

private extension URL {
    func addingQueryItems(_ queryItems: [URLQueryItem]) -> URL {
        var components = URLComponents(url: self, resolvingAgainstBaseURL: false)!
        components.queryItems = (components.queryItems ?? []) + queryItems
        return components.url!
    }
}

