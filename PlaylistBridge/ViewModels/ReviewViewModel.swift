import Foundation
import Observation

@Observable
@MainActor
public final class ReviewViewModel {
    public var selectedPlatform: MusicPlatform = .appleMusic
    public var pickerTargetTrackID: UUID?
    public var manualSearchTargetTrackID: UUID?
    public var manualSearchKeyword: String = ""
    public var manualCandidates: [PlatformCandidate] = []
    public var isManualSearching: Bool = false
    public var manualSearchError: String?

    public init() {}

    public func syncSelectedPlatform(with session: MigrationSession?) {
        guard let session, !session.targetPlatforms.isEmpty else { return }
        if !session.targetPlatforms.contains(selectedPlatform) {
            selectedPlatform = session.targetPlatforms[0]
        }
    }

    public func results(
        in session: MigrationSession?,
        for platform: MusicPlatform,
        bucket: MatchBucket
    ) -> [TrackMatchResult] {
        let all = session?.platformStates[platform]?.matchResults ?? []
        return all.filter { $0.bucket == bucket }
    }

    public func selectedCount(in session: MigrationSession?, for platform: MusicPlatform) -> Int {
        let all = session?.platformStates[platform]?.matchResults ?? []
        return all.filter { $0.isEnabledForExport && $0.selectedCandidate != nil }.count
    }

    public func totalSelectedAcrossPlatforms(in session: MigrationSession?) -> Int {
        guard let session else { return 0 }
        return session.targetPlatforms.reduce(0) { partial, platform in
            partial + selectedCount(in: session, for: platform)
        }
    }

    public func toggleExport(
        trackID: UUID,
        platform: MusicPlatform,
        flowState: MigrationFlowState,
        store: any MigrationStoring
    ) {
        guard var session = flowState.currentSession,
              var state = session.platformStates[platform],
              let idx = state.matchResults.firstIndex(where: { $0.id == trackID }) else {
            return
        }
        guard state.matchResults[idx].selectedCandidate != nil else { return }
        state.matchResults[idx].isEnabledForExport.toggle()
        session.platformStates[platform] = state
        session.updatedAt = Date()
        flowState.currentSession = session
        Task { try? await store.save(session) }
    }

    public func selectCandidate(
        _ candidate: PlatformCandidate,
        for trackID: UUID,
        platform: MusicPlatform,
        flowState: MigrationFlowState,
        store: any MigrationStoring
    ) {
        guard var session = flowState.currentSession,
              var state = session.platformStates[platform],
              let idx = state.matchResults.firstIndex(where: { $0.id == trackID }) else {
            return
        }
        if !state.matchResults[idx].candidates.contains(where: { $0.id == candidate.id }) {
            state.matchResults[idx].candidates.insert(candidate, at: 0)
            state.matchResults[idx].candidates = Array(state.matchResults[idx].candidates.prefix(5))
        }
        state.matchResults[idx].selectedCandidateID = candidate.id
        state.matchResults[idx].isEnabledForExport = true
        session.platformStates[platform] = state
        session.updatedAt = Date()
        flowState.currentSession = session
        Task { try? await store.save(session) }
    }

    public func prepareManualSearch(for result: TrackMatchResult) {
        manualSearchTargetTrackID = result.id
        manualSearchKeyword = result.manualSearchQuery
            ?? "\(result.normalizedTrack.cleanTitle) \(result.normalizedTrack.primaryArtist)"
                .trimmingCharacters(in: .whitespacesAndNewlines)
        manualCandidates = []
        manualSearchError = nil
    }

    public func performManualSearch(
        for result: TrackMatchResult,
        platform: MusicPlatform,
        container: AppContainer
    ) async {
        let keyword = manualSearchKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return }

        isManualSearching = true
        manualSearchError = nil
        defer { isManualSearching = false }

        let service = container.destinationService(for: platform)
        let query = DestinationSearchQuery(
            sourceTrack: result.sourceTrack,
            normalizedTrack: result.normalizedTrack,
            customKeyword: keyword,
            allowFallbackAPI: true
        )
        do {
            let response = try await service.searchTrack(query: query, limit: 5)
            manualCandidates = response.candidates
            if var session = container.flowState.currentSession,
               var state = session.platformStates[platform],
               let idx = state.matchResults.firstIndex(where: { $0.id == result.id }) {
                state.matchResults[idx].manualSearchQuery = keyword
                if response.searchSource == .youtubeDataAPI {
                    state.officialSearchQuotaUsedCount += 1
                }
                session.platformStates[platform] = state
                container.flowState.currentSession = session
                try? await container.migrationStore.save(session)
            }
        } catch {
            manualSearchError = error.localizedDescription
        }
    }

    public func selectAllExact(
        for platform: MusicPlatform,
        flowState: MigrationFlowState,
        store: any MigrationStoring
    ) {
        guard var session = flowState.currentSession,
              var state = session.platformStates[platform] else {
            return
        }
        for idx in state.matchResults.indices {
            if state.matchResults[idx].bucket == .exact && state.matchResults[idx].selectedCandidate != nil {
                state.matchResults[idx].isEnabledForExport = true
            }
        }
        session.platformStates[platform] = state
        session.updatedAt = Date()
        flowState.currentSession = session
        Task { try? await store.save(session) }
    }
}
