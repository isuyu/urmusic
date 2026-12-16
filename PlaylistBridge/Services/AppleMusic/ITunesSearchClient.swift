import Foundation

public enum ITunesSearchError: LocalizedError, Sendable {
    case invalidEndpoint
    case httpStatus(Int, String)
    case decodingFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint:
            return "Invalid iTunes Search API endpoint."
        case .httpStatus(let code, let message):
            return "iTunes Search API failed (HTTP \(code)): \(message)"
        case .decodingFailed(let detail):
            return "Failed to parse iTunes Search API response: \(detail)"
        }
    }
}

/// Mode A public iTunes Search API client requiring no paid Apple Developer Program account or MusicKit entitlement.
public struct ITunesSearchClient: Sendable {
    private static let endpoint = "https://itunes.apple.com/search"

    private let transport: any HTTPTransport
    private let preferredCountryCode: String

    public init(
        transport: any HTTPTransport = URLSessionHTTPTransport(),
        preferredCountryCode: String? = nil
    ) {
        self.transport = transport
        if let preferredCountryCode, !preferredCountryCode.isEmpty {
            self.preferredCountryCode = preferredCountryCode.uppercased()
        } else {
            self.preferredCountryCode = Self.defaultStorefrontCountryCode()
        }
    }

    public func searchSongs(query: String, limit: Int = 8) async throws -> [PlatformCandidate] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let primary = try await executeSearch(
            query: trimmed,
            countryCode: preferredCountryCode,
            limit: limit
        )
        if !primary.isEmpty {
            return primary
        }

        let fallbackCountry: String = {
            if Self.containsCJK(trimmed) && preferredCountryCode != "CN" {
                return "CN"
            }
            if preferredCountryCode != "US" {
                return "US"
            }
            return "HK"
        }()

        if fallbackCountry != preferredCountryCode {
            return try await executeSearch(
                query: trimmed,
                countryCode: fallbackCountry,
                limit: limit
            )
        }
        return []
    }

    private func executeSearch(
        query: String,
        countryCode: String,
        limit: Int
    ) async throws -> [PlatformCandidate] {
        guard var components = URLComponents(string: Self.endpoint) else {
            throw ITunesSearchError.invalidEndpoint
        }
        let clampedLimit = max(1, min(25, limit))
        components.queryItems = [
            URLQueryItem(name: "term", value: query),
            URLQueryItem(name: "media", value: "music"),
            URLQueryItem(name: "entity", value: "song"),
            URLQueryItem(name: "limit", value: "\(clampedLimit)"),
            URLQueryItem(name: "country", value: countryCode),
            URLQueryItem(name: "lang", value: Self.containsCJK(query) ? "zh_cn" : "en_us")
        ]
        guard let url = components.url else {
            throw ITunesSearchError.invalidEndpoint
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await transport.data(for: request)
        if let httpResponse = response as? HTTPURLResponse {
            let statusCode = httpResponse.statusCode
            if statusCode == 429 || (500...504).contains(statusCode) {
                let retryAfter = httpResponse.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
                throw HTTPRateLimitError(
                    statusCode: statusCode,
                    retryAfterSeconds: retryAfter,
                    message: "iTunes Search HTTP \(statusCode)"
                )
            }
            guard (200..<300).contains(statusCode) else {
                let snippet = String(data: data.prefix(200), encoding: .utf8) ?? ""
                throw ITunesSearchError.httpStatus(statusCode, snippet)
            }
        }

        return try Self.parseSearchResponse(data: data, limit: limit)
    }

    public static func parseSearchResponse(data: Data, limit: Int) throws -> [PlatformCandidate] {
        let decoded: ITunesSearchResponsePayload
        do {
            decoded = try JSONDecoder().decode(ITunesSearchResponsePayload.self, from: data)
        } catch {
            throw ITunesSearchError.decodingFailed(error.localizedDescription)
        }

        var seenIDs = Set<String>()
        var output: [PlatformCandidate] = []

        for item in decoded.results {
            guard let trackID = item.trackId,
                  let rawTitle = item.trackName?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawTitle.isEmpty else {
                continue
            }

            let idString = String(trackID)
            guard !seenIDs.contains(idString) else { continue }
            seenIDs.insert(idString)

            let artist = item.artistName?.trimmingCharacters(in: .whitespacesAndNewlines)
            let album = item.collectionName?.trimmingCharacters(in: .whitespacesAndNewlines)
            let durationSeconds = item.trackTimeMillis.map { max(1, Int((Double($0) / 1000.0).rounded())) }
            let artworkURL = upgradeArtworkURL(item.artworkUrl100)
            let externalURL = normalizeAppleMusicURL(item.trackViewUrl, trackID: idString)

            output.append(
                PlatformCandidate(
                    platform: .appleMusic,
                    platformItemID: idString,
                    title: rawTitle,
                    artist: (artist?.isEmpty == false ? artist! : "Unknown Artist"),
                    albumOrChannel: (album?.isEmpty == false ? album : nil),
                    durationSeconds: durationSeconds,
                    artworkURL: artworkURL,
                    externalURL: externalURL,
                    trackKind: .officialAudio,
                    searchSource: .iTunesPublicAPI,
                    scoreBreakdown: MatchScoreBreakdown(
                        titleScore: 0,
                        artistScore: 0,
                        durationScore: 0,
                        penalty: 0,
                        bonus: 0,
                        totalScore: 0
                    )
                )
            )
            if output.count >= max(1, limit) {
                break
            }
        }

        return output
    }

    public static func normalizeAppleMusicURL(_ rawURL: String?, trackID: String) -> URL? {
        if let rawURL, !rawURL.isEmpty {
            let upgraded = rawURL.replacingOccurrences(of: "://itunes.apple.com/", with: "://music.apple.com/")
            if let url = URL(string: upgraded) {
                return url
            }
        }
        return URL(string: "https://music.apple.com/song/\(trackID)")
    }

    public static func upgradeArtworkURL(_ rawURL: String?) -> URL? {
        guard let rawURL, !rawURL.isEmpty else { return nil }
        let upgraded = rawURL
            .replacingOccurrences(of: "100x100bb", with: "300x300bb")
            .replacingOccurrences(of: "60x60bb", with: "300x300bb")
        return URL(string: upgraded)
    }

    private static func defaultStorefrontCountryCode() -> String {
        if let region = Locale.current.region?.identifier.uppercased(), region.count == 2 {
            return region
        }
        return "US"
    }

    private static func containsCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            (0x4E00...0x9FFF).contains(scalar.value)
        }
    }
}

private struct ITunesSearchResponsePayload: Decodable {
    let resultCount: Int?
    let results: [ITunesTrackItem]
}

private struct ITunesTrackItem: Decodable {
    let trackId: Int64?
    let trackName: String?
    let artistName: String?
    let collectionName: String?
    let trackViewUrl: String?
    let artworkUrl100: String?
    let trackTimeMillis: Int?
}
