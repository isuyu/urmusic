import SwiftUI

struct RootTabView: View {
    @Environment(AppContainer.self) private var container
    @Environment(LocalizationManager.self) private var l10n

    @State private var matchingVM = MatchingViewModel()
    @State private var reviewVM = ReviewViewModel()
    @State private var exportVM = ExportViewModel()

    var body: some View {
        @Bindable var flow = container.flowState

        TabView(selection: $flow.selectedTab) {
            NavigationStack(path: $flow.path) {
                ImportView()
                    .navigationDestination(for: MigrationFlowState.MigrationRoute.self) { route in
                        switch route {
                        case .platformSelection:
                            PlatformSelectionView(matchingVM: matchingVM)
                        case .matchingProgress:
                            MatchingProgressView(matchingVM: matchingVM)
                        case .review:
                            DualPlatformReviewView(reviewVM: reviewVM)
                        case .exportConfig:
                            ExportConfigView(exportVM: exportVM)
                        case .exportProgress:
                            ExportProgressView(exportVM: exportVM)
                        case .exportReport:
                            ExportReportView(exportVM: exportVM)
                        }
                    }
            }
            .tabItem {
                Label(l10n.t("tab.migrate"), systemImage: "arrow.triangle.2.circlepath")
            }
            .tag(MigrationFlowState.AppTab.migrate)

            NavigationStack {
                MigrationHistoryView(exportVM: exportVM)
            }
            .tabItem {
                Label(l10n.t("tab.history"), systemImage: "clock.arrow.circlepath")
            }
            .tag(MigrationFlowState.AppTab.history)

            NavigationStack {
                SettingsView()
            }
            .tabItem {
                Label(l10n.t("tab.settings"), systemImage: "gearshape")
            }
            .tag(MigrationFlowState.AppTab.settings)
        }
    }
}
