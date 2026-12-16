import Foundation

/// Tier-3 fallback parser for plain-text and CSV/TSV track lists.
public struct PlainTextPlaylistParser: Sendable {
    public init() {}

    public func parse(
        _ text: String,
        options: PlainTextParseOptions = .default,
        playlistTitle: String? = nil
    ) throws -> SourcePlaylist {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        let lines = normalized
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { line in
                !line.isEmpty && !line.hasPrefix("#") && !line.hasPrefix("//")
            }

        guard !lines.isEmpty else {
            throw PlaylistParseError.emptyInput
        }

        let delimiter = options.delimiter.isEmpty ? "-" : options.delimiter
        var tracks: [SourceTrack] = []

        for (rawIdx, rawLine) in lines.enumerated() {
            if rawIdx == 0 && isHeaderRow(rawLine, delimiter: delimiter) {
                continue
            }

            let cleanedLine = options.stripLeadingTrackNumbers
                ? stripLeadingTrackNumber(rawLine)
                : rawLine

            guard !cleanedLine.isEmpty else { continue }

            let columns = splitColumns(cleanedLine, delimiter: delimiter)
            let title: String
            let artist: String
            let album: String?
            let duration: Int?

            if columns.count >= 2 {
                switch options.columnOrder {
                case .titleThenArtist:
                    title = columns[0]
                    artist = columns[1]
                case .artistThenTitle:
                    artist = columns[0]
                    title = columns[1]
                }
                album = columns.count >= 3 && !columns[2].isEmpty ? columns[2] : nil
                duration = columns.count >= 4 ? QQPlaylistJSONDecoder.parseDurationSeconds(columns[3]) : nil
            } else {
                title = cleanedLine
                artist = ""
                album = nil
                duration = nil
            }

            guard !title.isEmpty else { continue }
            tracks.append(
                SourceTrack(
                    index: tracks.count + 1,
                    title: title,
                    artist: artist,
                    album: album,
                    durationSeconds: duration
                )
            )
        }

        guard !tracks.isEmpty else {
            throw PlaylistParseError.invalidPlainTextFormat
        }

        let resolvedTitle = playlistTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = (resolvedTitle?.isEmpty == false ? resolvedTitle! : "Text Playlist (\(tracks.count))")

        return SourcePlaylist(
            title: title,
            description: "Imported via plain text / CSV",
            parseMethod: .plainText,
            tracks: tracks
        )
    }

    private func isHeaderRow(_ line: String, delimiter: String) -> Bool {
        let columns = splitColumns(line, delimiter: delimiter)
            .map { $0.lowercased() }
        guard columns.count >= 2 else { return false }
        let joined = columns.joined(separator: " ")
        let hasTitleKey = joined.contains("title") || joined.contains("song") || joined.contains("track")
            || joined.contains("歌名") || joined.contains("歌曲") || joined.contains("曲名")
        let hasArtistKey = joined.contains("artist") || joined.contains("singer")
            || joined.contains("歌手") || joined.contains("艺人")
        return hasTitleKey && hasArtistKey
    }

    private func stripLeadingTrackNumber(_ line: String) -> String {
        // Only strip explicit list prefixes ("1. ", "02、", "3) ", "[4] ", "(5) ")
        // so numeric titles like "1989 - Taylor Swift" remain untouched.
        let pattern = #"^\s*(?:\d+[\.\、\)\:]|\[\d+\]|\(\d+\))\s*"#
        return line.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func splitColumns(_ line: String, delimiter: String) -> [String] {
        if delimiter == "," {
            return parseCSVColumns(line)
        }

        if delimiter == "-" {
            for candidateSep in [" - ", " — ", " – "] {
                if line.contains(candidateSep) {
                    return line
                        .components(separatedBy: candidateSep)
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                }
            }
            if let range = line.range(of: "-") {
                let left = String(line[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                let right = String(line[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                return [left, right]
            }
            return [line]
        }

        return line
            .components(separatedBy: delimiter)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    private func parseCSVColumns(_ line: String) -> [String] {
        var columns: [String] = []
        var current = ""
        var inQuotes = false
        var idx = line.startIndex

        while idx < line.endIndex {
            let ch = line[idx]
            if ch == "\"" {
                let nextIdx = line.index(after: idx)
                if inQuotes, nextIdx < line.endIndex, line[nextIdx] == "\"" {
                    current.append("\"")
                    idx = line.index(after: nextIdx)
                    continue
                }
                inQuotes.toggle()
                idx = nextIdx
                continue
            }

            if ch == ",", !inQuotes {
                columns.append(current.trimmingCharacters(in: .whitespacesAndNewlines))
                current = ""
                idx = line.index(after: idx)
                continue
            }

            current.append(ch)
            idx = line.index(after: idx)
        }

        columns.append(current.trimmingCharacters(in: .whitespacesAndNewlines))
        return columns
    }
}
