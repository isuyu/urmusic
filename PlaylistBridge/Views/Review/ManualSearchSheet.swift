import SwiftUI

struct ManualSearchSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppContainer.self) private var container
    @Environment(LocalizationManager.self) private var l10n

    let result: TrackMatchResult
    let platform: MusicPlatform
    @Bindable var reviewVM: ReviewViewModel
    let onSelect: (PlatformCandidate) -> Void

    var body: some View {
        NavigationStack {
            List {
                Section(l10n.t("manualSearch.querySection")) {
                    HStack {
                        TextField(l10n.t("manualSearch.placeholder"), text: $reviewVM.manualSearchKeyword)
                            .textInputAutocapitalization(.never)
                            .submitLabel(.search)
                            .onSubmit {
                                triggerSearch()
                            }

                        Button(l10n.t("manualSearch.button.search")) {
                            triggerSearch()
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(reviewVM.isManualSearching || reviewVM.manualSearchKeyword.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }

                if reviewVM.isManualSearching {
                    Section {
                        HStack {
                            Spacer()
                            ProgressView()
                            Spacer()
                        }
                    }
                } else if let error = reviewVM.manualSearchError {
                    Section {
                        Text(error)
                            .foregroundStyle(.red)
                            .font(.caption)
                    }
                } else if !reviewVM.manualCandidates.isEmpty {
                    Section(l10n.t("manualSearch.resultsSection")) {
                        ForEach(reviewVM.manualCandidates) { candidate in
                            Button {
                                onSelect(candidate)
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(candidate.title)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.primary)
                                        Spacer()
                                        Text("\(candidate.scoreBreakdown.totalScore)")
                                            .font(.caption.bold())
                                            .foregroundStyle(.green)
                                    }
                                    Text(candidate.artist)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    if let albumOrChannel = candidate.albumOrChannel {
                                        Text(albumOrChannel)
                                            .font(.caption2)
                                            .foregroundStyle(.tertiary)
                                    }
                                }
                                .padding(.vertical, 3)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .navigationTitle(l10n.t("manualSearch.navTitle"))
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

    private func triggerSearch() {
        Task {
            await reviewVM.performManualSearch(
                for: result,
                platform: platform,
                container: container
            )
        }
    }
}
