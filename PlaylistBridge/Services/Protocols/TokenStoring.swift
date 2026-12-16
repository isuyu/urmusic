import Foundation

public struct OAuthTokenPair: Codable, Hashable, Sendable {
    public let accessToken: String
    public let refreshToken: String?
    public let expiresAt: Date
    public let scope: String?
    public let accountDisplayName: String?

    public init(
        accessToken: String,
        refreshToken: String?,
        expiresAt: Date,
        scope: String? = nil,
        accountDisplayName: String? = nil
    ) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.scope = scope
        self.accountDisplayName = accountDisplayName
    }

    public func isExpiringSoon(within margin: TimeInterval = 300) -> Bool {
        Date().addingTimeInterval(margin) >= expiresAt
    }

    public func updatingDisplayName(_ name: String?) -> OAuthTokenPair {
        OAuthTokenPair(
            accessToken: accessToken,
            refreshToken: refreshToken,
            expiresAt: expiresAt,
            scope: scope,
            accountDisplayName: name
        )
    }
}

public protocol TokenStoring: Sendable {
    func saveTokens(_ tokens: OAuthTokenPair, for accountKey: String) async throws
    func loadTokens(for accountKey: String) async throws -> OAuthTokenPair?
    func deleteTokens(for accountKey: String) async throws
}
