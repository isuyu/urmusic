import Foundation

public struct QQHTTPResponse: Sendable {
    public let data: Data
    public let statusCode: Int
    public let finalURL: URL
    public let redirectChain: [URL]

    public init(
        data: Data,
        statusCode: Int,
        finalURL: URL,
        redirectChain: [URL] = []
    ) {
        self.data = data
        self.statusCode = statusCode
        self.finalURL = finalURL
        self.redirectChain = redirectChain
    }
}

public protocol QQHTTPClient: Sendable {
    func get(url: URL, headers: [String: String], maxRedirects: Int) async throws -> QQHTTPResponse
}

/// URLSession-backed HTTP client that records every 301/302 redirect target URL.
public struct URLSessionQQHTTPClient: QQHTTPClient {
    private final class RedirectTracker: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private let maxRedirects: Int
        private var urls: [URL] = []

        init(maxRedirects: Int) {
            self.maxRedirects = maxRedirects
        }

        var recordedURLs: [URL] {
            lock.lock()
            defer { lock.unlock() }
            return urls
        }

        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            lock.lock()
            let count = urls.count
            if let nextURL = request.url {
                urls.append(nextURL)
            }
            lock.unlock()

            if count >= maxRedirects {
                completionHandler(nil)
            } else {
                completionHandler(request)
            }
        }
    }

    private let timeoutInterval: TimeInterval

    public init(timeoutInterval: TimeInterval = 8) {
        self.timeoutInterval = timeoutInterval
    }

    public func get(
        url: URL,
        headers: [String: String],
        maxRedirects: Int
    ) async throws -> QQHTTPResponse {
        let tracker = RedirectTracker(maxRedirects: maxRedirects)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeoutInterval
        config.timeoutIntervalForResource = timeoutInterval * 1.5
        config.httpCookieAcceptPolicy = .always

        let session = URLSession(configuration: config, delegate: tracker, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }

        do {
            let (data, response) = try await session.data(for: request)
            let httpResponse = response as? HTTPURLResponse
            let statusCode = httpResponse?.statusCode ?? 0
            let finalURL = httpResponse?.url ?? tracker.recordedURLs.last ?? url

            return QQHTTPResponse(
                data: data,
                statusCode: statusCode,
                finalURL: finalURL,
                redirectChain: [url] + tracker.recordedURLs
            )
        } catch {
            let recorded = tracker.recordedURLs
            if let lastURL = recorded.last {
                return QQHTTPResponse(
                    data: Data(),
                    statusCode: 0,
                    finalURL: lastURL,
                    redirectChain: [url] + recorded
                )
            }
            throw error
        }
    }
}

/// Tier-1 QQ Music link resolver: extracts URLs from share text, tracks 302 redirects for `disstid`,
/// attempts direct playlist endpoints, and raises `.requiresWebViewFallback` when direct access fails.
public struct QQLinkResolver: Sendable {
    public static let mobileUserAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 17_4 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.4 Mobile/15E148 Safari/604.1"

    private let httpClient: any QQHTTPClient

    public init(httpClient: any QQHTTPClient = URLSessionQQHTTPClient()) {
        self.httpClient = httpClient
    }

    public func resolveAndFetch(from shareText: String) async throws -> SourcePlaylist {
        let trimmed = shareText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw PlaylistParseError.emptyInput
        }

        guard let extractedURL = Self.extractURL(from: trimmed) else {
            throw PlaylistParseError.noValidURLFound
        }

        var candidateURLs: [URL] = [extractedURL]
        var resolvedURL = extractedURL
        var disstid = Self.extractPlaylistID(from: candidateURLs)
        var landingHTML: String?

        if disstid == nil {
            if let redirectResponse = try? await httpClient.get(
                url: extractedURL,
                headers: [
                    "User-Agent": Self.mobileUserAgent,
                    "Referer": "https://y.qq.com/"
                ],
                maxRedirects: 8
            ) {
                candidateURLs.append(contentsOf: redirectResponse.redirectChain)
                candidateURLs.append(redirectResponse.finalURL)
                resolvedURL = redirectResponse.finalURL
                disstid = Self.extractPlaylistID(from: candidateURLs)
                if disstid == nil, let html = String(data: redirectResponse.data, encoding: .utf8) {
                    landingHTML = html
                    disstid = Self.extractPlaylistID(fromHTML: html)
                }
            }
        }

        if let disstid {
            if let directPlaylist = try? await fetchDirectAPI(disstid: disstid, sourceURL: resolvedURL) {
                return directPlaylist
            }
        } else if let landingHTML, let htmlID = Self.extractPlaylistID(fromHTML: landingHTML) {
            if let directPlaylist = try? await fetchDirectAPI(disstid: htmlID, sourceURL: resolvedURL) {
                return directPlaylist
            }
            disstid = htmlID
        }

        let fallbackURL = Self.canonicalWebViewURL(disstid: disstid, fallbackURL: resolvedURL)
        throw PlaylistParseError.requiresWebViewFallback(url: fallbackURL)
    }

    public static func extractURL(from shareText: String) -> URL? {
        let pattern = #"https?://[^\s"'<>\]\)），。！？；：、】【》]+"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }

        let nsRange = NSRange(shareText.startIndex..., in: shareText)
        let matches = regex.matches(in: shareText, range: nsRange)
        var allURLs: [URL] = []

        for match in matches {
            guard let range = Range(match.range, in: shareText) else { continue }
            var raw = String(shareText[range])
            while let last = raw.last, ",.;!?:'\"".contains(last) {
                raw.removeLast()
            }
            if let url = URL(string: raw), let host = url.host?.lowercased(), !host.isEmpty {
                allURLs.append(url)
            }
        }

        if let qqURL = allURLs.first(where: { isQQMusicHost($0.host) }) {
            return qqURL
        }
        return allURLs.first
    }

    public static func extractPlaylistID(from urls: [URL]) -> String? {
        let queryKeys = ["disstid", "dissid", "id", "tid", "playlistid", "playlist_id"]
        let pathRegex = try? NSRegularExpression(
            pattern: #"/(?:playlist|playsquare|taoge|details)/(\d{5,15})"#,
            options: [.caseInsensitive]
        )
        let numericFragmentRegex = try? NSRegularExpression(
            pattern: #"(?:disstid|dissid|id|tid)=(\d{5,15})"#,
            options: [.caseInsensitive]
        )

        for url in urls {
            if let components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                if let queryItems = components.queryItems {
                    for key in queryKeys {
                        if let value = queryItems.first(where: { $0.name.lowercased() == key })?.value,
                           isValidPlaylistID(value) {
                            return value
                        }
                    }
                }
                if let fragment = components.fragment, let regex = numericFragmentRegex,
                   let match = regex.firstMatch(in: fragment, range: NSRange(fragment.startIndex..., in: fragment)),
                   let range = Range(match.range(at: 1), in: fragment) {
                    return String(fragment[range])
                }
            }

            let path = url.path
            if let regex = pathRegex,
               let match = regex.firstMatch(in: path, range: NSRange(path.startIndex..., in: path)),
               let range = Range(match.range(at: 1), in: path) {
                return String(path[range])
            }
        }
        return nil
    }

    public static func extractPlaylistID(fromHTML html: String) -> String? {
        let patterns = [
            #"(?:disstid|dissid|tid)\s*[:=]\s*["']?(\d{5,15})["']?"#,
            #"taoge\.html\?[^"'\s]*id=(\d{5,15})"#,
            #"/playlist/(\d{5,15})"#
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
               let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
               let range = Range(match.range(at: 1), in: html) {
                return String(html[range])
            }
        }
        return nil
    }

    public static func canonicalWebViewURL(disstid: String?, fallbackURL: URL) -> URL {
        if let disstid, isValidPlaylistID(disstid),
           let h5URL = URL(string: "https://i.y.qq.com/n2/m/share/details/taoge.html?id=\(disstid)") {
            return h5URL
        }
        return fallbackURL
    }

    private func fetchDirectAPI(disstid: String, sourceURL: URL) async throws -> SourcePlaylist {
        let headers = [
            "User-Agent": Self.mobileUserAgent,
            "Referer": "https://y.qq.com/",
            "Origin": "https://y.qq.com",
            "Accept": "application/json, text/plain, */*"
        ]

        if let cdURL = buildCdInfoURL(disstid: disstid) {
            if let response = try? await httpClient.get(url: cdURL, headers: headers, maxRedirects: 4),
               (200..<300).contains(response.statusCode),
               let parsed = try? QQPlaylistJSONDecoder.decodeDirectAPIResponse(
                   response.data,
                   fallbackPlaylistID: disstid,
                   sourceURL: sourceURL
               ) {
                return parsed
            }
        }

        if let musicuURL = buildMusicuURL(disstid: disstid) {
            if let response = try? await httpClient.get(url: musicuURL, headers: headers, maxRedirects: 4),
               (200..<300).contains(response.statusCode),
               let parsed = try? QQPlaylistJSONDecoder.decodeDirectAPIResponse(
                   response.data,
                   fallbackPlaylistID: disstid,
                   sourceURL: sourceURL
               ) {
                return parsed
            }
        }

        throw PlaylistParseError.noTracksExtracted
    }

    private func buildCdInfoURL(disstid: String) -> URL? {
        var components = URLComponents(string: "https://c.y.qq.com/qzone/fcg-bin/fcg_ucc_getcdinfo_byids_cp.fcg")
        components?.queryItems = [
            URLQueryItem(name: "type", value: "1"),
            URLQueryItem(name: "json", value: "1"),
            URLQueryItem(name: "utf8", value: "1"),
            URLQueryItem(name: "onlysong", value: "0"),
            URLQueryItem(name: "nosign", value: "1"),
            URLQueryItem(name: "disstid", value: disstid),
            URLQueryItem(name: "format", value: "json")
        ]
        return components?.url
    }

    private func buildMusicuURL(disstid: String) -> URL? {
        let disstidInt = Int64(disstid) ?? 0
        let payload: [String: Any] = [
            "req_0": [
                "module": "music.srfDissInfo.aiDissInfo",
                "method": "uniform_get_Dissinfo",
                "param": [
                    "disstid": disstidInt,
                    "userinfo": 1,
                    "tag": 1,
                    "orderlist": 1,
                    "song_begin": 0,
                    "song_num": 500,
                    "onlysonglist": 0
                ]
            ]
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let jsonString = String(data: data, encoding: .utf8) else {
            return nil
        }

        var components = URLComponents(string: "https://u.y.qq.com/cgi-bin/musicu.fcg")
        components?.queryItems = [
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "data", value: jsonString)
        ]
        return components?.url
    }

    private static func isQQMusicHost(_ host: String?) -> Bool {
        guard let lower = host?.lowercased() else { return false }
        return lower == "y.qq.com" || lower.hasSuffix(".y.qq.com")
    }

    private static func isValidPlaylistID(_ value: String) -> Bool {
        value.range(of: #"^\d{5,15}$"#, options: .regularExpression) != nil
    }
}
