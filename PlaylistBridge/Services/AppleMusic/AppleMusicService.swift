import Foundation
import MusicKit

public enum AppleMusicServiceError: LocalizedError, Sendable {
    case authorizationDenied(statusDescription: String)
    case subscriptionRequired
    case cloudLibraryDisabled
    case musicKitEntitlementOrTokenError(String)
    case playlistNotFound(String)
    case missingResolvedTracks

    public var errorDescription: String? {
        switch self {
        case .authorizationDenied(let detail):
            return "Apple Music access denied (\(detail)). Enable Media & Apple Music access in iOS Settings."
        case .subscriptionRequired:
            return "An active Apple Music subscription is required to search or write via MusicKit."
        case .cloudLibraryDisabled:
            return "Apple Music Sync Library is disabled. Turn on Settings > Music > Sync Library on your iPhone."
        case .musicKitEntitlementOrTokenError(let detail):
            return "MusicKit unavailable (often because this build uses a Personal Team without MusicKit capability): \(detail). Disable 'Use Native MusicKit Write' in Settings to use iTunes Search + Shortcuts Link Export instead."
        case .playlistNotFound(let id):
            return "Target Apple Music playlist (\(id)) could not be found in your library."
        case .missingResolvedTracks:
            return "None of the selected Apple Music track IDs could be resolved from the Apple Music catalog."
        }
    }

    public static func friendly(_ error: Error) -> Error {
        if let serviceError = error as? AppleMusicServiceError {
            return serviceError
        }
        if let destinationError = error as? MusicDestinationError {
            return destinationError
        }
        let desc = error.localizedDescription
        let lower = desc.lowercased()
        if lower.contains("developer token")
            || lower.contains("entitlement")
            || lower.contains("musickit")
            || lower.contains("privacyacknowledgement")
            || lower.contains("forbidden")
            || lower.contains("401")
            || lower.contains("403") {
            return AppleMusicServiceError.musicKitEntitlementOrTokenError(desc)
        }
        if let libError = error as? MusicLibrary.Error, libError == .permissionDenied {
            return AppleMusicServiceError.authorizationDenied("permissionDenied")
        }
        return error
    }
}

/// Dual-mode Apple Music destination service:
/// - Mode A (`useNativeMusicKitWrite == false`, default): Public iTunes Search API + link/Shortcuts export (Personal Team compatible)
/// - Mode B (`useNativeMusicKitWrite == true`): Native MusicKit catalog search & MusicLibrary batched playlist writing
public actor AppleMusicService: MusicDestinationService {
    public nonisolated let platform: MusicPlatform = .appleMusic
    public nonisolated let useNativeMusicKitWrite: Bool
    public nonisolated let capabilities: DestinationCapabilities

    private let iTunesClient: ITunesSearchClient
    private var cachedPlaylistsByID: [String: Playlist] = [:]

    public init(
        useNativeMusicKitWrite: Bool = false,
        transport: any HTTPTransport = URLSessionHTTPTransport(),
        preferredCountryCode: String? = nil
    ) {
        self.useNativeMusicKitWrite = useNativeMusicKitWrite
        self.iTunesClient = ITunesSearchClient(
            transport: transport,
            preferredCountryCode: preferredCountryCode
        )
        self.capabilities = DestinationCapabilities(
            supportsAppendingToExistingPlaylist: useNativeMusicKitWrite,
            supportsPrivacySelection: false,
            maxBatchWriteSize: 100,
            hasDailyWriteQuota: false,
            isReadOnlyTestMode: !useNativeMusicKitWrite
        )
    }

    public func authorizationState() async -> DestinationAuthState {
        guard useNativeMusicKitWrite else {
            return .testModeReadOnly
        }

        switch MusicAuthorization.currentStatus {
        case .notDetermined:
            return .notDetermined
        case .denied, .restricted:
            return .denied
        case .authorized:
            do {
                let subscription = try await MusicSubscription.current
                return Self.mapAuthorizationSnapshot(
                    isAuthorized: true,
                    canPlayCatalogContent: subscription.canPlayCatalogContent,
                    hasCloudLibraryEnabled: subscription.hasCloudLibraryEnabled
                )
            } catch {
                // Personal Team or missing developer token frequently fails MusicSubscription.current.
                return .denied
            }
        @unknown default:
            return .notDetermined
        }
    }

    public func authorize() async throws -> DestinationAuthState {
        guard useNativeMusicKitWrite else {
            return .testModeReadOnly
        }

        let status = await MusicAuthorization.request()
        switch status {
        case .notDetermined:
            return .notDetermined
        case .denied, .restricted:
            throw AppleMusicServiceError.authorizationDenied("\(status)")
        case .authorized:
            do {
                let subscription = try await MusicSubscription.current
                if !subscription.canPlayCatalogContent {
                    return .subscriptionRequired
                }
                if !subscription.hasCloudLibraryEnabled {
                    return .cloudLibraryDisabled
                }
                return .authorized(accountDisplayName: nil)
            } catch {
                throw AppleMusicServiceError.friendly(error)
            }
        @unknown default:
            return .notDetermined
        }
    }

    public func signOut() async throws {
        // MusicKit authorization is managed by iOS Privacy settings.
        cachedPlaylistsByID.removeAll()
    }

    public func searchTrack(query: DestinationSearchQuery, limit: Int) async throws -> DestinationSearchResponse {
        let searchKeywords: [String] = {
            if let custom = query.customKeyword?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
                return [custom]
            }
            let prioritized = Array(query.normalizedTrack.searchQueries.prefix(2))
            if !prioritized.isEmpty {
                return prioritized
            }
            let fallback = "\(query.sourceTrack.title) \(query.sourceTrack.artist)"
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return fallback.isEmpty ? [] : [fallback]
        }()

        guard !searchKeywords.isEmpty else {
            return DestinationSearchResponse(
                candidates: [],
                searchSource: useNativeMusicKitWrite ? .musicKit : .iTunesPublicAPI,
                consumedOfficialQuotaUnits: 0
            )
        }

        if !useNativeMusicKitWrite {
            for keyword in searchKeywords {
                try Task.checkCancellation()
                let candidates = try await iTunesClient.searchSongs(query: keyword, limit: limit)
                if !candidates.isEmpty {
                    return DestinationSearchResponse(
                        candidates: candidates,
                        searchSource: .iTunesPublicAPI,
                        consumedOfficialQuotaUnits: 0
                    )
                }
            }
            return DestinationSearchResponse(
                candidates: [],
                searchSource: .iTunesPublicAPI,
                consumedOfficialQuotaUnits: 0
            )
        }

        // Mode B: Native MusicCatalogSearchRequest
        if MusicAuthorization.currentStatus != .authorized {
            let authStatus = await MusicAuthorization.request()
            if authStatus != .authorized {
                throw AppleMusicServiceError.authorizationDenied("\(authStatus)")
            }
        }

        do {
            for keyword in searchKeywords {
                try Task.checkCancellation()
                var request = MusicCatalogSearchRequest(term: keyword, types: [Song.self])
                request.limit = max(1, min(25, limit))
                let response = try await request.response()
                if response.songs.isEmpty {
                    continue
                }
                let candidates = response.songs.prefix(max(1, limit)).map { song in
                    PlatformCandidate(
                        platform: .appleMusic,
                        platformItemID: song.id.rawValue,
                        title: song.title,
                        artist: song.artistName,
                        albumOrChannel: song.albumTitle,
                        durationSeconds: song.duration.map { max(1, Int($0.rounded())) },
                        artworkURL: song.artwork?.url(width: 300, height: 300),
                        externalURL: song.url ?? URL(string: "https://music.apple.com/song/\(song.id.rawValue)"),
                        trackKind: .officialAudio,
                        searchSource: .musicKit,
                        scoreBreakdown: MatchScoreBreakdown(
                            titleScore: 0,
                            artistScore: 0,
                            durationScore: 0,
                            penalty: 0,
                            bonus: 0,
                            totalScore: 0
                        )
                    )
                }
                return DestinationSearchResponse(
                    candidates: Array(candidates),
                    searchSource: .musicKit,
                    consumedOfficialQuotaUnits: 0
                )
            }
            return DestinationSearchResponse(
                candidates: [],
                searchSource: .musicKit,
                consumedOfficialQuotaUnits: 0
            )
        } catch {
            throw AppleMusicServiceError.friendly(error)
        }
    }

    public func fetchEditablePlaylists() async throws -> [DestinationPlaylistSummary] {
        guard useNativeMusicKitWrite else {
            throw MusicDestinationError.readOnlyTestMode
        }

        try await ensureMusicLibraryWriteReady()

        do {
            let request = MusicLibraryRequest<Playlist>()
            let response = try await request.response()

            var editableIDs: Set<String>?
            if let editableSet = try? await fetchEditablePlaylistIDsViaMusicDataRequest() {
                editableIDs = editableSet
            }

            cachedPlaylistsByID.removeAll()
            var summaries: [DestinationPlaylistSummary] = []

            for playlist in response.items.prefix(100) {
                let idString = playlist.id.rawValue
                let canEdit = editableIDs?.contains(idString) ?? true
                guard canEdit else { continue }

                cachedPlaylistsByID[idString] = playlist
                summaries.append(
                    DestinationPlaylistSummary(
                        id: idString,
                        title: playlist.name,
                        trackCount: playlist.tracks?.count,
                        privacy: nil,
                        canEdit: true
                    )
                )
            }
            return summaries
        } catch {
            throw AppleMusicServiceError.friendly(error)
        }
    }

    public func createPlaylist(request: CreatePlaylistRequest) async throws -> CreatePlaylistOutcome {
        guard useNativeMusicKitWrite else {
            throw MusicDestinationError.readOnlyTestMode
        }

        try await ensureMusicLibraryWriteReady()

        do {
            let trimmedDescription = request.description.trimmingCharacters(in: .whitespacesAndNewlines)
            let descriptionValue: String? = trimmedDescription.isEmpty ? nil : trimmedDescription

            let initialChunk = Array(request.initialItems.prefix(capabilities.maxBatchWriteSize))
            var initialFailures: [TrackExportFailure] = []
            var hydratedSongs: [Song] = []
            var succeededItems: [ExportTrackItem] = []

            if !initialChunk.isEmpty {
                let hydratedByID = try await hydrateCatalogSongs(for: initialChunk)
                for item in initialChunk {
                    if let song = hydratedByID[item.platformItemID] {
                        hydratedSongs.append(song)
                        succeededItems.append(item)
                    } else {
                        initialFailures.append(
                            TrackExportFailure(
                                id: item.id,
                                trackTitle: item.sourceTitle,
                                trackArtist: item.sourceArtist,
                                platformItemID: item.platformItemID,
                                reason: "Catalog track ID \(item.platformItemID) was not found."
                            )
                        )
                    }
                }
            }

            let createdPlaylist: Playlist
            if hydratedSongs.isEmpty {
                createdPlaylist = try await MusicLibrary.shared.createPlaylist(
                    name: request.name,
                    description: descriptionValue,
                    authorDisplayName: nil
                )
            } else {
                createdPlaylist = try await MusicLibrary.shared.createPlaylist(
                    name: request.name,
                    description: descriptionValue,
                    authorDisplayName: nil,
                    items: hydratedSongs
                )
            }

            let createdID = createdPlaylist.id.rawValue
            cachedPlaylistsByID[createdID] = createdPlaylist

            let summary = DestinationPlaylistSummary(
                id: createdID,
                title: createdPlaylist.name,
                trackCount: succeededItems.count,
                privacy: nil,
                canEdit: true
            )

            let batchOutcome: BatchWriteOutcome? = initialChunk.isEmpty
                ? nil
                : .completed(writtenCount: succeededItems.count, failures: initialFailures)

            return CreatePlaylistOutcome(playlist: summary, initialBatchOutcome: batchOutcome)
        } catch {
            throw AppleMusicServiceError.friendly(error)
        }
    }

    public func appendTracks(
        _ items: [ExportTrackItem],
        to playlistID: String,
        onProgress: @escaping @Sendable (TrackWriteEvent) async -> Void
    ) async throws -> BatchWriteOutcome {
        guard useNativeMusicKitWrite else {
            throw MusicDestinationError.readOnlyTestMode
        }
        guard !items.isEmpty else {
            return .completed(writtenCount: 0, failures: [])
        }

        try await ensureMusicLibraryWriteReady()

        var targetPlaylist = try await resolvePlaylist(id: playlistID)
        var writtenCount = 0
        var failures: [TrackExportFailure] = []
        let chunks = Self.chunkItems(items, batchSize: capabilities.maxBatchWriteSize)
        var globalIndex = 0

        for chunk in chunks {
            try Task.checkCancellation()

            let hydratedByID: [String: Song]
            do {
                hydratedByID = try await hydrateCatalogSongs(for: chunk)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw AppleMusicServiceError.friendly(error)
            }

            for item in chunk {
                try Task.checkCancellation()
                defer { globalIndex += 1 }

                guard let song = hydratedByID[item.platformItemID] else {
                    let reason = "Apple Music catalog ID \(item.platformItemID) could not be resolved."
                    let failure = TrackExportFailure(
                        id: item.id,
                        trackTitle: item.sourceTitle,
                        trackArtist: item.sourceArtist,
                        platformItemID: item.platformItemID,
                        reason: reason
                    )
                    failures.append(failure)
                    await onProgress(.trackFailed(item: item, index: globalIndex, reason: reason))
                    continue
                }

                do {
                    targetPlaylist = try await MusicLibrary.shared.add(song, to: targetPlaylist)
                    cachedPlaylistsByID[playlistID] = targetPlaylist
                    writtenCount += 1
                    await onProgress(.trackSucceeded(item: item, index: globalIndex))
                } catch is CancellationError {
                    throw CancellationError()
                } catch MusicLibrary.Error.permissionDenied {
                    return .pausedForAuthorization(
                        lastProcessedIndex: globalIndex,
                        message: AppleMusicServiceError.authorizationDenied("permissionDenied").localizedDescription
                    )
                } catch {
                    let friendlyError = AppleMusicServiceError.friendly(error)
                    let reason = friendlyError.localizedDescription
                    let failure = TrackExportFailure(
                        id: item.id,
                        trackTitle: item.sourceTitle,
                        trackArtist: item.sourceArtist,
                        platformItemID: item.platformItemID,
                        reason: reason
                    )
                    failures.append(failure)
                    await onProgress(.trackFailed(item: item, index: globalIndex, reason: reason))
                }
            }
        }

        return .completed(writtenCount: writtenCount, failures: failures)
    }

    // MARK: - MusicKit Helpers

    private func ensureMusicLibraryWriteReady() async throws {
        if MusicAuthorization.currentStatus != .authorized {
            let status = await MusicAuthorization.request()
            guard status == .authorized else {
                throw AppleMusicServiceError.authorizationDenied("\(status)")
            }
        }
        do {
            let subscription = try await MusicSubscription.current
            guard subscription.canPlayCatalogContent else {
                throw AppleMusicServiceError.subscriptionRequired
            }
            guard subscription.hasCloudLibraryEnabled else {
                throw AppleMusicServiceError.cloudLibraryDisabled
            }
        } catch let serviceError as AppleMusicServiceError {
            throw serviceError
        } catch {
            throw AppleMusicServiceError.friendly(error)
        }
    }

    private func resolvePlaylist(id: String) async throws -> Playlist {
        if let cached = cachedPlaylistsByID[id] {
            return cached
        }
        let request = MusicLibraryRequest<Playlist>()
        let response = try await request.response()
        if let found = response.items.first(where: { $0.id.rawValue == id }) {
            cachedPlaylistsByID[id] = found
            return found
        }
        throw AppleMusicServiceError.playlistNotFound(id)
    }

    private func hydrateCatalogSongs(for items: [ExportTrackItem]) async throws -> [String: Song] {
        let ids = items.map { MusicItemID($0.platformItemID) }
        guard !ids.isEmpty else { return [:] }

        let request = MusicCatalogResourceRequest<Song>(matching: \.id, memberOf: ids)
        let response = try await request.response()

        var map: [String: Song] = [:]
        for song in response.items {
            map[song.id.rawValue] = song
        }
        return map
    }

    private func fetchEditablePlaylistIDsViaMusicDataRequest() async throws -> Set<String> {
        guard let url = URL(string: "https://api.music.apple.com/v1/me/library/playlists?limit=50") else {
            return []
        }
        let dataRequest = MusicDataRequest(urlRequest: URLRequest(url: url))
        let response = try await dataRequest.response()
        let decoded = try JSONDecoder().decode(AppleLibraryPlaylistsPayload.self, from: response.data)
        return Set(decoded.data.compactMap { item in
            (item.attributes?.canEdit == true) ? item.id : nil
        })
    }

    // MARK: - Pure Helpers for Unit Tests

    nonisolated public static func chunkItems<T>(_ items: [T], batchSize: Int = 100) -> [[T]] {
        let size = max(1, batchSize)
        guard !items.isEmpty else { return [] }
        return stride(from: 0, to: items.count, by: size).map { start in
            Array(items[start..<min(start + size, items.count)])
        }
    }

    nonisolated public static func mapAuthorizationSnapshot(
        isAuthorized: Bool,
        canPlayCatalogContent: Bool,
        hasCloudLibraryEnabled: Bool
    ) -> DestinationAuthState {
        guard isAuthorized else { return .denied }
        guard canPlayCatalogContent else { return .subscriptionRequired }
        guard hasCloudLibraryEnabled else { return .cloudLibraryDisabled }
        return .authorized(accountDisplayName: nil)
    }
}

private struct AppleLibraryPlaylistsPayload: Decodable {
    struct Item: Decodable {
        struct Attributes: Decodable {
            let canEdit: Bool?
        }
        let id: String
        let attributes: Attributes?
    }
    let data: [Item]
}
