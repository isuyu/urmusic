import SwiftUI

struct MatchingProgressView: View {
    @Environment(AppContainer.self) private var container
    @Environment(LocalizationManager.self) private var l10n

    @Bindable var matchingVM: MatchingViewModel

    var body: some View {
        List {
            Section(l10n.t("matching.progress.section")) {
                ForEach(matchingVM.orderedSelectedPlatforms) { platform in
                    let progress = matchingVM.progressByPlatform[platform] ?? MatchingViewModel.PlatformMatchProgress()
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Label(platform.displayName, systemImage: platform.systemImageName)
                                .font(.headline)
                            Spacer()
                            if progress.isFinished {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                            } else {
                                ProgressView()
                            }
                        }

                        ProgressView(value: progress.fraction)
                            .tint(platform == .appleMusic ? .pink : .red)

                        HStack {
                            Text(l10n.t("matching.progress.count", [
                                "done": "\(progress.completed)",
                                "total": "\(progress.total)"
                            ]))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)

                            Spacer()

                            if platform == .youtubeMusic {
                                Text(l10n.t("matching.youtube.quotaStats", [
                                    "innertube": "\(progress.innerTubeCount)",
                                    "official": "\(progress.dataAPICount)"
                                ]))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(.vertical, 6)
                }
            }

            Section {
                if matchingVM.allFinished {
                    Button {
                        container.flowState.push(.review)
                    } label: {
                        HStack {
                            Spacer()
                            Text(l10n.t("matching.button.openReview"))
                                .fontWeight(.semibold)
                            Spacer()
                        }
                    }
                } else if matchingVM.isMatching {
                    Button(role: .destructive) {
                        matchingVM.cancelMatching()
                    } label: {
                        HStack {
                            Spacer()
                            Text(l10n.t("common.cancel"))
                            Spacer()
                        }
                    }
                }
            }
        }
        .navigationTitle(l10n.t("matching.navTitle"))
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(matchingVM.isMatching)
    }
}
