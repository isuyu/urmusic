import XCTest
@testable import PlaylistBridge

final class TrackMatchScorerTests: XCTestCase {
    private let normalizer = TrackNormalizer()
    private let scorer = TrackMatchScorer()

    func testExactMatchAndCrossScriptScoresAboveThreshold() {
        let source = SourceTrack(index: 1, title: "髮如雪", artist: "周杰倫", durationSeconds: 299)
        let normalized = normalizer.normalize(source)

        let exactOfficial = PlatformCandidate(
            platform: .youtubeMusic,
            platformItemID: "abc12345678",
            title: "发如雪",
            artist: "周杰伦",
            albumOrChannel: "Jay Chou - Topic",
            durationSeconds: 300,
            trackKind: .officialAudio,
            searchSource: .youtubeInnerTube,
            scoreBreakdown: MatchScoreBreakdown(titleScore: 0, artistScore: 0, durationScore: 0, penalty: 0, bonus: 0, totalScore: 0)
        )

        let breakdown = scorer.score(candidate: exactOfficial, against: normalized, sourceDurationSeconds: source.durationSeconds)
        XCTAssertGreaterThanOrEqual(breakdown.totalScore, 85)
        XCTAssertEqual(breakdown.penalty, 0)
        XCTAssertEqual(breakdown.bonus, 5)
    }

    func testPenaltiesDemoteCoverInstrumentalDJAndFancamUnlessRequested() {
        let source = SourceTrack(index: 1, title: "晴天", artist: "周杰伦", durationSeconds: 269)
        let normalized = normalizer.normalize(source)

        let studio = PlatformCandidate(
            platform: .youtubeMusic,
            platformItemID: "studio1",
            title: "晴天",
            artist: "周杰伦",
            albumOrChannel: "叶惠美",
            durationSeconds: 269,
            trackKind: .officialAudio,
            searchSource: .youtubeInnerTube,
            scoreBreakdown: MatchScoreBreakdown(titleScore: 0, artistScore: 0, durationScore: 0, penalty: 0, bonus: 0, totalScore: 0)
        )

        let cover = PlatformCandidate(
            platform: .youtubeMusic,
            platformItemID: "cover1",
            title: "晴天 (Guitar Cover 翻唱)",
            artist: "路人甲",
            albumOrChannel: "Cover Channel",
            durationSeconds: 265,
            trackKind: .userGenerated,
            searchSource: .youtubeInnerTube,
            scoreBreakdown: MatchScoreBreakdown(titleScore: 0, artistScore: 0, durationScore: 0, penalty: 0, bonus: 0, totalScore: 0)
        )

        let djRemix = PlatformCandidate(
            platform: .youtubeMusic,
            platformItemID: "dj1",
            title: "晴天 (DJ Remix)",
            artist: "DJ 小明",
            albumOrChannel: "Club",
            durationSeconds: 210,
            trackKind: .userGenerated,
            searchSource: .youtubeInnerTube,
            scoreBreakdown: MatchScoreBreakdown(titleScore: 0, artistScore: 0, durationScore: 0, penalty: 0, bonus: 0, totalScore: 0)
        )

        let ranked = scorer.rankCandidates([djRemix, cover, studio], against: normalized, sourceDurationSeconds: source.durationSeconds)
        XCTAssertEqual(ranked.first?.platformItemID, "studio1")
        XCTAssertGreaterThanOrEqual(ranked[0].scoreBreakdown.totalScore, 85)
        XCTAssertLessThan(ranked[1].scoreBreakdown.totalScore, 85)
        XCTAssertLessThan(ranked[2].scoreBreakdown.totalScore, 50)
    }

    func testLivePenaltyWaivedWhenSourceRequestsLive() {
        let source = SourceTrack(index: 1, title: "浮夸 (Live)", artist: "陈奕迅", durationSeconds: 290)
        let normalized = normalizer.normalize(source)

        let liveCandidate = PlatformCandidate(
            platform: .appleMusic,
            platformItemID: "live1",
            title: "浮夸 (Live)",
            artist: "陈奕迅",
            albumOrChannel: "DUO Live",
            durationSeconds: 291,
            trackKind: .officialAudio,
            searchSource: .iTunesPublicAPI,
            scoreBreakdown: MatchScoreBreakdown(titleScore: 0, artistScore: 0, durationScore: 0, penalty: 0, bonus: 0, totalScore: 0)
        )

        let breakdown = scorer.score(candidate: liveCandidate, against: normalized, sourceDurationSeconds: source.durationSeconds)
        XCTAssertEqual(breakdown.penalty, 0)
        XCTAssertGreaterThanOrEqual(breakdown.totalScore, 85)
    }
}
