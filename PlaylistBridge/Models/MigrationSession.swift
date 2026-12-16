import Foundation

public enum ExportMode: Codable, Hashable, Sendable {
    case createNew
    case appendExisting(playlistID: String, title: String)
}

public enum ExportStatus: String, Codable, Hashable, Sendable {
    case idle
    case matching
    case readyForReview
    case exporting
    case pausedQuotaExceeded
    case pausedWithError
    case completed

    public var localizationKey: String {
        switch self {
        case .idle: return "status.idle"
        case .matching: return "status.matching"
        case .readyForReview: return "status.readyForReview"
        case .exporting: return "status.exporting"
        case .pausedQuotaExceeded: return "status.pausedQuotaExceeded"
        case .pausedWithError: return "status.pausedWithError"
        case .completed: return "status.completed"
        }
    }
}

public struct TrackExportFailure: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public let trackTitle: String
    public let trackArtist: String
    public let platformItemID: String?
    public let reason: String

    public init(
        id: UUID,
        trackTitle: String,
        trackArtist: String,
        platformItemID: String? = nil,
        reason: String
    ) {
        self.id = id
        self.trackTitle = trackTitle
        self.trackArtist = trackArtist
        self.platformItemID = platformItemID
        self.reason = reason
    }
}

public struct ResumeCheckpoint: Codable, Hashable, Sendable {
    public var remotePlaylistID: String?
    public var remotePlaylistTitle: String
    public var queuedItems: [ExportTrackItem]
    public var nextPendingIndex: Int
    public var succeededItemIDs: [UUID]
    public var failures: [TrackExportFailure]
    public var quotaPausedAt: Date?

    public init(
        remotePlaylistID: String? = nil,
        remotePlaylistTitle: String,
        queuedItems: [ExportTrackItem],
        nextPendingIndex: Int = 0,
        succeededItemIDs: [UUID] = [],
        failures: [TrackExportFailure] = [],
        quotaPausedAt: Date? = nil
    ) {
        self.remotePlaylistID = remotePlaylistID
        self.remotePlaylistTitle = remotePlaylistTitle
        self.queuedItems = queuedItems
        self.nextPendingIndex = nextPendingIndex
        self.succeededItemIDs = succeededItemIDs
        self.failures = failures
        self.quotaPausedAt = quotaPausedAt
    }

    public var remainingItems: [ExportTrackItem] {
        guard nextPendingIndex < queuedItems.count else { return [] }
        return Array(queuedItems[nextPendingIndex...])
    }

    public var succeededCount: Int {
        succeededItemIDs.count
    }
}

public struct PlatformExportState: Codable, Hashable, Sendable {
    public let platform: MusicPlatform
    public var exportMode: ExportMode
    public var targetPrivacy: PlaylistPrivacy
    public var status: ExportStatus
    public var matchResults: [TrackMatchResult]
    public var checkpoint: ResumeCheckpoint?
    public var officialSearchQuotaUsedCount: Int

    public init(
        platform: MusicPlatform,
        exportMode: ExportMode = .createNew,
        targetPrivacy: PlaylistPrivacy = .private,
        status: ExportStatus = .idle,
        matchResults: [TrackMatchResult] = [],
        checkpoint: ResumeCheckpoint? = nil,
        officialSearchQuotaUsedCount: Int = 0
    ) {
        self.platform = platform
        self.exportMode = exportMode
        self.targetPrivacy = targetPrivacy
        self.status = status
        self.matchResults = matchResults
        self.checkpoint = checkpoint
        self.officialSearchQuotaUsedCount = officialSearchQuotaUsedCount
    }
}

public struct MigrationSession: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var sourcePlaylist: SourcePlaylist
    public var targetPlatforms: [MusicPlatform]
    public var platformStates: [MusicPlatform: PlatformExportState]
    public let createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        sourcePlaylist: SourcePlaylist,
        targetPlatforms: [MusicPlatform],
        platformStates: [MusicPlatform: PlatformExportState] = [:],
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.sourcePlaylist = sourcePlaylist
        self.targetPlatforms = targetPlatforms
        self.platformStates = platformStates
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public var hasResumableQuotaPause: Bool {
        platformStates.values.contains { $0.status == .pausedQuotaExceeded && $0.checkpoint != nil }
    }

    public func buildExportReport(generatedAt: Date = Date()) -> ExportReport {
        let summaries: [PlatformExportSummary] = targetPlatforms.compactMap { platform in
            guard let state = platformStates[platform] else { return nil }
            let selectedCount = state.matchResults.filter { $0.isEnabledForExport && $0.selectedCandidate != nil }.count
            let succeededCount = state.checkpoint?.succeededCount ?? 0
            let failedTracks = state.checkpoint?.failures ?? []
            let unmatchedOrSkipped = state.matchResults
                .filter { !$0.isEnabledForExport || $0.selectedCandidate == nil }
                .map(\.sourceTrack)

            return PlatformExportSummary(
                platform: platform,
                playlistTitle: state.checkpoint?.remotePlaylistTitle,
                remotePlaylistID: state.checkpoint?.remotePlaylistID,
                totalSelected: selectedCount,
                succeededCount: succeededCount,
                failedTracks: failedTracks,
                unmatchedOrSkippedTracks: unmatchedOrSkipped,
                isPausedForQuota: state.status == .pausedQuotaExceeded
            )
        }

        return ExportReport(
            sessionID: id,
            sourceTitle: sourcePlaylist.title,
            generatedAt: generatedAt,
            platformSummaries: summaries
        )
    }
}

public struct PlatformExportSummary: Identifiable, Sendable {
    public var id: MusicPlatform { platform }
    public let platform: MusicPlatform
    public let playlistTitle: String?
    public let remotePlaylistID: String?
    public let totalSelected: Int
    public let succeededCount: Int
    public let failedTracks: [TrackExportFailure]
    public let unmatchedOrSkippedTracks: [SourceTrack]
    public let isPausedForQuota: Bool
}

public struct ExportReport: Sendable {
    public let sessionID: UUID
    public let sourceTitle: String
    public let generatedAt: Date
    public let platformSummaries: [PlatformExportSummary]
}
