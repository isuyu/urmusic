import Foundation

public struct OAuthTokenPair: Codable, Hashable, Sendable {
    public let accessToken: String
    public let refreshToken: String?
    public let expiresAt: Date
    public let scope: String?

    public init(
        accessToken: String,
        refreshToken: String?,
        expiresAt: Date,
        scope: String? = nil
    ) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.scope = scope
    }

    public func isExpiringSoon(within margin: TimeInterval = 300) -> Bool {
        Date().addingTimeInterval(margin) >= expiresAt
    }
}

public protocol TokenStoring: Sendable {
    func saveTokens(_ tokens: OAuthTokenPair, for accountKey: String) async throws
    func loadTokens(for accountKey: String) async throws -> OAuthTokenPair?
    func deleteTokens(for accountKey: String) async throws
}
