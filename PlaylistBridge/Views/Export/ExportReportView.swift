import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

struct ExportReportView: View {
    @Environment(AppContainer.self) private var container
    @Environment(LocalizationManager.self) private var l10n

    @Bindable var exportVM: ExportViewModel

    @State private var copyFormat: ExportViewModel.CopyFormat = .markdown
    @State private var selectedFilter: MusicPlatform?
    @State private var didCopyToast: Bool = false

    private var activeReport: ExportReport? {
        exportVM.report ?? container.flowState.currentSession?.buildExportReport()
    }

    var body: some View {
        List {
            if let report = activeReport {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(report.sourceTitle)
                            .font(.headline)
                        Text(l10n.t("report.subtitle"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }

                ForEach(report.platformSummaries) { summary in
                    Section(summary.platform.displayName) {
                        if let title = summary.playlistTitle {
                            LabeledContent(l10n.t("report.label.playlist"), value: title)
                        }
                        LabeledContent(l10n.t("report.label.succeeded"), value: "\(summary.succeededCount) / \(summary.totalSelected)")
                        LabeledContent(l10n.t("report.label.failed"), value: "\(summary.failedTracks.count)")
                        LabeledContent(l10n.t("report.label.unmatched"), value: "\(summary.unmatchedOrSkippedTracks.count)")

                        if summary.isPausedForQuota {
                            Label(l10n.t("report.quotaPausedBanner"), systemImage: "clock.badge.exclamationmark")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                }

                Section(l10n.t("report.copySection")) {
                    Picker(l10n.t("report.copyFormat"), selection: $copyFormat) {
                        Text("Markdown").tag(ExportViewModel.CopyFormat.markdown)
                        Text(l10n.t("report.format.plainText")).tag(ExportViewModel.CopyFormat.plainText)
                    }
                    .pickerStyle(.segmented)

                    if report.platformSummaries.count > 1 {
                        Picker(l10n.t("report.platformFilter"), selection: $selectedFilter) {
                            Text(l10n.t("report.filter.all")).tag(MusicPlatform?.none)
                            ForEach(report.platformSummaries) { summary in
                                Text(summary.platform.displayName).tag(Optional(summary.platform))
                            }
                        }
                    }

                    Button {
                        let text = exportVM.formatUnmatchedAndFailed(
                            report: report,
                            format: copyFormat,
                            platformFilter: selectedFilter,
                            l10n: l10n
                        )
                        #if canImport(UIKit)
                        UIPasteboard.general.string = text
                        #endif
                        didCopyToast = true
                        Task {
                            try? await Task.sleep(nanoseconds: 2_000_000_000)
                            didCopyToast = false
                        }
                    } label: {
                        Label(
                            didCopyToast ? l10n.t("report.button.copied") : l10n.t("report.button.copyUnmatched"),
                            systemImage: didCopyToast ? "checkmark.circle.fill" : "doc.on.doc"
                        )
                    }
                }

                Section {
                    Button {
                        container.flowState.resetFlow()
                    } label: {
                        HStack {
                            Spacer()
                            Text(l10n.t("report.button.done"))
                                .fontWeight(.semibold)
                            Spacer()
                        }
                    }
                }
            }
        }
        .navigationTitle(l10n.t("report.navTitle"))
        .navigationBarTitleDisplayMode(.inline)
    }
}
