import Foundation

/// Decodes QQ Music direct API JSON/JSONP responses and WKWebView JS extraction payloads into `SourcePlaylist`.
public enum QQPlaylistJSONDecoder: Sendable {
    public static func decodeDirectAPIResponse(
        _ data: Data,
        fallbackPlaylistID: String? = nil,
        sourceURL: URL? = nil
    ) throws -> SourcePlaylist {
        let unwrapped = unwrapJSONP(data)
        guard let root = try? JSONSerialization.jsonObject(with: unwrapped) as? [String: Any] else {
            throw PlaylistParseError.noTracksExtracted
        }

        if let code = intValue(root["code"]), code != 0 {
            throw PlaylistParseError.noTracksExtracted
        }

        // Schema A: fcg_ucc_getcdinfo_byids_cp.fcg -> { code: 0, cdlist: [ { dissname, disstid, desc, logo, songlist: [...] } ] }
        if let cdlist = root["cdlist"] as? [[String: Any]], let first = cdlist.first {
            let tracks = parseSongArray(first["songlist"] as? [[String: Any]] ?? [])
            guard !tracks.isEmpty else { throw PlaylistParseError.noTracksExtracted }

            let title = decodeHTMLEntities(stringValue(first["dissname"]) ?? stringValue(first["title"]) ?? "")
            let playlistID = stringValue(first["disstid"]) ?? stringValue(first["dissid"]) ?? fallbackPlaylistID
            let desc = cleanDescription(stringValue(first["desc"]) ?? "")
            let coverURL = normalizeCoverURL(stringValue(first["logo"]) ?? stringValue(first["picUrl"]))

            return SourcePlaylist(
                sourceURL: sourceURL,
                playlistID: playlistID,
                title: title.isEmpty ? "QQ Music Playlist" : title,
                description: desc.isEmpty ? nil : desc,
                coverURL: coverURL,
                parseMethod: .directAPI,
                tracks: tracks
            )
        }

        // Schema B: musicu.fcg -> req_0.data / detail.data / data / root { dirinfo, songlist }
        let containerCandidates: [[String: Any]] = [
            (root["req_0"] as? [String: Any])?["data"] as? [String: Any],
            (root["detail"] as? [String: Any])?["data"] as? [String: Any],
            root["data"] as? [String: Any],
            root
        ].compactMap { $0 }

        for container in containerCandidates {
            if let code = intValue(container["code"]), code != 0 {
                continue
            }
            let dirinfo = (container["dirinfo"] as? [String: Any])
                ?? (container["cdinfo"] as? [String: Any])
                ?? container
            let rawSongs = (container["songlist"] as? [[String: Any]])
                ?? (container["songList"] as? [[String: Any]])
                ?? (dirinfo["songlist"] as? [[String: Any]])
                ?? []
            let tracks = parseSongArray(rawSongs)
            guard !tracks.isEmpty else { continue }

            let title = decodeHTMLEntities(
                stringValue(dirinfo["title"])
                    ?? stringValue(dirinfo["dissname"])
                    ?? ""
            )
            let playlistID = stringValue(dirinfo["id"])
                ?? stringValue(dirinfo["disstid"])
                ?? fallbackPlaylistID
            let desc = cleanDescription(stringValue(dirinfo["desc"]) ?? "")
            let coverURL = normalizeCoverURL(
                stringValue(dirinfo["picurl"])
                    ?? stringValue(dirinfo["logo"])
                    ?? stringValue(dirinfo["pic"])
            )

            return SourcePlaylist(
                sourceURL: sourceURL,
                playlistID: playlistID,
                title: title.isEmpty ? "QQ Music Playlist" : title,
                description: desc.isEmpty ? nil : desc,
                coverURL: coverURL,
                parseMethod: .directAPI,
                tracks: tracks
            )
        }

        throw PlaylistParseError.noTracksExtracted
    }

    public static func decodeWebViewPayload(
        _ body: Any,
        fallbackURL: URL? = nil
    ) throws -> SourcePlaylist {
        let dict: [String: Any]
        if let rawDict = body as? [String: Any] {
            dict = rawDict
        } else if let rawString = body as? String,
                  let data = rawString.data(using: .utf8),
                  let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            dict = parsed
        } else if let rawData = body as? Data,
                  let parsed = try? JSONSerialization.jsonObject(with: rawData) as? [String: Any] {
            dict = parsed
        } else {
            throw PlaylistParseError.noTracksExtracted
        }

        let rawTracks = dict["tracks"] as? [[String: Any]] ?? []
        var tracks: [SourceTrack] = []
        var seenKeys: Set<String> = []

        for item in rawTracks {
            let rawTitle = stringValue(item["title"]) ?? stringValue(item["songname"]) ?? stringValue(item["name"]) ?? ""
            let title = decodeHTMLEntities(rawTitle)
            guard !title.isEmpty else { continue }

            let artist = decodeHTMLEntities(stringValue(item["artist"]) ?? "")
            let dedupKey = "\(title.lowercased())|\(artist.lowercased())"
            guard seenKeys.insert(dedupKey).inserted else { continue }

            let albumRaw = decodeHTMLEntities(stringValue(item["album"]) ?? "")
            let album = albumRaw.isEmpty ? nil : albumRaw
            let duration = parseDurationSeconds(item["duration"] ?? item["interval"])
            let trackID = stringValue(item["sourceTrackID"]) ?? stringValue(item["mid"]) ?? stringValue(item["id"])

            tracks.append(
                SourceTrack(
                    index: tracks.count + 1,
                    title: title,
                    artist: artist,
                    album: album,
                    durationSeconds: duration,
                    sourceTrackID: trackID
                )
            )
        }

        guard !tracks.isEmpty else {
            throw PlaylistParseError.noTracksExtracted
        }

        let title = decodeHTMLEntities(stringValue(dict["title"]) ?? "")
        let description = cleanDescription(stringValue(dict["description"]) ?? "")
        let playlistID = stringValue(dict["playlistId"])
            ?? QQLinkResolver.extractPlaylistID(from: [fallbackURL].compactMap { $0 })
        let coverURL = normalizeCoverURL(stringValue(dict["coverURL"]))

        return SourcePlaylist(
            sourceURL: fallbackURL,
            playlistID: playlistID,
            title: title.isEmpty ? "QQ Music Playlist" : title,
            description: description.isEmpty ? nil : description,
            coverURL: coverURL,
            parseMethod: .webViewJS,
            tracks: tracks
        )
    }

    public static func unwrapJSONP(_ data: Data) -> Data {
        guard var text = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !text.isEmpty else {
            return data
        }

        if text.hasPrefix("{") || text.hasPrefix("[") {
            return data
        }

        if text.hasSuffix(";") {
            text.removeLast()
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if let openParen = text.firstIndex(of: "("),
           text.hasSuffix(")") {
            let prefix = String(text[..<openParen]).trimmingCharacters(in: .whitespacesAndNewlines)
            if prefix.range(of: #"^[a-zA-Z_$][a-zA-Z0-9_$.]*$"#, options: .regularExpression) != nil {
                let start = text.index(after: openParen)
                let end = text.index(before: text.endIndex)
                if start < end {
                    let inner = String(text[start..<end])
                    if let innerData = inner.data(using: .utf8) {
                        return innerData
                    }
                }
            }
        }
        return data
    }

    public static func cleanDescription(_ input: String) -> String {
        guard !input.isEmpty else { return "" }
        var text = decodeHTMLEntities(input)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        if let brRegex = try? NSRegularExpression(pattern: "(?i)<br\\s*/?>") {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = brRegex.stringByReplacingMatches(in: text, range: range, withTemplate: "\n")
        }
        if let pEndRegex = try? NSRegularExpression(pattern: "(?i)</p\\s*>") {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = pEndRegex.stringByReplacingMatches(in: text, range: range, withTemplate: "\n")
        }
        if let tagRegex = try? NSRegularExpression(pattern: "<[^>]+>") {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = tagRegex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
        }

        text = decodeHTMLEntities(text)
        let lines = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        text = lines.joined(separator: "\n")
        if let multiNewlineRegex = try? NSRegularExpression(pattern: "\n{3,}") {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = multiNewlineRegex.stringByReplacingMatches(in: text, range: range, withTemplate: "\n\n")
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func decodeHTMLEntities(_ input: String) -> String {
        guard !input.isEmpty else { return "" }
        var result = input
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: " ")

        if let decRegex = try? NSRegularExpression(pattern: #"&#(\d+);"#) {
            let matches = decRegex.matches(in: result, range: NSRange(result.startIndex..., in: result)).reversed()
            for m in matches {
                if let numRange = Range(m.range(at: 1), in: result),
                   let fullRange = Range(m.range(at: 0), in: result),
                   let code = UInt32(result[numRange]),
                   let scalar = UnicodeScalar(code) {
                    result.replaceSubrange(fullRange, with: String(Character(scalar)))
                }
            }
        }

        if let hexRegex = try? NSRegularExpression(pattern: #"&#x([0-9a-fA-F]+);"#) {
            let matches = hexRegex.matches(in: result, range: NSRange(result.startIndex..., in: result)).reversed()
            for m in matches {
                if let hexRange = Range(m.range(at: 1), in: result),
                   let fullRange = Range(m.range(at: 0), in: result),
                   let code = UInt32(result[hexRange], radix: 16),
                   let scalar = UnicodeScalar(code) {
                    result.replaceSubrange(fullRange, with: String(Character(scalar)))
                }
            }
        }

        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func normalizeCoverURL(_ raw: String?) -> URL? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              !trimmed.hasPrefix("data:") else {
            return nil
        }
        if trimmed.hasPrefix("//") {
            return URL(string: "https:\(trimmed)")
        }
        if trimmed.hasPrefix("http://") {
            return URL(string: "https://" + trimmed.dropFirst(7))
        }
        return URL(string: trimmed)
    }

    public static func parseDurationSeconds(_ raw: Any?) -> Int? {
        guard let raw else { return nil }
        if let intVal = raw as? Int {
            guard intVal > 0 else { return nil }
            return intVal > 36000 ? Int((Double(intVal) / 1000.0).rounded()) : intVal
        }
        if let doubleVal = raw as? Double {
            guard doubleVal > 0 else { return nil }
            return doubleVal > 36000 ? Int((doubleVal / 1000.0).rounded()) : Int(doubleVal.rounded())
        }
        if let strVal = raw as? String {
            let trimmed = strVal.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            if let direct = Int(trimmed) {
                return direct > 0 ? (direct > 36000 ? Int((Double(direct) / 1000.0).rounded()) : direct) : nil
            }
            let parts = trimmed.components(separatedBy: ":").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            guard parts.count == trimmed.components(separatedBy: ":").count,
                  parts.allSatisfy({ $0 >= 0 }) else {
                return nil
            }
            if parts.count == 2 {
                return parts[0] * 60 + parts[1]
            }
            if parts.count == 3 {
                return parts[0] * 3600 + parts[1] * 60 + parts[2]
            }
        }
        return nil
    }

    private static func parseSongArray(_ items: [[String: Any]]) -> [SourceTrack] {
        var tracks: [SourceTrack] = []
        for item in items {
            let rawTitle = stringValue(item["songname"])
                ?? stringValue(item["name"])
                ?? stringValue(item["title"])
                ?? ""
            let title = decodeHTMLEntities(rawTitle)
            guard !title.isEmpty else { continue }

            let artist = extractArtists(from: item)
            let albumDict = item["album"] as? [String: Any]
            let albumRaw = decodeHTMLEntities(
                stringValue(item["albumname"])
                    ?? stringValue(albumDict?["name"])
                    ?? stringValue(albumDict?["title"])
                    ?? ""
            )
            let album = albumRaw.isEmpty ? nil : albumRaw
            let duration = parseDurationSeconds(item["interval"] ?? item["duration"])
            let trackID = stringValue(item["songmid"])
                ?? stringValue(item["mid"])
                ?? stringValue(item["songid"])
                ?? stringValue(item["id"])

            tracks.append(
                SourceTrack(
                    index: tracks.count + 1,
                    title: title,
                    artist: artist,
                    album: album,
                    durationSeconds: duration,
                    sourceTrackID: trackID
                )
            )
        }
        return tracks
    }

    private static func extractArtists(from item: [String: Any]) -> String {
        if let singers = item["singer"] as? [[String: Any]], !singers.isEmpty {
            let names = singers.compactMap { dict -> String? in
                guard let name = stringValue(dict["name"]) ?? stringValue(dict["title"]) else { return nil }
                let decoded = decodeHTMLEntities(name)
                return decoded.isEmpty ? nil : decoded
            }
            if !names.isEmpty {
                return names.joined(separator: " / ")
            }
        }
        if let singers = item["singer"] as? [String], !singers.isEmpty {
            let names = singers.map { decodeHTMLEntities($0) }.filter { !$0.isEmpty }
            if !names.isEmpty {
                return names.joined(separator: " / ")
            }
        }
        return decodeHTMLEntities(
            stringValue(item["singername"])
                ?? stringValue(item["artist"])
                ?? ""
        )
    }

    private static func stringValue(_ raw: Any?) -> String? {
        if let s = raw as? String {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let n = raw as? NSNumber {
            return n.stringValue
        }
        return nil
    }

    private static func intValue(_ raw: Any?) -> Int? {
        if let i = raw as? Int { return i }
        if let n = raw as? NSNumber { return n.intValue }
        if let s = raw as? String { return Int(s) }
        return nil
    }
}
