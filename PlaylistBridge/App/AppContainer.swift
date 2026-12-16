import Foundation
import Observation

/// Central dependency injection container supporting Mock (M1), iTunes Test Mode, and Live services.
@Observable
@MainActor
public final class AppContainer {
    private static let appleTestModeKey = "playlistbridge.appleMusicTestMode"
    private static let mockQuotaSimulationKey = "playlistbridge.simulateYouTubeQuotaLimit"

    public let localization: LocalizationManager
    public let config: AppConfig
    public let migrationStore: any MigrationStoring
    public let flowState = MigrationFlowState()

    public let isUsingMockServices: Bool

    public var appleMusicTestMode: Bool {
        didSet {
            UserDefaults.standard.set(appleMusicTestMode, forKey: Self.appleTestModeKey)
            rebuildAppleMockService()
        }
    }

    public var simulateYouTubeQuotaLimit: Bool {
        didSet {
            UserDefaults.standard.set(simulateYouTubeQuotaLimit, forKey: Self.mockQuotaSimulationKey)
            let limit = simulateYouTubeQuotaLimit ? 3 : nil
            let ytService = mockYouTubeService
            Task {
                await ytService.updateQuotaSimulation(limit: limit)
            }
        }
    }

    private let playlistParser: any PlaylistParserProtocol
    private var mockAppleService: MockMusicDestinationService
    private let mockYouTubeService: MockMusicDestinationService

    public init(
        localization: LocalizationManager? = nil,
        config: AppConfig = AppConfig(),
        migrationStore: any MigrationStoring = MigrationStore(),
        useMockServices: Bool = true
    ) {
        self.localization = localization ?? LocalizationManager()
        self.config = config
        self.migrationStore = migrationStore
        self.isUsingMockServices = useMockServices

        let savedTestMode = UserDefaults.standard.bool(forKey: Self.appleTestModeKey)
        let savedQuotaSim = UserDefaults.standard.bool(forKey: Self.mockQuotaSimulationKey)
        self.appleMusicTestMode = savedTestMode
        self.simulateYouTubeQuotaLimit = savedQuotaSim

        self.playlistParser = QQPlaylistParser()
        self.mockAppleService = MockMusicDestinationService(
            platform: .appleMusic,
            isReadOnlyTestMode: savedTestMode
        )
        self.mockYouTubeService = MockMusicDestinationService(
            platform: .youtubeMusic,
            isReadOnlyTestMode: false,
            simulateQuotaAfterCount: savedQuotaSim ? 3 : nil
        )
    }

    public func makePlaylistParser() -> any PlaylistParserProtocol {
        playlistParser
    }

    public func makeDemoPlaylist() -> SourcePlaylist {
        MockPlaylistParser.samplePlaylist()
    }

    public func destinationService(for platform: MusicPlatform) -> any MusicDestinationService {
        switch platform {
        case .appleMusic:
            return mockAppleService
        case .youtubeMusic:
            return mockYouTubeService
        }
    }

    private func rebuildAppleMockService() {
        mockAppleService = MockMusicDestinationService(
            platform: .appleMusic,
            isReadOnlyTestMode: appleMusicTestMode
        )
    }
}
