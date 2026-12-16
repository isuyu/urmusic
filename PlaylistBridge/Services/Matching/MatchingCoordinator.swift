import Foundation

public struct PlatformMatchProgressEvent: Sendable {
    public let platform: MusicPlatform
    public let completedCount: Int
    public let totalCount: Int
    public let searchSource: SearchSource?
    public let isFinished: Bool
}

public struct PlatformMatchOutcome: Sendable {
    public let platform: MusicPlatform
    public let results: [TrackMatchResult]
    public let officialSearchQuotaCount: Int
}

/// Orchestrates cross-platform track normalization, per-platform rate-limited search, and scoring.
public struct MatchingCoordinator: Sendable {
    public let normalizer: TrackNormalizer
    public let scorer: TrackMatchScorer

    public init(
        normalizer: TrackNormalizer = TrackNormalizer(),
        scorer: TrackMatchScorer = TrackMatchScorer()
    ) {
        self.normalizer = normalizer
        self.scorer = scorer
    }

    public func matchPlaylist(
        tracks: [SourceTrack],
        platforms: [MusicPlatform],
        servicesByPlatform: [MusicPlatform: any MusicDestinationService],
        onProgress: @escaping @Sendable (PlatformMatchProgressEvent) async -> Void
    ) async -> [MusicPlatform: PlatformMatchOutcome] {
        let normalizedByTrackID: [UUID: NormalizedTrack] = Dictionary(
            uniqueKeysWithValues: tracks.map { ($0.id, normalizer.normalize($0)) }
        )

        return await withTaskGroup(
            of: PlatformMatchOutcome?.self,
            returning: [MusicPlatform: PlatformMatchOutcome].self
        ) { platformGroup in
            for platform in platforms {
                guard let service = servicesByPlatform[platform] else { continue }
                platformGroup.addTask {
                    let executor = RateLimitedExecutor(
                        maxConcurrency: 3,
                        minIntervalNanoseconds: 200_000_000,
                        maxRetries: 3,
                        baseBackoffSeconds: 1.0
                    )

                    let outcome = await matchPlatform(
                        platform: platform,
                        tracks: tracks,
                        normalizedByTrackID: normalizedByTrackID,
                        service: service,
                        executor: executor,
                        onProgress: onProgress
                    )
                    return outcome
                }
            }

            var collected: [MusicPlatform: PlatformMatchOutcome] = [:]
            for await outcome in platformGroup {
                if let outcome {
                    collected[outcome.platform] = outcome
                }
            }
            return collected
        }
    }

    public func matchSingleTrack(
        result: TrackMatchResult,
        customKeyword: String,
        platform: MusicPlatform,
        service: any MusicDestinationService
    ) async throws -> (candidates: [PlatformCandidate], searchSource: SearchSource, consumedOfficialQuotaUnits: Int) {
        let query = DestinationSearchQuery(
            sourceTrack: result.sourceTrack,
            normalizedTrack: result.normalizedTrack,
            customKeyword: customKeyword,
            allowFallbackAPI: true
        )
        let response = try await service.searchTrack(query: query, limit: 8)
        if response.searchSource == .mock {
            return (Array(response.candidates.prefix(5)), response.searchSource, response.consumedOfficialQuotaUnits)
        }
        let ranked = scorer.rankCandidates(
            response.candidates,
            against: result.normalizedTrack,
            sourceDurationSeconds: result.sourceTrack.durationSeconds,
            limit: 5
        )
        return (ranked, response.searchSource, response.consumedOfficialQuotaUnits)
    }

    private func matchPlatform(
        platform: MusicPlatform,
        tracks: [SourceTrack],
        normalizedByTrackID: [UUID: NormalizedTrack],
        service: any MusicDestinationService,
        executor: RateLimitedExecutor,
        onProgress: @escaping @Sendable (PlatformMatchProgressEvent) async -> Void
    ) async -> PlatformMatchOutcome {
        let totalCount = tracks.count
        var indexedResults: [Int: TrackMatchResult] = [:]
        var officialQuotaCount = 0
        var completedCount = 0

        await withTaskGroup(of: (Int, TrackMatchResult, SearchSource?, Int).self) { trackGroup in
            for (index, track) in tracks.enumerated() {
                if Task.isCancelled { break }
                let normalized = normalizedByTrackID[track.id] ?? normalizer.normalize(track)
                trackGroup.addTask {
                    let query = DestinationSearchQuery(
                        sourceTrack: track,
                        normalizedTrack: normalized,
                        customKeyword: nil,
                        allowFallbackAPI: true
                    )
                    do {
                        let response = try await executor.execute {
                            try await service.searchTrack(query: query, limit: 8)
                        }
                        let ranked: [PlatformCandidate]
                        if response.searchSource == .mock {
                            ranked = Array(response.candidates.prefix(5))
                        } else {
                            ranked = scorer.rankCandidates(
                                response.candidates,
                                against: normalized,
                                sourceDurationSeconds: track.durationSeconds,
                                limit: 5
                            )
                        }
                        let result = TrackMatchResult(
                            platform: platform,
                            sourceTrack: track,
                            normalizedTrack: normalized,
                            candidates: ranked
                        )
                        return (index, result, response.searchSource, response.consumedOfficialQuotaUnits)
                    } catch {
                        let result = TrackMatchResult(
                            platform: platform,
                            sourceTrack: track,
                            normalizedTrack: normalized,
                            candidates: [],
                            errorMessage: error.localizedDescription
                        )
                        return (index, result, nil, 0)
                    }
                }
            }

            for await (index, result, source, consumedUnits) in trackGroup {
                indexedResults[index] = result
                completedCount += 1
                if source == .youtubeDataAPI || consumedUnits > 0 {
                    officialQuotaCount += 1
                }
                await onProgress(
                    PlatformMatchProgressEvent(
                        platform: platform,
                        completedCount: completedCount,
                        totalCount: totalCount,
                        searchSource: source,
                        isFinished: false
                    )
                )
            }
        }

        await onProgress(
            PlatformMatchProgressEvent(
                platform: platform,
                completedCount: completedCount,
                totalCount: totalCount,
                searchSource: nil,
                isFinished: true
            )
        )

        let orderedResults = (0..<tracks.count).compactMap { indexedResults[$0] }
        return PlatformMatchOutcome(
            platform: platform,
            results: orderedResults,
            officialSearchQuotaCount: officialQuotaCount
        )
    }
}
