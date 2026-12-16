import Foundation

public enum DestinationAuthState: Equatable, Sendable {
    case authorized(accountDisplayName: String?)
    case notDetermined
    case denied
    case subscriptionRequired
    case cloudLibraryDisabled
    case testModeReadOnly
    case tokenExpired

    public var isReadyForWrite: Bool {
        if case .authorized = self {
            return true
        }
        return false
    }

    public var localizationKey: String {
        switch self {
        case .authorized: return "auth.state.authorized"
        case .notDetermined: return "auth.state.notDetermined"
        case .denied: return "auth.state.denied"
        case .subscriptionRequired: return "auth.state.subscriptionRequired"
        case .cloudLibraryDisabled: return "auth.state.cloudLibraryDisabled"
        case .testModeReadOnly: return "auth.state.testModeReadOnly"
        case .tokenExpired: return "auth.state.tokenExpired"
        }
    }
}

public struct DestinationSearchQuery: Hashable, Sendable {
    public let sourceTrack: SourceTrack
    public let normalizedTrack: NormalizedTrack
    public let customKeyword: String?
    public let allowFallbackAPI: Bool

    public init(
        sourceTrack: SourceTrack,
        normalizedTrack: NormalizedTrack,
        customKeyword: String? = nil,
        allowFallbackAPI: Bool = true
    ) {
        self.sourceTrack = sourceTrack
        self.normalizedTrack = normalizedTrack
        self.customKeyword = customKeyword
        self.allowFallbackAPI = allowFallbackAPI
    }
}

public struct DestinationSearchResponse: Sendable {
    public let candidates: [PlatformCandidate]
    public let searchSource: SearchSource
    public let consumedOfficialQuotaUnits: Int

    public init(
        candidates: [PlatformCandidate],
        searchSource: SearchSource,
        consumedOfficialQuotaUnits: Int = 0
    ) {
        self.candidates = candidates
        self.searchSource = searchSource
        self.consumedOfficialQuotaUnits = consumedOfficialQuotaUnits
    }
}

public struct DestinationPlaylistSummary: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let trackCount: Int?
    public let privacy: PlaylistPrivacy?
    public let canEdit: Bool

    public init(
        id: String,
        title: String,
        trackCount: Int? = nil,
        privacy: PlaylistPrivacy? = nil,
        canEdit: Bool = true
    ) {
        self.id = id
        self.title = title
        self.trackCount = trackCount
        self.privacy = privacy
        self.canEdit = canEdit
    }
}

public struct CreatePlaylistRequest: Sendable {
    public let name: String
    public let description: String
    public let privacy: PlaylistPrivacy
    public let initialItems: [ExportTrackItem]

    public init(
        name: String,
        description: String,
        privacy: PlaylistPrivacy = .private,
        initialItems: [ExportTrackItem] = []
    ) {
        self.name = name
        self.description = description
        self.privacy = privacy
        self.initialItems = initialItems
    }
}

public struct CreatePlaylistOutcome: Sendable {
    public let playlist: DestinationPlaylistSummary
    public let initialBatchOutcome: BatchWriteOutcome?

    public init(
        playlist: DestinationPlaylistSummary,
        initialBatchOutcome: BatchWriteOutcome? = nil
    ) {
        self.playlist = playlist
        self.initialBatchOutcome = initialBatchOutcome
    }
}

public struct ExportTrackItem: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public let sourceTitle: String
    public let sourceArtist: String
    public let platformItemID: String
    public let candidateTitle: String
    public let candidateArtist: String
    public let externalURL: URL?

    public init(
        id: UUID,
        sourceTitle: String,
        sourceArtist: String,
        platformItemID: String,
        candidateTitle: String,
        candidateArtist: String,
        externalURL: URL? = nil
    ) {
        self.id = id
        self.sourceTitle = sourceTitle
        self.sourceArtist = sourceArtist
        self.platformItemID = platformItemID
        self.candidateTitle = candidateTitle
        self.candidateArtist = candidateArtist
        self.externalURL = externalURL
    }
}

public enum TrackWriteEvent: Sendable {
    case trackSucceeded(item: ExportTrackItem, index: Int)
    case trackFailed(item: ExportTrackItem, index: Int, reason: String)
}

public enum BatchWriteOutcome: Equatable, Sendable {
    case completed(writtenCount: Int, failures: [TrackExportFailure])
    case pausedForQuota(lastProcessedIndex: Int, failures: [TrackExportFailure])
    case pausedForAuthorization(lastProcessedIndex: Int, message: String)
}

public enum MusicDestinationError: Error, LocalizedError, Sendable {
    case readOnlyTestMode
    case unauthorized(String)
    case networkFailure(String)
    case playlistNotFound(String)
    case invalidConfiguration(String)

    public var errorDescription: String? {
        switch self {
        case .readOnlyTestMode:
            return "Read-only test mode does not support writing playlists."
        case .unauthorized(let message):
            return message
        case .networkFailure(let message):
            return message
        case .playlistNotFound(let id):
            return "Playlist not found: \(id)"
        case .invalidConfiguration(let message):
            return message
        }
    }
}

public protocol MusicDestinationService: Sendable {
    var platform: MusicPlatform { get }
    var capabilities: DestinationCapabilities { get }

    func authorizationState() async -> DestinationAuthState
    func authorize() async throws -> DestinationAuthState
    func signOut() async throws
    func searchTrack(query: DestinationSearchQuery, limit: Int) async throws -> DestinationSearchResponse
    func fetchEditablePlaylists() async throws -> [DestinationPlaylistSummary]
    func createPlaylist(request: CreatePlaylistRequest) async throws -> CreatePlaylistOutcome
    func appendTracks(
        _ items: [ExportTrackItem],
        to playlistID: String,
        onProgress: @escaping @Sendable (TrackWriteEvent) async -> Void
    ) async throws -> BatchWriteOutcome
}
