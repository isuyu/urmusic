import XCTest
@testable import PlaylistBridge

final class MigrationStoreTests: XCTestCase {
    private var tempDirectory: URL!
    private var store: MigrationStore!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PlaylistBridgeTests-\(UUID().uuidString)", isDirectory: true)
        store = MigrationStore(baseDirectory: tempDirectory)
    }

    override func tearDownWithError() throws {
        if let tempDirectory {
            try? FileManager.default.removeItem(at: tempDirectory)
        }
        try super.tearDownWithError()
    }

    func testSaveLoadAndDeleteSessionRoundTrip() async throws {
        let track = SourceTrack(index: 1, title: "晴天", artist: "周杰伦", album: "叶惠美", durationSeconds: 269)
        let playlist = SourcePlaylist(title: "测试歌单", parseMethod: .plainText, tracks: [track])

        let normalized = NormalizedTrack(
            sourceTrackID: track.id,
            originalTitle: track.title,
            cleanTitle: track.title,
            simplifiedTitle: "晴天",
            traditionalTitle: "晴天",
            artists: ["周杰伦"],
            primaryArtist: "周杰伦",
            simplifiedArtists: ["周杰伦"],
            traditionalArtists: ["周杰倫"]
        )
        let candidate = PlatformCandidate(
            platform: .youtubeMusic,
            platformItemID: "vid123",
            title: "晴天",
            artist: "周杰伦",
            albumOrChannel: "Jay Chou - Topic",
            durationSeconds: 269,
            trackKind: .officialAudio,
            searchSource: .youtubeInnerTube,
            scoreBreakdown: MatchScoreBreakdown(titleScore: 45, artistScore: 35, durationScore: 20, penalty: 0, bonus: 5, totalScore: 100)
        )
        let matchResult = TrackMatchResult(
            platform: .youtubeMusic,
            sourceTrack: track,
            normalizedTrack: normalized,
            candidates: [candidate]
        )
        let checkpoint = ResumeCheckpoint(
            remotePlaylistID: "PL_TEST_123",
            remotePlaylistTitle: "测试歌单",
            queuedItems: [
                ExportTrackItem(
                    id: track.id,
                    sourceTitle: track.title,
                    sourceArtist: track.artist,
                    platformItemID: "vid123",
                    candidateTitle: candidate.title,
                    candidateArtist: candidate.artist
                )
            ],
            nextPendingIndex: 0
        )

        let session = MigrationSession(
            sourcePlaylist: playlist,
            targetPlatforms: [.youtubeMusic],
            platformStates: [
                .youtubeMusic: PlatformExportState(
                    platform: .youtubeMusic,
                    exportMode: .createNew,
                    targetPrivacy: .private,
                    status: .pausedQuotaExceeded,
                    matchResults: [matchResult],
                    checkpoint: checkpoint,
                    officialSearchQuotaUsedCount: 1
                )
            ]
        )

        try await store.save(session)

        let loaded = try await store.load(id: session.id)
        XCTAssertEqual(loaded?.id, session.id)
        XCTAssertEqual(loaded?.platformStates[.youtubeMusic]?.checkpoint?.remotePlaylistID, "PL_TEST_123")
        XCTAssertEqual(loaded?.platformStates[.youtubeMusic]?.status, .pausedQuotaExceeded)

        let all = try await store.loadAll()
        XCTAssertEqual(all.count, 1)

        try await store.delete(id: session.id)
        let afterDelete = try await store.load(id: session.id)
        XCTAssertNil(afterDelete)
    }

    @MainActor
    func testLocalizationManagerFollowsSystemAndSwitches() {
        let suiteName = "PlaylistBridgeTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let manager = LocalizationManager(
            userDefaults: defaults,
            preferredLanguagesProvider: { ["zh-Hans-CN", "en-US"] }
        )
        XCTAssertEqual(manager.language, .system)
        XCTAssertEqual(manager.effectiveLanguageCode, "zh-Hans")

        manager.language = .en
        XCTAssertEqual(manager.effectiveLanguageCode, "en")
        XCTAssertEqual(manager.effectiveLocale.identifier, "en")

        manager.language = .zhHans
        XCTAssertEqual(manager.effectiveLanguageCode, "zh-Hans")
        XCTAssertEqual(manager.effectiveLocale.identifier, "zh-Hans")

        let reloaded = LocalizationManager(
            userDefaults: defaults,
            preferredLanguagesProvider: { ["en-US"] }
        )
        XCTAssertEqual(reloaded.language, .zhHans)
    }
}
