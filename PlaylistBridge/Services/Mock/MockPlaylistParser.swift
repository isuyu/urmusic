import Foundation

/// Mock QQ Music parser used in M1 skeleton before real QQLinkResolver and WKWebView extraction in Step 3.
public struct MockPlaylistParser: PlaylistParserProtocol {
    public init() {}

    public func parseFromShareText(_ text: String) async throws -> SourcePlaylist {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw PlaylistParseError.emptyInput
        }

        try await Task.sleep(nanoseconds: 350_000_000)

        let lower = trimmed.lowercased()
        if lower.contains("webview") {
            let fallbackURL = URL(string: "https://y.qq.com/n/ryqq/playlist/8801234567")!
            throw PlaylistParseError.requiresWebViewFallback(url: fallbackURL)
        }

        guard lower.contains("http") || lower.contains("y.qq.com") else {
            throw PlaylistParseError.noValidURLFound
        }

        let extractedID = extractPlaylistID(from: trimmed) ?? "8801234567"
        return Self.samplePlaylist(
            id: extractedID,
            sourceURL: URL(string: "https://y.qq.com/n/ryqq/playlist/\(extractedID)"),
            method: .directAPI
        )
    }

    public func parseWithWebViewFallback(url: URL) async throws -> SourcePlaylist {
        try await Task.sleep(nanoseconds: 500_000_000)
        return Self.samplePlaylist(
            id: extractPlaylistID(from: url.absoluteString) ?? "8801234567",
            sourceURL: url,
            method: .webViewJS
        )
    }

    public func parsePlainText(_ text: String, options: PlainTextParseOptions) throws -> SourcePlaylist {
        let lines = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        guard !lines.isEmpty else {
            throw PlaylistParseError.emptyInput
        }

        var tracks: [SourceTrack] = []
        let delimiter = options.delimiter.isEmpty ? "-" : options.delimiter

        for (rawIdx, rawLine) in lines.enumerated() {
            if rawIdx == 0 {
                let headerCheck = rawLine.lowercased()
                if (headerCheck.contains("title") && headerCheck.contains("artist"))
                    || (headerCheck.contains("歌名") && headerCheck.contains("歌手")) {
                    continue
                }
            }

            let cleanedLine = options.stripLeadingTrackNumbers
                ? stripLeadingIndex(rawLine)
                : rawLine

            let parts = splitLine(cleanedLine, delimiter: delimiter)
            let title: String
            let artist: String

            if parts.count >= 2 {
                switch options.columnOrder {
                case .titleThenArtist:
                    title = parts[0]
                    artist = parts[1]
                case .artistThenTitle:
                    artist = parts[0]
                    title = parts[1]
                }
            } else {
                title = cleanedLine
                artist = ""
            }

            guard !title.isEmpty else { continue }
            tracks.append(
                SourceTrack(
                    index: tracks.count + 1,
                    title: title,
                    artist: artist
                )
            )
        }

        guard !tracks.isEmpty else {
            throw PlaylistParseError.invalidPlainTextFormat
        }

        return SourcePlaylist(
            title: "Imported Text Playlist (\(tracks.count))",
            description: "Parsed from plain text / CSV",
            parseMethod: .plainText,
            tracks: tracks
        )
    }

    private func extractPlaylistID(from text: String) -> String? {
        let pattern = #"(?:disstid=|id=|playlist/)(\d{5,15})"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[range])
    }

    private func stripLeadingIndex(_ line: String) -> String {
        let pattern = #"^\s*(?:\d+[\.\、\)\:]|\[\d+\])\s*"#
        return line.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
    }

    private func splitLine(_ line: String, delimiter: String) -> [String] {
        if delimiter == "-" {
            if let spacedRange = line.range(of: " - ") {
                let left = String(line[..<spacedRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                let right = String(line[spacedRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                return [left, right]
            }
        }
        guard let range = line.range(of: delimiter) else {
            return [line]
        }
        let left = String(line[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        let right = String(line[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        return [left, right]
    }

    public static func samplePlaylist(
        id: String = "8801234567",
        sourceURL: URL? = URL(string: "https://y.qq.com/n/ryqq/playlist/8801234567"),
        method: ParseMethod = .directAPI
    ) -> SourcePlaylist {
        SourcePlaylist(
            sourceURL: sourceURL,
            playlistID: id,
            title: "通勤华语精选 · QQ歌单",
            description: "Mock M1 sample playlist covering Live, Instrumental, feat., movie theme, and Traditional/Simplified edge cases.",
            parseMethod: method,
            tracks: [
                SourceTrack(index: 1, title: "晴天", artist: "周杰伦", album: "叶惠美", durationSeconds: 269, sourceTrackID: "0039MnYb0qxYhV"),
                SourceTrack(index: 2, title: "浮夸 (Live)", artist: "陈奕迅", album: "DUO 陈奕迅2010演唱会", durationSeconds: 285, sourceTrackID: "001fXNWa3vwVLd"),
                SourceTrack(index: 3, title: "珊瑚海 [feat. Lara梁心颐]", artist: "周杰伦 / 梁心颐", album: "十一月的萧邦", durationSeconds: 254, sourceTrackID: "002B2L2K1Q7r6Y"),
                SourceTrack(index: 4, title: "富士山下（伴奏）", artist: "陈奕迅", album: "What's Going On...?", durationSeconds: 259, sourceTrackID: "000909M521yL1A"),
                SourceTrack(index: 5, title: "光年之外《太空旅客》电影中国区主题曲", artist: "G.E.M. 邓紫棋", album: "新的心跳", durationSeconds: 235, sourceTrackID: "00153g9k1nN4zZ"),
                SourceTrack(index: 6, title: "发如雪", artist: "周杰伦", album: "十一月的萧邦", durationSeconds: 299, sourceTrackID: "004e5P5r2o6Y4C"),
                SourceTrack(index: 7, title: "Cruel Summer", artist: "Taylor Swift", album: "Lover", durationSeconds: 178, sourceTrackID: "001L4M5o2A8x1B"),
                SourceTrack(index: 8, title: "晚风与深夜电台 (Demo)", artist: "独立卧室计划", album: "Demo 2024", durationSeconds: 212, sourceTrackID: "000DemoTrack99")
            ]
        )
    }
}
