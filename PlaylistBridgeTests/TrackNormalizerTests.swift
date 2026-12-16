import XCTest
@testable import PlaylistBridge

final class TrackNormalizerTests: XCTestCase {
    private let normalizer = TrackNormalizer()

    func testCleanTrackTitleStripsLiveInstrumentalRemasteredFeaturedAndOST() {
        XCTAssertEqual(normalizer.cleanTrackTitle("浮夸 (Live)"), "浮夸")
        XCTAssertEqual(normalizer.cleanTrackTitle("富士山下（伴奏）"), "富士山下")
        XCTAssertEqual(normalizer.cleanTrackTitle("珊瑚海 [feat. Lara梁心颐]"), "珊瑚海")
        XCTAssertEqual(normalizer.cleanTrackTitle("Yellow (2020 Remastered)"), "Yellow")
        XCTAssertEqual(normalizer.cleanTrackTitle("光年之外《太空旅客》电影中国区主题曲"), "光年之外")
        XCTAssertEqual(normalizer.cleanTrackTitle("晴天 - Live at Taipei"), "晴天")
    }

    func testTraditionalAndSimplifiedVariants() {
        let track = SourceTrack(index: 1, title: "髮如雪", artist: "周杰倫")
        let normalized = normalizer.normalize(track)

        XCTAssertEqual(normalized.cleanTitle, "髮如雪")
        XCTAssertEqual(normalized.simplifiedTitle, "发如雪")
        XCTAssertEqual(normalized.traditionalTitle, "髮如雪")
        XCTAssertEqual(normalized.simplifiedArtists.first, "周杰伦")
        XCTAssertTrue(normalized.searchQueries.contains("发如雪 周杰伦"))
        XCTAssertTrue(normalized.searchQueries.contains("髮如雪 周杰倫"))
    }

    func testMultiArtistSplittingAndFeaturedExtraction() {
        let split1 = normalizer.splitArtists("周杰伦 / 梁心颐、方文山 & 袁咏琳")
        XCTAssertEqual(split1, ["周杰伦", "梁心颐", "方文山", "袁咏琳"])

        let split2 = normalizer.splitArtists("Tyler, The Creator feat. Kali Uchis")
        XCTAssertEqual(split2, ["Tyler, The Creator", "Kali Uchis"])

        let track = SourceTrack(index: 1, title: "珊瑚海 [feat. 梁心颐]", artist: "周杰伦")
        let normalized = normalizer.normalize(track)
        XCTAssertEqual(normalized.artists, ["周杰伦", "梁心颐"])
        XCTAssertEqual(normalized.primaryArtist, "周杰伦")
    }

    func testIntentFlagsExtraction() {
        let liveFlags = normalizer.extractIntentFlags(from: "浮夸 (Live)")
        XCTAssertTrue(liveFlags.wantsLive)
        XCTAssertFalse(liveFlags.wantsInstrumental)

        let instFlags = normalizer.extractIntentFlags(from: "富士山下（伴奏）")
        XCTAssertTrue(instFlags.wantsInstrumental)
        XCTAssertFalse(instFlags.wantsLive)

        let remixFlags = normalizer.extractIntentFlags(from: "Closer (DJ Remix)")
        XCTAssertTrue(remixFlags.wantsRemix)
        XCTAssertTrue(remixFlags.wantsDJ)
    }
}
