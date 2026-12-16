import XCTest
@testable import PlaylistBridge

final class QQPlaylistDescriptionAndFallbackTests: XCTestCase {
    func testCleanDescriptionConvertsBRTagsAndEntitiesIntoNewlines() {
        let raw = "Line 1&amp;More<br>Line 2<br/>Line 3<BR />Line 4 &quot;Quoted&quot; &#39;Single&#39;&nbsp;Space &lt;br&gt;Line 5"
        let cleaned = QQPlaylistJSONDecoder.cleanDescription(raw)
        XCTAssertEqual(
            cleaned,
            "Line 1&More\nLine 2\nLine 3\nLine 4 \"Quoted\" 'Single' Space\nLine 5"
        )
    }

    func testConnectionResetSilentlyFallsBackToWebView() async {
        let client = ConnectionResetQQHTTPClient()
        let resolver = QQLinkResolver(httpClient: client)

        do {
            _ = try await resolver.resolveAndFetch(from: "https://c6.y.qq.com/base/fcgi-bin/u?__=abc12345")
            XCTFail("Expected requiresWebViewFallback when direct fetch/redirect hits connection reset.")
        } catch let error as PlaylistParseError {
            if case .requiresWebViewFallback = error {
                // Expected smooth fallback trigger
            } else {
                XCTFail("Unexpected PlaylistParseError: \(error)")
            }
        } catch {
            XCTFail("Unexpected non-PlaylistParseError: \(error)")
        }
    }
}

private struct ConnectionResetQQHTTPClient: QQHTTPClient {
    func get(url: URL, headers: [String: String], maxRedirects: Int) async throws -> QQHTTPResponse {
        throw URLError(.networkConnectionLost)
    }
}
