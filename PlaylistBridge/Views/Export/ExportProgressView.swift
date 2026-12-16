import SwiftUI

struct ExportProgressView: View {
    @Environment(AppContainer.self) private var container
    @Environment(LocalizationManager.self) private var l10n

    @Bindable var exportVM: ExportViewModel

    private var session: MigrationSession? {
        container.flowState.currentSession
    }

    var body: some View {
        List {
            if let session {
                Section(l10n.t("exportProgress.section")) {
                    ForEach(session.targetPlatforms) { platform in
                        let progress = exportVM.writeProgress[platform]
                            ?? progressFromSession(session.platformStates[platform])
                        let isAppleModeA = platform == .appleMusic && !container.useNativeMusicKitWrite

                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Label(platform.displayName, systemImage: platform.systemImageName)
                                    .font(.headline)
                                Spacer()
                                Text(l10n.t(progress.status.localizationKey))
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(statusColor(progress.status))
                            }

                            if isAppleModeA {
                                Label(l10n.t("exportProgress.apple.modeAReady"), systemImage: "link.circle.fill")
                                    .font(.caption)
                                    .foregroundStyle(.blue)
                            } else {
                                if progress.total > 0 {
                                    ProgressView(
                                        value: Double(progress.written),
                                        total: Double(progress.total)
                                    )
                                    .tint(statusColor(progress.status))
                                }

                                HStack {
                                    Text(l10n.t("exportProgress.count", [
                                        "written": "\(progress.written)",
                                        "total": "\(progress.total)"
                                    ]))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)

                                    Spacer()

                                    if !progress.currentTrackTitle.isEmpty {
                                        Text(progress.currentTrackTitle)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                            }

                            if progress.status == .pausedQuotaExceeded {
                                Label(l10n.t("exportProgress.quotaPausedHint"), systemImage: "exclamationmark.octagon.fill")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                            } else if let errorMessage = progress.errorMessage, !errorMessage.isEmpty {
                                Text(errorMessage)
                                    .font(.caption)
                                    .foregroundStyle(.red)
                            }
                        }
                        .padding(.vertical, 6)
                    }
                }

                if !exportVM.isExporting {
                    Section {
                        if session.hasResumableQuotaPause {
                            Button {
                                Task {
                                    if container.isUsingMockServices {
                                        container.simulateYouTubeQuotaLimit = false
                                    }
                                    await exportVM.startExport(container: container, resumeOnly: true) {}
                                }
                            } label: {
                                HStack {
                                    Spacer()
                                    Label(l10n.t("exportProgress.button.resumeSamePlaylist"), systemImage: "play.circle.fill")
                                        .fontWeight(.semibold)
                                    Spacer()
                                }
                            }
                        }

                        Button {
                            if exportVM.report == nil {
                                exportVM.report = session.buildExportReport()
                            }
                            container.flowState.push(.exportReport)
                        } label: {
                            HStack {
                                Spacer()
                                Text(l10n.t("exportProgress.button.viewReport"))
                                    .fontWeight(.semibold)
                                Spacer()
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(l10n.t("exportProgress.navTitle"))
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(exportVM.isExporting)
    }

    private func progressFromSession(_ state: PlatformExportState?) -> ExportViewModel.PlatformWriteProgress {
        guard let state else { return ExportViewModel.PlatformWriteProgress() }
        return ExportViewModel.PlatformWriteProgress(
            written: state.checkpoint?.succeededCount ?? 0,
            total: state.checkpoint?.queuedItems.count ?? 0,
            currentTrackTitle: "",
            status: state.status
        )
    }

    private func statusColor(_ status: ExportStatus) -> Color {
        switch status {
        case .completed: return .green
        case .pausedQuotaExceeded: return .orange
        case .pausedWithError: return .red
        default: return .accentColor
        }
    }
}
