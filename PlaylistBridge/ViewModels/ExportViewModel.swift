import Foundation
import Observation

@Observable
@MainActor
public final class ExportViewModel {
    public struct PlatformWriteProgress: Sendable {
        public var written: Int = 0
        public var total: Int = 0
        public var currentTrackTitle: String = ""
        public var status: ExportStatus = .idle
        public var errorMessage: String?
    }

    public enum CopyFormat: String, CaseIterable, Identifiable {
        case markdown
        case plainText

        public var id: String { rawValue }
    }

    public var authStates: [MusicPlatform: DestinationAuthState] = [:]
    public var editablePlaylists: [MusicPlatform: [DestinationPlaylistSummary]] = [:]
    public var playlistName: String = ""
    public var playlistDescription: String = ""
    public var exportModes: [MusicPlatform: ExportMode] = [:]
    public var youtubePrivacy: PlaylistPrivacy = .private

    public var writeProgress: [MusicPlatform: PlatformWriteProgress] = [:]
    public var isExporting: Bool = false
    public var report: ExportReport?

    public init() {}

    public func prepare(session: MigrationSession, container: AppContainer) async {
        if playlistName.isEmpty {
            playlistName = session.sourcePlaylist.title
        }
        if playlistDescription.isEmpty {
            playlistDescription = session.sourcePlaylist.description ?? "Migrated from QQ Music via PlaylistBridge"
        }

        for platform in session.targetPlatforms {
            if exportModes[platform] == nil {
                exportModes[platform] = session.platformStates[platform]?.exportMode ?? .createNew
            }
            if let existingState = session.platformStates[platform] {
                writeProgress[platform] = PlatformWriteProgress(
                    written: existingState.checkpoint?.succeededCount ?? 0,
                    total: existingState.checkpoint?.queuedItems.count
                        ?? existingState.matchResults.filter { $0.isEnabledForExport && $0.selectedCandidate != nil }.count,
                    currentTrackTitle: "",
                    status: existingState.status
                )
            }
        }

        await refreshAuthAndPlaylists(for: session.targetPlatforms, container: container)
    }

    public func refreshAuthAndPlaylists(for platforms: [MusicPlatform], container: AppContainer) async {
        for platform in platforms {
            let service = container.destinationService(for: platform)
            let state = await service.authorizationState()
            authStates[platform] = state
            if state.isReadyForWrite {
                if let lists = try? await service.fetchEditablePlaylists() {
                    editablePlaylists[platform] = lists
                }
            } else {
                editablePlaylists[platform] = []
            }
        }
    }

    public func authorize(platform: MusicPlatform, container: AppContainer) async {
        let service = container.destinationService(for: platform)
        do {
            let state = try await service.authorize()
            authStates[platform] = state
            if state.isReadyForWrite {
                editablePlaylists[platform] = (try? await service.fetchEditablePlaylists()) ?? []
            }
        } catch {
            authStates[platform] = .denied
        }
    }

    public func canStartExport(for session: MigrationSession) -> Bool {
        let writablePlatforms = session.targetPlatforms.filter { platform in
            let state = authStates[platform] ?? .notDetermined
            return state.isReadyForWrite
        }
        guard !writablePlatforms.isEmpty else { return false }
        return !playlistName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public func startExport(
        container: AppContainer,
        resumeOnly: Bool,
        onFinished: @escaping () -> Void
    ) async {
        guard var session = container.flowState.currentSession else { return }
        isExporting = true
        defer { isExporting = false }

        for platform in session.targetPlatforms {
            let service = container.destinationService(for: platform)
            let auth = await service.authorizationState()
            guard auth.isReadyForWrite else {
                writeProgress[platform] = PlatformWriteProgress(
                    written: 0,
                    total: 0,
                    currentTrackTitle: "",
                    status: .pausedWithError,
                    errorMessage: service.capabilities.isReadOnlyTestMode
                        ? "Test mode (read-only)"
                        : "Platform not authorized"
                )
                continue
            }

            var platformState = session.platformStates[platform] ?? PlatformExportState(platform: platform)
            let mode = exportModes[platform] ?? platformState.exportMode
            platformState.exportMode = mode
            platformState.targetPrivacy = platform == .youtubeMusic ? youtubePrivacy : .private

            var checkpoint: ResumeCheckpoint
            if resumeOnly, let existing = platformState.checkpoint {
                checkpoint = existing
            } else {
                let items = buildExportItems(from: platformState.matchResults)
                let initialTitle: String
                let initialPlaylistID: String?
                switch mode {
                case .createNew:
                    initialTitle = playlistName.trimmingCharacters(in: .whitespacesAndNewlines)
                    initialPlaylistID = nil
                case .appendExisting(let playlistID, let title):
                    initialTitle = title
                    initialPlaylistID = playlistID
                }
                checkpoint = ResumeCheckpoint(
                    remotePlaylistID: initialPlaylistID,
                    remotePlaylistTitle: initialTitle,
                    queuedItems: items
                )
            }

            guard !checkpoint.remainingItems.isEmpty else {
                platformState.status = .completed
                platformState.checkpoint = checkpoint
                session.platformStates[platform] = platformState
                writeProgress[platform] = PlatformWriteProgress(
                    written: checkpoint.succeededCount,
                    total: checkpoint.queuedItems.count,
                    currentTrackTitle: "",
                    status: .completed
                )
                continue
            }

            platformState.status = .exporting
            platformState.checkpoint = checkpoint
            session.platformStates[platform] = platformState
            container.flowState.currentSession = session
            try? await container.migrationStore.save(session)

            writeProgress[platform] = PlatformWriteProgress(
                written: checkpoint.succeededCount,
                total: checkpoint.queuedItems.count,
                currentTrackTitle: checkpoint.remainingItems.first?.sourceTitle ?? "",
                status: .exporting
            )

            do {
                if checkpoint.remotePlaylistID == nil {
                    let createOutcome = try await service.createPlaylist(
                        request: CreatePlaylistRequest(
                            name: checkpoint.remotePlaylistTitle,
                            description: playlistDescription,
                            privacy: platformState.targetPrivacy,
                            initialItems: []
                        )
                    )
                    checkpoint.remotePlaylistID = createOutcome.playlist.id
                    checkpoint.remotePlaylistTitle = createOutcome.playlist.title
                    platformState.checkpoint = checkpoint
                    session.platformStates[platform] = platformState
                    container.flowState.currentSession = session
                    try? await container.migrationStore.save(session)
                }

                guard let remoteID = checkpoint.remotePlaylistID else {
                    continue
                }

                let pending = checkpoint.remainingItems
                let baseIndex = checkpoint.nextPendingIndex

                let outcome = try await service.appendTracks(pending, to: remoteID) { [weak self] event in
                    await MainActor.run {
                        guard var currentSession = container.flowState.currentSession,
                              var currentState = currentSession.platformStates[platform],
                              var cp = currentState.checkpoint else {
                            return
                        }
                        switch event {
                        case .trackSucceeded(let item, let offset):
                            cp.nextPendingIndex = max(cp.nextPendingIndex, baseIndex + offset + 1)
                            if !cp.succeededItemIDs.contains(item.id) {
                                cp.succeededItemIDs.append(item.id)
                            }
                            self?.writeProgress[platform] = PlatformWriteProgress(
                                written: cp.succeededCount,
                                total: cp.queuedItems.count,
                                currentTrackTitle: item.sourceTitle,
                                status: .exporting
                            )
                        case .trackFailed(let item, let offset, let reason):
                            cp.nextPendingIndex = max(cp.nextPendingIndex, baseIndex + offset + 1)
                            cp.failures.append(
                                TrackExportFailure(
                                    id: item.id,
                                    trackTitle: item.sourceTitle,
                                    trackArtist: item.sourceArtist,
                                    platformItemID: item.platformItemID,
                                    reason: reason
                                )
                            )
                        }
                        currentState.checkpoint = cp
                        currentSession.platformStates[platform] = currentState
                        container.flowState.currentSession = currentSession
                        Task { try? await container.migrationStore.save(currentSession) }
                    }
                }

                // Refresh latest checkpoint state from flowState after appendTracks finishes
                var latestState = container.flowState.currentSession?.platformStates[platform] ?? platformState
                var latestCP = latestState.checkpoint ?? checkpoint

                switch outcome {
                case .completed:
                    latestState.status = .completed
                    latestCP.quotaPausedAt = nil
                case .pausedForQuota(_, let failures):
                    latestState.status = .pausedQuotaExceeded
                    latestCP.quotaPausedAt = Date()
                    latestCP.failures.append(contentsOf: failures)
                case .pausedForAuthorization(_, let message):
                    latestState.status = .pausedWithError
                    writeProgress[platform]?.errorMessage = message
                }

                latestState.checkpoint = latestCP
                session.platformStates[platform] = latestState
                session.updatedAt = Date()
                container.flowState.currentSession = session
                try? await container.migrationStore.save(session)

                writeProgress[platform] = PlatformWriteProgress(
                    written: latestCP.succeededCount,
                    total: latestCP.queuedItems.count,
                    currentTrackTitle: "",
                    status: latestState.status,
                    errorMessage: writeProgress[platform]?.errorMessage
                )
            } catch {
                platformState.status = .pausedWithError
                session.platformStates[platform] = platformState
                container.flowState.currentSession = session
                try? await container.migrationStore.save(session)
                writeProgress[platform] = PlatformWriteProgress(
                    written: checkpoint.succeededCount,
                    total: checkpoint.queuedItems.count,
                    currentTrackTitle: "",
                    status: .pausedWithError,
                    errorMessage: error.localizedDescription
                )
            }
        }

        if let finalSession = container.flowState.currentSession {
            report = finalSession.buildExportReport()
        }
        onFinished()
    }

    public func buildExportItems(from matchResults: [TrackMatchResult]) -> [ExportTrackItem] {
        matchResults.compactMap { result in
            guard result.isEnabledForExport, let candidate = result.selectedCandidate else {
                return nil
            }
            return ExportTrackItem(
                id: result.sourceTrack.id,
                sourceTitle: result.sourceTrack.title,
                sourceArtist: result.sourceTrack.artist,
                platformItemID: candidate.platformItemID,
                candidateTitle: candidate.title,
                candidateArtist: candidate.artist
            )
        }
    }

    public func formatUnmatchedAndFailed(
        report: ExportReport,
        format: CopyFormat,
        platformFilter: MusicPlatform? = nil,
        l10n: LocalizationManager
    ) -> String {
        let summaries = report.platformSummaries.filter { summary in
            platformFilter == nil || summary.platform == platformFilter
        }
        var lines: [String] = []
        switch format {
        case .markdown:
            lines.append("# \(report.sourceTitle) — \(l10n.t("report.export.unmatchedTitle"))")
            lines.append("")
            for summary in summaries {
                lines.append("## \(summary.platform.displayName)")
                if summary.unmatchedOrSkippedTracks.isEmpty && summary.failedTracks.isEmpty {
                    lines.append("- \(l10n.t("report.export.none"))")
                } else {
                    if !summary.unmatchedOrSkippedTracks.isEmpty {
                        lines.append("")
                        lines.append("| # | \(l10n.t("report.col.title")) | \(l10n.t("report.col.artist")) | \(l10n.t("report.col.status")) |")
                        lines.append("| --- | --- | --- | --- |")
                        for track in summary.unmatchedOrSkippedTracks {
                            lines.append("| \(track.index) | \(track.title) | \(track.artist) | \(l10n.t("report.status.unmatchedOrSkipped")) |")
                        }
                    }
                    for failed in summary.failedTracks {
                        lines.append("- [\(l10n.t("report.status.failed"))] \(failed.trackTitle) - \(failed.trackArtist) (\(failed.reason))")
                    }
                }
                lines.append("")
            }
        case .plainText:
            lines.append("\(report.sourceTitle)")
            for summary in summaries {
                lines.append("[\(summary.platform.displayName)]")
                for track in summary.unmatchedOrSkippedTracks {
                    lines.append("\(track.title) - \(track.artist)")
                }
                for failed in summary.failedTracks {
                    lines.append("\(failed.trackTitle) - \(failed.trackArtist) [\(failed.reason)]")
                }
                lines.append("")
            }
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
