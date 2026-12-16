import Foundation

public enum YouTubeInnerTubeError: LocalizedError, Sendable {
    case invalidEndpoint
    case httpStatus(Int, String)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint:
            return "Invalid YouTube Music InnerTube endpoint."
        case .httpStatus(let code, let message):
            return "YouTube Music InnerTube failed (HTTP \(code)): \(message)"
        case .invalidResponse:
            return "YouTube Music InnerTube returned an unreadable response."
        }
    }
}

/// Zero-quota YouTube Music InnerTube search client (WEB_REMIX).
public struct YouTubeInnerTubeClient: Sendable {
    private static let searchURL = URL(string: "https://music.youtube.com/youtubei/v1/search?prettyPrint=false")!
    private static let songsFilterParams = "EgWKAQIIAWoKEAMQBBAJEAoQBQ=="
    private static let clientVersion = "1.20260301.01.00"

    private let transport: any HTTPTransport

    public init(transport: any HTTPTransport = URLSessionHTTPTransport()) {
        self.transport = transport
    }

    public func searchSongs(query: String, limit: Int = 8) async throws -> [PlatformCandidate] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let songsFiltered = try await performSearchRequest(
            query: trimmed,
            params: Self.songsFilterParams,
            limit: limit,
            assumeSongsCategory: true
        )
        if !songsFiltered.isEmpty {
            return songsFiltered
        }

        // Unfiltered InnerTube search remains zero official Data API quota and catches tracks
        // that YouTube Music indexes under video/other shelves rather than ATV Songs.
        return try await performSearchRequest(
            query: trimmed,
            params: nil,
            limit: limit,
            assumeSongsCategory: false
        )
    }

    private func performSearchRequest(
        query: String,
        params: String?,
        limit: Int,
        assumeSongsCategory: Bool
    ) async throws -> [PlatformCandidate] {
        var clientPayload: [String: Any] = [
            "clientName": "WEB_REMIX",
            "clientVersion": Self.clientVersion,
            "hl": "zh-CN",
            "gl": "US"
        ]
        if let regionCode = Locale.current.region?.identifier, regionCode.count == 2 {
            clientPayload["gl"] = regionCode.uppercased()
        }

        var bodyDict: [String: Any] = [
            "context": [
                "client": clientPayload
            ],
            "query": query
        ]
        if let params {
            bodyDict["params"] = params
        }

        var request = URLRequest(url: Self.searchURL)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("https://music.youtube.com", forHTTPHeaderField: "Origin")
        request.setValue("https://music.youtube.com/", forHTTPHeaderField: "Referer")
        request.setValue("67", forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue(Self.clientVersion, forHTTPHeaderField: "X-YouTube-Client-Version")
        request.setValue("zh-CN,zh;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36",
            forHTTPHeaderField: "User-Agent"
        )
        request.httpBody = try JSONSerialization.data(withJSONObject: bodyDict)

        let (data, response) = try await transport.data(for: request)
        if let httpResponse = response as? HTTPURLResponse {
            let statusCode = httpResponse.statusCode
            if statusCode == 429 || (500...504).contains(statusCode) {
                let retryAfter = httpResponse.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
                throw HTTPRateLimitError(
                    statusCode: statusCode,
                    retryAfterSeconds: retryAfter,
                    message: "InnerTube HTTP \(statusCode)"
                )
            }
            guard (200..<300).contains(statusCode) else {
                let snippet = String(data: data.prefix(240), encoding: .utf8) ?? ""
                throw YouTubeInnerTubeError.httpStatus(statusCode, snippet)
            }
        }

        return try Self.parseSearchResponse(
            data: data,
            limit: limit,
            assumeSongsCategory: assumeSongsCategory
        )
    }

    // MARK: - Recursive JSON Parser

    public static func parseSearchResponse(
        data: Data,
        limit: Int,
        assumeSongsCategory: Bool
    ) throws -> [PlatformCandidate] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw YouTubeInnerTubeError.invalidResponse
        }

        var candidates: [PlatformCandidate] = []
        var seenVideoIDs = Set<String>()

        collectCandidates(
            from: root,
            limit: max(1, limit),
            assumeSongsCategory: assumeSongsCategory,
            seenVideoIDs: &seenVideoIDs,
            output: &candidates
        )
        return Array(candidates.prefix(max(1, limit)))
    }

    private static func collectCandidates(
        from node: Any,
        limit: Int,
        assumeSongsCategory: Bool,
        seenVideoIDs: inout Set<String>,
        output: inout [PlatformCandidate]
    ) {
        guard output.count < limit else { return }

        if let dict = node as? [String: Any] {
            if let listItem = dict["musicResponsiveListItemRenderer"] as? [String: Any],
               let candidate = parseResponsiveListItem(
                   listItem,
                   assumeSongsCategory: assumeSongsCategory
               ),
               !seenVideoIDs.contains(candidate.platformItemID) {
                seenVideoIDs.insert(candidate.platformItemID)
                output.append(candidate)
                if output.count >= limit { return }
            }

            if let twoRowItem = dict["musicTwoRowItemRenderer"] as? [String: Any],
               let candidate = parseTwoRowItem(
                   twoRowItem,
                   assumeSongsCategory: assumeSongsCategory
               ),
               !seenVideoIDs.contains(candidate.platformItemID) {
                seenVideoIDs.insert(candidate.platformItemID)
                output.append(candidate)
                if output.count >= limit { return }
            }

            for (_, value) in dict {
                collectCandidates(
                    from: value,
                    limit: limit,
                    assumeSongsCategory: assumeSongsCategory,
                    seenVideoIDs: &seenVideoIDs,
                    output: &output
                )
                if output.count >= limit { return }
            }
        } else if let array = node as? [Any] {
            for element in array {
                collectCandidates(
                    from: element,
                    limit: limit,
                    assumeSongsCategory: assumeSongsCategory,
                    seenVideoIDs: &seenVideoIDs,
                    output: &output
                )
                if output.count >= limit { return }
            }
        }
    }

    private static func parseResponsiveListItem(
        _ item: [String: Any],
        assumeSongsCategory: Bool
    ) -> PlatformCandidate? {
        guard let watchInfo = extractWatchInfo(from: item), !watchInfo.videoID.isEmpty else {
            return nil
        }

        let flexColumns = item["flexColumns"] as? [[String: Any]] ?? []
        let columnTexts: [String] = flexColumns.compactMap { col in
            guard let renderer = col["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any] else {
                return nil
            }
            return joinRunsText(renderer["text"] as? [String: Any])
        }

        let rawTitle = columnTexts.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !rawTitle.isEmpty else { return nil }

        let fixedDurationSeconds: Int? = (item["fixedColumns"] as? [[String: Any]])?
            .compactMap { col -> String? in
                guard let renderer = col["musicResponsiveListItemFixedColumnRenderer"] as? [String: Any] else {
                    return nil
                }
                return joinRunsText(renderer["text"] as? [String: Any])
            }
            .compactMap { parseDurationSeconds($0) }
            .first

        let subtitleColumns = Array(columnTexts.dropFirst())
        let parsedSubtitle = parseSubtitleSegments(
            rawSegments: subtitleColumns.flatMap { splitMetadataLine($0) },
            fallbackDurationSeconds: fixedDurationSeconds
        )

        let artist = parsedSubtitle.artist.isEmpty ? "Unknown Artist" : parsedSubtitle.artist
        let artworkURL = extractThumbnailURL(from: item)
        let trackKind = classifyTrackKind(
            musicVideoType: watchInfo.musicVideoType,
            albumOrChannel: parsedSubtitle.albumOrChannel,
            assumeSongsCategory: assumeSongsCategory
        )

        return PlatformCandidate(
            platform: .youtubeMusic,
            platformItemID: watchInfo.videoID,
            title: rawTitle,
            artist: artist,
            albumOrChannel: parsedSubtitle.albumOrChannel,
            durationSeconds: parsedSubtitle.durationSeconds,
            artworkURL: artworkURL,
            externalURL: URL(string: "https://music.youtube.com/watch?v=\(watchInfo.videoID)"),
            trackKind: trackKind,
            searchSource: .youtubeInnerTube,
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

    private static func parseTwoRowItem(
        _ item: [String: Any],
        assumeSongsCategory: Bool
    ) -> PlatformCandidate? {
        guard let watchInfo = extractWatchInfo(from: item), !watchInfo.videoID.isEmpty else {
            return nil
        }

        let rawTitle = joinRunsText(item["title"] as? [String: Any])?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !rawTitle.isEmpty else { return nil }

        let subtitleLine = joinRunsText(item["subtitle"] as? [String: Any]) ?? ""
        let parsedSubtitle = parseSubtitleSegments(
            rawSegments: splitMetadataLine(subtitleLine),
            fallbackDurationSeconds: nil
        )
        let artist = parsedSubtitle.artist.isEmpty ? "Unknown Artist" : parsedSubtitle.artist
        let artworkURL = extractThumbnailURL(from: item["thumbnailRenderer"] ?? item)
        let trackKind = classifyTrackKind(
            musicVideoType: watchInfo.musicVideoType,
            albumOrChannel: parsedSubtitle.albumOrChannel,
            assumeSongsCategory: assumeSongsCategory
        )

        return PlatformCandidate(
            platform: .youtubeMusic,
            platformItemID: watchInfo.videoID,
            title: rawTitle,
            artist: artist,
            albumOrChannel: parsedSubtitle.albumOrChannel,
            durationSeconds: parsedSubtitle.durationSeconds,
            artworkURL: artworkURL,
            externalURL: URL(string: "https://music.youtube.com/watch?v=\(watchInfo.videoID)"),
            trackKind: trackKind,
            searchSource: .youtubeInnerTube,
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

    // MARK: - Field Extractors

    private struct WatchInfo {
        let videoID: String
        let musicVideoType: String?
    }

    private static func extractWatchInfo(from item: [String: Any]) -> WatchInfo? {
        let directID = (item["playlistItemData"] as? [String: Any])?["videoId"] as? String

        let overlayEndpoint = nestedDict(
            item,
            path: [
                "overlay",
                "musicItemThumbnailOverlayRenderer",
                "content",
                "musicPlayButtonRenderer",
                "playNavigationEndpoint",
                "watchEndpoint"
            ]
        )

        let navEndpoint = nestedDict(item, path: ["navigationEndpoint", "watchEndpoint"])

        let firstColEndpoint: [String: Any]? = {
            guard let flexColumns = item["flexColumns"] as? [[String: Any]],
                  let first = flexColumns.first,
                  let renderer = first["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any],
                  let textDict = renderer["text"] as? [String: Any],
                  let runs = textDict["runs"] as? [[String: Any]],
                  let firstRun = runs.first else {
                return nil
            }
            return nestedDict(firstRun, path: ["navigationEndpoint", "watchEndpoint"])
        }()

        let resolvedEndpoint = overlayEndpoint ?? firstColEndpoint ?? navEndpoint
        let endpointVideoID = resolvedEndpoint?["videoId"] as? String
        let videoID = [directID, endpointVideoID]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty })

        guard let videoID else { return nil }

        let musicConfig = resolvedEndpoint?["watchEndpointMusicConfig"] as? [String: Any]
        let musicVideoType = musicConfig?["musicVideoType"] as? String
        return WatchInfo(videoID: videoID, musicVideoType: musicVideoType)
    }

    private static func extractThumbnailURL(from node: Any) -> URL? {
        guard let dict = node as? [String: Any] else { return nil }
        let thumbnails =
            nestedDict(dict, path: ["thumbnail", "musicThumbnailRenderer", "thumbnail"])?["thumbnails"] as? [[String: Any]]
            ?? nestedDict(dict, path: ["musicThumbnailRenderer", "thumbnail"])?["thumbnails"] as? [[String: Any]]
            ?? (dict["thumbnails"] as? [[String: Any]])

        guard let rawURL = thumbnails?.last?["url"] as? String, !rawURL.isEmpty else {
            return nil
        }
        let normalized = rawURL.hasPrefix("//") ? "https:" + rawURL : rawURL
        return URL(string: normalized)
    }

    private static func joinRunsText(_ textDict: [String: Any]?) -> String? {
        guard let textDict else { return nil }
        if let simple = textDict["simpleText"] as? String {
            return simple
        }
        guard let runs = textDict["runs"] as? [[String: Any]] else { return nil }
        let joined = runs.compactMap { $0["text"] as? String }.joined()
        return joined.isEmpty ? nil : joined
    }

    private static func splitMetadataLine(_ line: String) -> [String] {
        line
            .replacingOccurrences(of: " • ", with: "\n")
            .replacingOccurrences(of: "•", with: "\n")
            .replacingOccurrences(of: " · ", with: "\n")
            .replacingOccurrences(of: "·", with: "\n")
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func parseSubtitleSegments(
        rawSegments: [String],
        fallbackDurationSeconds: Int?
    ) -> (artist: String, albumOrChannel: String?, durationSeconds: Int?) {
        let ignoredTypeLabels: Set<String> = [
            "song", "video", "single", "ep", "album",
            "歌曲", "视频", "单曲", "专辑", "mv"
        ]

        var durationSeconds = fallbackDurationSeconds
        var metadataSegments: [String] = []

        for segment in rawSegments {
            let trimmed = segment.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            if ignoredTypeLabels.contains(trimmed.lowercased()) {
                continue
            }
            if durationSeconds == nil, let parsedDuration = parseDurationSeconds(trimmed) {
                durationSeconds = parsedDuration
                continue
            }
            if looksLikePlayOrViewCount(trimmed) {
                continue
            }
            metadataSegments.append(trimmed)
        }

        let artist = metadataSegments.first ?? ""
        let albumOrChannel = metadataSegments.count >= 2 ? metadataSegments[1] : nil
        return (artist, albumOrChannel, durationSeconds)
    }

    private static func looksLikePlayOrViewCount(_ segment: String) -> Bool {
        let lower = segment.lowercased()
        return lower.contains("views")
            || lower.contains("view")
            || lower.contains("plays")
            || lower.contains("play")
            || segment.contains("次观看")
            || segment.contains("次播放")
    }

    private static func classifyTrackKind(
        musicVideoType: String?,
        albumOrChannel: String?,
        assumeSongsCategory: Bool
    ) -> CandidateTrackKind {
        switch musicVideoType {
        case "MUSIC_VIDEO_TYPE_ATV", "MUSIC_VIDEO_TYPE_OFFICIAL_SOURCE_MUSIC":
            return .officialAudio
        case "MUSIC_VIDEO_TYPE_OMV":
            return .officialVideo
        case "MUSIC_VIDEO_TYPE_UGC":
            return .userGenerated
        default:
            break
        }

        if let albumOrChannel {
            let trimmed = albumOrChannel.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasSuffix("- Topic") || trimmed.hasSuffix(" - Topic") {
                return .officialAudio
            }
        }

        return assumeSongsCategory ? .officialAudio : .unknown
    }

    private static func parseDurationSeconds(_ text: String) -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.range(of: #"^\d{1,2}:\d{2}(:\d{2})?$"#, options: .regularExpression) != nil else {
            return nil
        }

        let parts = trimmed.split(separator: ":").compactMap { Int($0) }
        if parts.count == 2 {
            return parts[0] * 60 + parts[1]
        }
        if parts.count == 3 {
            return parts[0] * 3600 + parts[1] * 60 + parts[2]
        }
        return nil
    }

    private static func nestedDict(_ root: [String: Any], path: [String]) -> [String: Any]? {
        var current: Any = root
        for key in path {
            guard let dict = current as? [String: Any], let next = dict[key] else {
                return nil
            }
            current = next
        }
        return current as? [String: Any]
    }
}
