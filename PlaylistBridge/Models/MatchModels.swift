import Foundation

public struct TrackIntentFlags: Codable, Hashable, Sendable {
    public let wantsLive: Bool
    public let wantsInstrumental: Bool
    public let wantsRemix: Bool
    public let wantsCover: Bool
    public let wantsDJ: Bool

    public static let none = TrackIntentFlags(
        wantsLive: false,
        wantsInstrumental: false,
        wantsRemix: false,
        wantsCover: false,
        wantsDJ: false
    )

    public init(
        wantsLive: Bool,
        wantsInstrumental: Bool,
        wantsRemix: Bool,
        wantsCover: Bool,
        wantsDJ: Bool
    ) {
        self.wantsLive = wantsLive
        self.wantsInstrumental = wantsInstrumental
        self.wantsRemix = wantsRemix
        self.wantsCover = wantsCover
        self.wantsDJ = wantsDJ
    }
}

public struct NormalizedTrack: Codable, Hashable, Sendable {
    public let sourceTrackID: UUID
    public let originalTitle: String
    public let cleanTitle: String
    public let simplifiedTitle: String
    public let traditionalTitle: String
    public let artists: [String]
    public let primaryArtist: String
    public let simplifiedArtists: [String]
    public let traditionalArtists: [String]
    public let intentFlags: TrackIntentFlags

    public init(
        sourceTrackID: UUID,
        originalTitle: String,
        cleanTitle: String,
        simplifiedTitle: String,
        traditionalTitle: String,
        artists: [String],
        primaryArtist: String,
        simplifiedArtists: [String],
        traditionalArtists: [String],
        intentFlags: TrackIntentFlags = .none
    ) {
        self.sourceTrackID = sourceTrackID
        self.originalTitle = originalTitle
        self.cleanTitle = cleanTitle
        self.simplifiedTitle = simplifiedTitle
        self.traditionalTitle = traditionalTitle
        self.artists = artists
        self.primaryArtist = primaryArtist
        self.simplifiedArtists = simplifiedArtists
        self.traditionalArtists = traditionalArtists
        self.intentFlags = intentFlags
    }

    /// Generates deduplicated prioritized search queries combining clean title + Simplified/Traditional variants.
    public var searchQueries: [String] {
        let simpArtist = simplifiedArtists.first ?? primaryArtist
        let tradArtist = traditionalArtists.first ?? primaryArtist

        var rawCandidates: [String] = []
        if !primaryArtist.isEmpty {
            rawCandidates.append("\(cleanTitle) \(primaryArtist)")
            rawCandidates.append("\(traditionalTitle) \(tradArtist)")
            rawCandidates.append("\(simplifiedTitle) \(simpArtist)")
        } else {
            rawCandidates.append(cleanTitle)
            rawCandidates.append(traditionalTitle)
            rawCandidates.append(simplifiedTitle)
        }
        rawCandidates.append(cleanTitle)

        var seen: Set<String> = []
        var unique: [String] = []
        for candidate in rawCandidates {
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
            unique.append(trimmed)
        }
        return unique
    }
}

public enum CandidateTrackKind: String, Codable, Hashable, Sendable {
    case officialAudio
    case officialVideo
    case userGenerated
    case unknown

    public var localizationKey: String {
        switch self {
        case .officialAudio: return "candidate.kind.officialAudio"
        case .officialVideo: return "candidate.kind.officialVideo"
        case .userGenerated: return "candidate.kind.userGenerated"
        case .unknown: return "candidate.kind.unknown"
        }
    }
}

public enum SearchSource: String, Codable, Hashable, Sendable {
    case musicKit
    case iTunesPublicAPI
    case youtubeInnerTube
    case youtubeDataAPI
    case mock

    public var displayBadge: String {
        switch self {
        case .musicKit: return "MusicKit"
        case .iTunesPublicAPI: return "iTunes API"
        case .youtubeInnerTube: return "InnerTube"
        case .youtubeDataAPI: return "Data API v3"
        case .mock: return "Mock"
        }
    }
}

public struct MatchScoreBreakdown: Codable, Hashable, Sendable {
    public let titleScore: Int
    public let artistScore: Int
    public let durationScore: Int
    public let penalty: Int
    public let bonus: Int
    public let totalScore: Int

    public init(
        titleScore: Int,
        artistScore: Int,
        durationScore: Int,
        penalty: Int,
        bonus: Int,
        totalScore: Int
    ) {
        self.titleScore = titleScore
        self.artistScore = artistScore
        self.durationScore = durationScore
        self.penalty = penalty
        self.bonus = bonus
        self.totalScore = totalScore
    }
}

public struct PlatformCandidate: Identifiable, Codable, Hashable, Sendable {
    public var id: String { "\(platform.rawValue):\(platformItemID)" }
    public let platform: MusicPlatform
    public let platformItemID: String
    public let title: String
    public let artist: String
    public let albumOrChannel: String?
    public let durationSeconds: Int?
    public let artworkURL: URL?
    public let externalURL: URL?
    public let trackKind: CandidateTrackKind
    public let searchSource: SearchSource
    public let scoreBreakdown: MatchScoreBreakdown

    public init(
        platform: MusicPlatform,
        platformItemID: String,
        title: String,
        artist: String,
        albumOrChannel: String? = nil,
        durationSeconds: Int? = nil,
        artworkURL: URL? = nil,
        externalURL: URL? = nil,
        trackKind: CandidateTrackKind = .unknown,
        searchSource: SearchSource,
        scoreBreakdown: MatchScoreBreakdown
    ) {
        self.platform = platform
        self.platformItemID = platformItemID
        self.title = title
        self.artist = artist
        self.albumOrChannel = albumOrChannel
        self.durationSeconds = durationSeconds
        self.artworkURL = artworkURL
        self.externalURL = externalURL
        self.trackKind = trackKind
        self.searchSource = searchSource
        self.scoreBreakdown = scoreBreakdown
    }

    public func withScoreBreakdown(_ newBreakdown: MatchScoreBreakdown) -> PlatformCandidate {
        PlatformCandidate(
            platform: platform,
            platformItemID: platformItemID,
            title: title,
            artist: artist,
            albumOrChannel: albumOrChannel,
            durationSeconds: durationSeconds,
            artworkURL: artworkURL,
            externalURL: externalURL,
            trackKind: trackKind,
            searchSource: searchSource,
            scoreBreakdown: newBreakdown
        )
    }

    public var formattedDuration: String? {
        guard let durationSeconds, durationSeconds >= 0 else { return nil }
        return String(format: "%d:%02d", durationSeconds / 60, durationSeconds % 60)
    }
}

public enum MatchBucket: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case exact
    case probable
    case unmatched

    public var id: String { rawValue }

    public static func from(score: Int) -> MatchBucket {
        if score >= 85 { return .exact }
        if score >= 50 { return .probable }
        return .unmatched
    }

    public var localizationKey: String {
        switch self {
        case .exact: return "review.bucket.exact"
        case .probable: return "review.bucket.probable"
        case .unmatched: return "review.bucket.unmatched"
        }
    }
}

public struct TrackMatchResult: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public let platform: MusicPlatform
    public let sourceTrack: SourceTrack
    public let normalizedTrack: NormalizedTrack
    public var candidates: [PlatformCandidate]
    public var selectedCandidateID: String?
    public var isEnabledForExport: Bool
    public var manualSearchQuery: String?
    public var errorMessage: String?

    public init(
        id: UUID? = nil,
        platform: MusicPlatform,
        sourceTrack: SourceTrack,
        normalizedTrack: NormalizedTrack,
        candidates: [PlatformCandidate],
        selectedCandidateID: String? = nil,
        isEnabledForExport: Bool? = nil,
        manualSearchQuery: String? = nil,
        errorMessage: String? = nil
    ) {
        self.id = id ?? sourceTrack.id
        self.platform = platform
        self.sourceTrack = sourceTrack
        self.normalizedTrack = normalizedTrack
        self.candidates = Array(candidates.prefix(5))
        let defaultSelected = selectedCandidateID ?? candidates.first?.id
        self.selectedCandidateID = defaultSelected
        if let explicitEnabled = isEnabledForExport {
            self.isEnabledForExport = explicitEnabled
        } else if let topScore = candidates.first?.scoreBreakdown.totalScore {
            self.isEnabledForExport = topScore >= 85
        } else {
            self.isEnabledForExport = false
        }
        self.manualSearchQuery = manualSearchQuery
        self.errorMessage = errorMessage
    }

    public var selectedCandidate: PlatformCandidate? {
        guard let selectedCandidateID else { return nil }
        return candidates.first { $0.id == selectedCandidateID }
    }

    public var bestScore: Int {
        selectedCandidate?.scoreBreakdown.totalScore ?? candidates.first?.scoreBreakdown.totalScore ?? 0
    }

    public var bucket: MatchBucket {
        MatchBucket.from(score: bestScore)
    }
}
