import Foundation

@MainActor
final class LyricsService {
    private let api: SpotifyAPIClient

    init(api: SpotifyAPIClient) {
        self.api = api
    }

    func lyrics(for track: MediaItem) async -> [LyricsLine] {
        if track.kind == .episode {
            guard let raw = try? await api.transcript(episodeID: track.spotifyID) else { return [] }
            return (try? parseTranscript(raw)) ?? []
        }
        async let spotify = try? spotifyLyrics(trackID: track.spotifyID)
        async let netease = try? neteaseLyrics(for: track)
        let primary = await spotify ?? []
        let secondary = await netease ?? []
        if !primary.isEmpty, primary[0].isTimed { return merge(primary, with: secondary) }
        let fallback = (try? await lrclibLyrics(for: track)) ?? []
        if !fallback.isEmpty, fallback[0].isTimed { return merge(fallback, with: secondary) }
        if !secondary.isEmpty, secondary[0].isTimed { return secondary }
        return [primary, fallback, secondary].first { !$0.isEmpty } ?? []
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
        if response.lyrics.syncType == "UNSYNCED" {
            return plainLines(response.lyrics.lines.map(\.words).joined(separator: "\n"))
        }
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
        let (data, response) = try await NetworkSettings.session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { return [] }
        struct Reply: Decodable { let syncedLyrics: String?; let plainLyrics: String? }
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        let synced = parseLRC(reply.syncedLyrics ?? "")
        return synced.isEmpty ? plainLines(reply.plainLyrics ?? "") : synced
    }

    private func neteaseLyrics(for track: MediaItem) async throws -> [LyricsLine] {
        guard let duration = track.durationMilliseconds, duration > 0 else { return [] }
        var search = URLComponents(string: "https://music.163.com/api/cloudsearch/pc")!
        search.queryItems = [
            URLQueryItem(name: "s", value: "\(track.name) \(track.artists.first?.name ?? track.subtitle)"),
            URLQueryItem(name: "type", value: "1"),
            URLQueryItem(name: "limit", value: "10"),
            URLQueryItem(name: "offset", value: "0")
        ]
        var request = URLRequest(url: search.url!)
        request.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
        let (data, response) = try await NetworkSettings.session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { return [] }
        let root = try JSONDecoder().decode(JSONValue.self, from: data)
        let title = normalized(track.name)
        let candidates = (root["result"]?["songs"]?.arrayValue ?? []).compactMap { song -> (id: Int, delta: Int)? in
            guard let id = song["id"]?.intValue, let name = song["name"]?.stringValue,
                  normalized(name) == title, let length = song["dt"]?.intValue,
                  length > 0, abs(length - duration) <= 2_000 else { return nil }
            return (id, abs(length - duration))
        }
        guard let songID = candidates.min(by: { $0.delta < $1.delta })?.id else { return [] }

        var lyricURL = URLComponents(string: "https://music.163.com/api/song/lyric")!
        lyricURL.queryItems = [
            URLQueryItem(name: "id", value: String(songID)),
            URLQueryItem(name: "lv", value: "1"),
            URLQueryItem(name: "kv", value: "1"),
            URLQueryItem(name: "tv", value: "-1")
        ]
        let (lyricData, lyricResponse) = try await NetworkSettings.session.data(from: lyricURL.url!)
        guard (lyricResponse as? HTTPURLResponse)?.statusCode == 200 else { return [] }
        let lyricRoot = try JSONDecoder().decode(JSONValue.self, from: lyricData)
        if lyricRoot["pureMusic"]?.boolValue == true { return [] }
        let raw = lyricRoot["lrc"]?["lyric"]?.stringValue ?? ""
        let source = parseLRC(raw)
        if source.isEmpty { return plainLines(raw) }
        let translations = parseLRC(lyricRoot["tlyric"]?["lyric"]?.stringValue ?? "")
        return source.map { line in
            var result = line
            result.translation = translations.first { abs($0.time - line.time) < 0.08 }?.text
            return result
        }
    }

    private func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .filter { $0.isLetter || $0.isNumber }
    }

    private func merge(_ source: [LyricsLine], with secondary: [LyricsLine]) -> [LyricsLine] {
        let translations = Dictionary(grouping: secondary.filter { $0.translation != nil }, by: { normalized($0.text) })
        return source.map { line in
            guard let match = translations[normalized(line.text)]?
                .min(by: { abs($0.time - line.time) < abs($1.time - line.time) }),
                abs(match.time - line.time) <= 3 else { return line }
            var result = line
            result.translation = match.translation
            return result
        }
    }

    private func plainLines(_ text: String) -> [LyricsLine] {
        text.split(whereSeparator: \.isNewline).map {
            var line = LyricsLine(time: 0, text: String($0))
            line.isTimed = false
            return line
        }
    }

    func parseTranscript(_ data: Data) throws -> [LyricsLine] {
        struct Transcript: Decodable {
            struct Section: Decodable {
                struct Content: Decodable {
                    struct Sentence: Decodable {
                        struct Highlight: Decodable { let startMs: Int; let numChars: Int }
                        let startMs: Int?
                        let text: String
                        let highlight: [Highlight]?
                    }
                    let sentence: Sentence?
                }
                let startMs: Int?
                let text: Content?
            }
            let section: [Section]
        }
        let transcript = try JSONDecoder().decode(Transcript.self, from: data)
        var lines = transcript.section.compactMap { part -> LyricsLine? in
            guard let sentence = part.text?.sentence, !sentence.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let start = (sentence.startMs ?? 0) == 0 ? (part.startMs ?? 0) : (sentence.startMs ?? 0)
            var line = LyricsLine(time: Double(start) / 1_000, text: sentence.text)
            let characters = Array(sentence.text.unicodeScalars)
            var offset = 0
            for word in sentence.highlight ?? [] {
                let count = min(max(0, word.numChars), characters.count - offset)
                guard count > 0 else { continue }
                let segment = String(String.UnicodeScalarView(characters[offset..<(offset + count)]))
                line.words.append(TimedWord(time: Double(word.startMs) / 1_000, text: segment))
                offset += count
            }
            if offset < characters.count, !line.words.isEmpty {
                let tail = String(String.UnicodeScalarView(characters[offset...]))
                line.words.append(TimedWord(time: line.words[line.words.count - 1].time, text: tail))
            }
            return line
        }.sorted { $0.time < $1.time }
        if !lines.contains(where: { $0.time > 0 || $0.words.contains(where: { $0.time > 0 }) }) {
            for index in lines.indices { lines[index].isTimed = false }
        }
        return lines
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

