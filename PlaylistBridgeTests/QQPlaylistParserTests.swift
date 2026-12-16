import XCTest
@testable import PlaylistBridge

final class QQPlaylistParserTests: XCTestCase {
    private actor MockQQHTTPClient: QQHTTPClient {
        typealias Handler = @Sendable (URL) async throws -> QQHTTPResponse
        private let handler: Handler

        init(handler: @escaping Handler) {
            self.handler = handler
        }

        func get(url: URL, headers: [String: String], maxRedirects: Int) async throws -> QQHTTPResponse {
            try await handler(url)
        }
    }

    // MARK: - Way A: URL & Playlist ID Extraction

    func testExtractURLFromShareTextVariants() {
        let share1 = "分享歌单《深夜循环》给你：https://c6.y.qq.com/base/fcgi-bin/u?__=AbCdEf123，快来听！"
        XCTAssertEqual(
            QQLinkResolver.extractURL(from: share1)?.absoluteString,
            "https://c6.y.qq.com/base/fcgi-bin/u?__=AbCdEf123"
        )

        let share2 = "Check https://example.com/info or https://i.y.qq.com/n2/m/share/details/taoge.html?id=9911223344."
        XCTAssertEqual(
            QQLinkResolver.extractURL(from: share2)?.host,
            "i.y.qq.com"
        )

        let share3 = "https://y.qq.com/n/ryqq/playlist/7766554433"
        XCTAssertEqual(
            QQLinkResolver.extractURL(from: share3)?.absoluteString,
            "https://y.qq.com/n/ryqq/playlist/7766554433"
        )

        XCTAssertNil(QQLinkResolver.extractURL(from: "没有链接的普通文字"))
    }

    func testExtractPlaylistIDFromURLFormats() {
        let u1 = URL(string: "https://c.y.qq.com/qzone/fcg-bin/fcg_ucc_getcdinfo_byids_cp.fcg?disstid=8801234567")!
        XCTAssertEqual(QQLinkResolver.extractPlaylistID(from: [u1]), "8801234567")

        let u2 = URL(string: "https://i.y.qq.com/n2/m/share/details/taoge.html?ADTAG=newyqq.taoge&id=1234567890")!
        XCTAssertEqual(QQLinkResolver.extractPlaylistID(from: [u2]), "1234567890")

        let u3 = URL(string: "https://y.qq.com/n/ryqq/playlist/7766554433")!
        XCTAssertEqual(QQLinkResolver.extractPlaylistID(from: [u3]), "7766554433")

        let u4 = URL(string: "https://y.qq.com/w/taoge.html#id=5566778899")!
        XCTAssertEqual(QQLinkResolver.extractPlaylistID(from: [u4]), "5566778899")
    }

    // MARK: - Way A: Redirect Resolution & Direct API Decoding

    func testResolveShortLinkVia302RedirectAndCdlistJSON() async throws {
        let client = MockQQHTTPClient { url in
            if url.host == "c6.y.qq.com" {
                let target = URL(string: "https://i.y.qq.com/n2/m/share/details/taoge.html?id=8801234567")!
                return QQHTTPResponse(
                    data: Data(),
                    statusCode: 200,
                    finalURL: target,
                    redirectChain: [url, target]
                )
            }
            if url.absoluteString.contains("fcg_ucc_getcdinfo_byids_cp.fcg") {
                let json = """
                {
                  "code": 0,
                  "cdlist": [{
                    "disstid": "8801234567",
                    "dissname": "Rock &amp; Pop Classics",
                    "desc": "Don&#39;t Stop",
                    "logo": "//y.gtimg.cn/music/photo_new/T002R300x300.jpg",
                    "songlist": [
                      {
                        "songname": "珊瑚海",
                        "songmid": "mid001",
                        "albumname": "十一月的萧邦",
                        "interval": 254,
                        "singer": [
                          { "name": "周杰伦" },
                          { "name": "梁心颐" }
                        ]
                      }
                    ]
                  }]
                }
                """
                return QQHTTPResponse(data: Data(json.utf8), statusCode: 200, finalURL: url)
            }
            return QQHTTPResponse(data: Data(), statusCode: 404, finalURL: url)
        }

        let resolver = QQLinkResolver(httpClient: client)
        let playlist = try await resolver.resolveAndFetch(from: "歌单：https://c6.y.qq.com/base/fcgi-bin/u?__=xyz")

        XCTAssertEqual(playlist.playlistID, "8801234567")
        XCTAssertEqual(playlist.title, "Rock & Pop Classics")
        XCTAssertEqual(playlist.description, "Don't Stop")
        XCTAssertEqual(playlist.coverURL?.absoluteString, "https://y.gtimg.cn/music/photo_new/T002R300x300.jpg")
        XCTAssertEqual(playlist.parseMethod, .directAPI)
        XCTAssertEqual(playlist.tracks.count, 1)
        XCTAssertEqual(playlist.tracks[0].title, "珊瑚海")
        XCTAssertEqual(playlist.tracks[0].artist, "周杰伦 / 梁心颐")
        XCTAssertEqual(playlist.tracks[0].album, "十一月的萧邦")
        XCTAssertEqual(playlist.tracks[0].durationSeconds, 254)
    }

    func testDecodeJSONPAndMusicuFallbackSchema() throws {
        let jsonp = """
        MusicJsonCallback({"code":0,"cdlist":[{"dissname":"JSONP 歌单","songlist":[{"songname":"晴天","singer":[{"name":"周杰伦"}],"interval":269}]}]});
        """
        let p1 = try QQPlaylistJSONDecoder.decodeDirectAPIResponse(Data(jsonp.utf8))
        XCTAssertEqual(p1.title, "JSONP 歌单")
        XCTAssertEqual(p1.tracks.first?.title, "晴天")

        let musicuJSON = """
        {
          "code": 0,
          "req_0": {
            "code": 0,
            "data": {
              "dirinfo": {
                "id": 99887766,
                "title": "Musicu 歌单",
                "picurl": "//y.gtimg.cn/cover.jpg"
              },
              "songlist": [
                {
                  "name": "浮夸",
                  "mid": "m123",
                  "singer": [{ "name": "陈奕迅" }],
                  "album": { "name": "U87" },
                  "interval": 284
                }
              ]
            }
          }
        }
        """
        let p2 = try QQPlaylistJSONDecoder.decodeDirectAPIResponse(Data(musicuJSON.utf8))
        XCTAssertEqual(p2.playlistID, "99887766")
        XCTAssertEqual(p2.title, "Musicu 歌单")
        XCTAssertEqual(p2.coverURL?.absoluteString, "https://y.gtimg.cn/cover.jpg")
        XCTAssertEqual(p2.tracks.first?.album, "U87")
    }

    func testDirectAPIFailureTriggersCanonicalWebViewFallback() async {
        let client = MockQQHTTPClient { url in
            if url.host == "c6.y.qq.com" {
                let redirected = URL(string: "https://y.qq.com/n/ryqq/playlist/8801234567")!
                return QQHTTPResponse(data: Data(), statusCode: 200, finalURL: redirected, redirectChain: [url, redirected])
            }
            return QQHTTPResponse(data: Data("{\"code\":-1}".utf8), statusCode: 403, finalURL: url)
        }

        let resolver = QQLinkResolver(httpClient: client)
        do {
            _ = try await resolver.resolveAndFetch(from: "https://c6.y.qq.com/base/fcgi-bin/u?__=abc")
            XCTFail("Expected requiresWebViewFallback error")
        } catch let error as PlaylistParseError {
            XCTAssertEqual(
                error,
                .requiresWebViewFallback(url: URL(string: "https://i.y.qq.com/n2/m/share/details/taoge.html?id=8801234567")!)
            )
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    // MARK: - Way B: WebView JS Payload & Bundled Script

    func testDecodeWebViewPayloadAndDeduplication() throws {
        let payload: [String: Any] = [
            "status": "success",
            "source": "dom",
            "playlistId": "8801234567",
            "title": "通勤必备 &amp; 放松",
            "coverURL": "//y.gtimg.cn/test.jpg",
            "tracks": [
                ["title": "晴天", "artist": "周杰伦", "album": "叶惠美", "duration": "04:29", "sourceTrackID": "001"],
                ["title": "晴天", "artist": "周杰伦", "album": "叶惠美", "duration": "04:29", "sourceTrackID": "001"],
                ["title": "光年之外", "artist": "G.E.M. 邓紫棋", "duration": 235000]
            ]
        ]

        let playlist = try QQPlaylistJSONDecoder.decodeWebViewPayload(
            payload,
            fallbackURL: URL(string: "https://i.y.qq.com/n2/m/share/details/taoge.html?id=8801234567")
        )
        XCTAssertEqual(playlist.parseMethod, .webViewJS)
        XCTAssertEqual(playlist.title, "通勤必备 & 放松")
        XCTAssertEqual(playlist.coverURL?.absoluteString, "https://y.gtimg.cn/test.jpg")
        XCTAssertEqual(playlist.tracks.count, 2)
        XCTAssertEqual(playlist.tracks[0].durationSeconds, 269)
        XCTAssertEqual(playlist.tracks[1].durationSeconds, 235)
    }

    @MainActor
    func testBundledExtractionScriptExistsAndIsNonEmpty() throws {
        let script = try QQWebViewExtractor.loadExtractionScript(bundle: Bundle(for: QQWebViewExtractor.self))
        XCTAssertTrue(script.contains("__playlistBridgeExtract"))
    }

    // MARK: - Way C: Plain Text & CSV Parsing

    func testPlainTextParserDelimitersColumnOrderAndSafeNumberStripping() throws {
        let parser = PlainTextPlaylistParser()

        let text = """
        # Comment line
        1. 1989 - Taylor Swift
        02、T-Shirt - Migos
        [3] 晴天 - 周杰伦 - 叶惠美 - 04:29
        """
        let p1 = try parser.parse(text, options: .default)
        XCTAssertEqual(p1.parseMethod, .plainText)
        XCTAssertEqual(p1.tracks.count, 3)
        XCTAssertEqual(p1.tracks[0].title, "1989")
        XCTAssertEqual(p1.tracks[0].artist, "Taylor Swift")
        XCTAssertEqual(p1.tracks[1].title, "T-Shirt")
        XCTAssertEqual(p1.tracks[1].artist, "Migos")
        XCTAssertEqual(p1.tracks[2].title, "晴天")
        XCTAssertEqual(p1.tracks[2].artist, "周杰伦")
        XCTAssertEqual(p1.tracks[2].album, "叶惠美")
        XCTAssertEqual(p1.tracks[2].durationSeconds, 269)

        let artistFirst = "周杰伦 | 晴天\n陈奕迅 | 浮夸"
        let p2 = try parser.parse(
            artistFirst,
            options: PlainTextParseOptions(delimiter: "|", columnOrder: .artistThenTitle, stripLeadingTrackNumbers: true)
        )
        XCTAssertEqual(p2.tracks[0].title, "晴天")
        XCTAssertEqual(p2.tracks[0].artist, "周杰伦")

        let csv = """
        Title,Artist,Album
        "Hello, Goodbye",The Beatles,Magical Mystery Tour
        """
        let p3 = try parser.parse(
            csv,
            options: PlainTextParseOptions(delimiter: ",", columnOrder: .titleThenArtist, stripLeadingTrackNumbers: true)
        )
        XCTAssertEqual(p3.tracks.count, 1)
        XCTAssertEqual(p3.tracks[0].title, "Hello, Goodbye")
        XCTAssertEqual(p3.tracks[0].artist, "The Beatles")
        XCTAssertEqual(p3.tracks[0].album, "Magical Mystery Tour")
    }
}
