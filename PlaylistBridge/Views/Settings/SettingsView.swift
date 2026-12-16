import SwiftUI

struct SettingsView: View {
    @Environment(AppContainer.self) private var container
    @Environment(LocalizationManager.self) private var l10n

    @State private var viewModel = SettingsViewModel()

    var body: some View {
        @Bindable var appContainer = container
        @Bindable var bindableLocalization = l10n

        Form {
            Section(l10n.t("settings.language.section")) {
                Picker(l10n.t("settings.language.picker"), selection: $bindableLocalization.language) {
                    ForEach(AppLanguage.allCases) { lang in
                        Text(l10n.t(lang.localizationKey)).tag(lang)
                    }
                }
                Text(l10n.t("settings.language.footer"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section(l10n.t("settings.apple.section")) {
                Toggle(l10n.t("settings.apple.testModeToggle"), isOn: $appContainer.appleMusicTestMode)
                Text(l10n.t("settings.apple.testModeDesc"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if container.isUsingMockServices {
                Section(l10n.t("settings.mock.section")) {
                    Toggle(l10n.t("settings.mock.quotaSimToggle"), isOn: $appContainer.simulateYouTubeQuotaLimit)
                    Text(l10n.t("settings.mock.quotaSimDesc"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section(l10n.t("settings.accounts.section")) {
                ForEach(MusicPlatform.allCases) { platform in
                    let state = viewModel.authStates[platform] ?? .notDetermined
                    HStack {
                        Label(platform.displayName, systemImage: platform.systemImageName)
                        Spacer()
                        Text(authSummary(state))
                            .font(.caption)
                            .foregroundStyle(state.isReadyForWrite ? .green : .secondary)
                    }

                    if state != .testModeReadOnly {
                        HStack {
                            Button(l10n.t("settings.accounts.authorize")) {
                                Task {
                                    await viewModel.authorize(platform: platform, container: container)
                                }
                            }
                            .disabled(viewModel.isBusy)

                            Spacer()

                            if state.isReadyForWrite {
                                Button(l10n.t("settings.accounts.signOut"), role: .destructive) {
                                    Task {
                                        await viewModel.signOut(platform: platform, container: container)
                                    }
                                }
                                .disabled(viewModel.isBusy)
                            }
                        }
                        .font(.subheadline)
                    }
                }
            }

            Section(l10n.t("settings.config.section")) {
                LabeledContent(
                    l10n.t("settings.config.googleOAuth"),
                    value: container.config.isGoogleOAuthConfigured
                        ? l10n.t("settings.config.configured")
                        : l10n.t("settings.config.placeholder")
                )
                LabeledContent(
                    l10n.t("settings.config.serviceMode"),
                    value: container.isUsingMockServices
                        ? l10n.t("settings.config.modeMock")
                        : l10n.t("settings.config.modeLive")
                )
            }

            Section(l10n.t("settings.storage.section")) {
                LabeledContent(l10n.t("settings.storage.savedCount"), value: "\(viewModel.savedSessionCount)")
                Button(l10n.t("settings.storage.clearButton"), role: .destructive) {
                    Task {
                        await viewModel.clearAllHistory(container: container)
                    }
                }
                .disabled(viewModel.savedSessionCount == 0 || viewModel.isBusy)
            }
        }
        .navigationTitle(l10n.t("settings.navTitle"))
        .task {
            await viewModel.refresh(container: container)
        }
        .onChange(of: container.appleMusicTestMode) {
            Task {
                await viewModel.refresh(container: container)
            }
        }
    }

    private func authSummary(_ state: DestinationAuthState) -> String {
        switch state {
        case .authorized(let name):
            if let name, !name.isEmpty { return name }
            return l10n.t(state.localizationKey)
        default:
            return l10n.t(state.localizationKey)
        }
    }
}
