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
                Toggle(l10n.t("settings.apple.nativeMusicKitToggle"), isOn: $appContainer.useNativeMusicKitWrite)
                Text(l10n.t("settings.apple.nativeMusicKitDesc"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section(l10n.t("settings.accounts.section")) {
                ForEach(MusicPlatform.allCases) { platform in
                    let state = viewModel.authStates[platform] ?? .notDetermined
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Label(platform.displayName, systemImage: platform.systemImageName)
                            Spacer()
                            Text(authSummary(state))
                                .font(.caption)
                                .foregroundStyle(statusColor(state))
                        }

                        if platform == .youtubeMusic {
                            HStack {
                                if state.isReadyForWrite {
                                    Button(l10n.t("settings.accounts.signOut"), role: .destructive) {
                                        Task {
                                            await viewModel.signOut(platform: .youtubeMusic, container: container)
                                        }
                                    }
                                    .disabled(viewModel.isBusy)
                                } else {
                                    Button {
                                        Task {
                                            await viewModel.authorize(platform: .youtubeMusic, container: container)
                                        }
                                    } label: {
                                        Label(l10n.t("auth.button.signInGoogle"), systemImage: "person.crop.circle.badge.checkmark")
                                    }
                                    .disabled(viewModel.isBusy)
                                }
                                Spacer()
                            }
                            .font(.subheadline)
                        } else if container.useNativeMusicKitWrite {
                            HStack {
                                Button(l10n.t("settings.accounts.authorize")) {
                                    Task {
                                        await viewModel.authorize(platform: .appleMusic, container: container)
                                    }
                                }
                                .disabled(viewModel.isBusy)
                                Spacer()
                            }
                            .font(.subheadline)
                        }

                        if let errorText = viewModel.authErrors[platform], !errorText.isEmpty {
                            Text(errorText)
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            Section(l10n.t("settings.mock.section")) {
                Toggle(l10n.t("settings.mock.enableToggle"), isOn: $appContainer.useMockServices)
                Text(l10n.t("settings.mock.enableDesc"))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if container.useMockServices {
                    Toggle(l10n.t("settings.mock.quotaSimToggle"), isOn: $appContainer.simulateYouTubeQuotaLimit)
                    Text(l10n.t("settings.mock.quotaSimDesc"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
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
        .onChange(of: container.useNativeMusicKitWrite) {
            Task {
                await viewModel.refresh(container: container)
            }
        }
        .onChange(of: container.useMockServices) {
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

    private func statusColor(_ state: DestinationAuthState) -> Color {
        switch state {
        case .authorized: return .green
        case .testModeReadOnly: return .blue
        case .denied, .tokenExpired: return .red
        default: return .secondary
        }
    }
}
