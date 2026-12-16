import Foundation

/// Evaluates cross-platform candidates on a 0~100 scale combining title similarity,
/// artist match, duration delta, official audio bonus, and unwanted-version penalties.
public struct TrackMatchScorer: Sendable {
    private let normalizer: TrackNormalizer

    public init(normalizer: TrackNormalizer = TrackNormalizer()) {
        self.normalizer = normalizer
    }

    public func rankCandidates(
        _ candidates: [PlatformCandidate],
        against normalized: NormalizedTrack,
        sourceDurationSeconds: Int?,
        limit: Int = 5
    ) -> [PlatformCandidate] {
        let scored = candidates.map { candidate -> PlatformCandidate in
            let breakdown = score(
                candidate: candidate,
                against: normalized,
                sourceDurationSeconds: sourceDurationSeconds
            )
            return candidate.withScoreBreakdown(breakdown)
        }

        let sorted = scored.sorted { lhs, rhs in
            if lhs.scoreBreakdown.totalScore != rhs.scoreBreakdown.totalScore {
                return lhs.scoreBreakdown.totalScore > rhs.scoreBreakdown.totalScore
            }
            if lhs.trackKind != rhs.trackKind {
                return lhs.trackKind == .officialAudio
            }
            return lhs.title.count < rhs.title.count
        }
        return Array(sorted.prefix(limit))
    }

    public func score(
        candidate: PlatformCandidate,
        against normalized: NormalizedTrack,
        sourceDurationSeconds: Int?
    ) -> MatchScoreBreakdown {
        let titleScore = computeTitleScore(candidateTitle: candidate.title, against: normalized)
        let artistScore = computeArtistScore(candidate: candidate, against: normalized)
        let durationScore = computeDurationScore(
            sourceSeconds: sourceDurationSeconds,
            candidateSeconds: candidate.durationSeconds
        )
        let penalty = computePenalty(candidate: candidate, intentFlags: normalized.intentFlags)
        let bonus = computeBonus(candidate: candidate)

        let rawTotal = titleScore + artistScore + durationScore + bonus - penalty
        let total = max(0, min(100, rawTotal))

        return MatchScoreBreakdown(
            titleScore: titleScore,
            artistScore: artistScore,
            durationScore: durationScore,
            penalty: penalty,
            bonus: bonus,
            totalScore: total
        )
    }

    // MARK: - Title Similarity (0 ~ 45)

    private func computeTitleScore(candidateTitle: String, against normalized: NormalizedTrack) -> Int {
        let cleanedCandidate = normalizer.cleanTrackTitle(candidateTitle)
        let sourceForms = [
            foldForComparison(normalized.cleanTitle),
            foldForComparison(normalized.originalTitle)
        ].filter { !$0.isEmpty }

        let candidateForms = [
            foldForComparison(cleanedCandidate),
            foldForComparison(candidateTitle)
        ].filter { !$0.isEmpty }

        guard !sourceForms.isEmpty, !candidateForms.isEmpty else { return 0 }

        var bestScore = 0
        for src in sourceForms {
            for cand in candidateForms {
                let srcCompact = src.replacingOccurrences(of: " ", with: "")
                let candCompact = cand.replacingOccurrences(of: " ", with: "")
                if srcCompact == candCompact {
                    return 45
                }

                if min(srcCompact.count, candCompact.count) >= 2 {
                    if candCompact.contains(srcCompact) || srcCompact.contains(candCompact) {
                        let ratio = Double(min(srcCompact.count, candCompact.count))
                            / Double(max(srcCompact.count, candCompact.count))
                        if ratio >= 0.55 {
                            bestScore = max(bestScore, Int((36.0 + 7.0 * ratio).rounded()))
                            continue
                        }
                    }
                }

                let levSim = normalizedLevenshteinSimilarity(srcCompact, candCompact)
                let jaccardSim = characterAndTokenJaccard(src, cand)
                let blended = 0.65 * levSim + 0.35 * jaccardSim
                bestScore = max(bestScore, Int((42.0 * blended).rounded()))
            }
        }
        return min(45, bestScore)
    }

    // MARK: - Artist Match (0 ~ 35)

    private func computeArtistScore(candidate: PlatformCandidate, against normalized: NormalizedTrack) -> Int {
        let sourceArtists = normalized.artists.map { foldForComparison($0) }.filter { !$0.isEmpty }
        guard !sourceArtists.isEmpty else { return 22 }

        let cleanChannel = cleanChannelName(candidate.albumOrChannel ?? "")
        var candidateArtists = normalizer.splitArtists(candidate.artist)
            .map { foldForComparison($0) }
            .filter { !$0.isEmpty }

        if candidateArtists.isEmpty || candidateArtists.allSatisfy({ $0 == "various artists" || $0 == "unknown" }) {
            let foldedChannel = foldForComparison(cleanChannel)
            if !foldedChannel.isEmpty {
                candidateArtists.append(foldedChannel)
            }
        } else {
            let foldedChannel = foldForComparison(cleanChannel)
            if !foldedChannel.isEmpty {
                candidateArtists.append(foldedChannel)
            }
        }

        // Also inspect candidate title prefix (common in YouTube MV: "周杰伦 - 晴天")
        let foldedCandTitle = foldForComparison(candidate.title)

        let primarySource = sourceArtists[0]
        var bestScore = 0

        for cand in candidateArtists {
            let candCompact = cand.replacingOccurrences(of: " ", with: "")
            let primaryCompact = primarySource.replacingOccurrences(of: " ", with: "")

            if candCompact == primaryCompact {
                return 35
            }
            if candCompact.contains(primaryCompact) || primaryCompact.contains(candCompact) {
                let ratio = Double(min(candCompact.count, primaryCompact.count))
                    / Double(max(candCompact.count, primaryCompact.count))
                if ratio >= 0.5 {
                    bestScore = max(bestScore, Int((26.0 + 7.0 * ratio).rounded()))
                }
            }

            for src in sourceArtists.dropFirst() {
                let srcCompact = src.replacingOccurrences(of: " ", with: "")
                if candCompact == srcCompact {
                    bestScore = max(bestScore, 28)
                } else if candCompact.contains(srcCompact) || srcCompact.contains(candCompact) {
                    bestScore = max(bestScore, 22)
                }
            }

            let sim = normalizedLevenshteinSimilarity(primaryCompact, candCompact)
            if sim >= 0.65 {
                bestScore = max(bestScore, Int((32.0 * sim).rounded()))
            }
        }

        // Secondary fallback: artist name appears inside candidate title
        let primaryCompact = primarySource.replacingOccurrences(of: " ", with: "")
        if bestScore < 20 && !primaryCompact.isEmpty {
            let titleCompact = foldedCandTitle.replacingOccurrences(of: " ", with: "")
            if titleCompact.contains(primaryCompact) {
                bestScore = max(bestScore, 24)
            }
        }

        return min(35, bestScore)
    }

    // MARK: - Duration Score (0 ~ 20)

    private func computeDurationScore(sourceSeconds: Int?, candidateSeconds: Int?) -> Int {
        guard let sourceSeconds, sourceSeconds > 0,
              let candidateSeconds, candidateSeconds > 0 else {
            return 12
        }
        let delta = abs(sourceSeconds - candidateSeconds)
        switch delta {
        case ...3: return 20
        case ...7: return 16
        case ...15: return 10
        case ...30: return 4
        default: return 0
        }
    }

    // MARK: - Penalties (0 ~ 45) & Bonuses (0 ~ 5)

    private func computePenalty(candidate: PlatformCandidate, intentFlags: TrackIntentFlags) -> Int {
        let combined = [
            candidate.title,
            candidate.artist,
            candidate.albumOrChannel ?? ""
        ].joined(separator: " ")
        let lower = combined.lowercased()

        var penalty = 0

        if !intentFlags.wantsCover && (
            matchesWord(lower, pattern: #"\bcover\b"#)
                || combined.contains("翻唱")
                || combined.contains("改编")
                || combined.contains("改編")
        ) {
            penalty += 30
        }

        if !intentFlags.wantsInstrumental && (
            lower.contains("instrumental")
                || lower.contains("karaoke")
                || lower.contains("ktv")
                || lower.contains("off vocal")
                || lower.contains("backing track")
                || combined.contains("伴奏")
                || combined.contains("纯音乐")
                || combined.contains("純音樂")
                || combined.contains("消音")
        ) {
            penalty += 35
        }

        if !intentFlags.wantsDJ && (
            matchesWord(lower, pattern: #"\bdj\b"#)
                || lower.contains("dj版")
                || combined.contains("慢摇")
                || combined.contains("串烧")
        ) {
            penalty += 35
        }

        if !intentFlags.wantsRemix && (
            matchesWord(lower, pattern: #"\b(?:remix|rework|bootleg|mashup|nightcore)\b"#)
                || lower.contains("speed up")
                || lower.contains("sped up")
                || lower.contains("8d")
                || combined.contains("混音")
        ) {
            penalty += 30
        }

        if !intentFlags.wantsLive && (
            matchesWord(lower, pattern: #"\b(?:live|fancam)\b"#)
                || combined.contains("饭拍")
                || combined.contains("飯拍")
                || combined.contains("直拍")
                || combined.contains("现场")
                || combined.contains("現場")
                || combined.contains("演唱会")
                || combined.contains("演唱會")
        ) {
            penalty += 25
        }

        return min(45, penalty)
    }

    private func computeBonus(candidate: PlatformCandidate) -> Int {
        if candidate.trackKind == .officialAudio {
            return 5
        }
        if let channel = candidate.albumOrChannel,
           channel.localizedCaseInsensitiveContains("- topic") {
            return 5
        }
        return 0
    }

    // MARK: - Helpers

    private func foldForComparison(_ input: String) -> String {
        let simplified = normalizer.toSimplifiedChinese(input)
        let folded = simplified
            .folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: .current)

        let allowed = CharacterSet.alphanumerics.union(.whitespaces)
        var cleaned = ""
        cleaned.reserveCapacity(folded.count)
        for scalar in folded.unicodeScalars {
            if allowed.contains(scalar) {
                cleaned.unicodeScalars.append(scalar)
            } else {
                cleaned.append(" ")
            }
        }
        return cleaned
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private func cleanChannelName(_ channel: String) -> String {
        var cleaned = channel
        let patterns = [
            #"\s*-\s*Topic\s*$"#,
            #"\s*VEVO\s*$"#,
            #"\s*Official(?:\s+Channel)?\s*$"#,
            #"\s*官方频道\s*$"#
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                let range = NSRange(cleaned.startIndex..., in: cleaned)
                cleaned = regex.stringByReplacingMatches(in: cleaned, range: range, withTemplate: "")
            }
        }
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func normalizedLevenshteinSimilarity(_ a: String, _ b: String) -> Double {
        if a == b { return 1.0 }
        let lhs = Array(a)
        let rhs = Array(b)
        if lhs.isEmpty || rhs.isEmpty { return 0.0 }

        var prev = Array(0...rhs.count)
        var curr = Array(repeating: 0, count: rhs.count + 1)

        for i in 1...lhs.count {
            curr[0] = i
            for j in 1...rhs.count {
                let cost = lhs[i - 1] == rhs[j - 1] ? 0 : 1
                curr[j] = min(
                    prev[j] + 1,
                    curr[j - 1] + 1,
                    prev[j - 1] + cost
                )
            }
            swap(&prev, &curr)
        }

        let distance = prev[rhs.count]
        return max(0.0, 1.0 - Double(distance) / Double(max(lhs.count, rhs.count)))
    }

    private func characterAndTokenJaccard(_ a: String, _ b: String) -> Double {
        let tokensA = Set(a.components(separatedBy: " ").filter { !$0.isEmpty })
        let tokensB = Set(b.components(separatedBy: " ").filter { !$0.isEmpty })
        let tokenUnion = tokensA.union(tokensB).count
        let tokenSim = tokenUnion > 0 ? Double(tokensA.intersection(tokensB).count) / Double(tokenUnion) : 0.0

        let charsA = Set(a.replacingOccurrences(of: " ", with: ""))
        let charsB = Set(b.replacingOccurrences(of: " ", with: ""))
        let charUnion = charsA.union(charsB).count
        let charSim = charUnion > 0 ? Double(charsA.intersection(charsB).count) / Double(charUnion) : 0.0

        return max(tokenSim, charSim)
    }

    private func matchesWord(_ input: String, pattern: String) -> Bool {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return false
        }
        let range = NSRange(input.startIndex..., in: input)
        return regex.firstMatch(in: input, range: range) != nil
    }
}
