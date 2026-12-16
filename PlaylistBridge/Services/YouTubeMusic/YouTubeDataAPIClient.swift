import Foundation

public enum YouTubeAPIError: LocalizedError, Equatable, Sendable {
    case unauthorized(message: String)
    case quotaExceeded(message: String)
    case forbidden(reason: String?, message: String)
    case trackRejected(statusCode: Int, reason: String?, message: String)
    case httpError(statusCode: Int, message: String)
    case decodingError(String)

    public var errorDescription: String? {
        switch self {
        case .unauthorized(let message):
            return "YouTube authorization failed: \(message)"
        case .quotaExceeded(let message):
            return "YouTube Data API daily quota exceeded: \(message)"
        case .forbidden(let reason, let message):
            if let reason, !reason.isEmpty {
                return "YouTube access forbidden (\(reason)): \(message)"
            }
            return "YouTube access forbidden: \(message)"
        case .trackRejected(let statusCode, let reason, let message):
            if let reason, !reason.isEmpty {
                return "Track rejected (HTTP \(statusCode), \(reason)): \(message)"
            }
            return "Track rejected (HTTP \(statusCode)): \(message)"
        case .httpError(let statusCode, let message):
            return "YouTube Data API error (HTTP \(statusCode)): \(message)"
        case .decodingError(let message):
            return "Failed to decode YouTube Data API response: \(message)"
        }
    }
}

/// Official YouTube Data API v3 client for channel lookup, fallback search, playlist management, and serial writes.
public struct YouTubeDataAPIClient: Sendable {
    private static let baseURL = "https://www.googleapis.com/youtube/v3"

    private let transport: any HTTPTransport
    private let accessTokenProvider: @Sendable (_ forceRefresh: Bool) async throws -> String

    public init(
        transport: any HTTPTransport = URLSessionHTTPTransport(),
        accessTokenProvider: @escaping @Sendable (_ forceRefresh: Bool) async throws -> String
    ) {
        self.transport = transport
        self.accessTokenProvider = accessTokenProvider
    }

    public func fetchMyChannelDisplayName() async throws -> String? {
        let url = try buildURL(
            path: "/channels",
            queryItems: [
                URLQueryItem(name: "part", value: "snippet"),
                URLQueryItem(name: "mine", value: "true"),
                URLQueryItem(name: "maxResults", value: "1")
            ]
        )

        let data = try await sendAuthorizedJSONRequest(url: url, method: "GET", body: nil)
        let decoded = try decode(YouTubeListResponse<YouTubeChannelItem>.self, from: data)
        guard let first = decoded.items.first else { return nil }
        let title = first.snippet.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty {
            return title
        }
        let customUrl = first.snippet.customUrl?.trimmingCharacters(in: .whitespacesAndNewlines)
        return customUrl?.isEmpty == false ? customUrl : nil
    }

    public func searchVideos(query: String, maxResults: Int = 8) async throws -> [PlatformCandidate] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let clampedLimit = max(1, min(10, maxResults))
        let url = try buildURL(
            path: "/search",
            queryItems: [
                URLQueryItem(name: "part", value: "snippet"),
                URLQueryItem(name: "type", value: "video"),
                URLQueryItem(name: "videoCategoryId", value: "10"),
                URLQueryItem(name: "q", value: trimmed),
                URLQueryItem(name: "maxResults", value: "\(clampedLimit)")
            ]
        )

        let data = try await sendAuthorizedJSONRequest(url: url, method: "GET", body: nil)
        let decoded = try decode(YouTubeListResponse<YouTubeSearchItem>.self, from: data)

        let videoIDs = decoded.items.compactMap { $0.id.videoId }
        let durationsByID = (try? await fetchVideoDurations(videoIDs: videoIDs)) ?? [:]

        return decoded.items.compactMap { item -> PlatformCandidate? in
            guard let videoID = item.id.videoId, !videoID.isEmpty else { return nil }
            let cleanTitle = QQPlaylistJSONDecoder.decodeHTMLEntities(item.snippet.title)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let channelTitle = QQPlaylistJSONDecoder.decodeHTMLEntities(item.snippet.channelTitle)
                .trimmingCharacters(in: .whitespacesAndNewlines)

            let trackKind: CandidateTrackKind = {
                if channelTitle.hasSuffix("- Topic") || channelTitle.hasSuffix(" - Topic") {
                    return .officialAudio
                }
                if channelTitle.localizedCaseInsensitiveContains("VEVO")
                    || channelTitle.localizedCaseInsensitiveContains("Official") {
                    return .officialVideo
                }
                return .unknown
            }()

            let artworkURL = item.snippet.thumbnails?.bestURL.flatMap(URL.init(string:))

            return PlatformCandidate(
                platform: .youtubeMusic,
                platformItemID: videoID,
                title: cleanTitle,
                artist: inferArtist(fromVideoTitle: cleanTitle, channelTitle: channelTitle),
                albumOrChannel: channelTitle.isEmpty ? nil : channelTitle,
                durationSeconds: durationsByID[videoID],
                artworkURL: artworkURL,
                externalURL: URL(string: "https://music.youtube.com/watch?v=\(videoID)"),
                trackKind: trackKind,
                searchSource: .youtubeDataAPI,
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
    }

    public func fetchVideoDurations(videoIDs: [String]) async throws -> [String: Int] {
        let filtered = Array(videoIDs.filter { !$0.isEmpty }.prefix(50))
        guard !filtered.isEmpty else { return [:] }

        let url = try buildURL(
            path: "/videos",
            queryItems: [
                URLQueryItem(name: "part", value: "contentDetails"),
                URLQueryItem(name: "id", value: filtered.joined(separator: ","))
            ]
        )

        let data = try await sendAuthorizedJSONRequest(url: url, method: "GET", body: nil)
        let decoded = try decode(YouTubeListResponse<YouTubeVideoDetailItem>.self, from: data)
        var result: [String: Int] = [:]
        for item in decoded.items {
            if let iso = item.contentDetails?.duration,
               let seconds = Self.parseISO8601Duration(iso) {
                result[item.id] = seconds
            }
        }
        return result
    }

    public func fetchMyPlaylists(maxResults: Int = 50) async throws -> [DestinationPlaylistSummary] {
        let url = try buildURL(
            path: "/playlists",
            queryItems: [
                URLQueryItem(name: "part", value: "snippet,contentDetails,status"),
                URLQueryItem(name: "mine", value: "true"),
                URLQueryItem(name: "maxResults", value: "\(max(1, min(50, maxResults)))")
            ]
        )

        let data = try await sendAuthorizedJSONRequest(url: url, method: "GET", body: nil)
        let decoded = try decode(YouTubeListResponse<YouTubePlaylistItemResponse>.self, from: data)
        return decoded.items.map { item in
            DestinationPlaylistSummary(
                id: item.id,
                title: item.snippet.title,
                trackCount: item.contentDetails?.itemCount,
                privacy: PlaylistPrivacy(rawValue: item.status?.privacyStatus ?? "private"),
                canEdit: true
            )
        }
    }

    public func createPlaylist(
        title: String,
        description: String,
        privacy: PlaylistPrivacy
    ) async throws -> DestinationPlaylistSummary {
        let url = try buildURL(
            path: "/playlists",
            queryItems: [URLQueryItem(name: "part", value: "snippet,status")]
        )

        let payload = YouTubeCreatePlaylistPayload(
            snippet: .init(title: title, description: description),
            status: .init(privacyStatus: privacy.rawValue)
        )
        let body = try JSONEncoder().encode(payload)
        let data = try await sendAuthorizedJSONRequest(url: url, method: "POST", body: body)
        let created = try decode(YouTubePlaylistItemResponse.self, from: data)
        return DestinationPlaylistSummary(
            id: created.id,
            title: created.snippet.title,
            trackCount: created.contentDetails?.itemCount ?? 0,
            privacy: PlaylistPrivacy(rawValue: created.status?.privacyStatus ?? privacy.rawValue) ?? privacy,
            canEdit: true
        )
    }

    public func insertPlaylistItem(playlistID: String, videoID: String) async throws {
        let url = try buildURL(
            path: "/playlistItems",
            queryItems: [URLQueryItem(name: "part", value: "snippet")]
        )

        let payload = YouTubeInsertPlaylistItemPayload(
            snippet: .init(
                playlistId: playlistID,
                resourceId: .init(kind: "youtube#video", videoId: videoID)
            )
        )
        let body = try JSONEncoder().encode(payload)

        // Retry transient HTTP 409 ABORTED conflicts that YouTube throws on rapid serial inserts.
        var conflictAttempt = 0
        while true {
            do {
                _ = try await sendAuthorizedJSONRequest(url: url, method: "POST", body: body)
                return
            } catch YouTubeAPIError.httpError(let code, _) where code == 409 && conflictAttempt < 2 {
                conflictAttempt += 1
                let delayNs = UInt64(conflictAttempt) * 400_000_000
                try await Task.sleep(nanoseconds: delayNs)
            }
        }
    }

    // MARK: - Helpers

    private func sendAuthorizedJSONRequest(
        url: URL,
        method: String,
        body: Data?
    ) async throws -> Data {
        var didForceRefresh = false

        while true {
            let token = try await accessTokenProvider(didForceRefresh)
            var request = URLRequest(url: url)
            request.httpMethod = method
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            if let body {
                request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
                request.httpBody = body
            }

            let (data, response) = try await transport.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse else {
                return data
            }

            let statusCode = httpResponse.statusCode
            if (200..<300).contains(statusCode) {
                return data
            }

            if statusCode == 401 && !didForceRefresh {
                didForceRefresh = true
                continue
            }

            throw Self.mapHTTPError(statusCode: statusCode, response: httpResponse, data: data)
        }
    }

    public static func mapHTTPError(
        statusCode: Int,
        response: HTTPURLResponse?,
        data: Data
    ) -> Error {
        let errorEnvelope = try? JSONDecoder().decode(YouTubeAPIErrorEnvelope.self, from: data)
        let reason = errorEnvelope?.error.errors?.first?.reason
        let message = errorEnvelope?.error.message
            ?? (String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "HTTP \(statusCode)")

        if statusCode == 401 {
            return YouTubeAPIError.unauthorized(message: message)
        }

        if statusCode == 429 || (500...504).contains(statusCode) {
            let retryAfter = response?.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
            return HTTPRateLimitError(statusCode: statusCode, retryAfterSeconds: retryAfter, message: message)
        }

        if statusCode == 403 {
            let normalizedReason = reason?.lowercased() ?? ""
            if normalizedReason == "quotaexceeded"
                || normalizedReason == "dailylimitexceeded"
                || normalizedReason == "dailylimitexceededunreg"
                || (normalizedReason.isEmpty && message.localizedCaseInsensitiveContains("quota")) {
                return YouTubeAPIError.quotaExceeded(message: message)
            }
            if normalizedReason == "ratelimitexceeded" || normalizedReason == "userratelimitexceeded" {
                return HTTPRateLimitError(statusCode: 429, retryAfterSeconds: 2, message: message)
            }
            return YouTubeAPIError.forbidden(reason: reason, message: message)
        }

        if statusCode == 400 || statusCode == 404 {
            return YouTubeAPIError.trackRejected(statusCode: statusCode, reason: reason, message: message)
        }

        return YouTubeAPIError.httpError(statusCode: statusCode, message: message)
    }

    public static func parseISO8601Duration(_ duration: String) -> Int? {
        let trimmed = duration.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard trimmed.hasPrefix("P"), let tIndex = trimmed.firstIndex(of: "T") else {
            return nil
        }
        let timePart = String(trimmed[trimmed.index(after: tIndex)...])
        guard !timePart.isEmpty else { return nil }

        var hours = 0
        var minutes = 0
        var seconds = 0
        var numberBuffer = ""

        for ch in timePart {
            if ch.isNumber {
                numberBuffer.append(ch)
            } else {
                let value = Int(numberBuffer) ?? 0
                numberBuffer = ""
                switch ch {
                case "H": hours = value
                case "M": minutes = value
                case "S": seconds = value
                default: break
                }
            }
        }

        let total = hours * 3600 + minutes * 60 + seconds
        return total > 0 ? total : nil
    }

    private func inferArtist(fromVideoTitle title: String, channelTitle: String) -> String {
        if channelTitle.hasSuffix(" - Topic") {
            return String(channelTitle.dropLast(" - Topic".count))
        }
        if channelTitle.hasSuffix("- Topic") {
            return String(channelTitle.dropLast("- Topic".count)).trimmingCharacters(in: .whitespaces)
        }
        if let range = title.range(of: " - ") {
            let left = String(title[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !left.isEmpty {
                return left
            }
        }
        return channelTitle
    }

    private func buildURL(path: String, queryItems: [URLQueryItem]) throws -> URL {
        guard var components = URLComponents(string: Self.baseURL + path) else {
            throw YouTubeAPIError.decodingError("Invalid endpoint \(path)")
        }
        components.queryItems = queryItems
        guard let url = components.url else {
            throw YouTubeAPIError.decodingError("Failed to assemble URL for \(path)")
        }
        return url
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw YouTubeAPIError.decodingError(error.localizedDescription)
        }
    }
}

// MARK: - API Models

private struct YouTubeListResponse<Item: Decodable>: Decodable {
    let items: [Item]
}

private struct YouTubeChannelItem: Decodable {
    struct Snippet: Decodable {
        let title: String
        let customUrl: String?
    }
    let id: String
    let snippet: Snippet
}

private struct YouTubeSearchItem: Decodable {
    struct Identifier: Decodable {
        let videoId: String?
    }
    struct Snippet: Decodable {
        let title: String
        let channelTitle: String
        let thumbnails: YouTubeThumbnailSet?
    }
    let id: Identifier
    let snippet: Snippet
}

private struct YouTubeVideoDetailItem: Decodable {
    struct ContentDetails: Decodable {
        let duration: String?
    }
    let id: String
    let contentDetails: ContentDetails?
}

private struct YouTubePlaylistItemResponse: Decodable {
    struct Snippet: Decodable {
        let title: String
    }
    struct ContentDetails: Decodable {
        let itemCount: Int?
    }
    struct Status: Decodable {
        let privacyStatus: String?
    }
    let id: String
    let snippet: Snippet
    let contentDetails: ContentDetails?
    let status: Status?
}

private struct YouTubeThumbnailSet: Decodable {
    struct Thumbnail: Decodable {
        let url: String?
    }
    let high: Thumbnail?
    let medium: Thumbnail?
    let `default`: Thumbnail?

    var bestURL: String? {
        high?.url ?? medium?.url ?? `default`?.url
    }
}

private struct YouTubeCreatePlaylistPayload: Encodable {
    struct Snippet: Encodable {
        let title: String
        let description: String
    }
    struct Status: Encodable {
        let privacyStatus: String
    }
    let snippet: Snippet
    let status: Status
}

private struct YouTubeInsertPlaylistItemPayload: Encodable {
    struct Snippet: Encodable {
        struct ResourceID: Encodable {
            let kind: String
            let videoId: String
        }
        let playlistId: String
        let resourceId: ResourceID
    }
    let snippet: Snippet
}

private struct YouTubeAPIErrorEnvelope: Decodable {
    struct ErrorBody: Decodable {
        struct Detail: Decodable {
            let reason: String?
        }
        let code: Int?
        let message: String?
        let errors: [Detail]?
    }
    let error: ErrorBody
}
