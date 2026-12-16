import Foundation
import Observation

@Observable
@MainActor
public final class MatchingViewModel {
    public struct PlatformMatchProgress: Sendable {
        public var completed: Int = 0
        public var total: Int = 0
        public var innerTubeCount: Int = 0
        public var dataAPICount: Int = 0
        public var isFinished: Bool = false

        public var fraction: Double {
            guard total > 0 else { return 0 }
            return Double(completed) / Double(total)
        }
    }

    public var selectedPlatforms: Set<MusicPlatform> = [.appleMusic, .youtubeMusic]
    public var progressByPlatform: [MusicPlatform: PlatformMatchProgress] = [:]
    public var isMatching: Bool = false
    public var errorMessage: String?

    private var activeTask: Task<Void, Never>?

    public init() {}

    public func togglePlatform(_ platform: MusicPlatform) {
        if selectedPlatforms.contains(platform) {
            selectedPlatforms.remove(platform)
        } else {
            selectedPlatforms.insert(platform)
        }
    }

    public var orderedSelectedPlatforms: [MusicPlatform] {
        MusicPlatform.allCases.filter { selectedPlatforms.contains($0) }
    }

    public var allFinished: Bool {
        let platforms = orderedSelectedPlatforms
        guard !platforms.isEmpty else { return false }
        return platforms.allSatisfy { progressByPlatform[$0]?.isFinished == true }
    }

    public func startMatching(
        session: MigrationSession,
        container: AppContainer,
        onCompleted: @escaping (MigrationSession) -> Void
    ) {
        activeTask?.cancel()
        errorMessage = nil
        isMatching = true

        let platforms = orderedSelectedPlatforms
        let tracks = session.sourcePlaylist.tracks
        for platform in platforms {
            progressByPlatform[platform] = PlatformMatchProgress(completed: 0, total: tracks.count)
        }

        let servicesByPlatform: [MusicPlatform: any MusicDestinationService] = Dictionary(
            uniqueKeysWithValues: platforms.map { ($0, container.destinationService(for: $0)) }
        )
        let coordinator = container.matchingCoordinator

        activeTask = Task { [weak self] in
            guard let self else { return }
            var updatedSession = session
            updatedSession.targetPlatforms = platforms

            let outcomesByPlatform = await coordinator.matchPlaylist(
                tracks: tracks,
                platforms: platforms,
                servicesByPlatform: servicesByPlatform
            ) { [weak self] event in
                await MainActor.run {
                    guard let self else { return }
                    var progress = self.progressByPlatform[event.platform]
                        ?? PlatformMatchProgress(total: event.totalCount)
                    progress.completed = event.completedCount
                    progress.total = event.totalCount
                    if event.searchSource == .youtubeInnerTube {
                        progress.innerTubeCount += 1
                    } else if event.searchSource == .youtubeDataAPI {
                        progress.dataAPICount += 1
                    }
                    if event.isFinished {
                        progress.isFinished = true
                    }
                    self.progressByPlatform[event.platform] = progress
                }
            }

            if Task.isCancelled {
                isMatching = false
                return
            }

            for platform in platforms {
                let outcome = outcomesByPlatform[platform]
                var existing = updatedSession.platformStates[platform] ?? PlatformExportState(platform: platform)
                existing.matchResults = outcome?.results ?? []
                existing.officialSearchQuotaUsedCount = outcome?.officialSearchQuotaCount ?? 0
                existing.status = .readyForReview
                updatedSession.platformStates[platform] = existing
            }
            updatedSession.updatedAt = Date()

            try? await container.migrationStore.save(updatedSession)
            isMatching = false
            onCompleted(updatedSession)
        }
    }

    public func cancelMatching() {
        activeTask?.cancel()
        activeTask = nil
        isMatching = false
    }
}
