import Foundation

/// Three-tier QQ Music playlist parser orchestrator:
/// - Tier A: Share link regex + 302 `disstid` resolution + direct API fetch (`QQLinkResolver`)
/// - Tier B: Built-in `WKWebView` + `Resources/qq_extract.js` lazy-load DOM extraction (`QQWebViewExtractor`)
/// - Tier C: Plain text / CSV flexible column & delimiter parser (`PlainTextPlaylistParser`)
public struct QQPlaylistParser: PlaylistParserProtocol {
    private let linkResolver: QQLinkResolver
    private let plainTextParser: PlainTextPlaylistParser

    public init(
        linkResolver: QQLinkResolver = QQLinkResolver(),
        plainTextParser: PlainTextPlaylistParser = PlainTextPlaylistParser()
    ) {
        self.linkResolver = linkResolver
        self.plainTextParser = plainTextParser
    }

    public func parseFromShareText(_ text: String) async throws -> SourcePlaylist {
        try await linkResolver.resolveAndFetch(from: text)
    }

    public func parseWithWebViewFallback(url: URL) async throws -> SourcePlaylist {
        try await QQWebViewExtractor.extractHeadless(url: url)
    }

    public func parsePlainText(_ text: String, options: PlainTextParseOptions) throws -> SourcePlaylist {
        try plainTextParser.parse(text, options: options)
    }
}
