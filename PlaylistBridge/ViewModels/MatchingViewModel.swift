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

        activeTask = Task { [weak self] in
            guard let self else { return }
            var updatedSession = session
            updatedSession.targetPlatforms = platforms

            let resultsByPlatform = await withTaskGroup(
                of: (MusicPlatform, [TrackMatchResult], Int).self,
                returning: [MusicPlatform: ([TrackMatchResult], Int)].self
            ) { group in
                for platform in platforms {
                    guard let service = servicesByPlatform[platform] else { continue }
                    group.addTask { [weak self] in
                        var matchResults: [TrackMatchResult] = []
                        var officialQuotaCount = 0

                        for track in tracks {
                            if Task.isCancelled { break }
                            let normalized = Self.makeBasicNormalizedTrack(from: track)
                            let query = DestinationSearchQuery(sourceTrack: track, normalizedTrack: normalized)
                            do {
                                let response = try await service.searchTrack(query: query, limit: 5)
                                let isDataAPI = response.searchSource == .youtubeDataAPI
                                if isDataAPI {
                                    officialQuotaCount += 1
                                }
                                let result = TrackMatchResult(
                                    platform: platform,
                                    sourceTrack: track,
                                    normalizedTrack: normalized,
                                    candidates: response.candidates
                                )
                                matchResults.append(result)
                                await MainActor.run {
                                    guard var progress = self?.progressByPlatform[platform] else { return }
                                    progress.completed += 1
                                    if response.searchSource == .youtubeInnerTube {
                                        progress.innerTubeCount += 1
                                    } else if isDataAPI {
                                        progress.dataAPICount += 1
                                    }
                                    self?.progressByPlatform[platform] = progress
                                }
                            } catch {
                                let result = TrackMatchResult(
                                    platform: platform,
                                    sourceTrack: track,
                                    normalizedTrack: normalized,
                                    candidates: [],
                                    errorMessage: error.localizedDescription
                                )
                                matchResults.append(result)
                                await MainActor.run {
                                    guard var progress = self?.progressByPlatform[platform] else { return }
                                    progress.completed += 1
                                    self?.progressByPlatform[platform] = progress
                                }
                            }
                        }

                        await MainActor.run {
                            self?.progressByPlatform[platform]?.isFinished = true
                        }
                        return (platform, matchResults, officialQuotaCount)
                    }
                }

                var collected: [MusicPlatform: ([TrackMatchResult], Int)] = [:]
                for await (platform, results, quotaCount) in group {
                    collected[platform] = (results, quotaCount)
                }
                return collected
            }

            if Task.isCancelled {
                isMatching = false
                return
            }

            for platform in platforms {
                let pair = resultsByPlatform[platform] ?? ([], 0)
                var existing = updatedSession.platformStates[platform] ?? PlatformExportState(platform: platform)
                existing.matchResults = pair.0
                existing.officialSearchQuotaUsedCount = pair.1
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

    /// Lightweight M1 normalization; replaced by full TrackNormalizer in Step 4.
    private nonisolated static func makeBasicNormalizedTrack(from track: SourceTrack) -> NormalizedTrack {
        let strippedTitle = track.title
            .replacingOccurrences(of: #"\s*[\(\[（【《].*?[\)\]）】》]"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTitle = strippedTitle.isEmpty ? track.title : strippedTitle
        let simplified = cleanTitle.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? cleanTitle
        let traditional = cleanTitle.applyingTransform(StringTransform("Hans-Hant"), reverse: false) ?? cleanTitle

        let splitArtists = track.artist
            .components(separatedBy: CharacterSet(charactersIn: "/、&"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let artists = splitArtists.isEmpty ? [track.artist].filter { !$0.isEmpty } : splitArtists
        let primary = artists.first ?? track.artist

        return NormalizedTrack(
            sourceTrackID: track.id,
            originalTitle: track.title,
            cleanTitle: cleanTitle,
            simplifiedTitle: simplified,
            traditionalTitle: traditional,
            artists: artists,
            primaryArtist: primary,
            simplifiedArtists: artists.map { $0.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? $0 },
            traditionalArtists: artists.map { $0.applyingTransform(StringTransform("Hans-Hant"), reverse: false) ?? $0 },
            intentFlags: TrackIntentFlags(
                wantsLive: track.title.localizedCaseInsensitiveContains("live"),
                wantsInstrumental: track.title.contains("伴奏") || track.title.localizedCaseInsensitiveContains("instrumental"),
                wantsRemix: track.title.localizedCaseInsensitiveContains("remix"),
                wantsCover: track.title.contains("翻唱") || track.title.localizedCaseInsensitiveContains("cover"),
                wantsDJ: track.title.localizedCaseInsensitiveContains("dj")
            )
        )
    }
}
