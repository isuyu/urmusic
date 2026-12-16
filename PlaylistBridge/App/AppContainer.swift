import Foundation
import Observation

/// Central dependency injection container supporting Live Services (Mode A iTunes Search + YouTube Music),
/// Native MusicKit Write (Mode B), and optional Offline Mock Demo mode.
@Observable
@MainActor
public final class AppContainer {
    private static let useMockServicesKey = "playlistbridge.useMockServices"
    private static let useNativeMusicKitWriteKey = "playlistbridge.useNativeMusicKitWrite"
    private static let mockQuotaSimulationKey = "playlistbridge.simulateYouTubeQuotaLimit"

    public let localization: LocalizationManager
    public let config: AppConfig
    public let migrationStore: any MigrationStoring
    public let flowState = MigrationFlowState()
    public let matchingCoordinator = MatchingCoordinator()

    public var useMockServices: Bool {
        didSet {
            UserDefaults.standard.set(useMockServices, forKey: Self.useMockServicesKey)
        }
    }

    public var useNativeMusicKitWrite: Bool {
        didSet {
            UserDefaults.standard.set(useNativeMusicKitWrite, forKey: Self.useNativeMusicKitWriteKey)
            rebuildAppleServices()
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

    /// Compatibility computed flags for views and tests.
    public var isUsingMockServices: Bool {
        useMockServices
    }

    public var appleMusicTestMode: Bool {
        get { !useNativeMusicKitWrite }
        set { useNativeMusicKitWrite = !newValue }
    }

    private let playlistParser: any PlaylistParserProtocol
    private var liveAppleService: AppleMusicService
    private let liveYouTubeService: YouTubeMusicService
    private var mockAppleService: MockMusicDestinationService
    private let mockYouTubeService: MockMusicDestinationService

    public init(
        localization: LocalizationManager? = nil,
        config: AppConfig = AppConfig(),
        migrationStore: any MigrationStoring = MigrationStore(),
        useMockServices: Bool? = nil
    ) {
        self.localization = localization ?? LocalizationManager()
        self.config = config
        self.migrationStore = migrationStore

        let resolvedMockMode = useMockServices
            ?? UserDefaults.standard.bool(forKey: Self.useMockServicesKey)
        let savedNativeMusicKit = UserDefaults.standard.bool(forKey: Self.useNativeMusicKitWriteKey)
        let savedQuotaSim = UserDefaults.standard.bool(forKey: Self.mockQuotaSimulationKey)

        self.useMockServices = resolvedMockMode
        self.useNativeMusicKitWrite = savedNativeMusicKit
        self.simulateYouTubeQuotaLimit = savedQuotaSim

        self.playlistParser = QQPlaylistParser()
        self.liveAppleService = AppleMusicService(useNativeMusicKitWrite: savedNativeMusicKit)
        self.liveYouTubeService = YouTubeMusicService(config: config)
        self.mockAppleService = MockMusicDestinationService(
            platform: .appleMusic,
            isReadOnlyTestMode: !savedNativeMusicKit
        )
        self.mockYouTubeService = MockMusicDestinationService(
            platform: .youtubeMusic,
            isReadOnlyTestMode: false,
            initialAuthState: .authorized(accountDisplayName: "YouTube (Offline Demo)"),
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
        if useMockServices {
            switch platform {
            case .appleMusic:
                return mockAppleService
            case .youtubeMusic:
                return mockYouTubeService
            }
        }
        switch platform {
        case .appleMusic:
            return liveAppleService
        case .youtubeMusic:
            return liveYouTubeService
        }
    }

    private func rebuildAppleServices() {
        liveAppleService = AppleMusicService(useNativeMusicKitWrite: useNativeMusicKitWrite)
        mockAppleService = MockMusicDestinationService(
            platform: .appleMusic,
            isReadOnlyTestMode: !useNativeMusicKitWrite
        )
    }
}
