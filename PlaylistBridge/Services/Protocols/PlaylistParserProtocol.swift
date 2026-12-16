import Foundation

public enum PlaylistParseError: Error, Equatable, Sendable {
    case emptyInput
    case noValidURLFound
    case requiresWebViewFallback(url: URL)
    case noTracksExtracted
    case invalidPlainTextFormat
    case networkError(String)
}

public protocol PlaylistParserProtocol: Sendable {
    func parseFromShareText(_ text: String) async throws -> SourcePlaylist
    func parseWithWebViewFallback(url: URL) async throws -> SourcePlaylist
    func parsePlainText(_ text: String, options: PlainTextParseOptions) throws -> SourcePlaylist
}
