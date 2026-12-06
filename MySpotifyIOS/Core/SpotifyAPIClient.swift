import Foundation

@MainActor
final class SpotifyAPIClient {
    enum APIError: LocalizedError {
        case signedOut
        case missingOperation(String)
        case invalidResponse
        case status(Int, String)
        case graphql(String)
        case rateLimited(String?)

        var errorDescription: String? {
            switch self {
            case .signedOut: AppLanguage.text("请先登录 Spotify")
            case .missingOperation(let operation): AppLanguage.format("缺少 Spotify 查询：%@", operation)
            case .invalidResponse: AppLanguage.text("Spotify 返回了无法识别的数据")
            case .status(let code, let message): AppLanguage.format("Spotify 请求失败（%lld）：%@", Int64(code), message)
            case .graphql(let message): message
            case .rateLimited: AppLanguage.text("Spotify 播放请求过多，已暂时限流。")
            }
        }
    }

    private let session: SpotifySession
    var renewMediaSession: ((String) async -> Bool)?
    private var fairPlayCertificate: Data?
    private var urlSession: URLSession { NetworkSettings.session }
    private let pathfinderURL = URL(string: "https://api-partner.spotify.com/pathfinder/v2/query")!
    private let spclientURL = URL(string: "https://spclient.wg.spotify.com")!
    private let webAPIURL = URL(string: "https://api.spotify.com/v1")!
    private var refreshedHashes = UserDefaults.standard.dictionary(forKey: "spotifyOperationHashes") as? [String: String] ?? [:]
    private var lastHashRefresh = Date.distantPast
    private var hashRefresh: Task<[String: String], Error>?

    init(session: SpotifySession) {
        self.session = session
    }

    func mediaData(_ url: URL, accept: String = "application/json", challenge: Data? = nil) async throws -> Data {
        guard url.scheme == "https", url.host == "spclient.wg.spotify.com" else { throw MediaFailure.invalidManifest }
        if !session.isSignedIn {
            if !session.isAnonymous { _ = await renewMediaSession?(session.accessToken) }
            guard session.isSignedIn else {
                session.requireLogin()
                throw APIError.signedOut
            }
        }
        for attempt in 0...1 {
            let token = session.accessToken
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
            request.setValue("https://open.spotify.com/", forHTTPHeaderField: "Referer")
            request.setValue(accept, forHTTPHeaderField: "Accept")
            request.setValue("WebPlayer", forHTTPHeaderField: "app-platform")
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            if !session.clientToken.isEmpty { request.setValue(session.clientToken, forHTTPHeaderField: "client-token") }
            if let challenge {
                request.httpMethod = "POST"
                request.httpBody = challenge
                request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            }
            let (data, response) = try await urlSession.data(for: request)
            guard let response = response as? HTTPURLResponse else { throw APIError.invalidResponse }
            if response.statusCode == 200 { return data }
            if response.statusCode == 401, attempt == 0, await renewMediaSession?(token) == true { continue }
            if response.statusCode == 429 { throw APIError.rateLimited(response.value(forHTTPHeaderField: "Retry-After")) }
            throw APIError.status(response.statusCode, HTTPURLResponse.localizedString(forStatusCode: response.statusCode))
        }
        throw APIError.signedOut
    }

    func applicationCertificate() async throws -> Data {
        if let fairPlayCertificate { return fairPlayCertificate }
        let data = try await mediaData(URL(string: "https://spclient.wg.spotify.com/fairplay-license/v1/application-certificate")!,
                                       accept: "application/octet-stream")
        guard !data.isEmpty else { throw MediaFailure.invalidCertificate }
        fairPlayCertificate = data
        return data
    }

    func connectRequest(_ path: String, method: String, body: [String: Any], connection: String? = nil) async throws -> Data {
        guard session.isSignedIn else { throw APIError.signedOut }
        let token = session.accessToken
        var request = URLRequest(url: spclientURL.appending(path: path), timeoutInterval: 12)
        request.httpMethod = method
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(session.clientToken, forHTTPHeaderField: "client-token")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://open.spotify.com", forHTTPHeaderField: "Origin")
        request.setValue("https://open.spotify.com/", forHTTPHeaderField: "Referer")
        request.setValue("WebPlayer", forHTTPHeaderField: "app-platform")
        if let connection { request.setValue(connection, forHTTPHeaderField: "X-Spotify-Connection-Id") }
        let (data, response) = try await urlSession.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw APIError.invalidResponse }
        if response.statusCode == 401 { _ = await renewMediaSession?(token) }
        guard (200..<300).contains(response.statusCode) else {
            let message = String(data: data.prefix(300), encoding: .utf8) ?? "Connect"
            throw APIError.status(response.statusCode, message)
        }
        return data
    }

    func home(facet: String = "") async throws -> [ContentSection] {
        let data = try await query("home", variables: [
            "timeZone": TimeZone.current.identifier,
            "sp_t": "",
            "facet": facet,
            "sectionItemsLimit": 20,
            "homeEndUserIntegration": "INTEGRATION_WEB_PLAYER"
        ])
        return SpotifyJSONMapper.sections(from: data, fallbackTitle: AppLanguage.text("为你推荐"))
    }

    func browse() async throws -> [ContentSection] {
        let data = try await query("browseAll", variables: [
            "pagePagination": ["offset": 0, "limit": 10],
            "sectionPagination": ["offset": 0, "limit": 99],
            "browseEndUserIntegration": "INTEGRATION_WEB_PLAYER"
        ])
        return SpotifyJSONMapper.sections(from: data, fallbackTitle: AppLanguage.text("浏览全部"))
    }

    func category(uri: String, limit: Int = 50) async throws -> [ContentSection] {
        let data = try await query("browsePage", variables: [
            "uri": uri,
            "pagePagination": ["offset": 0, "limit": 10],
            "sectionPagination": ["offset": 0, "limit": limit],
            "browseEndUserIntegration": "INTEGRATION_WEB_PLAYER"
        ])
        return SpotifyJSONMapper.sections(from: data, fallbackTitle: AppLanguage.text("分类"))
    }

    func homeSection(uri: String) async throws -> [MediaItem] {
        var offset = 0
        var items: [MediaItem] = []
        while offset < 100 {
            let data = try await query("homeSection", variables: [
                "uri": uri, "timeZone": TimeZone.current.identifier, "sp_t": "",
                "sectionItemsOffset": offset, "sectionItemsLimit": 20,
                "homeEndUserIntegration": "INTEGRATION_WEB_PLAYER",
                "includeHomeChapterVideoCards": false, "includeEpisodeContentRatingsV2": false
            ])
            guard let page = data["homeSections"]?["sections"]?.arrayValue?.first?["sectionItems"] else { break }
            items += SpotifyJSONMapper.sections(from: data, fallbackTitle: "").flatMap(\.items)
            guard let next = page["pagingInfo"]?["nextOffset"]?.intValue, next > offset else { break }
            offset = next
        }
        return SpotifyJSONMapper.unique(items)
    }

    func dailyMix() async throws -> MediaItem? {
        let homeSections = try await home()
        let homeItems = homeSections.flatMap(\.items)
        func isDailyMix(_ item: MediaItem) -> Bool {
            item.uri.hasPrefix("spotify:playlist:37i9dQZF1E3")
        }
        if let mix = homeItems.first(where: isDailyMix) { return mix }

        let sections = try await category(uri: "spotify:page:0JQ5DAt0tbjZptfcdMSKl3")
        return sections.flatMap(\.items).first(where: isDailyMix)
            ?? homeSections.first { $0.id == "spotify:section:0JQ5DAUnp4wcj0bCb3wh3S" }?.items.first { $0.kind == .playlist }
    }

    func recommendations(for uri: String) async throws -> [MediaItem] {
        let data = try await query("internalLinkRecommenderTrack", variables: ["uri": uri, "limit": 20])
        return SpotifyJSONMapper.mediaItems(from: data).filter { $0.kind == .track && $0.isPlayable && $0.uri != uri }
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
        let operations: [(String, String, String, SpotifyItemKind)] = [
            ("searchTracks", "歌曲", "tracksV2", .track),
            ("searchArtists", "艺人", "artists", .artist),
            ("searchAlbums", "专辑", "albumsV2", .album),
            ("searchPlaylists", "歌单", "playlists", .playlist),
            ("searchPodcasts", "播客", "podcasts", .show)
        ]
        var sections: [ContentSection] = []
        var failed: [Error] = []
        for (operation, title, key, kind) in operations {
            try Task.checkCancellation()
            do {
                let data = try await query(operation, variables: variables)
                let root = data["searchV2"]?[key]
                let items = SpotifyJSONMapper.mediaItems(from: root ?? data).filter { $0.kind == kind }
                if !items.isEmpty {
                    sections.append(ContentSection(id: operation, title: AppLanguage.text(title), items: items, totalCount: items.count))
                }
            } catch {
                failed.append(error)
            }
        }
        if failed.count == operations.count { throw failed[0] }
        return sections
    }

    func library() async throws -> [ContentSection] {
        var all: [MediaItem] = []
        var offset = 0
        while true {
            let data = try await query("libraryV3", variables: [
                "filters": [], "order": NSNull(), "textFilter": "", "features": ["LIKED_SONGS"],
                "limit": 50, "offset": offset, "flatten": true, "expandedFolders": [],
                "folderUri": NSNull(), "includeFoldersWhenFlattening": false
            ])
            guard let page = data["me"]?["libraryV3"],
                  let rows = page["items"]?.arrayValue else { throw APIError.invalidResponse }
            all += rows.compactMap { row in
                row["item"]?["data"].flatMap(SpotifyJSONMapper.mediaItem)
            }
            offset += rows.count
            if rows.isEmpty || offset >= (page["totalCount"]?.intValue ?? offset) { break }
        }
        all = SpotifyJSONMapper.unique(all)
        let playlists = all.filter { [.playlist, .album, .show].contains($0.kind) }
        let artists = all.filter { $0.kind == .artist }
        let liked = MediaItem(uri: "spotify:collection:tracks", name: AppLanguage.text("已点赞的歌曲"), kind: .playlist)
        return [
            ContentSection(id: "library-lists", title: AppLanguage.text("歌单、专辑和播客"), items: [liked] + playlists.filter { $0.uri != liked.uri }, totalCount: playlists.count + 1),
            ContentSection(id: "library-artists", title: AppLanguage.text("关注的艺人"), items: artists, totalCount: artists.count)
        ].filter { !$0.items.isEmpty }
    }

    func likedSongs() async throws -> [MediaItem] {
        var output: [MediaItem] = []
        var offset = 0
        while true {
            let data = try await query("fetchLibraryTracks", variables: ["offset": offset, "limit": 50])
            guard let page = data["me"]?["library"]?["tracks"]?["items"]?.arrayValue else { throw APIError.invalidResponse }
            output += page.flatMap { SpotifyJSONMapper.mediaItems(from: $0) }.filter { $0.kind == .track }
            if page.count < 50 { break }
            offset += page.count
        }
        return SpotifyJSONMapper.unique(output)
    }

    func detail(for item: MediaItem) async throws -> [ContentSection] {
        if [.playlist, .album, .show].contains(item.kind), item.uri != "spotify:collection:tracks" {
            let tracks = try await collectionItems(item)
            return [ContentSection(id: item.uri, title: item.name, items: tracks, totalCount: tracks.count)]
        }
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
        if item.kind == .artist, let artist = data["artistUnion"] {
            let discography = artist["discography"]
            let groups: [(String, String, JSONValue?, SpotifyItemKind)] = [
                ("top", "热门歌曲", discography?["topTracks"], .track),
                ("popular", "热门发行", discography?["popularReleasesAlbums"], .album),
                ("albums", "专辑", discography?["albums"], .album),
                ("singles", "单曲与 EP", discography?["singles"], .album),
                ("compilations", "合辑", discography?["compilations"], .album),
                ("related", "相似艺人", artist["relatedContent"]?["relatedArtists"], .artist)
            ]
            return groups.compactMap { id, title, value, kind in
                guard let value else { return nil }
                let items = SpotifyJSONMapper.mediaItems(from: value).filter { $0.kind == kind }
                return items.isEmpty ? nil : ContentSection(id: id, title: AppLanguage.text(title), items: items, totalCount: items.count)
            }
        }
        if item.kind == .track {
            let results = (try? await recommendations(for: item.uri)) ?? []
            return results.isEmpty ? [] : [ContentSection(id: "similar", title: AppLanguage.text("相似歌曲"), items: results, totalCount: results.count)]
        }
        return SpotifyJSONMapper.sections(from: data, fallbackTitle: item.name)
    }

    private func collectionItems(_ collection: MediaItem) async throws -> [MediaItem] {
        var offset = 0
        var items: [MediaItem] = []
        while true {
            var variables: [String: Any] = ["uri": collection.uri, "offset": offset, "limit": 50]
            let container: JSONValue?
            switch collection.kind {
            case .album:
                variables["locale"] = ""
                let data = try await query("getAlbum", variables: variables)
                container = data["albumUnion"]?["tracksV2"]
            case .show:
                variables["includeEpisodeContentRatingsV2"] = false
                let data = try await query("queryPodcastEpisodes", variables: variables)
                container = data["podcastUnionV2"]?["episodesV2"]
            default:
                variables["enableWatchFeedEntrypoint"] = false
                let data = try await query("fetchPlaylist", variables: variables)
                container = data["playlistV2"]?["content"]
            }
            guard let rows = container?["items"]?.arrayValue else { throw APIError.invalidResponse }
            items += rows.compactMap { row -> MediaItem? in
                let entity: JSONValue?
                switch collection.kind {
                case .album: entity = row["track"]
                case .show: entity = row["entity"]?["data"]
                default: entity = row["itemV2"]?["data"]
                }
                guard let entity else { return nil }
                var item = SpotifyJSONMapper.mediaItem(from: entity)
                if item == nil, collection.kind == .show, let uri = row["entity"]?["_uri"]?.stringValue,
                   var values = entity.objectValue {
                    values["uri"] = .string(uri)
                    item = SpotifyJSONMapper.mediaItem(from: .object(values))
                }
                guard var item, item.kind == .track || item.kind == .episode else { return nil }
                item.uid = row["uid"]?.stringValue
                item.imageURL = item.imageURL ?? collection.imageURL
                if collection.kind == .album { item.albumURI = collection.uri }
                if item.subtitle.isEmpty { item.subtitle = collection.subtitle }
                return item
            }
            offset += rows.count
            if rows.isEmpty || offset >= (container?["totalCount"]?.intValue ?? offset) { break }
        }
        return items
    }

    func credits(for uri: String) async throws -> [TrackCredit] {
        var credits: [TrackCredit] = []
        var seen = Set<String>()
        for offset in stride(from: 0, to: 1_000, by: 100) {
            let data = try await query("queryTrackCreditsGroupedModal", variables: [
                "trackUri": uri, "contributorsLimit": 100, "contributorsOffset": offset
            ])
            let page = data["trackUnion"]?["creditsTrait"]?["contributors"]?["items"]?.arrayValue ?? []
            for row in page {
                guard let name = row["name"]?.stringValue else { continue }
                let credit = TrackCredit(
                    name: name, role: row["role"]?.stringValue ?? "",
                    group: row["roleGroup"]?["name"]?.stringValue ?? AppLanguage.text("制作人员"),
                    artistURI: row["uri"]?.stringValue
                )
                if seen.insert(credit.id).inserted { credits.append(credit) }
            }
            if page.count < 100 { break }
        }
        return credits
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
        return [ContentSection(id: "profile-\(username)", title: AppLanguage.text("公开内容"), items: items, totalCount: items.count)]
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
        return [ContentSection(id: "recently-played", title: AppLanguage.text("Spotify 最近播放"), items: items, totalCount: items.count)]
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

    func move(uid: String, in playlistURI: String, after predecessor: String?) async throws {
        let position: [String: Any] = [
            "moveType": predecessor == nil ? "TOP_OF_PLAYLIST" : "AFTER_UID",
            "fromUid": predecessor as Any? ?? NSNull()
        ]
        _ = try await query("moveItemsInPlaylist", variables: [
            "playlistUri": playlistURI, "uids": [uid], "newPosition": position
        ])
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

    func transcript(episodeID: String) async throws -> Data {
        try await request(
            url: spclientURL.appending(path: "transcript-read-along/v2/episode/\(episodeID)"),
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

    func castDeviceToken(clientID: String, deviceID: String) async throws -> String {
        for attempt in 0...1 {
            let previous = session.accessToken
            do {
                let data = try await connectRequest("device-auth/v1/refresh", method: "POST",
                                                    body: ["clientId": clientID, "deviceId": deviceID])
                struct Reply: Decodable { let accessToken: String }
                let reply = try JSONDecoder().decode(Reply.self, from: data)
                guard !reply.accessToken.isEmpty else { throw CastWakeError.denied }
                return reply.accessToken
            } catch APIError.status(401, _) where attempt == 0 && session.accessToken != previous {
                continue
            }
        }
        throw CastWakeError.denied
    }

    func startCastPlayback(on deviceID: String, local: CastWake.LocalPlayback) async throws {
        _ = try await request(
            url: webAPIURL.appending(path: "me/player/play")
                .addingQueryItems([URLQueryItem(name: "device_id", value: deviceID)]),
            method: "PUT", json: ["uris": local.uris, "position_ms": local.position],
            acceptedStatusCodes: [200, 202, 204]
        )
    }

    func transferToAuthorizedCast(_ deviceID: String, local: CastWake.LocalPlayback?) async throws -> Bool {
        guard (1...128).contains(deviceID.utf8.count),
              deviceID.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0)
                  || (97...122).contains($0) || $0 == 45 || $0 == 95 }) else { throw CastWakeError.denied }
        let source = (UserDefaults.standard.string(forKey: "connectReceiverID") ?? "") + "-observer"
        guard source != "-observer" else { return false }
        do {
            if let local {
                let context: [String: Any] = ["uri": "", "url": "", "metadata": [:],
                                              "pages": [["tracks": local.uris.map { ["uri": $0] }]]]
                let command: [String: Any] = [
                    "endpoint": "play", "context": context, "play_origin": [:],
                    "options": ["license": "on-demand", "skip_to": ["track_index": 0], "seek_to": local.position]
                ]
                _ = try await connectRequest("connect-state/v1/player/command/from/\(source)/to/\(deviceID)",
                                             method: "POST", body: ["command": command])
            } else {
                _ = try await connectRequest("connect-state/v1/connect/transfer/from/\(source)/to/\(deviceID)",
                                             method: "POST", body: ["transfer_options": ["restore_paused": "restore"]])
            }
            return true
        } catch APIError.status(let status, _) where [403, 404, 409].contains(status) {
            return false
        }
    }

    enum RemoteCommand {
        case play, pause, next, previous, seek(Int), volume(Int), shuffle(Bool), repeatMode(String)
    }

    func currentPlayback() async throws -> RemotePlayback? {
        let data = try await request(
            url: webAPIURL.appending(path: "me/player"), method: "GET", acceptedStatusCodes: [200, 204]
        )
        return data.isEmpty ? nil : try JSONDecoder().decode(RemotePlayback.self, from: data)
    }

    func remoteControl(_ command: RemoteCommand, deviceID: String) async throws {
        var parameters = [URLQueryItem(name: "device_id", value: deviceID)]
        let endpoint: String
        let method: String
        switch command {
        case .play: (endpoint, method) = ("play", "PUT")
        case .pause: (endpoint, method) = ("pause", "PUT")
        case .next: (endpoint, method) = ("next", "POST")
        case .previous: (endpoint, method) = ("previous", "POST")
        case .seek(let milliseconds):
            (endpoint, method) = ("seek", "PUT")
            parameters.append(URLQueryItem(name: "position_ms", value: String(milliseconds)))
        case .volume(let percent):
            (endpoint, method) = ("volume", "PUT")
            parameters.append(URLQueryItem(name: "volume_percent", value: String(percent)))
        case .shuffle(let enabled):
            (endpoint, method) = ("shuffle", "PUT")
            parameters.append(URLQueryItem(name: "state", value: String(enabled)))
        case .repeatMode(let mode):
            (endpoint, method) = ("repeat", "PUT")
            parameters.append(URLQueryItem(name: "state", value: mode))
        }
        _ = try await request(
            url: webAPIURL.appending(path: "me/player/\(endpoint)").addingQueryItems(parameters),
            method: method, acceptedStatusCodes: [200, 202, 204]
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
        guard let defaultHash = Self.operationHashes[operation] else { throw APIError.missingOperation(operation) }
        let hash = refreshedHashes[operation] ?? defaultHash
        do {
            return try await executeQuery(operation, hash: hash, variables: variables)
        } catch {
            if Task.isCancelled { throw error }
            let stale: Bool
            switch error {
            case APIError.status(412, _): stale = true
            case APIError.graphql(let message):
                stale = message.localizedCaseInsensitiveContains("PersistedQueryNotFound")
                    || message.localizedCaseInsensitiveContains("Invalid query hash")
            default: stale = false
            }
            guard stale, let updated = await refreshHash(operation, replacing: hash), updated != hash else { throw error }
            return try await executeQuery(operation, hash: updated, variables: variables)
        }
    }

    private func executeQuery(_ operation: String, hash: String, variables: [String: Any]) async throws -> JSONValue {
        let payload: [String: Any] = [
            "variables": variables,
            "operationName": operation,
            "extensions": ["persistedQuery": ["version": 1, "sha256Hash": hash]]
        ]
        let raw = try await request(url: pathfinderURL, method: "POST", json: payload)
        let envelope = try JSONDecoder().decode(GraphQLEnvelope.self, from: raw)
        if let message = envelope.errors?.first?.message,
           envelope.data?.objectValue?.values.contains(where: { value in
               if case .null = value { return false }
               return true
           }) != true {
            throw APIError.graphql("\(operation)：\(message)")
        }
        guard let data = envelope.data else { throw APIError.invalidResponse }
        return data
    }

    private func refreshHash(_ operation: String, replacing old: String) async -> String? {
        if let current = refreshedHashes[operation], current != old { return current }
        let refresh: Task<[String: String], Error>
        if let existing = hashRefresh {
            refresh = existing
        } else {
            guard Date().timeIntervalSince(lastHashRefresh) >= 600 else { return nil }
            lastHashRefresh = Date()
            refresh = Task { try await fetchOperationHashes() }
            hashRefresh = refresh
        }
        if let found = try? await refresh.value {
            refreshedHashes.merge(found) { _, new in new }
            UserDefaults.standard.set(refreshedHashes, forKey: "spotifyOperationHashes")
        }
        hashRefresh = nil
        return refreshedHashes[operation]
    }

    private func fetchOperationHashes() async throws -> [String: String] {
        let pageURL = URL(string: "https://open.spotify.com/")!
        func text(at url: URL) async throws -> String {
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
            request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
            let (data, response) = try await urlSession.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let text = String(data: data, encoding: .utf8) else { throw APIError.invalidResponse }
            return text
        }
        func matches(_ pattern: String, in string: String) -> [[String]] {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
            let range = NSRange(string.startIndex..., in: string)
            return regex.matches(in: string, range: range).map { match in
                (1..<match.numberOfRanges).map {
                    Range(match.range(at: $0), in: string).map { String(string[$0]) } ?? ""
                }
            }
        }
        let html = try await text(at: pageURL)
        let entries = matches(#"<script[^>]+src="([^"]+\.js)""#, in: html)
        guard let path = entries.last(where: { $0[0].contains("/web-player.") })?.first,
              let mainURL = URL(string: path, relativeTo: pageURL)?.absoluteURL,
              mainURL.scheme == "https", let host = mainURL.host,
              host == "open.spotify.com" || host == "spotifycdn.com" || host.hasSuffix(".spotifycdn.com") else {
            throw APIError.invalidResponse
        }
        let javascript = try await text(at: mainURL)
        var output: [String: String] = [:]
        func collect(from string: String) {
            for fields in matches(#""(\w+)","(?:query|mutation)","([0-9a-f]{64})""#, in: string)
                where Self.operationHashes[fields[0]] != nil {
                output[fields[0]] = fields[1]
            }
        }
        collect(from: javascript)
        let pattern = #"\.u=\w+=>""\+\(\(\{([^}]*)\}\)\[\w+\]\|\|\w+\)\+"\."\+\(\{([^}]*)\}\)\[\w+\]\+"\.js""#
        if let map = matches(pattern, in: javascript).first {
            let pair = #"(\d+):"([a-zA-Z0-9_.-]+)""#
            let names = Dictionary(matches(pair, in: map[0]).map { ($0[0], $0[1]) }, uniquingKeysWith: { _, new in new })
            let chunks = matches(pair, in: map[1])
            for chunk in chunks.prefix(24) {
                if output.count == Self.operationHashes.count { break }
                let name = names[chunk[0]] ?? chunk[0]
                let url = mainURL.deletingLastPathComponent().appending(path: "\(name).\(chunk[1]).js")
                if let script = try? await text(at: url) { collect(from: script) }
            }
        }
        return output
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
        let language = UserDefaults.standard.string(forKey: "interfaceLanguage")
        request.setValue(language.flatMap { $0 == "system" ? nil : $0 } ?? Locale.preferredLanguages.first ?? "zh-CN",
                         forHTTPHeaderField: "Accept-Language")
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

