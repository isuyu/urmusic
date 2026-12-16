import Foundation

/// Reads xcconfig-injected values from Info.plist without hardcoding secrets in Swift source.
public struct AppConfig: Sendable {
    public let googleClientID: String
    public let googleReversedClientID: String
    public let googleRedirectURI: String

    public init(bundle: Bundle = .main) {
        let info = bundle.infoDictionary ?? [:]
        self.googleClientID = Self.cleanValue(info["GOOGLE_OAUTH_CLIENT_ID"] as? String)
        self.googleReversedClientID = Self.cleanValue(info["GOOGLE_OAUTH_REVERSED_CLIENT_ID"] as? String)
        self.googleRedirectURI = Self.cleanValue(info["GOOGLE_OAUTH_REDIRECT_URI"] as? String)
    }

    public var isGoogleOAuthConfigured: Bool {
        !googleClientID.isEmpty
            && !googleClientID.contains("YOUR_GOOGLE_IOS_CLIENT_ID")
            && !googleClientID.hasPrefix("$(")
            && !googleReversedClientID.isEmpty
            && !googleReversedClientID.hasPrefix("$(")
            && !googleRedirectURI.isEmpty
            && !googleRedirectURI.hasPrefix("$(")
    }

    private static func cleanValue(_ raw: String?) -> String {
        (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
