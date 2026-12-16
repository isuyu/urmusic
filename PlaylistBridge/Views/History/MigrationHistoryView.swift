import SwiftUI

struct MigrationHistoryView: View {
    @Environment(AppContainer.self) private var container
    @Environment(LocalizationManager.self) private var l10n

    @Bindable var exportVM: ExportViewModel

    @State private var sessions: [MigrationSession] = []
    @State private var isLoading: Bool = false

    var body: some View {
        List {
            if sessions.isEmpty && !isLoading {
                ContentUnavailableView(
                    l10n.t("history.empty.title"),
                    systemImage: "tray",
                    description: Text(l10n.t("history.empty.subtitle"))
                )
            } else {
                ForEach(sessions) { session in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(session.sourcePlaylist.title)
                                .font(.headline)
                                .lineLimit(1)
                            Spacer()
                            Text(session.updatedAt, style: .date)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }

                        HStack(spacing: 8) {
                            Text(l10n.t("history.trackCount", ["count": "\(session.sourcePlaylist.tracks.count)"]))
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            ForEach(session.targetPlatforms) { platform in
                                Text(platform.displayName)
                                    .font(.caption2)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(.quaternary, in: Capsule())
                            }
                        }

                        if session.hasResumableQuotaPause {
                            HStack {
                                Label(l10n.t("history.quotaPausedBadge"), systemImage: "exclamationmark.triangle.fill")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                                Spacer()
                                Button(l10n.t("history.button.resume")) {
                                    resume(session)
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            }
                        } else {
                            Button(l10n.t("history.button.open")) {
                                container.flowState.resumeSession(session)
                            }
                            .font(.caption)
                            .buttonStyle(.bordered)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .onDelete(perform: deleteSessions)
            }
        }
        .navigationTitle(l10n.t("history.navTitle"))
        .refreshable {
            await loadSessions()
        }
        .task {
            await loadSessions()
        }
    }

    private func loadSessions() async {
        isLoading = true
        defer { isLoading = false }
        sessions = (try? await container.migrationStore.loadAll()) ?? []
    }

    private func resume(_ session: MigrationSession) {
        container.flowState.resumeSession(session)
        Task {
            await exportVM.prepare(session: session, container: container)
            if container.isUsingMockServices {
                container.simulateYouTubeQuotaLimit = false
            }
            await exportVM.startExport(container: container, resumeOnly: true) {}
        }
    }

    private func deleteSessions(at offsets: IndexSet) {
        let toDelete = offsets.map { sessions[$0] }
        sessions.remove(atOffsets: offsets)
        Task {
            for item in toDelete {
                try? await container.migrationStore.delete(id: item.id)
            }
        }
    }
}
