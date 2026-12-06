import XCTest
@testable import MySpotifyIOS

final class CoreTests: XCTestCase {
    @MainActor
    func testPodcastEpisodeArtworkUsesLandscapeCard() {
        XCTAssertEqual(MediaCard.artworkSize(for: .episode), CGSize(width: 240, height: 135))
        XCTAssertEqual(MediaCard.artworkSize(for: .album), CGSize(width: 150, height: 150))
    }

    @MainActor
    func testShazamFailure202IsQualifiedByDomain() {
        let failure = NSError(domain: "com.apple.ShazamKit", code: 202)
        XCTAssertTrue(RecognitionView.recognitionErrorMessage(failure).contains("202"))
        let unrelated = NSError(domain: "Test", code: 202, userInfo: [NSLocalizedDescriptionKey: "Test error"])
        XCTAssertEqual(RecognitionView.recognitionErrorMessage(unrelated), "Test error")
    }

    func testCastAuthorizationRequiresMatchingPhaseAndSuccessStatus() throws {
        let info = #"{"type":"getInfoResponse","payload":{"deviceID":"device-1","clientID":"client-1","status":101}}"#
        XCTAssertEqual(try CastReply.decode(info, expecting: .info)?.get(),
                       .info(deviceID: "device-1", clientID: "client-1"))
        XCTAssertNil(CastReply.decode(info, expecting: .authorized))
        let rejected = #"{"type":"addUserResponse","payload":{"status":202}}"#
        XCTAssertThrowsError(try CastReply.decode(rejected, expecting: .authorized)?.get())
        XCTAssertEqual(try CastReply.decode(#"{"type":"addUserResponse","payload":{"status":101}}"#, expecting: .authorized)?.get(),
                       .authorized)
    }

    func testDynamicTranslationPreservesArgument() {
        let appBundle = Bundle(for: PlaybackController.self)
        let key = "无法连接 %@：%@"
        let pattern = AppLanguage.text(key, language: "en-GB", bundle: appBundle)
        XCTAssertEqual(String(format: pattern, "客厅音箱", "HTTP 403"), "Couldn't connect to 客厅音箱: HTTP 403")
        XCTAssertEqual(AppLanguage.text("唤醒并连接", language: "zh-TW", bundle: appBundle), "喚醒並連線")
        XCTAssertEqual(AppLanguage.text(key, language: "zh-Hans", bundle: appBundle), key)
    }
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

    func testExplicitRatingDoesNotOverrideSpotifyPlayability() throws {
        let data = Data("""
        {"items":[
          {"uri":"spotify:track:allowed","name":"Allowed","contentRating":{"label":"EXPLICIT"},"playability":{"playable":true}},
          {"uri":"spotify:track:blocked","name":"Blocked","explicit":true,"is_playable":false,"restrictions":{"reason":"explicit"}},
          {"uri":"spotify:track:restricted","name":"Restricted","explicit":true,"restrictions":{"reason":"explicit"}},
          {"uri":"spotify:track:ratingOnly","name":"Rating Only","explicit":true}
        ]}
        """.utf8)
        let items = SpotifyJSONMapper.mediaItems(from: try JSONDecoder().decode(JSONValue.self, from: data))
        XCTAssertEqual(items.map(\.explicit), [true, true, true, true])
        XCTAssertEqual(items.map(\.isPlayable), [true, false, false, true])
        XCTAssertEqual(items[1].playbackRestriction, "explicit")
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

    @MainActor
    func testSpotifyVideoIDsUseWebPlayerBase62Alphabet() {
        let gid = "1e6028dab84d4a17a1b3fb28ad51df5d"
        XCTAssertEqual(SpotifyAPIClient.videoGID("spotify:track:0VjIjW4GlUZAMYd2vXMi3b"), gid)
        XCTAssertEqual(SpotifyAPIClient.videoGID(gid.uppercased()), gid)
        XCTAssertNil(SpotifyAPIClient.videoGID(String(repeating: "Z", count: 22)))
    }

    @MainActor
    func testMediaServerOnlyExposesRegisteredPaths() async throws {
        let list = "#EXTM3U\n#EXT-X-MAP:URI=\"https://audio.example.com/init.mp4\"\n#EXTINF:2,\nhttps://audio.example.com/segment.mp4\n#EXT-X-ENDLIST\n"
        let server = try HLSLoopback(.init(entry: "audio.m3u8", playlists: ["audio.m3u8": list],
                                         base: URL(string: "https://audio.example.com/")!, contentID: nil, license: nil))
        let url = try await server.start()
        defer { server.stop() }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 5
        let client = URLSession(configuration: configuration)
        defer { client.invalidateAndCancel() }
        let (data, response) = try await client.data(from: url)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let body = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(body.contains("#EXT-X-MAP:URI=\"/"))
        XCTAssertTrue(body.contains("segment-1"))
        XCTAssertFalse(body.contains("audio.example.com"))
        let (_, unknown) = try await client.data(from: url.deletingLastPathComponent().appending(path: "unknown"))
        XCTAssertEqual((unknown as? HTTPURLResponse)?.statusCode, 404)
    }

    @MainActor
    func testConnectQueueReorderKeepsDelimitersAndTrackIdentity() throws {
        let data = Data("""
        [
          {"uri":"spotify:track:1","uid":"first","provider":"queue"},
          {"uri":"spotify:delimiter:divider"},
          {"uri":"spotify:track:1","uid":"second","provider":"context"}
        ]
        """.utf8)
        let rows = try JSONDecoder().decode([JSONValue].self, from: data)
        let first = MediaItem(uri: "spotify:track:1", name: "One", uid: "first")
        let second = MediaItem(uri: "spotify:track:1", name: "One", uid: "second")
        let revised = try XCTUnwrap(ConnectReceiver.reviseQueue(rows, matching: [first, second], action: .move(2, 1)))
        XCTAssertEqual(revised[0]["uid"]?.stringValue, "second")
        XCTAssertEqual(revised[0]["provider"]?.stringValue, "queue")
        XCTAssertEqual(revised[0]["metadata"]?["is_queued"]?.stringValue, "true")
        XCTAssertEqual(revised[1]["uri"]?.stringValue, "spotify:delimiter:divider")
        XCTAssertEqual(revised[2]["uid"]?.stringValue, "first")
        XCTAssertNil(ConnectReceiver.reviseQueue(rows, matching: [second, first], action: .move(2, 1)))
        XCTAssertNil(ConnectReceiver.reviseQueue(rows, matching: [first, second], action: .move(1, 0)))
    }

    @MainActor
    func testConnectPreviousStateRejectsStalePausedFlag() {
        let value = JSONValue.object(["state_machine_id": .string("machine"), "state_id": .string("state"), "paused": .bool(true)])
        XCTAssertFalse(ConnectReceiver.previousConflicts(value, machine: "machine", state: "state", paused: true))
        XCTAssertTrue(ConnectReceiver.previousConflicts(value, machine: "machine", state: "state", paused: false))
    }

    @MainActor
    func testCrossfadeUsesEqualPowerGains() {
        let start = PlaybackController.fadeGains(fraction: 0)
        let midpoint = PlaybackController.fadeGains(fraction: 0.5)
        let end = PlaybackController.fadeGains(fraction: 1)
        XCTAssertEqual(start.outgoing, 1, accuracy: 0.000_1)
        XCTAssertEqual(start.incoming, 0, accuracy: 0.000_1)
        XCTAssertEqual(end.outgoing, 0, accuracy: 0.000_1)
        XCTAssertEqual(end.incoming, 1, accuracy: 0.000_1)
        XCTAssertEqual(midpoint.outgoing * midpoint.outgoing + midpoint.incoming * midpoint.incoming, 1, accuracy: 0.000_1)
    }
}

