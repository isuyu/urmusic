import SwiftUI

struct CandidatePickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(LocalizationManager.self) private var l10n

    let result: TrackMatchResult
    let onSelect: (PlatformCandidate) -> Void

    var body: some View {
        NavigationStack {
            List {
                Section(l10n.t("candidatePicker.sourceSection")) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(result.sourceTrack.title)
                            .font(.headline)
                        Text(result.sourceTrack.artist)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        if let duration = result.sourceTrack.formattedDuration {
                            Text(l10n.t("candidatePicker.sourceDuration", ["duration": duration]))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section(l10n.t("candidatePicker.candidatesSection")) {
                    ForEach(result.candidates) { candidate in
                        let isCurrent = candidate.id == result.selectedCandidateID
                        HStack(spacing: 10) {
                            Button {
                                onSelect(candidate)
                            } label: {
                                HStack(spacing: 12) {
                                    CandidateArtworkPlaceholder(platform: candidate.platform, artworkURL: candidate.artworkURL)

                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack {
                                            Text(candidate.title)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                            Spacer()
                                            Text("\(candidate.scoreBreakdown.totalScore)")
                                                .font(.caption.bold().monospacedDigit())
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(scoreColor(candidate.scoreBreakdown.totalScore).opacity(0.15), in: Capsule())
                                                .foregroundStyle(scoreColor(candidate.scoreBreakdown.totalScore))
                                        }

                                        Text(candidate.artist)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)

                                        HStack(spacing: 8) {
                                            if let albumOrChannel = candidate.albumOrChannel {
                                                Text(albumOrChannel)
                                                    .lineLimit(1)
                                            }
                                            if let duration = candidate.formattedDuration {
                                                Text(duration)
                                            }
                                            Text(l10n.t(candidate.trackKind.localizationKey))
                                        }
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)

                                        Text(l10n.t("candidatePicker.scoreBreakdown", [
                                            "title": "\(candidate.scoreBreakdown.titleScore)",
                                            "artist": "\(candidate.scoreBreakdown.artistScore)",
                                            "duration": "\(candidate.scoreBreakdown.durationScore)",
                                            "penalty": "\(candidate.scoreBreakdown.penalty)"
                                        ]))
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.tertiary)
                                    }

                                    if isCurrent {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(Color.accentColor)
                                    }
                                }
                            }
                            .buttonStyle(.plain)

                            if let url = candidate.externalURL {
                                Button {
                                    openURL(url)
                                } label: {
                                    Image(systemName: "arrow.up.right.square")
                                        .foregroundStyle(Color.accentColor)
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            .navigationTitle(l10n.t("candidatePicker.navTitle"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(l10n.t("common.close")) {
                        dismiss()
                    }
                }
            }
        }
    }

    private func scoreColor(_ score: Int) -> Color {
        if score >= 85 { return .green }
        if score >= 50 { return .orange }
        return .red
    }
}

private struct CandidateArtworkPlaceholder: View {
    let platform: MusicPlatform
    let artworkURL: URL?

    var body: some View {
        Group {
            if let artworkURL {
                AsyncImage(url: artworkURL) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    fallbackIcon
                }
            } else {
                fallbackIcon
            }
        }
        .frame(width: 44, height: 44)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private var fallbackIcon: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8)
                .fill(platform == .appleMusic ? Color.pink.opacity(0.15) : Color.red.opacity(0.15))
            Image(systemName: platform.systemImageName)
                .foregroundStyle(platform == .appleMusic ? .pink : .red)
        }
    }
}
