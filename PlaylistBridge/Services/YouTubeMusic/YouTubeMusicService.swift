import Foundation

public actor YouTubeMusicService: MusicDestinationService {
    public nonisolated let platform: MusicPlatform = .youtubeMusic
    public nonisolated let capabilities = DestinationCapabilities(
        supportsAppendingToExistingPlaylist: true,
        supportsPrivacySelection: true,
        maxBatchWriteSize: 1,
        hasDailyWriteQuota: true,
        isReadOnlyTestMode: false
    )

    private let oauthService: any GoogleOAuthProviding
    private let innerTubeClient: YouTubeInnerTubeClient
    private let dataAPIClient: YouTubeDataAPIClient
    private let interItemDelayNanoseconds: UInt64

    public init(
        config: AppConfig,
        tokenStore: any TokenStoring = KeychainTokenStore(),
        transport: any HTTPTransport = URLSessionHTTPTransport(),
        oauthService: (any GoogleOAuthProviding)? = nil,
        interItemDelayNanoseconds: UInt64 = 150_000_000
    ) {
        let resolvedOAuth: any GoogleOAuthProviding = oauthService ?? GoogleOAuthPKCEService(
            config: config,
            tokenStore: tokenStore,
            transport: transport
        )
        self.oauthService = resolvedOAuth
        self.innerTubeClient = YouTubeInnerTubeClient(transport: transport)
        self.dataAPIClient = YouTubeDataAPIClient(
            transport: transport,
            accessTokenProvider: { forceRefresh in
                try await resolvedOAuth.validAccessToken(forceRefresh: forceRefresh)
            }
        )
        self.interItemDelayNanoseconds = interItemDelayNanoseconds
    }

    public func authorizationState() async -> DestinationAuthState {
        guard let tokens = (try? await oauthService.currentTokens()) ?? nil else {
            return .notDetermined
        }

        if tokens.isExpiringSoon(within: 180) {
            do {
                _ = try await oauthService.validAccessToken(forceRefresh: true)
            } catch GoogleOAuthError.refreshTokenExpired, GoogleOAuthError.refreshTokenMissing {
                return .tokenExpired
            } catch {
                // Keep existing session state if offline while refresh token exists.
                if tokens.refreshToken == nil {
                    return .tokenExpired
                }
            }
        }

        if let cachedName = tokens.accountDisplayName, !cachedName.isEmpty {
            return .authorized(accountDisplayName: cachedName)
        }

        if let fetchedName = try? await dataAPIClient.fetchMyChannelDisplayName(), !fetchedName.isEmpty {
            try? await oauthService.updateAccountDisplayName(fetchedName)
            return .authorized(accountDisplayName: fetchedName)
        }

        return .authorized(accountDisplayName: nil)
    }

    public func authorize() async throws -> DestinationAuthState {
        let tokens = try await oauthService.authorize()
        let displayName = try? await dataAPIClient.fetchMyChannelDisplayName()
        if let displayName, !displayName.isEmpty {
            try? await oauthService.updateAccountDisplayName(displayName)
            return .authorized(accountDisplayName: displayName)
        }
        return .authorized(accountDisplayName: tokens.accountDisplayName)
    }

    public func signOut() async throws {
        await oauthService.signOut()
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

        guard let primaryKeyword = searchKeywords.first else {
            return DestinationSearchResponse(
                candidates: [],
                searchSource: .youtubeInnerTube,
                consumedOfficialQuotaUnits: 0
            )
        }

        var innerTubeError: Error?
        for keyword in searchKeywords {
            try Task.checkCancellation()
            do {
                let candidates = try await innerTubeClient.searchSongs(query: keyword, limit: limit)
                if !candidates.isEmpty {
                    return DestinationSearchResponse(
                        candidates: Array(candidates.prefix(limit)),
                        searchSource: .youtubeInnerTube,
                        consumedOfficialQuotaUnits: 0
                    )
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch let rateLimitError as any RetryableRateLimitError where rateLimitError.isRateLimitedOrTransient {
                throw rateLimitError
            } catch {
                innerTubeError = error
            }
        }

        let hasOAuthSession = ((try? await oauthService.currentTokens()) ?? nil) != nil
        if query.allowFallbackAPI && hasOAuthSession {
            let fallbackCandidates = try await dataAPIClient.searchVideos(query: primaryKeyword, maxResults: limit)
            return DestinationSearchResponse(
                candidates: Array(fallbackCandidates.prefix(limit)),
                searchSource: .youtubeDataAPI,
                consumedOfficialQuotaUnits: 100
            )
        }

        if let innerTubeError {
            throw innerTubeError
        }

        return DestinationSearchResponse(
            candidates: [],
            searchSource: .youtubeInnerTube,
            consumedOfficialQuotaUnits: 0
        )
    }

    public func fetchEditablePlaylists() async throws -> [DestinationPlaylistSummary] {
        try await dataAPIClient.fetchMyPlaylists()
    }

    public func createPlaylist(request: CreatePlaylistRequest) async throws -> CreatePlaylistOutcome {
        let created = try await dataAPIClient.createPlaylist(
            title: request.name,
            description: request.description,
            privacy: request.privacy
        )
        return CreatePlaylistOutcome(playlist: created, initialBatchOutcome: nil)
    }

    public func appendTracks(
        _ items: [ExportTrackItem],
        to playlistID: String,
        onProgress: @escaping @Sendable (TrackWriteEvent) async -> Void
    ) async throws -> BatchWriteOutcome {
        var writtenCount = 0
        var failures: [TrackExportFailure] = []

        for (index, item) in items.enumerated() {
            try Task.checkCancellation()

            do {
                try await dataAPIClient.insertPlaylistItem(
                    playlistID: playlistID,
                    videoID: item.platformItemID
                )
                writtenCount += 1
                await onProgress(.trackSucceeded(item: item, index: index))

                if index + 1 < items.count && interItemDelayNanoseconds > 0 {
                    try await Task.sleep(nanoseconds: interItemDelayNanoseconds)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch YouTubeAPIError.quotaExceeded {
                return .pausedForQuota(lastProcessedIndex: index, failures: failures)
            } catch YouTubeAPIError.unauthorized(let message) {
                return .pausedForAuthorization(lastProcessedIndex: index, message: message)
            } catch GoogleOAuthError.refreshTokenExpired, GoogleOAuthError.refreshTokenMissing {
                return .pausedForAuthorization(
                    lastProcessedIndex: index,
                    message: GoogleOAuthError.refreshTokenExpired.localizedDescription
                )
            } catch {
                let failure = TrackExportFailure(
                    id: item.id,
                    trackTitle: item.sourceTitle,
                    trackArtist: item.sourceArtist,
                    platformItemID: item.platformItemID,
                    reason: error.localizedDescription
                )
                failures.append(failure)
                await onProgress(.trackFailed(item: item, index: index, reason: error.localizedDescription))
            }
        }

        return .completed(writtenCount: writtenCount, failures: failures)
    }
}
