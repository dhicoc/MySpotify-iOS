import Foundation

enum SpotifyJSONMapper {
    static func sections(from root: JSONValue, fallbackTitle: String) -> [ContentSection] {
        var output: [ContentSection] = []
        var seen = Set<String>()

        for node in root.descendants() {
            guard let object = node.objectValue else { continue }
            let sectionItems = object["sectionItems"] ?? object["content"]
            guard let rawItems = sectionItems?["items"]?.arrayValue else { continue }
            let items = unique(rawItems.compactMap { row in
                if let uri = row["uri"]?.stringValue, uri.hasPrefix("spotify:page:"),
                   let card = row["content"]?["data"]?["data"]?["cardRepresentation"],
                   let name = card.firstString(at: [["title", "transformedLabel"]]) {
                    return MediaItem(uri: uri, name: name, imageURL: bestImageURL(in: card),
                                     accentHex: card.firstString(at: [["backgroundColor", "hex"]]))
                }
                return row["content"]?["data"].flatMap(mediaItem) ?? mediaItem(from: row)
            })
            guard !items.isEmpty else { continue }
            let title = node.firstString(at: [
                ["data", "title", "transformedLabel"],
                ["title", "transformedLabel"],
                ["title"],
                ["name"]
            ]) ?? fallbackTitle
            let uri = object["uri"]?.stringValue ?? "\(title)-\(output.count)"
            guard seen.insert(uri).inserted else { continue }
            let total = sectionItems?["totalCount"]?.intValue ?? items.count
            output.append(ContentSection(id: uri, title: title, items: items, totalCount: total))
        }

        if output.isEmpty {
            let items = mediaItems(from: root)
            if !items.isEmpty {
                output = [ContentSection(id: fallbackTitle, title: fallbackTitle, items: items, totalCount: items.count)]
            }
        }
        return output
    }

    static func mediaItems(from root: JSONValue) -> [MediaItem] {
        var output: [MediaItem] = []
        var seen = Set<String>()
        var wrappedURIs = Set<String>()
        for node in root.descendants() {
            guard let item = mediaItem(from: node) else { continue }
            if item.uid != nil {
                guard seen.insert(item.id).inserted else { continue }
                wrappedURIs.insert(item.uri)
            } else {
                guard !wrappedURIs.contains(item.uri), seen.insert(item.id).inserted else { continue }
            }
            output.append(item)
        }
        return output.filter { $0.uid != nil || !wrappedURIs.contains($0.uri) }
    }

    static func unique(_ items: [MediaItem]) -> [MediaItem] {
        var seen = Set<String>()
        return items.filter { seen.insert($0.id).inserted }
    }

    static func bestImageURL(in root: JSONValue) -> URL? {
        let candidates: [(URL, Int)] = root.descendants().compactMap { node in
            guard let object = node.objectValue else { return nil }
            let string = object["url"]?.stringValue ?? object["uri"]?.stringValue
            guard let string, string.hasPrefix("http"), let url = URL(string: string) else { return nil }
            let width = object["width"]?.intValue ?? object["maxWidth"]?.intValue ?? 0
            return (url, width)
        }
        return candidates.max { $0.1 < $1.1 }?.0
    }

    static func mediaItem(from node: JSONValue) -> MediaItem? {
        guard let object = node.objectValue else { return nil }
        let directURI = object["uri"]?.stringValue
            ?? object["_uri"]?.stringValue
            ?? object["link"]?.stringValue
        if directURI == nil, let uid = object["uid"]?.stringValue {
            let nested = object["itemV2"]?["data"]
                ?? object["item"]?["data"]
                ?? object["track"]?["data"]
                ?? object["entity"]?["data"]
                ?? object["content"]?["data"]
            if var item = nested.flatMap({ mediaItem(from: $0) }) {
                item.uid = uid
                return item
            }
        }
        if directURI == nil, let data = object["data"] {
            return mediaItem(from: data)
        }
        guard let uri = directURI, uri.hasPrefix("spotify:") else { return nil }

        let kind = SpotifyItemKind(uri: uri)
        guard kind != .unknown && kind != .section else { return nil }
        let name = node.firstString(at: [
            ["name"],
            ["profile", "name"],
            ["title", "transformedLabel"],
            ["title"],
            ["data", "name"]
        ]) ?? kind.rawValue.capitalized
        let artists = artistSummaries(in: node)
        let owner = node.firstString(at: [
            ["ownerV2", "data", "name"],
            ["ownerV2", "data", "username"],
            ["owner", "name"],
            ["publisher", "name"],
            ["creator", "name"]
        ])
        let subtitle = !artists.isEmpty ? artists.map(\.name).joined(separator: "、") : (owner ?? "")
        let duration = node.firstInt(at: [
            ["duration", "totalMilliseconds"],
            ["trackDuration", "totalMilliseconds"],
            ["duration", "milliseconds"],
            ["durationMs"],
            ["duration"]
        ])
        let restriction = node.firstString(at: [["restrictions", "reason"], ["playability", "reason"]])
        let playable = object["playability"]?["playable"]?.boolValue
            ?? object["is_playable"]?.boolValue
            ?? object["playable"]?.boolValue
            ?? (object["restrictions"]?["reason"]?.stringValue == nil)
        let explicit = object["contentRating"]?["label"]?.stringValue == "EXPLICIT"
            || object["explicit"]?.boolValue == true
        let releaseDate = node.firstString(at: [
            ["releaseDate", "isoString"],
            ["date", "isoString"],
            ["date", "year"]
        ])
        let description = node.firstString(at: [["description"], ["description", "text"]])
        let uid = object["uid"]?.stringValue
        let accent = node.firstString(at: [["backgroundColor", "hex"], ["color", "hex"]])

        var item = MediaItem(
            uri: uri,
            name: name,
            subtitle: subtitle,
            kind: kind,
            imageURL: bestImageURL(in: node),
            artists: artists,
            durationMilliseconds: duration,
            description: description,
            ownerName: owner,
            uid: uid,
            playable: playable,
            explicit: explicit,
            releaseDate: releaseDate,
            accentHex: accent
        )
        item.ownerUsername = node.firstString(at: [["ownerV2", "data", "username"], ["owner", "id"]])
        item.albumURI = node.firstString(at: [["albumOfTrack", "uri"], ["album", "uri"]])
        item.playbackRestriction = restriction
        if let count = object["associationsV3"]?["videoAssociations"]?["totalCount"]?.intValue {
            item.hasVideo = count > 0
        }
        return item
    }

    private static func artistSummaries(in root: JSONValue) -> [ArtistSummary] {
        var output: [ArtistSummary] = []
        var seen = Set<String>()
        for node in root.descendants() {
            guard let object = node.objectValue else { continue }
            let uri = object["uri"]?.stringValue ?? ""
            guard uri.hasPrefix("spotify:artist:") else { continue }
            let name = node.firstString(at: [["profile", "name"], ["name"]]) ?? ""
            guard !name.isEmpty, seen.insert(uri).inserted else { continue }
            output.append(ArtistSummary(uri: uri, name: name, imageURL: bestImageURL(in: node)))
        }
        return output
    }
}
