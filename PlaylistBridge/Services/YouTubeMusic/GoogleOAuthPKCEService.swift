import AuthenticationServices
import CryptoKit
import Foundation
import Security
import UIKit

public enum GoogleOAuthError: LocalizedError, Equatable, Sendable {
    case missingConfiguration
    case invalidConfiguration(String)
    case userCancelled
    case stateMismatch
    case missingAuthorizationCode
    case authorizationError(String)
    case invalidCallback(String)
    case tokenExchangeFailed(String)
    case refreshTokenMissing
    case refreshTokenExpired
    case sessionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .missingConfiguration:
            return "Google OAuth Client ID is not configured in Config.xcconfig / Info.plist."
        case .invalidConfiguration(let detail):
            return "Invalid Google OAuth configuration: \(detail)"
        case .userCancelled:
            return "Google sign-in was cancelled."
        case .stateMismatch:
            return "OAuth state validation failed."
        case .missingAuthorizationCode:
            return "Google authorization callback did not include an authorization code."
        case .authorizationError(let code):
            return "Google authorization failed: \(code)"
        case .invalidCallback(let detail):
            return "Invalid Google OAuth callback: \(detail)"
        case .tokenExchangeFailed(let detail):
            return "Google OAuth token exchange failed: \(detail)"
        case .refreshTokenMissing:
            return "No refresh token available. Please sign in with Google again."
        case .refreshTokenExpired:
            return "Google session expired. Please sign in with Google again."
        case .sessionFailed(let detail):
            return "Unable to complete Google sign-in session: \(detail)"
        }
    }
}

public protocol GoogleOAuthProviding: Sendable {
    var isConfigured: Bool { get }
    func currentTokens() async throws -> OAuthTokenPair?
    func authorize() async throws -> OAuthTokenPair
    func validAccessToken(forceRefresh: Bool) async throws -> String
    func updateAccountDisplayName(_ displayName: String?) async throws
    func signOut() async
}

public actor GoogleOAuthPKCEService: GoogleOAuthProviding {
    public static let defaultScope = "https://www.googleapis.com/auth/youtube"
    public static let defaultAccountKey = "google_youtube_oauth"

    private static let authorizationEndpoint = "https://accounts.google.com/o/oauth2/v2/auth"
    private static let tokenEndpoint = URL(string: "https://oauth2.googleapis.com/token")!
    private static let revokeEndpoint = URL(string: "https://oauth2.googleapis.com/revoke")!

    private let config: AppConfig
    private let tokenStore: any TokenStoring
    private let transport: any HTTPTransport
    private let accountKey: String
    private let scope: String
    private let webAuthenticator: (@Sendable (URL, String) async throws -> URL)?

    private var activeRefreshTask: Task<OAuthTokenPair, Error>?

    public nonisolated var isConfigured: Bool {
        config.isGoogleOAuthConfigured
    }

    public init(
        config: AppConfig,
        tokenStore: any TokenStoring = KeychainTokenStore(),
        transport: any HTTPTransport = URLSessionHTTPTransport(),
        accountKey: String = GoogleOAuthPKCEService.defaultAccountKey,
        scope: String = GoogleOAuthPKCEService.defaultScope,
        webAuthenticator: (@Sendable (URL, String) async throws -> URL)? = nil
    ) {
        self.config = config
        self.tokenStore = tokenStore
        self.transport = transport
        self.accountKey = accountKey
        self.scope = scope
        self.webAuthenticator = webAuthenticator
    }

    public func currentTokens() async throws -> OAuthTokenPair? {
        try await tokenStore.loadTokens(for: accountKey)
    }

    public func updateAccountDisplayName(_ displayName: String?) async throws {
        guard let current = try await tokenStore.loadTokens(for: accountKey) else { return }
        let updated = current.updatingDisplayName(displayName)
        try await tokenStore.saveTokens(updated, for: accountKey)
    }

    public func authorize() async throws -> OAuthTokenPair {
        guard config.isGoogleOAuthConfigured else {
            throw GoogleOAuthError.missingConfiguration
        }

        let callbackScheme = try Self.callbackScheme(from: config)
        let verifier = Self.generateCodeVerifier()
        let challenge = Self.codeChallenge(for: verifier)
        let state = Self.generateCodeVerifier(byteCount: 24)
        let authURL = try Self.buildAuthorizationURL(
            config: config,
            codeChallenge: challenge,
            state: state,
            scope: scope
        )

        let callbackURL: URL
        if let webAuthenticator {
            callbackURL = try await webAuthenticator(authURL, callbackScheme)
        } else {
            callbackURL = try await Self.runASWebAuthenticationSession(
                authURL: authURL,
                callbackScheme: callbackScheme
            )
        }

        let authCode = try Self.parseCallbackURL(callbackURL, expectedState: state)
        let tokens = try await exchangeAuthorizationCode(authCode, codeVerifier: verifier)
        try await tokenStore.saveTokens(tokens, for: accountKey)
        return tokens
    }

    public func validAccessToken(forceRefresh: Bool = false) async throws -> String {
        guard let existing = try await tokenStore.loadTokens(for: accountKey) else {
            throw GoogleOAuthError.refreshTokenMissing
        }

        if !forceRefresh && !existing.isExpiringSoon(within: 180) {
            return existing.accessToken
        }

        let refreshed = try await singleFlightRefresh(existingTokens: existing)
        return refreshed.accessToken
    }

    public func signOut() async {
        activeRefreshTask?.cancel()
        activeRefreshTask = nil

        let existing = try? await tokenStore.loadTokens(for: accountKey)
        try? await tokenStore.deleteTokens(for: accountKey)

        if let tokenToRevoke = existing?.refreshToken ?? existing?.accessToken, !tokenToRevoke.isEmpty {
            var request = URLRequest(url: Self.revokeEndpoint)
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
            request.httpBody = Self.formURLEncodedBody([("token", tokenToRevoke)])
            _ = try? await transport.data(for: request)
        }
    }

    // MARK: - Token Requests

    private func singleFlightRefresh(existingTokens: OAuthTokenPair) async throws -> OAuthTokenPair {
        if let activeRefreshTask {
            return try await activeRefreshTask.value
        }

        guard let refreshToken = existingTokens.refreshToken, !refreshToken.isEmpty else {
            throw GoogleOAuthError.refreshTokenMissing
        }
        guard config.isGoogleOAuthConfigured else {
            throw GoogleOAuthError.missingConfiguration
        }

        let task = Task<OAuthTokenPair, Error> {
            try await self.performTokenRefresh(
                refreshToken: refreshToken,
                existingDisplayName: existingTokens.accountDisplayName,
                existingScope: existingTokens.scope
            )
        }
        activeRefreshTask = task
        defer { activeRefreshTask = nil }

        let updated = try await task.value
        try await tokenStore.saveTokens(updated, for: accountKey)
        return updated
    }

    private func exchangeAuthorizationCode(
        _ code: String,
        codeVerifier: String
    ) async throws -> OAuthTokenPair {
        var request = URLRequest(url: Self.tokenEndpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.formURLEncodedBody([
            ("client_id", config.googleClientID),
            ("code", code),
            ("code_verifier", codeVerifier),
            ("grant_type", "authorization_code"),
            ("redirect_uri", config.googleRedirectURI)
        ])

        let (data, response) = try await transport.data(for: request)
        return try Self.decodeTokenResponse(
            data: data,
            response: response,
            fallbackRefreshToken: nil,
            fallbackScope: scope,
            fallbackDisplayName: nil
        )
    }

    private func performTokenRefresh(
        refreshToken: String,
        existingDisplayName: String?,
        existingScope: String?
    ) async throws -> OAuthTokenPair {
        var request = URLRequest(url: Self.tokenEndpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.formURLEncodedBody([
            ("client_id", config.googleClientID),
            ("grant_type", "refresh_token"),
            ("refresh_token", refreshToken)
        ])

        let (data, response) = try await transport.data(for: request)
        return try Self.decodeTokenResponse(
            data: data,
            response: response,
            fallbackRefreshToken: refreshToken,
            fallbackScope: existingScope ?? scope,
            fallbackDisplayName: existingDisplayName
        )
    }

    // MARK: - Pure Static PKCE & Encoding Helpers

    nonisolated public static func generateCodeVerifier(byteCount: Int = 32) -> String {
        var bytes = [UInt8](repeating: 0, count: max(32, byteCount))
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status == errSecSuccess {
            return base64URLEncode(Data(bytes))
        }
        var fallback = [UInt8]()
        fallback.reserveCapacity(bytes.count)
        for _ in 0..<bytes.count {
            fallback.append(UInt8.random(in: 0...255))
        }
        return base64URLEncode(Data(fallback))
    }

    nonisolated public static func codeChallenge(for verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return base64URLEncode(Data(digest))
    }

    nonisolated public static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    nonisolated public static func callbackScheme(from config: AppConfig) throws -> String {
        if let scheme = URL(string: config.googleRedirectURI)?.scheme, !scheme.isEmpty {
            return scheme
        }
        if !config.googleReversedClientID.isEmpty {
            return config.googleReversedClientID
        }
        throw GoogleOAuthError.invalidConfiguration("Missing redirect URI scheme.")
    }

    nonisolated public static func buildAuthorizationURL(
        config: AppConfig,
        codeChallenge: String,
        state: String,
        scope: String = defaultScope
    ) throws -> URL {
        guard config.isGoogleOAuthConfigured else {
            throw GoogleOAuthError.missingConfiguration
        }
        guard var components = URLComponents(string: authorizationEndpoint) else {
            throw GoogleOAuthError.invalidConfiguration("Bad authorization endpoint.")
        }
        components.queryItems = [
            URLQueryItem(name: "client_id", value: config.googleClientID),
            URLQueryItem(name: "redirect_uri", value: config.googleRedirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: scope),
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "select_account consent")
        ]
        guard let url = components.url else {
            throw GoogleOAuthError.invalidConfiguration("Failed to build OAuth URL.")
        }
        return url
    }

    nonisolated public static func parseCallbackURL(_ url: URL, expectedState: String) throws -> String {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw GoogleOAuthError.invalidCallback("Malformed redirect URL.")
        }
        let items = components.queryItems ?? []
        if let errorCode = items.first(where: { $0.name == "error" })?.value, !errorCode.isEmpty {
            if errorCode == "access_denied" {
                throw GoogleOAuthError.userCancelled
            }
            let detail = items.first(where: { $0.name == "error_description" })?.value
            throw GoogleOAuthError.authorizationError(detail ?? errorCode)
        }
        let returnedState = items.first(where: { $0.name == "state" })?.value
        guard returnedState == expectedState else {
            throw GoogleOAuthError.stateMismatch
        }
        guard let code = items.first(where: { $0.name == "code" })?.value, !code.isEmpty else {
            throw GoogleOAuthError.missingAuthorizationCode
        }
        return code
    }

    nonisolated public static func formURLEncodedBody(_ items: [(String, String)]) -> Data {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&=?/")
        let encoded = items.map { key, value -> String in
            let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(k)=\(v)"
        }.joined(separator: "&")
        return Data(encoded.utf8)
    }

    nonisolated public static func decodeTokenResponse(
        data: Data,
        response: URLResponse,
        fallbackRefreshToken: String?,
        fallbackScope: String?,
        fallbackDisplayName: String?
    ) throws -> OAuthTokenPair {
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 200
        if !(200..<300).contains(statusCode) {
            if let errorPayload = try? JSONDecoder().decode(GoogleTokenErrorResponse.self, from: data) {
                if errorPayload.error == "invalid_grant" {
                    throw GoogleOAuthError.refreshTokenExpired
                }
                let message = errorPayload.errorDescription ?? errorPayload.error
                throw GoogleOAuthError.tokenExchangeFailed("HTTP \(statusCode): \(message)")
            }
            let raw = String(data: data, encoding: .utf8) ?? "Unknown error"
            throw GoogleOAuthError.tokenExchangeFailed("HTTP \(statusCode): \(raw)")
        }

        let decoded: GoogleTokenSuccessResponse
        do {
            decoded = try JSONDecoder().decode(GoogleTokenSuccessResponse.self, from: data)
        } catch {
            throw GoogleOAuthError.tokenExchangeFailed("Malformed JSON response.")
        }

        let expiresIn = TimeInterval(max(60, decoded.expiresIn ?? 3600))
        return OAuthTokenPair(
            accessToken: decoded.accessToken,
            refreshToken: decoded.refreshToken ?? fallbackRefreshToken,
            expiresAt: Date().addingTimeInterval(expiresIn),
            scope: decoded.scope ?? fallbackScope,
            accountDisplayName: fallbackDisplayName
        )
    }

    // MARK: - ASWebAuthenticationSession Bridge

    @MainActor
    private static func runASWebAuthenticationSession(
        authURL: URL,
        callbackScheme: String
    ) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let holder = ActiveAuthSessionHolder()
            let provider = OAuthPresentationContextProvider()
            let guardFlag = OnceResumeFlag()

            let session = ASWebAuthenticationSession(
                url: authURL,
                callbackURLScheme: callbackScheme
            ) { callbackURL, error in
                Task { @MainActor in
                    holder.session = nil
                    holder.provider = nil
                }

                guard guardFlag.tryMarkResumed() else { return }

                if let error {
                    if let authError = error as? ASWebAuthenticationSessionError,
                       authError.code == .canceledLogin {
                        continuation.resume(throwing: GoogleOAuthError.userCancelled)
                    } else {
                        continuation.resume(throwing: GoogleOAuthError.sessionFailed(error.localizedDescription))
                    }
                    return
                }

                guard let callbackURL else {
                    continuation.resume(throwing: GoogleOAuthError.invalidCallback("Missing callback URL."))
                    return
                }
                continuation.resume(returning: callbackURL)
            }

            session.presentationContextProvider = provider
            session.prefersEphemeralWebBrowserSession = false
            holder.provider = provider
            holder.session = session

            if !session.start() {
                holder.session = nil
                holder.provider = nil
                if guardFlag.tryMarkResumed() {
                    continuation.resume(throwing: GoogleOAuthError.sessionFailed("Unable to start Google OAuth web session."))
                }
            }
        }
    }
}

private struct GoogleTokenSuccessResponse: Decodable {
    let accessToken: String
    let refreshToken: String?
    let expiresIn: Int?
    let scope: String?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case expiresIn = "expires_in"
        case scope
    }
}

private struct GoogleTokenErrorResponse: Decodable {
    let error: String
    let errorDescription: String?

    enum CodingKeys: String, CodingKey {
        case error
        case errorDescription = "error_description"
    }
}

@MainActor
private final class ActiveAuthSessionHolder {
    var session: ASWebAuthenticationSession?
    var provider: OAuthPresentationContextProvider?
}

@MainActor
private final class OAuthPresentationContextProvider: NSObject, ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let preferredScene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        if let window = preferredScene?.windows.first(where: { $0.isKeyWindow }) ?? preferredScene?.windows.first {
            return window
        }
        return ASPresentationAnchor()
    }
}

private final class OnceResumeFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var resumed = false

    func tryMarkResumed() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if resumed { return false }
        resumed = true
        return true
    }
}
