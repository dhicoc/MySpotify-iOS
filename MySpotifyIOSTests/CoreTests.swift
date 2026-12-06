import XCTest
@testable import MySpotifyIOS

final class CoreTests: XCTestCase {
    func testClockFormatting() {
        XCTAssertEqual(TimeInterval(0).clockString, "0:00")
        XCTAssertEqual(TimeInterval(65).clockString, "1:05")
        XCTAssertEqual(TimeInterval(3_661).clockString, "61:01")
    }

    @MainActor
    func testLRCParserReadsMinutesSecondsAndFractions() {
        let session = SpotifySession()
        let api = SpotifyAPIClient(session: session)
        let service = LyricsService(api: api)
        let lines = service.parseLRC("[00:01.50]第一句\n[01:02.005]第二句")
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines[0].time, 1.5, accuracy: 0.001)
        XCTAssertEqual(lines[1].time, 62.005, accuracy: 0.001)
        XCTAssertEqual(lines[1].text, "第二句")
    }

    func testJSONMapperDeduplicatesSpotifyEntities() throws {
        let data = Data("""
        {
          "sectionItems": {
            "items": [
              {"uri":"spotify:track:abc","name":"Song","duration":{"totalMilliseconds":180000}},
              {"data":{"uri":"spotify:track:abc","name":"Song"}},
              {"uri":"spotify:album:def","name":"Album"}
            ]
          }
        }
        """.utf8)
        let json = try JSONDecoder().decode(JSONValue.self, from: data)
        let items = SpotifyJSONMapper.mediaItems(from: json)
        XCTAssertEqual(items.map(\.uri), ["spotify:track:abc", "spotify:album:def"])
        XCTAssertEqual(items[0].durationMilliseconds, 180_000)
    }

    func testPlaylistItemsKeepOccurrenceUIDAndDuration() throws {
        let data = Data("""
        {"items":[
          {"uri":"spotify:track:abc","name":"Song"},
          {"uid":"first","itemV2":{"data":{"uri":"spotify:track:abc","name":"Song","trackDuration":{"totalMilliseconds":192000}}}},
          {"uid":"second","itemV2":{"data":{"uri":"spotify:track:abc","name":"Song","trackDuration":{"totalMilliseconds":192000}}}}
        ]}
        """.utf8)
        let json = try JSONDecoder().decode(JSONValue.self, from: data)
        let tracks = SpotifyJSONMapper.mediaItems(from: json)
        XCTAssertEqual(tracks.map(\.id), ["spotify:track:abc#first", "spotify:track:abc#second"])
        XCTAssertEqual(tracks.first?.durationMilliseconds, 192_000)
    }

    @MainActor
    func testTranscriptUsesUnicodeScalarCountsAndSectionTime() throws {
        let data = Data("""
        {"section":[{"startMs":1000,"text":{"sentence":{"startMs":0,"text":"你 好！","highlight":[
          {"startMs":1000,"numChars":2},{"startMs":1450,"numChars":2}
        ]}}}]}
        """.utf8)
        let service = LyricsService(api: SpotifyAPIClient(session: SpotifySession()))
        let line = try XCTUnwrap(service.parseTranscript(data).first)
        XCTAssertEqual(line.time, 1)
        XCTAssertEqual(line.words.map(\.text), ["你 ", "好！"])
        XCTAssertEqual(line.words.map(\.time), [1, 1.45])
    }

    func testItemKindUsesSpotifyURI() {
        XCTAssertEqual(SpotifyItemKind(uri: "spotify:track:1"), .track)
        XCTAssertEqual(SpotifyItemKind(uri: "spotify:episode:1"), .episode)
        XCTAssertEqual(SpotifyItemKind(uri: "spotify:page:genre"), .category)
    }
}

