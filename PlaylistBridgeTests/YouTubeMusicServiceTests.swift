import XCTest
@testable import PlaylistBridge

final class YouTubeMusicServiceTests: XCTestCase {
    func testPKCEChallengeAndCallbackValidation() throws {
        let verifier = GoogleOAuthPKCEService.generateCodeVerifier()
        XCTAssertGreaterThanOrEqual(verifier.count, 43)

        let challenge = GoogleOAuthPKCEService.codeChallenge(for: verifier)
        XCTAssertFalse(challenge.contains("+"))
        XCTAssertFalse(challenge.contains("/"))
        XCTAssertFalse(challenge.contains("="))

        let bundle = Bundle(for: DummyBundleAnchor.self)
        let config = AppConfig(bundle: bundle)
        _ = config

        let callback = URL(string: "com.googleusercontent.apps.123:/oauth2redirect/google?code=AUTH_CODE_99&state=STATE_XYZ")!
        let parsedCode = try GoogleOAuthPKCEService.parseCallbackURL(callback, expectedState: "STATE_XYZ")
        XCTAssertEqual(parsedCode, "AUTH_CODE_99")

        XCTAssertThrowsError(
            try GoogleOAuthPKCEService.parseCallbackURL(callback, expectedState: "WRONG_STATE")
        )
    }

    func testInnerTubeSearchAndDataAPIFallbackAndQuotaPauseResume() async throws {
        let tokenStore = InMemoryTokenStore()
        try await tokenStore.saveTokens(
            OAuthTokenPair(
                accessToken: "mock_access_token",
                refreshToken: "mock_refresh_token",
                expiresAt: Date().addingTimeInterval(3600),
                scope: GoogleOAuthPKCEService.defaultScope,
                accountDisplayName: "Test Channel"
            ),
            for: GoogleOAuthPKCEService.defaultAccountKey
        )

        let innerTubeJSON = """
        {
          "contents": {
            "tabbedSearchResultsRenderer": {
              "tabs": [{
                "tabRenderer": {
                  "content": {
                    "sectionListRenderer": {
                      "contents": [{
                        "musicShelfRenderer": {
                          "contents": [{
                            "musicResponsiveListItemRenderer": {
                              "playlistItemData": { "videoId": "ytVid123456" },
                              "overlay": {
                                "musicItemThumbnailOverlayRenderer": {
                                  "content": {
                                    "musicPlayButtonRenderer": {
                                      "playNavigationEndpoint": {
                                        "watchEndpoint": {
                                          "videoId": "ytVid123456",
                                          "watchEndpointMusicConfig": { "musicVideoType": "MUSIC_VIDEO_TYPE_ATV" }
                                        }
                                      }
                                    }
                                  }
                                }
                              },
                              "flexColumns": [
                                { "musicResponsiveListItemFlexColumnRenderer": { "text": { "runs": [{ "text": "晴天" }] } } },
                                { "musicResponsiveListItemFlexColumnRenderer": { "text": { "runs": [{ "text": "Song • 周杰伦 • 叶惠美 • 4:29" }] } } }
                              ],
                              "thumbnail": {
                                "musicThumbnailRenderer": {
                                  "thumbnail": { "thumbnails": [{ "url": "https://lh3.googleusercontent.com/cover.jpg" }] }
                                }
                              }
                            }
                          }]
                        }
                      }]
                    }
                  }
                }
              }]
            }
          }
        }
        """

        let dataAPISearchJSON = """
        {
          "items": [
            {
              "id": { "videoId": "fallbackVid99" },
              "snippet": {
                "title": "晴天 (Official Audio)",
                "channelTitle": "Jay Chou - Topic"
              }
            }
          ]
        }
        """

        let quotaErrorJSON = """
        {
          "error": {
            "code": 403,
            "message": "The request cannot be completed because you have exceeded your quota.",
            "errors": [{ "reason": "quotaExceeded" }]
          }
        }
        """

        let transport = MockYouTubeHTTPTransport(
            innerTubeJSON: Data(innerTubeJSON.utf8),
            dataAPISearchJSON: Data(dataAPISearchJSON.utf8),
            quotaErrorJSON: Data(quotaErrorJSON.utf8)
        )

        let oauth = GoogleOAuthPKCEService(
            config: AppConfig(bundle: .main),
            tokenStore: tokenStore,
            transport: transport
        )
        let service = YouTubeMusicService(
            config: AppConfig(bundle: .main),
            tokenStore: tokenStore,
            transport: transport,
            oauthService: oauth,
            interItemDelayNanoseconds: 0
        )

        let normalizer = TrackNormalizer()
        let track = SourceTrack(index: 1, title: "晴天", artist: "周杰伦", durationSeconds: 269)
        let query = DestinationSearchQuery(sourceTrack: track, normalizedTrack: normalizer.normalize(track))

        // 1. Primary InnerTube search consumes 0 official quota units
        let response1 = try await service.searchTrack(query: query, limit: 5)
        XCTAssertEqual(response1.searchSource, .youtubeInnerTube)
        XCTAssertEqual(response1.consumedOfficialQuotaUnits, 0)
        XCTAssertEqual(response1.candidates.first?.platformItemID, "ytVid123456")
        XCTAssertEqual(response1.candidates.first?.durationSeconds, 269)

        // 2. When InnerTube fails, falls back automatically to Data API v3 search (100 quota units)
        await transport.setFailInnerTube(true)
        let response2 = try await service.searchTrack(query: query, limit: 5)
        XCTAssertEqual(response2.searchSource, .youtubeDataAPI)
        XCTAssertEqual(response2.consumedOfficialQuotaUnits, 100)
        XCTAssertEqual(response2.candidates.first?.platformItemID, "fallbackVid99")

        // 3. Quota exceeded during serial playlistItems.insert returns resumable pause index
        let items = [
            ExportTrackItem(id: UUID(), sourceTitle: "T1", sourceArtist: "A", platformItemID: "v1", candidateTitle: "T1", candidateArtist: "A"),
            ExportTrackItem(id: UUID(), sourceTitle: "T2", sourceArtist: "A", platformItemID: "v2", candidateTitle: "T2", candidateArtist: "A"),
            ExportTrackItem(id: UUID(), sourceTitle: "T3", sourceArtist: "A", platformItemID: "v3", candidateTitle: "T3", candidateArtist: "A")
        ]
        await transport.setQuotaTriggerAfterInserts(1)
        let outcome = try await service.appendTracks(items, to: "PL123") { _ in }
        XCTAssertEqual(outcome, .pausedForQuota(lastProcessedIndex: 1, failures: []))

        // 4. Resuming remaining items next day into same playlist finishes cleanly
        await transport.setQuotaTriggerAfterInserts(nil)
        let resumeOutcome = try await service.appendTracks(Array(items.dropFirst(1)), to: "PL123") { _ in }
        XCTAssertEqual(resumeOutcome, .completed(writtenCount: 2, failures: []))
    }
}

private final class DummyBundleAnchor {}

private actor InMemoryTokenStore: TokenStoring {
    private var storage: [String: OAuthTokenPair] = [:]

    func saveTokens(_ tokens: OAuthTokenPair, for accountKey: String) async throws {
        storage[accountKey] = tokens
    }

    func loadTokens(for accountKey: String) async throws -> OAuthTokenPair? {
        storage[accountKey]
    }

    func deleteTokens(for accountKey: String) async throws {
        storage.removeValue(forKey: accountKey)
    }
}

private actor MockYouTubeHTTPTransport: HTTPTransport {
    let innerTubeJSON: Data
    let dataAPISearchJSON: Data
    let quotaErrorJSON: Data

    var failInnerTube = false
    var quotaTriggerAfterInserts: Int?
    var insertCount = 0

    init(innerTubeJSON: Data, dataAPISearchJSON: Data, quotaErrorJSON: Data) {
        self.innerTubeJSON = innerTubeJSON
        self.dataAPISearchJSON = dataAPISearchJSON
        self.quotaErrorJSON = quotaErrorJSON
    }

    func setFailInnerTube(_ value: Bool) { failInnerTube = value }
    func setQuotaTriggerAfterInserts(_ value: Int?) { quotaTriggerAfterInserts = value }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let url = request.url!
        let path = url.path

        if url.host == "music.youtube.com" {
            if failInnerTube {
                return (Data(), HTTPURLResponse(url: url, statusCode: 400, httpVersion: nil, headerFields: nil)!)
            }
            return (innerTubeJSON, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }

        if path.hasSuffix("/search") {
            return (dataAPISearchJSON, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }

        if path.hasSuffix("/videos") {
            let empty = Data("{\"items\":[]}".utf8)
            return (empty, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }

        if path.hasSuffix("/playlistItems") {
            if let limit = quotaTriggerAfterInserts, insertCount >= limit {
                return (quotaErrorJSON, HTTPURLResponse(url: url, statusCode: 403, httpVersion: nil, headerFields: nil)!)
            }
            insertCount += 1
            return (Data("{\"id\":\"item-\(insertCount)\"}".utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }

        return (Data("{}".utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}
