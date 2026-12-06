import Foundation

@MainActor
final class LyricsService {
    private let api: SpotifyAPIClient

    init(api: SpotifyAPIClient) {
        self.api = api
    }

    func lyrics(for track: MediaItem) async -> [LyricsLine] {
        if let spotify = try? await spotifyLyrics(trackID: track.spotifyID), !spotify.isEmpty {
            return spotify
        }
        if let lrclib = try? await lrclibLyrics(for: track), !lrclib.isEmpty {
            return lrclib
        }
        if let netease = try? await neteaseLyrics(for: track), !netease.isEmpty {
            return netease
        }
        return []
    }

    private func spotifyLyrics(trackID: String) async throws -> [LyricsLine] {
        struct Response: Decodable {
            struct Lyrics: Decodable {
                struct Line: Decodable {
                    let startTimeMs: String
                    let words: String
                }
                let syncType: String
                let lines: [Line]
            }
            let lyrics: Lyrics
        }
        let data = try await api.lyrics(trackID: trackID)
        let response = try JSONDecoder().decode(Response.self, from: data)
        guard ["LINE_SYNCED", "SYLLABLE_SYNCED"].contains(response.lyrics.syncType) else { return [] }
        return response.lyrics.lines.compactMap {
            guard let milliseconds = Double($0.startTimeMs) else { return nil }
            let text = $0.words.trimmingCharacters(in: .whitespacesAndNewlines)
            return LyricsLine(time: milliseconds / 1_000, text: text == "♪" ? "" : text)
        }
    }

    private func lrclibLyrics(for track: MediaItem) async throws -> [LyricsLine] {
        var components = URLComponents(string: "https://lrclib.net/api/get")!
        components.queryItems = [
            URLQueryItem(name: "track_name", value: track.name),
            URLQueryItem(name: "artist_name", value: track.artists.first?.name ?? track.subtitle),
            URLQueryItem(name: "album_name", value: nil),
            URLQueryItem(name: "duration", value: track.durationMilliseconds.map { String($0 / 1_000) })
        ].filter { $0.value != nil }
        var request = URLRequest(url: components.url!)
        request.setValue("MySpotify-iOS/0.1", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { return [] }
        struct Reply: Decodable { let syncedLyrics: String? }
        return parseLRC(try JSONDecoder().decode(Reply.self, from: data).syncedLyrics ?? "")
    }

    private func neteaseLyrics(for track: MediaItem) async throws -> [LyricsLine] {
        var search = URLComponents(string: "https://music.163.com/api/search/get")!
        search.queryItems = [
            URLQueryItem(name: "s", value: "\(track.name) \(track.artists.first?.name ?? track.subtitle)"),
            URLQueryItem(name: "type", value: "1"),
            URLQueryItem(name: "limit", value: "5"),
            URLQueryItem(name: "offset", value: "0")
        ]
        var request = URLRequest(url: search.url!)
        request.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { return [] }
        let root = try JSONDecoder().decode(JSONValue.self, from: data)
        guard let songID = root.firstInt(at: [["result", "songs", "0", "id"]])
            ?? root["result"]?["songs"]?.arrayValue?.first?["id"]?.intValue
        else { return [] }

        var lyricURL = URLComponents(string: "https://music.163.com/api/song/lyric")!
        lyricURL.queryItems = [
            URLQueryItem(name: "id", value: String(songID)),
            URLQueryItem(name: "lv", value: "1"),
            URLQueryItem(name: "kv", value: "1"),
            URLQueryItem(name: "tv", value: "-1")
        ]
        let (lyricData, lyricResponse) = try await URLSession.shared.data(from: lyricURL.url!)
        guard (lyricResponse as? HTTPURLResponse)?.statusCode == 200 else { return [] }
        let lyricRoot = try JSONDecoder().decode(JSONValue.self, from: lyricData)
        return parseLRC(lyricRoot["lrc"]?["lyric"]?.stringValue ?? "")
    }

    func parseLRC(_ text: String) -> [LyricsLine] {
        let pattern = #"\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\](.*)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return text.components(separatedBy: .newlines).compactMap { rawLine in
            let range = NSRange(rawLine.startIndex..., in: rawLine)
            guard let match = regex.firstMatch(in: rawLine, range: range), match.numberOfRanges == 5 else { return nil }
            func value(_ index: Int) -> String {
                guard let range = Range(match.range(at: index), in: rawLine) else { return "" }
                return String(rawLine[range])
            }
            let minutes = Double(value(1)) ?? 0
            let seconds = Double(value(2)) ?? 0
            let fractionText = value(3)
            let fraction = fractionText.isEmpty ? 0 : (Double(fractionText) ?? 0) / pow(10, Double(fractionText.count))
            return LyricsLine(time: minutes * 60 + seconds + fraction, text: value(4).trimmingCharacters(in: .whitespaces))
        }.sorted { $0.time < $1.time }
    }
}

