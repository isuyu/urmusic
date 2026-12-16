import SwiftUI

struct DualPlatformReviewView: View {
    @Environment(AppContainer.self) private var container
    @Environment(LocalizationManager.self) private var l10n

    @Bindable var reviewVM: ReviewViewModel

    @State private var pickerTargetResult: TrackMatchResult?
    @State private var manualTargetResult: TrackMatchResult?

    private var session: MigrationSession? {
        container.flowState.currentSession
    }

    private var targetPlatforms: [MusicPlatform] {
        session?.targetPlatforms ?? [.appleMusic]
    }

    var body: some View {
        VStack(spacing: 0) {
            if targetPlatforms.count > 1 {
                Picker(l10n.t("review.platformPicker"), selection: $reviewVM.selectedPlatform) {
                    ForEach(targetPlatforms) { platform in
                        Text(platform.displayName).tag(platform)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.vertical, 10)
            }

            reviewHeaderBar

            List {
                bucketSection(bucket: .exact, color: .green)
                bucketSection(bucket: .probable, color: .orange)
                bucketSection(bucket: .unmatched, color: .red)
            }
            .listStyle(.insetGrouped)

            bottomActionBar
        }
        .navigationTitle(l10n.t("review.navTitle"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            reviewVM.syncSelectedPlatform(with: session)
        }
        .sheet(item: $pickerTargetResult) { result in
            CandidatePickerSheet(
                result: result,
                onSelect: { candidate in
                    reviewVM.selectCandidate(
                        candidate,
                        for: result.id,
                        platform: reviewVM.selectedPlatform,
                        flowState: container.flowState,
                        store: container.migrationStore
                    )
                    pickerTargetResult = nil
                }
            )
        }
        .sheet(item: $manualTargetResult) { result in
            ManualSearchSheet(
                result: result,
                platform: reviewVM.selectedPlatform,
                reviewVM: reviewVM,
                onSelect: { candidate in
                    reviewVM.selectCandidate(
                        candidate,
                        for: result.id,
                        platform: reviewVM.selectedPlatform,
                        flowState: container.flowState,
                        store: container.migrationStore
                    )
                    manualTargetResult = nil
                }
            )
        }
    }

    private var reviewHeaderBar: some View {
        let count = reviewVM.selectedCount(in: session, for: reviewVM.selectedPlatform)
        let total = session?.platformStates[reviewVM.selectedPlatform]?.matchResults.count ?? 0
        let fallbackCalls = session?.platformStates[reviewVM.selectedPlatform]?.officialSearchQuotaUsedCount ?? 0

        return HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(l10n.t("review.header.selectedCount", [
                    "selected": "\(count)",
                    "total": "\(total)"
                ]))
                .font(.subheadline.weight(.medium))

                if reviewVM.selectedPlatform == .youtubeMusic {
                    Text(l10n.t("review.header.youtubeFallbackUsed", ["count": "\(fallbackCalls)"]))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            Button(l10n.t("review.button.selectAllExact")) {
                reviewVM.selectAllExact(
                    for: reviewVM.selectedPlatform,
                    flowState: container.flowState,
                    store: container.migrationStore
                )
            }
            .font(.caption.weight(.medium))
            .buttonStyle(.bordered)
        }
        .padding(.horizontal)
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private func bucketSection(bucket: MatchBucket, color: Color) -> some View {
        let items = reviewVM.results(in: session, for: reviewVM.selectedPlatform, bucket: bucket)
        Section {
            if items.isEmpty {
                Text(l10n.t("review.bucket.empty"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(items) { result in
                    ReviewRowView(
                        result: result,
                        bucketColor: color,
                        onToggle: {
                            reviewVM.toggleExport(
                                trackID: result.id,
                                platform: reviewVM.selectedPlatform,
                                flowState: container.flowState,
                                store: container.migrationStore
                            )
                        },
                        onOpenCandidates: {
                            pickerTargetResult = result
                        },
                        onOpenManualSearch: {
                            reviewVM.prepareManualSearch(for: result)
                            manualTargetResult = result
                        }
                    )
                }
            }
        } header: {
            HStack(spacing: 6) {
                Circle()
                    .fill(color)
                    .frame(width: 8, height: 8)
                Text("\(l10n.t(bucket.localizationKey)) (\(items.count))")
            }
        }
    }

    private var bottomActionBar: some View {
        let totalSelected = reviewVM.totalSelectedAcrossPlatforms(in: session)
        return VStack(spacing: 0) {
            Divider()
            Button {
                container.flowState.push(.exportConfig)
            } label: {
                Text(l10n.t("review.button.proceedToExport", ["count": "\(totalSelected)"]))
                    .fontWeight(.semibold)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.borderedProminent)
            .disabled(totalSelected == 0)
            .padding()
        }
        .background(.bar)
    }
}

private struct ReviewRowView: View {
    @Environment(LocalizationManager.self) private var l10n
    @Environment(\.openURL) private var openURL

    let result: TrackMatchResult
    let bucketColor: Color
    let onToggle: () -> Void
    let onOpenCandidates: () -> Void
    let onOpenManualSearch: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Button(action: onToggle) {
                    Image(systemName: result.isEnabledForExport ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(result.isEnabledForExport ? bucketColor : .secondary)
                }
                .buttonStyle(.plain)
                .disabled(result.selectedCandidate == nil)

                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text("\(result.sourceTrack.title) — \(result.sourceTrack.artist)")
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Spacer()
                        Text("\(result.bestScore)")
                            .font(.caption.bold().monospacedDigit())
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(bucketColor.opacity(0.15), in: Capsule())
                            .foregroundStyle(bucketColor)
                    }

                    if let candidate = result.selectedCandidate {
                        Text("\(candidate.title) · \(candidate.artist)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)

                        HStack(spacing: 8) {
                            if let albumOrChannel = candidate.albumOrChannel {
                                Text(albumOrChannel)
                                    .lineLimit(1)
                            }
                            if let duration = candidate.formattedDuration {
                                Text(duration)
                                    .monospacedDigit()
                            }
                            Text(candidate.searchSource.displayBadge)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
                        }
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    } else {
                        Text(l10n.t("review.row.noCandidate"))
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    if !result.candidates.isEmpty {
                        Button {
                            onOpenCandidates()
                        } label: {
                            Label(
                                l10n.t("review.button.switchCandidate", ["count": "\(result.candidates.count)"]),
                                systemImage: "list.bullet"
                            )
                            .font(.caption)
                        }
                        .buttonStyle(.bordered)
                    }

                    Button {
                        onOpenManualSearch()
                    } label: {
                        Label(l10n.t("review.button.manualSearch"), systemImage: "magnifyingglass")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)

                    if let candidate = result.selectedCandidate,
                       let url = candidate.externalURL ?? (candidate.platform == .appleMusic
                        ? URL(string: "https://music.apple.com/song/\(candidate.platformItemID)")
                        : URL(string: "https://music.youtube.com/watch?v=\(candidate.platformItemID)")) {
                        Button {
                            openURL(url)
                        } label: {
                            Label(
                                candidate.platform == .appleMusic
                                    ? l10n.t("review.button.openAppleMusic")
                                    : l10n.t("review.button.openLink"),
                                systemImage: "arrow.up.right.square"
                            )
                            .font(.caption)
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
            .padding(.leading, 30)
        }
        .padding(.vertical, 4)
    }
}
