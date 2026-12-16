import Foundation

/// Normalizes QQ Music track titles and artists for cross-region / cross-platform matching.
public struct TrackNormalizer: Sendable {
    public init() {}

    public func normalize(_ track: SourceTrack) -> NormalizedTrack {
        let intentFlags = extractIntentFlags(from: track.title)
        let featuredArtists = extractFeaturedArtists(from: track.title)
        let cleanTitle = cleanTrackTitle(track.title)

        let rawArtists = splitArtists(track.artist) + featuredArtists
        var uniqueArtists: [String] = []
        var seenArtists: Set<String> = []
        for artist in rawArtists {
            let trimmed = artist.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if seenArtists.insert(key).inserted {
                uniqueArtists.append(trimmed)
            }
        }

        let primaryArtist = uniqueArtists.first ?? track.artist.trimmingCharacters(in: .whitespacesAndNewlines)

        let simplifiedTitle = toSimplifiedChinese(cleanTitle)
        let traditionalTitle = toTraditionalChinese(cleanTitle)
        let simplifiedArtists = uniqueArtists.map { toSimplifiedChinese($0) }
        let traditionalArtists = uniqueArtists.map { toTraditionalChinese($0) }

        return NormalizedTrack(
            sourceTrackID: track.id,
            originalTitle: track.title,
            cleanTitle: cleanTitle,
            simplifiedTitle: simplifiedTitle,
            traditionalTitle: traditionalTitle,
            artists: uniqueArtists,
            primaryArtist: primaryArtist,
            simplifiedArtists: simplifiedArtists,
            traditionalArtists: traditionalArtists,
            intentFlags: intentFlags
        )
    }

    public func extractIntentFlags(from title: String) -> TrackIntentFlags {
        let lower = title.lowercased()
        let wantsLive = matchesRegex(lower, pattern: #"(?:^|[\s\(\[（【])(?:live|unplugged)(?:[\s\)\]）】版]|$)"#)
            || lower.contains("live版")
            || title.contains("现场")
            || title.contains("演唱会")
            || title.contains("演唱會")

        let wantsInstrumental = lower.contains("instrumental")
            || lower.contains("karaoke")
            || lower.contains("ktv")
            || lower.contains("off vocal")
            || title.contains("伴奏")
            || title.contains("纯音乐")
            || title.contains("純音樂")
            || title.contains("消音")

        let wantsRemix = matchesRegex(lower, pattern: #"\b(?:remix|rework|bootleg|mashup)\b"#)
            || title.contains("混音")

        let wantsCover = matchesRegex(lower, pattern: #"\bcover\b"#)
            || title.contains("翻唱")

        let wantsDJ = matchesRegex(lower, pattern: #"\bdj\b"#)
            || lower.contains("dj版")
            || title.contains("慢摇")

        return TrackIntentFlags(
            wantsLive: wantsLive,
            wantsInstrumental: wantsInstrumental,
            wantsRemix: wantsRemix,
            wantsCover: wantsCover,
            wantsDJ: wantsDJ
        )
    }

    public func cleanTrackTitle(_ rawTitle: String) -> String {
        var title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return "" }

        // 1. Strip movie / drama OST promotional suffix such as 《太空旅客》电影中国区主题曲
        let ostPatterns = [
            #"\s*[\(\[（【]?\s*《[^》]+》[^()\[\]（）【】\n]*(?:主题曲|片头曲|片尾曲|插曲|推广曲|印象曲|宣传曲|原声带|原声|ost)?\s*[\)\]）】]?"#,
            #"\s*[\(\[（【][^()\[\]（）【】]*(?:主题曲|片头曲|片尾曲|插曲|推广曲|电视剧|电影|网剧|动画|游戏|综艺|ost)[^()\[\]（）【】]*[\)\]）】]"#,
            #"\s*[-–—]\s*(?:影视原声带|电影原声|电视剧原声|ost)\s*$"#
        ]
        for pattern in ostPatterns {
            title = replacingRegex(title, pattern: pattern, with: "", caseInsensitive: true)
        }

        // 2. Strip noisy parenthetical/bracketed tags: (Live), （伴奏）, [feat. ...], (Remastered), etc.
        let noiseKeywords = [
            "live", "现场", "演唱会", "演唱會", "unplugged",
            "伴奏", "纯音乐", "純音樂", "instrumental", "karaoke", "ktv", "off vocal", "消音",
            "feat", "ft\\.", "featuring",
            "remaster", "remastered", "acoustic", "radio edit", "single version", "album version",
            "explicit", "clean", "deluxe", "bonus track", "demo", "完整版", "正式版", "官方版", "高音质", "无损",
            "dj", "remix", "cover", "翻唱", "电影版", "tv version", "short ver"
        ].joined(separator: "|")

        let bracketPatterns = [
            #"\s*\([^\)]*(?:"# + noiseKeywords + #"|\b(?:19|20)\d{2}\b)[^\)]*\)"#,
            #"\s*\[[^\]]*(?:"# + noiseKeywords + #"|\b(?:19|20)\d{2}\b)[^\]]*\]"#,
            #"\s*（[^）]*(?:"# + noiseKeywords + #"|\b(?:19|20)\d{2}\b)[^）]*）"#,
            #"\s*【[^】]*(?:"# + noiseKeywords + #"|\b(?:19|20)\d{2}\b)[^】]*】"#
        ]
        for pattern in bracketPatterns {
            title = replacingRegex(title, pattern: pattern, with: "", caseInsensitive: true)
        }

        // 3. Strip trailing unbracketed feat / remastered / live suffixes
        let trailingPatterns = [
            #"\s+(?:feat\.?|ft\.?|featuring)\s+.*$"#,
            #"\s+[-–—]\s*(?:live(?:\s+at.*)?|remaster(?:ed)?(?:\s+\d{4})?|acoustic|instrumental|radio edit|伴奏|纯音乐|dj|remix).*$"#
        ]
        for pattern in trailingPatterns {
            title = replacingRegex(title, pattern: pattern, with: "", caseInsensitive: true)
        }

        title = replacingRegex(title, pattern: #"\s{2,}"#, with: " ", caseInsensitive: false)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-–—/")))
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return title.isEmpty ? rawTitle.trimmingCharacters(in: .whitespacesAndNewlines) : title
    }

    public func extractFeaturedArtists(from rawTitle: String) -> [String] {
        let patterns = [
            #"[\(\[（【]\s*(?:feat\.?|ft\.?|featuring)\s+([^()\[\]（）【】]+)[\)\]）】]"#,
            #"\b(?:feat\.?|ft\.?|featuring)\s+([^()\[\]（）【】]+)$"#
        ]
        var found: [String] = []
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            let range = NSRange(rawTitle.startIndex..., in: rawTitle)
            for match in regex.matches(in: rawTitle, range: range) {
                if match.numberOfRanges > 1,
                   let captureRange = Range(match.range(at: 1), in: rawTitle) {
                    let rawSegment = String(rawTitle[captureRange])
                    found.append(contentsOf: splitArtists(rawSegment))
                }
            }
        }
        return found
    }

    public func splitArtists(_ rawArtist: String) -> [String] {
        let trimmed = rawArtist.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        // Protect well-known comma-containing artist names from splitting on ", "
        let protectedCommaToken = "__PROTECTED_COMMA__"
        var working = trimmed
            .replacingOccurrences(of: "Tyler, The Creator", with: "Tyler\(protectedCommaToken) The Creator", options: .caseInsensitive)

        // Replace word-bounded collaboration keywords and multi-artist delimiters with a sentinel
        let separatorSentinel = "\u{001F}"
        let patterns = [
            #"\s+(?:feat\.?|ft\.?|featuring|with|and|x)\s+"#,
            #"\s*[/、&×;；]\s*"#,
            #",\s+"#
        ]
        for pattern in patterns {
            working = replacingRegex(working, pattern: pattern, with: separatorSentinel, caseInsensitive: true)
        }

        return working
            .components(separatedBy: separatorSentinel)
            .map {
                $0.replacingOccurrences(of: protectedCommaToken, with: ",")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            .filter { !$0.isEmpty }
    }

    public func toSimplifiedChinese(_ input: String) -> String {
        input.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? input
    }

    public func toTraditionalChinese(_ input: String) -> String {
        input.applyingTransform(StringTransform("Hans-Hant"), reverse: false) ?? input
    }

    private func matchesRegex(_ input: String, pattern: String) -> Bool {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return false
        }
        let range = NSRange(input.startIndex..., in: input)
        return regex.firstMatch(in: input, range: range) != nil
    }

    private func replacingRegex(
        _ input: String,
        pattern: String,
        with replacement: String,
        caseInsensitive: Bool
    ) -> String {
        let options: NSRegularExpression.Options = caseInsensitive ? [.caseInsensitive] : []
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else {
            return input
        }
        let range = NSRange(input.startIndex..., in: input)
        return regex.stringByReplacingMatches(in: input, range: range, withTemplate: replacement)
    }
}
