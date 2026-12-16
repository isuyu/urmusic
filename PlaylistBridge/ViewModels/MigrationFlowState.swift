import Foundation
import Observation

@Observable
@MainActor
public final class MigrationFlowState {
    public enum AppTab: Hashable {
        case migrate
        case history
        case settings
    }

    public enum MigrationRoute: Hashable {
        case platformSelection
        case matchingProgress
        case review
        case exportConfig
        case exportProgress
        case exportReport
    }

    public var selectedTab: AppTab = .migrate
    public var path: [MigrationRoute] = []
    public var currentSession: MigrationSession?

    public init() {}

    public func startNewMigration(with playlist: SourcePlaylist) {
        let session = MigrationSession(
            sourcePlaylist: playlist,
            targetPlatforms: [.appleMusic, .youtubeMusic]
        )
        currentSession = session
        selectedTab = .migrate
        path = [.platformSelection]
    }

    public func push(_ route: MigrationRoute) {
        path.append(route)
    }

    public func resumeSession(_ session: MigrationSession) {
        currentSession = session
        selectedTab = .migrate
        if session.hasResumableQuotaPause {
            path = [.platformSelection, .review, .exportConfig, .exportProgress]
        } else if !session.platformStates.isEmpty {
            path = [.platformSelection, .review]
        } else {
            path = [.platformSelection]
        }
    }

    public func resetFlow() {
        path = []
        currentSession = nil
    }
}
