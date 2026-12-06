import Foundation

struct SpotifyMedia {
    struct HLS {
        let entry: String
        let playlists: [String: String]
        let base: URL
        let contentID: String?
        let license: URL?
    }

    let source: Source
    let bitrate: Int?
    let videoAvailable: Bool

    enum Source {
        case file(URL)
        case hls(HLS)
    }
}

extension SpotifyAPIClient {
    func resolveMedia(_ item: MediaItem, video: Bool, highQuality: Bool) async throws -> SpotifyMedia {
        let origin = URL(string: "https://spclient.wg.spotify.com")!
        let audio = "file_ids_mp4_cbcs"
        let videos = "manifest_ids_video"
        let external = "file_urls_external"
        var formats = [audio, videos]
        if item.kind == .episode { formats.append(external) }
        var components = URLComponents(url: origin.appending(path: "/track-playback/v1/media/\(item.uri)"), resolvingAgainstBaseURL: false)!
        components.queryItems = formats.map { URLQueryItem(name: "manifestFileFormat", value: $0) }
        let reply = try JSONDecoder().decode(MediaReply.self, from: await mediaData(components.url!))
        guard let entry = reply.media[item.uri] ?? reply.media.values.first(where: { $0.item.track_type != "VIDEO" }) else {
            throw MediaFailure.unavailable
        }

        let videoEntry = entry.item.track_type == "MIXED" ? entry : entry.video_version_uri.flatMap { reply.media[$0] }
        let videoID = videoEntry?.item.manifest[videos]?.first?.file_id
        if video {
            guard let videoID else { throw MediaFailure.noVideo }
            return try await resolveVideo(videoID, origin: origin)
        }
        let files = (entry.item.manifest[audio] ?? []).filter { file in
            guard let id = file.file_id, !id.isEmpty else { return false }
            return (file.track_type == nil || file.track_type == "" || file.track_type == "AUDIO")
                && id.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) || (65...70).contains($0) }
        }
        let ordered = files.sorted { ($0.bitrate?.value ?? 0) < ($1.bitrate?.value ?? 0) }
        if let file = highQuality ? ordered.last : ordered.first, let id = file.file_id {
            let url = origin.appending(path: "/sneaktables/v2/hls/1/\(id)/audio.m3u8")
            let raw = try await mediaData(url, accept: "application/x-mpegURL")
            guard let manifest = String(data: raw, encoding: .utf8), manifest.hasPrefix("#EXTM3U") else { throw MediaFailure.invalidManifest }
            let assetID = id.lowercased()
            let playlist = manifest.split(whereSeparator: \.isNewline).map { line in
                line.hasPrefix("#EXT-X-KEY:") ? Self.fairPlayTag(assetID) : String(line)
            }.joined(separator: "\n") + "\n"
            return SpotifyMedia(
                source: .hls(.init(entry: "audio.m3u8", playlists: ["audio.m3u8": playlist], base: url, contentID: assetID,
                                   license: URL(string: "https://spclient.wg.spotify.com/fairplay-license/v1/audio/license?assetId=hex")!)),
                bitrate: file.bitrate?.value, videoAvailable: videoID != nil
            )
        }
        if item.kind == .episode, let url = entry.item.manifest[external]?.compactMap(\.file_url).first(where: { $0.scheme == "https" }) {
            return SpotifyMedia(source: .file(url), bitrate: nil, videoAvailable: videoID != nil)
        }
        if item.kind == .episode, let videoID {
            let resolved = try await resolveVideo(videoID, origin: origin)
            if case .hls(let hls) = resolved.source, hls.license == nil, hls.playlists["sound.m3u8"] != nil {
                return SpotifyMedia(source: .hls(.init(entry: "sound.m3u8", playlists: hls.playlists,
                                                       base: hls.base, contentID: nil, license: nil)),
                                    bitrate: nil, videoAvailable: true)
            }
        }
        throw MediaFailure.unavailable
    }

    private func resolveVideo(_ id: String, origin: URL) async throws -> SpotifyMedia {
        guard let gid = Self.videoGID(id) else { throw MediaFailure.invalidManifest }
        let url = origin.appending(path: "/manifests/v9/json/sources/\(gid)/options/supports_drm")
        let raw = try await mediaData(url)
        let manifest = try JSONDecoder().decode(VideoManifest.self, from: raw)
        return try Self.videoPlaylist(manifest, origin: origin)
    }

    static func videoGID(_ input: String) -> String? {
        let id = input.split(separator: ":").last.map(String.init) ?? input
        if id.count == 32, id.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) {
            return id.lowercased()
        }
        let alphabet = Array("0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ".utf8)
        guard id.utf8.count == 22 else { return nil }
        var bytes = [Int](repeating: 0, count: 16)
        for digit in id.utf8 {
            guard var carry = alphabet.firstIndex(of: digit) else { return nil }
            for index in bytes.indices.reversed() {
                carry += bytes[index] * 62
                bytes[index] = carry & 255
                carry >>= 8
            }
            guard carry == 0 else { return nil }
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    private static func fairPlayTag(_ id: String) -> String {
        "#EXT-X-KEY:METHOD=SAMPLE-AES,URI=\"skd://\(id)\",KEYFORMATVERSIONS=\"1\",KEYFORMAT=\"com.apple.streamingkeydelivery\""
    }

    private static func videoPlaylist(_ manifest: VideoManifest, origin: URL) throws -> SpotifyMedia {
        guard let content = manifest.contents.first, let base = manifest.base_urls.first, base.scheme == "https",
              content.end_time_millis > content.start_time_millis, content.start_time_millis >= 0,
              (1...120).contains(content.segment_length) else { throw MediaFailure.invalidManifest }
        let encryption = content.encryption_infos ?? []
        let fairPlay = encryption.firstIndex { $0.key_system == "fairplay" }
        if !encryption.isEmpty && fairPlay == nil { throw MediaFailure.unavailable }
        let tracks = content.profiles.filter { profile in
            guard profile.file_type == (fairPlay == nil ? "mp4" : "ts") else { return false }
            let indices = profile.encryption_indices ?? []
            return fairPlay.map { indices.contains($0) } ?? indices.isEmpty
        }
        let pictures = tracks.filter { !($0.video_codec ?? "").isEmpty }.sorted { ($0.video_bitrate ?? 0) < ($1.video_bitrate ?? 0) }
        guard !pictures.isEmpty, let sound = tracks.filter({ !($0.audio_codec ?? "").isEmpty && ($0.video_codec ?? "").isEmpty })
            .max(by: { ($0.audio_bitrate ?? 0) < ($1.audio_bitrate ?? 0) }) else { throw MediaFailure.unavailable }

        let duration = Double(content.end_time_millis - content.start_time_millis) / 1_000
        guard duration <= 24 * 60 * 60 else { throw MediaFailure.invalidManifest }
        let assetID = fairPlay.map { _ in content.encoding_id.lowercased() }
        var license: URL?
        if let fairPlay {
            let endpoint = encryption[fairPlay].license_server_endpoint
            guard endpoint.hasPrefix("/fairplay-license/"),
                  let target = URL(string: endpoint, relativeTo: origin)?.absoluteURL,
                  var components = URLComponents(url: target, resolvingAgainstBaseURL: false)
            else { throw MediaFailure.invalidManifest }
            components.queryItems = (components.queryItems ?? []) + [URLQueryItem(name: "assetId", value: "hex")]
            license = components.url
            guard license != nil else { throw MediaFailure.invalidManifest }
        }
        func playlist(_ profile: VideoManifest.Profile) throws -> String {
            func fill(_ template: String, seconds: Int? = nil) throws -> URL {
                var route = template.replacingOccurrences(of: "{{profile_id}}", with: String(profile.id))
                    .replacingOccurrences(of: "{{file_type}}", with: profile.file_type)
                if let seconds { route = route.replacingOccurrences(of: "{{segment_timestamp}}", with: String(seconds)) }
                guard let url = URL(string: base.absoluteString + route), url.scheme == "https", url.host == base.host else {
                    throw MediaFailure.invalidManifest
                }
                return url
            }
            var lines = ["#EXTM3U", "#EXT-X-VERSION:6", "#EXT-X-TARGETDURATION:\(content.segment_length)",
                         "#EXT-X-PLAYLIST-TYPE:VOD", "#EXT-X-MEDIA-SEQUENCE:0"]
            if let assetID { lines.append(fairPlayTag(assetID)) }
            if profile.file_type != "ts" {
                guard let initialization = manifest.initialization_template else { throw MediaFailure.invalidManifest }
                lines.append("#EXT-X-MAP:URI=\"\(try fill(initialization).absoluteString)\"")
            }
            for seconds in stride(from: 0, to: Int(ceil(duration)), by: content.segment_length) {
                let length = min(Double(content.segment_length), duration - Double(seconds))
                lines.append("#EXTINF:" + String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), length) + ",")
                lines.append(try fill(manifest.segment_template, seconds: seconds).absoluteString)
            }
            return (lines + ["#EXT-X-ENDLIST", ""]).joined(separator: "\n")
        }
        var master = ["#EXTM3U", "#EXT-X-VERSION:6", "#EXT-X-INDEPENDENT-SEGMENTS",
                      "#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"audio\",NAME=\"audio\",DEFAULT=YES,AUTOSELECT=YES,URI=\"sound.m3u8\""]
        var playlists = ["sound.m3u8": try playlist(sound)]
        for profile in pictures {
            let name = "video-\(profile.id).m3u8"
            let rate = max(1, (profile.max_bitrate ?? profile.video_bitrate ?? 0) + (sound.max_bitrate ?? sound.audio_bitrate ?? 0))
            let codecs = [profile.video_codec, sound.audio_codec].compactMap { $0 }.joined(separator: ",")
            var stream = "#EXT-X-STREAM-INF:BANDWIDTH=\(rate),CODECS=\"\(codecs)\",AUDIO=\"audio\""
            if let width = profile.video_width, let height = profile.video_height, width > 0 && height > 0 {
                stream += ",RESOLUTION=\(width)x\(height)"
            }
            master += [stream, name]
            playlists[name] = try playlist(profile)
        }
        playlists["master.m3u8"] = (master + [""]).joined(separator: "\n")
        return SpotifyMedia(source: .hls(.init(entry: "master.m3u8", playlists: playlists, base: base,
                                               contentID: assetID, license: license)), bitrate: nil, videoAvailable: true)
    }
}

enum MediaFailure: LocalizedError {
    case unavailable, noVideo, invalidManifest, invalidCertificate
    var errorDescription: String? {
        switch self {
        case .unavailable: AppLanguage.text("Spotify 没有为此曲目返回系统支持的媒体。")
        case .noVideo: AppLanguage.text("此曲目没有可播放的视频版本。")
        case .invalidManifest: AppLanguage.text("Spotify 媒体清单无法解析。")
        case .invalidCertificate: AppLanguage.text("FairPlay 服务没有返回有效的授权数据。")
        }
    }
}

private struct MediaReply: Decodable {
    struct Entry: Decodable {
        struct Item: Decodable {
            let track_type: String?
            let manifest: [String: [File]]
        }
        let item: Item
        let video_version_uri: String?
    }
    struct File: Decodable {
        let file_id: String?
        let bitrate: FlexibleInt?
        let track_type: String?
        let file_url: URL?
    }
    let media: [String: Entry]
}

private struct FlexibleInt: Decodable {
    let value: Int?
    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        self.value = (try? value.decode(Int.self)) ?? (try? value.decode(String.self)).flatMap(Int.init)
    }
}

private struct VideoManifest: Decodable {
    struct Content: Decodable {
        let encoding_id: String
        let segment_length: Int
        let start_time_millis: Int
        let end_time_millis: Int
        let profiles: [Profile]
        let encryption_infos: [Encryption]?
    }
    struct Profile: Decodable {
        let id: Int
        let file_type: String
        let audio_codec: String?
        let video_codec: String?
        let audio_bitrate: Int?
        let video_bitrate: Int?
        let max_bitrate: Int?
        let video_width: Int?
        let video_height: Int?
        let encryption_indices: [Int]?
    }
    struct Encryption: Decodable {
        let key_system: String
        let license_server_endpoint: String
    }
    let contents: [Content]
    let initialization_template: String?
    let segment_template: String
    let base_urls: [URL]
}
