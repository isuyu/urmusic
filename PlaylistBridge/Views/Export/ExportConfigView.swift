import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

struct ExportConfigView: View {
    @Environment(AppContainer.self) private var container
    @Environment(LocalizationManager.self) private var l10n

    @Bindable var exportVM: ExportViewModel

    @State private var didCopyAppleLinks: Bool = false
    @State private var didCopyAppleJSON: Bool = false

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
                    if exportVM.canStartExport(for: session) {
                        Button {
                            exportVM.report = nil
                            container.flowState.push(.exportProgress)
                            Task {
                                await exportVM.startExport(container: container, resumeOnly: false) {}
                            }
                        } label: {
                            HStack {
                                Spacer()
                                Text(l10n.t("exportConfig.button.startExport"))
                                    .fontWeight(.semibold)
                                Spacer()
                            }
                        }
                        .disabled(exportVM.isExporting)
                    } else if !exportVM.matchedAppleMusicTracks(in: session).isEmpty {
                        Button {
                            exportVM.report = session.buildExportReport()
                            container.flowState.push(.exportReport)
                        } label: {
                            HStack {
                                Spacer()
                                Label(l10n.t("exportConfig.apple.openReport"), systemImage: "arrow.up.right.square")
                                    .fontWeight(.semibold)
                                Spacer()
                            }
                        }
                    } else {
                        Button {
                        } label: {
                            HStack {
                                Spacer()
                                Text(l10n.t("exportConfig.button.startExport"))
                                    .fontWeight(.semibold)
                                Spacer()
                            }
                        }
                        .disabled(true)
                    }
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
                    .foregroundStyle(statusColor(authState))
            }

            if !authState.isReadyForWrite {
                if authState == .testModeReadOnly && platform == .appleMusic {
                    Label(l10n.t("exportConfig.apple.modeAHint"), systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.blue)

                    Text(l10n.t("exportConfig.selectedTrackCount", ["count": "\(selectedCount)"]))
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if selectedCount > 0 {
                        Button {
                            copyToClipboard(exportVM.formatAppleMusicLinks(in: session), isJSON: false)
                        } label: {
                            Label(
                                didCopyAppleLinks ? l10n.t("report.button.copied") : l10n.t("exportConfig.apple.copyLinks"),
                                systemImage: didCopyAppleLinks ? "checkmark.circle.fill" : "link"
                            )
                        }

                        Button {
                            copyToClipboard(exportVM.formatAppleMusicJSON(in: session), isJSON: true)
                        } label: {
                            Label(
                                didCopyAppleJSON ? l10n.t("report.button.copied") : l10n.t("exportConfig.apple.copyJSON"),
                                systemImage: didCopyAppleJSON ? "checkmark.circle.fill" : "curlybraces"
                            )
                        }
                    }
                } else {
                    Button {
                        Task {
                            await exportVM.authorize(platform: platform, container: container)
                        }
                    } label: {
                        HStack {
                            if exportVM.isAuthorizing[platform] == true {
                                ProgressView()
                                    .padding(.trailing, 4)
                            }
                            if platform == .youtubeMusic {
                                Label(l10n.t("auth.button.signInGoogle"), systemImage: "person.crop.circle.badge.checkmark")
                            } else {
                                Text(l10n.t("exportConfig.button.authorize", ["platform": platform.displayName]))
                            }
                        }
                    }
                    .disabled(exportVM.isAuthorizing[platform] == true)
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

                    Button(l10n.t("settings.accounts.signOut"), role: .destructive) {
                        Task {
                            await exportVM.signOut(platform: .youtubeMusic, container: container)
                        }
                    }
                    .font(.subheadline)
                }
            }

            if let errorMessage = exportVM.authErrors[platform], !errorMessage.isEmpty {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        } header: {
            Text(platform.displayName)
        }
    }

    private func copyToClipboard(_ value: String, isJSON: Bool) {
        #if canImport(UIKit)
        UIPasteboard.general.string = value
        #endif
        if isJSON {
            didCopyAppleJSON = true
            Task {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                didCopyAppleJSON = false
            }
        } else {
            didCopyAppleLinks = true
            Task {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                didCopyAppleLinks = false
            }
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

    private func statusColor(_ state: DestinationAuthState) -> Color {
        switch state {
        case .authorized: return .green
        case .testModeReadOnly: return .blue
        case .denied, .tokenExpired: return .red
        default: return .orange
        }
    }
}
