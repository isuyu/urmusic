import Foundation

/// Mock destination service powering the M1 end-to-end SwiftUI workflow.
public actor MockMusicDestinationService: MusicDestinationService {
    public nonisolated let platform: MusicPlatform
    public nonisolated let capabilities: DestinationCapabilities

    private var authState: DestinationAuthState
    private var playlists: [DestinationPlaylistSummary]
    private var quotaAfterCount: Int?

    public init(
        platform: MusicPlatform,
        isReadOnlyTestMode: Bool = false,
        initialAuthState: DestinationAuthState? = nil,
        simulateQuotaAfterCount: Int? = nil
    ) {
        self.platform = platform
        self.quotaAfterCount = simulateQuotaAfterCount

        switch platform {
        case .appleMusic:
            self.capabilities = DestinationCapabilities(
                supportsAppendingToExistingPlaylist: true,
                supportsPrivacySelection: false,
                maxBatchWriteSize: 100,
                hasDailyWriteQuota: false,
                isReadOnlyTestMode: isReadOnlyTestMode
            )
            if isReadOnlyTestMode {
                self.authState = .testModeReadOnly
            } else {
                self.authState = initialAuthState ?? .authorized(accountDisplayName: "Apple Music (Mock)")
            }
            self.playlists = [
                DestinationPlaylistSummary(id: "am-pl-001", title: "深夜驾驶 · Apple Music", trackCount: 42, canEdit: true),
                DestinationPlaylistSummary(id: "am-pl-002", title: "华语经典收藏", trackCount: 118, canEdit: true)
            ]
        case .youtubeMusic:
            self.capabilities = DestinationCapabilities(
                supportsAppendingToExistingPlaylist: true,
                supportsPrivacySelection: true,
                maxBatchWriteSize: 1,
                hasDailyWriteQuota: true,
                isReadOnlyTestMode: false
            )
            self.authState = initialAuthState ?? .authorized(accountDisplayName: "YouTube (Offline Demo)")
            self.playlists = [
                DestinationPlaylistSummary(id: "PLMockYouTube001", title: "Chill Mandopop Mix", trackCount: 35, privacy: .private, canEdit: true),
                DestinationPlaylistSummary(id: "PLMockYouTube002", title: "Workout Favorites", trackCount: 64, privacy: .unlisted, canEdit: true)
            ]
        }
    }

    public func updateQuotaSimulation(limit: Int?) {
        self.quotaAfterCount = limit
    }

    public func authorizationState() async -> DestinationAuthState {
        authState
    }

    public func authorize() async throws -> DestinationAuthState {
        try await Task.sleep(nanoseconds: 250_000_000)
        if capabilities.isReadOnlyTestMode {
            authState = .testModeReadOnly
            return authState
        }
        switch platform {
        case .appleMusic:
            authState = .authorized(accountDisplayName: "Apple Music (Mock)")
        case .youtubeMusic:
            authState = .authorized(accountDisplayName: "YouTube (Offline Demo)")
        }
        return authState
    }

    public func signOut() async throws {
        authState = capabilities.isReadOnlyTestMode ? .testModeReadOnly : .notDetermined
    }

    public func searchTrack(query: DestinationSearchQuery, limit: Int) async throws -> DestinationSearchResponse {
        try await Task.sleep(nanoseconds: 120_000_000)

        let source: SearchSource = {
            switch platform {
            case .appleMusic:
                return capabilities.isReadOnlyTestMode ? .iTunesPublicAPI : .musicKit
            case .youtubeMusic:
                return query.sourceTrack.index == 6 ? .youtubeDataAPI : .youtubeInnerTube
            }
        }()

        let consumedQuota = (platform == .youtubeMusic && source == .youtubeDataAPI) ? 100 : 0

        if let custom = query.customKeyword?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            let candidates = buildManualCandidates(keyword: custom, sourceTrack: query.sourceTrack, searchSource: source)
            return DestinationSearchResponse(
                candidates: Array(candidates.prefix(limit)),
                searchSource: source,
                consumedOfficialQuotaUnits: consumedQuota
            )
        }

        let candidates = buildMockCandidates(for: query.sourceTrack, searchSource: source)
        return DestinationSearchResponse(
            candidates: Array(candidates.prefix(limit)),
            searchSource: source,
            consumedOfficialQuotaUnits: consumedQuota
        )
    }

    public func fetchEditablePlaylists() async throws -> [DestinationPlaylistSummary] {
        try await Task.sleep(nanoseconds: 150_000_000)
        return playlists
    }

    public func createPlaylist(request: CreatePlaylistRequest) async throws -> CreatePlaylistOutcome {
        if capabilities.isReadOnlyTestMode {
            throw MusicDestinationError.readOnlyTestMode
        }
        try await Task.sleep(nanoseconds: 220_000_000)
        let prefix = platform == .appleMusic ? "am-pl" : "PLMock"
        let created = DestinationPlaylistSummary(
            id: "\(prefix)-\(Int.random(in: 1000...9999))",
            title: request.name,
            trackCount: request.initialItems.count,
            privacy: platform == .youtubeMusic ? request.privacy : nil,
            canEdit: true
        )
        playlists.insert(created, at: 0)
        return CreatePlaylistOutcome(playlist: created, initialBatchOutcome: nil)
    }

    public func appendTracks(
        _ items: [ExportTrackItem],
        to playlistID: String,
        onProgress: @escaping @Sendable (TrackWriteEvent) async -> Void
    ) async throws -> BatchWriteOutcome {
        if capabilities.isReadOnlyTestMode {
            throw MusicDestinationError.readOnlyTestMode
        }

        var written = 0
        for (idx, item) in items.enumerated() {
            try Task.checkCancellation()
            if platform == .youtubeMusic, let quotaAfterCount, idx >= quotaAfterCount {
                return .pausedForQuota(lastProcessedIndex: idx, failures: [])
            }
            try await Task.sleep(nanoseconds: 90_000_000)
            written += 1
            await onProgress(.trackSucceeded(item: item, index: idx))
        }

        if let idx = playlists.firstIndex(where: { $0.id == playlistID }) {
            let old = playlists[idx]
            playlists[idx] = DestinationPlaylistSummary(
                id: old.id,
                title: old.title,
                trackCount: (old.trackCount ?? 0) + written,
                privacy: old.privacy,
                canEdit: true
            )
        }
        return .completed(writtenCount: written, failures: [])
    }

    private func buildManualCandidates(
        keyword: String,
        sourceTrack: SourceTrack,
        searchSource: SearchSource
    ) -> [PlatformCandidate] {
        let baseID = "\(platform.rawValue)-manual-\(abs(keyword.hashValue % 100000))"
        return [
            PlatformCandidate(
                platform: platform,
                platformItemID: "\(baseID)-1",
                title: keyword,
                artist: sourceTrack.artist.isEmpty ? "Official Artist" : sourceTrack.artist,
                albumOrChannel: platform == .appleMusic ? "Single" : "\(sourceTrack.artist) - Topic",
                durationSeconds: sourceTrack.durationSeconds ?? 215,
                externalURL: URL(string: platform == .appleMusic
                    ? "https://music.apple.com/song/\(baseID)-1"
                    : "https://music.youtube.com/watch?v=\(baseID)-1"),
                trackKind: .officialAudio,
                searchSource: searchSource,
                scoreBreakdown: MatchScoreBreakdown(titleScore: 42, artistScore: 30, durationScore: 18, penalty: 0, bonus: 5, totalScore: 95)
            ),
            PlatformCandidate(
                platform: platform,
                platformItemID: "\(baseID)-2",
                title: "\(keyword) (Acoustic)",
                artist: sourceTrack.artist,
                albumOrChannel: platform == .appleMusic ? "Sessions EP" : "Official Channel",
                durationSeconds: (sourceTrack.durationSeconds ?? 215) + 12,
                externalURL: URL(string: platform == .appleMusic
                    ? "https://music.apple.com/song/\(baseID)-2"
                    : "https://music.youtube.com/watch?v=\(baseID)-2"),
                trackKind: .officialVideo,
                searchSource: searchSource,
                scoreBreakdown: MatchScoreBreakdown(titleScore: 34, artistScore: 30, durationScore: 10, penalty: 0, bonus: 0, totalScore: 74)
            )
        ]
    }

    private func buildMockCandidates(
        for track: SourceTrack,
        searchSource: SearchSource
    ) -> [PlatformCandidate] {
        let idx = track.index
        // Track 8 intentionally returns a low-score unmatched result (< 50) to demo Manual Search UI
        if idx == 8 || track.title.localizedCaseInsensitiveContains("Demo") {
            return [
                PlatformCandidate(
                    platform: platform,
                    platformItemID: "low-\(idx)-1",
                    title: "Late Night Radio Lo-Fi Mix",
                    artist: "Chill Beats Collective",
                    albumOrChannel: platform == .appleMusic ? "Midnight Tape" : "Lo-Fi Radio",
                    durationSeconds: 180,
                    externalURL: URL(string: platform == .appleMusic
                        ? "https://music.apple.com/song/low-\(idx)-1"
                        : "https://music.youtube.com/watch?v=low-\(idx)-1"),
                    trackKind: .userGenerated,
                    searchSource: searchSource,
                    scoreBreakdown: MatchScoreBreakdown(titleScore: 18, artistScore: 5, durationScore: 10, penalty: 0, bonus: 0, totalScore: 33)
                )
            ]
        }

        // Tracks 4 & 6 return probable matches (50~84) with 5 selectable candidates
        if idx == 4 || idx == 6 {
            let primaryTitle = idx == 6 ? "髮如雪" : "富士山下 (Instrumental)"
            let album1 = platform == .appleMusic ? "11月的蕭邦" : "Jay Chou - Topic"
            let album2 = platform == .appleMusic ? "十一月的蕭邦 (Remastered)" : "JVR Music Official"
            return [
                PlatformCandidate(
                    platform: platform,
                    platformItemID: "prob-\(idx)-1",
                    title: primaryTitle,
                    artist: track.artist,
                    albumOrChannel: album1,
                    durationSeconds: (track.durationSeconds ?? 260) + 9,
                    externalURL: URL(string: platform == .appleMusic
                        ? "https://music.apple.com/song/prob-\(idx)-1"
                        : "https://music.youtube.com/watch?v=prob-\(idx)-1"),
                    trackKind: .officialAudio,
                    searchSource: searchSource,
                    scoreBreakdown: MatchScoreBreakdown(titleScore: 34, artistScore: 28, durationScore: 10, penalty: 0, bonus: 5, totalScore: 77)
                ),
                PlatformCandidate(
                    platform: platform,
                    platformItemID: "prob-\(idx)-2",
                    title: idx == 6 ? "髮如雪 (Official MV)" : "富士山下 (KTV 伴奏版)",
                    artist: track.artist,
                    albumOrChannel: album2,
                    durationSeconds: (track.durationSeconds ?? 260) + 14,
                    externalURL: URL(string: platform == .appleMusic
                        ? "https://music.apple.com/song/prob-\(idx)-2"
                        : "https://music.youtube.com/watch?v=prob-\(idx)-2"),
                    trackKind: .officialVideo,
                    searchSource: searchSource,
                    scoreBreakdown: MatchScoreBreakdown(titleScore: 31, artistScore: 28, durationScore: 10, penalty: 0, bonus: 0, totalScore: 69)
                ),
                PlatformCandidate(
                    platform: platform,
                    platformItemID: "prob-\(idx)-3",
                    title: "\(track.title) (Live at Hong Kong Coliseum)",
                    artist: track.artist,
                    albumOrChannel: platform == .appleMusic ? "World Tour Live" : "Concert Archive",
                    durationSeconds: (track.durationSeconds ?? 260) + 22,
                    trackKind: .officialVideo,
                    searchSource: searchSource,
                    scoreBreakdown: MatchScoreBreakdown(titleScore: 32, artistScore: 28, durationScore: 4, penalty: 0, bonus: 0, totalScore: 64)
                ),
                PlatformCandidate(
                    platform: platform,
                    platformItemID: "prob-\(idx)-4",
                    title: "\(track.title) (Piano Cover)",
                    artist: "Studio Piano",
                    albumOrChannel: platform == .appleMusic ? "Mandopop Covers" : "Piano Covers",
                    durationSeconds: track.durationSeconds,
                    trackKind: .userGenerated,
                    searchSource: searchSource,
                    scoreBreakdown: MatchScoreBreakdown(titleScore: 35, artistScore: 15, durationScore: 20, penalty: 15, bonus: 0, totalScore: 55)
                ),
                PlatformCandidate(
                    platform: platform,
                    platformItemID: "prob-\(idx)-5",
                    title: "\(track.title) (DJ Remix)",
                    artist: track.artist,
                    albumOrChannel: "Club Mixes",
                    durationSeconds: (track.durationSeconds ?? 260) - 25,
                    trackKind: .userGenerated,
                    searchSource: searchSource,
                    scoreBreakdown: MatchScoreBreakdown(titleScore: 32, artistScore: 24, durationScore: 4, penalty: 10, bonus: 0, totalScore: 50)
                )
            ]
        }

        // Exact matches (>= 85)
        let exactTitle: String = {
            switch idx {
            case 2: return "浮誇 (DUO Live)"
            case 3: return "珊瑚海"
            case 5: return "光年之外"
            default: return track.title
            }
        }()

        let channelOrAlbum = platform == .appleMusic
            ? (track.album ?? "Studio Album")
            : "\(track.artist.components(separatedBy: "/").first?.trimmingCharacters(in: .whitespaces) ?? track.artist) - Topic"

        return [
            PlatformCandidate(
                platform: platform,
                platformItemID: "exact-\(idx)-1",
                title: exactTitle,
                artist: track.artist,
                albumOrChannel: channelOrAlbum,
                durationSeconds: track.durationSeconds,
                externalURL: URL(string: platform == .appleMusic
                    ? "https://music.apple.com/song/exact-\(idx)-1"
                    : "https://music.youtube.com/watch?v=exact-\(idx)-1"),
                trackKind: .officialAudio,
                searchSource: searchSource,
                scoreBreakdown: MatchScoreBreakdown(titleScore: 45, artistScore: 33, durationScore: 20, penalty: 0, bonus: 5, totalScore: idx == 2 ? 91 : 96)
            ),
            PlatformCandidate(
                platform: platform,
                platformItemID: "exact-\(idx)-2",
                title: "\(exactTitle) (Remastered)",
                artist: track.artist,
                albumOrChannel: platform == .appleMusic ? "Greatest Hits" : "Official Channel",
                durationSeconds: (track.durationSeconds ?? 240) + 4,
                externalURL: URL(string: platform == .appleMusic
                    ? "https://music.apple.com/song/exact-\(idx)-2"
                    : "https://music.youtube.com/watch?v=exact-\(idx)-2"),
                trackKind: .officialVideo,
                searchSource: searchSource,
                scoreBreakdown: MatchScoreBreakdown(titleScore: 40, artistScore: 33, durationScore: 16, penalty: 0, bonus: 0, totalScore: 89)
            )
        ]
    }
}
