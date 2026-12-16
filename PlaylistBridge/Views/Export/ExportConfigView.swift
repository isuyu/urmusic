import SwiftUI

struct ExportConfigView: View {
    @Environment(AppContainer.self) private var container
    @Environment(LocalizationManager.self) private var l10n

    @Bindable var exportVM: ExportViewModel

    private var session: MigrationSession? {
        container.flowState.currentSession
    }

    var body: some View {
        @Bindable var appContainer = container

        Form {
            Section(l10n.t("exportConfig.metadata.section")) {
                TextField(l10n.t("exportConfig.playlistName"), text: $exportVM.playlistName)
                TextField(l10n.t("exportConfig.playlistDescription"), text: $exportVM.playlistDescription, axis: .vertical)
                    .lineLimit(2...4)
            }

            if let session {
                ForEach(session.targetPlatforms) { platform in
                    platformSection(
                        for: platform,
                        session: session,
                        simulateQuota: $appContainer.simulateYouTubeQuotaLimit
                    )
                }

                Section {
                    Button {
                        exportVM.report = nil
                        container.flowState.push(.exportProgress)
                        Task {
                            await exportVM.startExport(container: container, resumeOnly: false) {
                                // Progress view transitions to report via button or user review
                            }
                        }
                    } label: {
                        HStack {
                            Spacer()
                            Text(l10n.t("exportConfig.button.startExport"))
                                .fontWeight(.semibold)
                            Spacer()
                        }
                    }
                    .disabled(!exportVM.canStartExport(for: session) || exportVM.isExporting)
                }
            }
        }
        .navigationTitle(l10n.t("exportConfig.navTitle"))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if let session {
                await exportVM.prepare(session: session, container: container)
            }
        }
    }

    @ViewBuilder
    private func platformSection(
        for platform: MusicPlatform,
        session: MigrationSession,
        simulateQuota: Binding<Bool>
    ) -> some View {
        let authState = exportVM.authStates[platform] ?? .notDetermined
        let selectedCount = session.platformStates[platform]?.matchResults
            .filter { $0.isEnabledForExport && $0.selectedCandidate != nil }
            .count ?? 0

        Section {
            HStack {
                Label(platform.displayName, systemImage: platform.systemImageName)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(authStatusLabel(authState))
                    .font(.caption)
                    .foregroundStyle(authState.isReadyForWrite ? .green : .orange)
            }

            if !authState.isReadyForWrite {
                if authState == .testModeReadOnly {
                    Label(l10n.t("exportConfig.apple.testModeWarning"), systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                } else {
                    Button(l10n.t("exportConfig.button.authorize", ["platform": platform.displayName])) {
                        Task {
                            await exportVM.authorize(platform: platform, container: container)
                        }
                    }
                }
            } else {
                Text(l10n.t("exportConfig.selectedTrackCount", ["count": "\(selectedCount)"]))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                modePicker(for: platform)

                if platform == .youtubeMusic {
                    Picker(l10n.t("exportConfig.youtube.privacy"), selection: $exportVM.youtubePrivacy) {
                        ForEach(PlaylistPrivacy.allCases) { privacy in
                            Text(l10n.t(privacy.localizationKey)).tag(privacy)
                        }
                    }

                    if container.isUsingMockServices {
                        Toggle(
                            l10n.t("exportConfig.youtube.mockQuotaToggle"),
                            isOn: simulateQuota
                        )
                        .font(.subheadline)
                    }
                }
            }
        } header: {
            Text(platform.displayName)
        }
    }

    private func modePicker(for platform: MusicPlatform) -> some View {
        let playlists = exportVM.editablePlaylists[platform] ?? []
        let selectionBinding = Binding<String>(
            get: {
                switch exportVM.exportModes[platform] ?? .createNew {
                case .createNew:
                    return "__NEW__"
                case .appendExisting(let playlistID, _):
                    return playlistID
                }
            },
            set: { newValue in
                if newValue == "__NEW__" {
                    exportVM.exportModes[platform] = .createNew
                } else if let found = playlists.first(where: { $0.id == newValue }) {
                    exportVM.exportModes[platform] = .appendExisting(playlistID: found.id, title: found.title)
                }
            }
        )

        return Picker(l10n.t("exportConfig.targetPlaylist"), selection: selectionBinding) {
            Text(l10n.t("exportConfig.mode.createNew")).tag("__NEW__")
            ForEach(playlists) { playlist in
                Text(l10n.t("exportConfig.mode.appendExisting", [
                    "title": playlist.title,
                    "count": "\(playlist.trackCount ?? 0)"
                ])).tag(playlist.id)
            }
        }
    }

    private func authStatusLabel(_ state: DestinationAuthState) -> String {
        switch state {
        case .authorized(let name):
            if let name, !name.isEmpty {
                return l10n.t("auth.state.authorizedNamed", ["name": name])
            }
            return l10n.t(state.localizationKey)
        default:
            return l10n.t(state.localizationKey)
        }
    }
}
