import XCTest
@testable import PlaylistBridge

final class AppleMusicServiceTests: XCTestCase {
    func testITunesSearchResponseParsingAndURLNormalization() async throws {
        let json = """
        {
          "resultCount": 2,
          "results": [
            {
              "trackId": 1440892231,
              "trackName": "Cruel Summer",
              "artistName": "Taylor Swift",
              "collectionName": "Lover",
              "trackViewUrl": "https://itunes.apple.com/us/album/cruel-summer/1468058165?i=1440892231&uo=4",
              "artworkUrl100": "https://is1-ssl.mzstatic.com/image/thumb/Music/100x100bb.jpg",
              "trackTimeMillis": 178426
            },
            {
              "trackId": 1440892231,
              "trackName": "Cruel Summer",
              "artistName": "Taylor Swift"
            }
          ]
        }
        """

        let candidates = try ITunesSearchClient.parseSearchResponse(data: Data(json.utf8), limit: 5)
        XCTAssertEqual(candidates.count, 1)

        let first = try XCTUnwrap(candidates.first)
        XCTAssertEqual(first.platform, .appleMusic)
        XCTAssertEqual(first.platformItemID, "1440892231")
        XCTAssertEqual(first.title, "Cruel Summer")
        XCTAssertEqual(first.artist, "Taylor Swift")
        XCTAssertEqual(first.albumOrChannel, "Lover")
        XCTAssertEqual(first.durationSeconds, 178)
        XCTAssertEqual(first.searchSource, .iTunesPublicAPI)
        XCTAssertEqual(first.artworkURL?.absoluteString, "https://is1-ssl.mzstatic.com/image/thumb/Music/300x300bb.jpg")
        XCTAssertEqual(first.externalURL?.host, "music.apple.com")
    }

    func testModeAISReadOnlyAndSearchesViaITunesAPI() async throws {
        let json = """
        {
          "resultCount": 1,
          "results": [
            {
              "trackId": 555001,
              "trackName": "晴天",
              "artistName": "周杰伦",
              "collectionName": "叶惠美",
              "trackViewUrl": "https://music.apple.com/cn/album/qing-tian/555000?i=555001",
              "artworkUrl100": "https://example.com/100x100bb.jpg",
              "trackTimeMillis": 269000
            }
          ]
        }
        """

        let transport = MockITunesTransport(data: Data(json.utf8))
        let service = AppleMusicService(useNativeMusicKitWrite: false, transport: transport, preferredCountryCode: "US")

        let authState = await service.authorizationState()
        XCTAssertEqual(authState, .testModeReadOnly)
        XCTAssertTrue(service.capabilities.isReadOnlyTestMode)

        let track = SourceTrack(index: 1, title: "晴天", artist: "周杰伦", durationSeconds: 269)
        let normalized = TrackNormalizer().normalize(track)
        let response = try await service.searchTrack(
            query: DestinationSearchQuery(sourceTrack: track, normalizedTrack: normalized),
            limit: 5
        )
        XCTAssertEqual(response.searchSource, .iTunesPublicAPI)
        XCTAssertEqual(response.candidates.first?.platformItemID, "555001")
    }

    func testChunkItemsSplitsOver100TracksAndMapsAuthStates() {
        let ids = Array(1...250)
        let chunks = AppleMusicService.chunkItems(ids, batchSize: 100)
        XCTAssertEqual(chunks.map(\.count), [100, 100, 50])

        XCTAssertEqual(
            AppleMusicService.mapAuthorizationSnapshot(isAuthorized: false, canPlayCatalogContent: true, hasCloudLibraryEnabled: true),
            .denied
        )
        XCTAssertEqual(
            AppleMusicService.mapAuthorizationSnapshot(isAuthorized: true, canPlayCatalogContent: false, hasCloudLibraryEnabled: true),
            .subscriptionRequired
        )
        XCTAssertEqual(
            AppleMusicService.mapAuthorizationSnapshot(isAuthorized: true, canPlayCatalogContent: true, hasCloudLibraryEnabled: false),
            .cloudLibraryDisabled
        )
        XCTAssertEqual(
            AppleMusicService.mapAuthorizationSnapshot(isAuthorized: true, canPlayCatalogContent: true, hasCloudLibraryEnabled: true),
            .authorized(accountDisplayName: nil)
        )
    }
}

private struct MockITunesTransport: HTTPTransport {
    let data: Data

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        return (data, response)
    }
}
