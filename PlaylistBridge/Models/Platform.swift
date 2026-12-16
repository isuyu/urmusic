import Foundation

public enum MusicPlatform: String, CaseIterable, Codable, CodingKeyRepresentable, Hashable, Identifiable, Sendable {
    case appleMusic
    case youtubeMusic

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .appleMusic: return "Apple Music"
        case .youtubeMusic: return "YouTube Music"
        }
    }

    public var systemImageName: String {
        switch self {
        case .appleMusic: return "music.note"
        case .youtubeMusic: return "play.rectangle.fill"
        }
    }
}

public enum PlaylistPrivacy: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case `private`
    case unlisted
    case `public`

    public var id: String { rawValue }

    public var localizationKey: String {
        switch self {
        case .private: return "privacy.private"
        case .unlisted: return "privacy.unlisted"
        case .public: return "privacy.public"
        }
    }
}

public struct DestinationCapabilities: Codable, Hashable, Sendable {
    public let supportsAppendingToExistingPlaylist: Bool
    public let supportsPrivacySelection: Bool
    public let maxBatchWriteSize: Int
    public let hasDailyWriteQuota: Bool
    public let isReadOnlyTestMode: Bool

    public init(
        supportsAppendingToExistingPlaylist: Bool,
        supportsPrivacySelection: Bool,
        maxBatchWriteSize: Int,
        hasDailyWriteQuota: Bool,
        isReadOnlyTestMode: Bool
    ) {
        self.supportsAppendingToExistingPlaylist = supportsAppendingToExistingPlaylist
        self.supportsPrivacySelection = supportsPrivacySelection
        self.maxBatchWriteSize = maxBatchWriteSize
        self.hasDailyWriteQuota = hasDailyWriteQuota
        self.isReadOnlyTestMode = isReadOnlyTestMode
    }
}
