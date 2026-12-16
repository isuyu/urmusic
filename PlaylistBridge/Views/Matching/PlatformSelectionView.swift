import SwiftUI

struct PlatformSelectionView: View {
    @Environment(AppContainer.self) private var container
    @Environment(LocalizationManager.self) private var l10n

    @Bindable var matchingVM: MatchingViewModel

    private var playlist: SourcePlaylist? {
        container.flowState.currentSession?.sourcePlaylist
    }

    var body: some View {
        List {
            if let playlist {
                Section(l10n.t("platform.source.section")) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(playlist.title)
                            .font(.headline)
                        HStack(spacing: 12) {
                            Label(
                                l10n.t("platform.source.trackCount", ["count": "\(playlist.tracks.count)"]),
                                systemImage: "music.note.list"
                            )
                            Text(l10n.t(playlist.parseMethod.localizationKey))
                                .font(.caption2)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(.blue.opacity(0.12), in: Capsule())
                                .foregroundStyle(.blue)
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        if let description = playlist.description, !description.isEmpty {
                            Text(description)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(3)
                        }
                    }
                    .padding(.vertical, 4)

                    ForEach(playlist.tracks.prefix(5)) { track in
                        HStack {
                            Text("\(track.index).")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 24, alignment: .leading)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(track.title)
                                    .font(.subheadline)
                                    .lineLimit(1)
                                Text(track.artist)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            if let duration = track.formattedDuration {
                                Text(duration)
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    if playlist.tracks.count > 5 {
                        Text(l10n.t("platform.source.moreTracks", ["count": "\(playlist.tracks.count - 5)"]))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section(l10n.t("platform.target.section")) {
                ForEach(MusicPlatform.allCases) { platform in
                    let isSelected = matchingVM.selectedPlatforms.contains(platform)
                    Button {
                        matchingVM.togglePlatform(platform)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                                .font(.title3)
                                .foregroundStyle(isSelected ? Color.accentColor : .secondary)

                            Image(systemName: platform.systemImageName)
                                .frame(width: 24)
                                .foregroundStyle(platform == .appleMusic ? .pink : .red)

                            VStack(alignment: .leading, spacing: 3) {
                                Text(platform.displayName)
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(.primary)
                                Text(platformSubtitle(for: platform))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .padding(.vertical, 4)
                    }
                    .buttonStyle(.plain)
                }
            }

            Section {
                Button {
                    guard let session = container.flowState.currentSession else { return }
                    container.flowState.push(.matchingProgress)
                    matchingVM.startMatching(session: session, container: container) { updated in
                        container.flowState.currentSession = updated
                    }
                } label: {
                    HStack {
                        Spacer()
                        Text(l10n.t("platform.button.startMatching"))
                            .fontWeight(.semibold)
                        Spacer()
                    }
                }
                .disabled(matchingVM.selectedPlatforms.isEmpty || playlist == nil)
            }
        }
        .navigationTitle(l10n.t("platform.navTitle"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func platformSubtitle(for platform: MusicPlatform) -> String {
        switch platform {
        case .appleMusic:
            return container.appleMusicTestMode
                ? l10n.t("platform.apple.testModeHint")
                : l10n.t("platform.apple.liveHint")
        case .youtubeMusic:
            return l10n.t("platform.youtube.hint")
        }
    }
}
