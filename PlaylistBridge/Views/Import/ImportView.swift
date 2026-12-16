import SwiftUI

struct ImportView: View {
    @Environment(AppContainer.self) private var container
    @Environment(LocalizationManager.self) private var l10n

    @State private var viewModel = ImportViewModel()

    private let delimiters: [(labelKey: String, value: String)] = [
        ("import.delimiter.dash", "-"),
        ("import.delimiter.emdash", "—"),
        ("import.delimiter.comma", ","),
        ("import.delimiter.tab", "\t"),
        ("import.delimiter.pipe", "|")
    ]

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text(l10n.t("import.hero.title"))
                        .font(.headline)
                    Text(l10n.t("import.hero.subtitle"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if container.isUsingMockServices {
                        Label(l10n.t("common.mockModeBanner"), systemImage: "sparkles")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .padding(.top, 2)
                    }
                }
                .padding(.vertical, 4)
            }

            Section {
                Picker(l10n.t("import.mode.label"), selection: $viewModel.inputMode) {
                    ForEach(ImportViewModel.InputMode.allCases) { mode in
                        Text(l10n.t(mode.localizationKey)).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
            }

            if viewModel.inputMode == .shareLink {
                Section(l10n.t("import.shareLink.section")) {
                    TextEditor(text: $viewModel.shareInputText)
                        .frame(minHeight: 110)
                        .font(.body)
                        .overlay(alignment: .topLeading) {
                            if viewModel.shareInputText.isEmpty {
                                Text(l10n.t("import.shareLink.placeholder"))
                                    .foregroundStyle(.tertiary)
                                    .padding(.top, 8)
                                    .padding(.leading, 4)
                                    .allowsHitTesting(false)
                            }
                        }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            Button(l10n.t("import.sample.shareLink")) {
                                viewModel.loadSampleShareLink()
                            }
                            .buttonStyle(.bordered)
                            .font(.caption)

                            Button(l10n.t("import.button.openWebView")) {
                                viewModel.openWebViewDirectly(l10n: l10n)
                            }
                            .buttonStyle(.bordered)
                            .font(.caption)

                            Button(l10n.t("import.sample.demoPlaylist")) {
                                container.flowState.startNewMigration(with: container.makeDemoPlaylist())
                            }
                            .buttonStyle(.bordered)
                            .font(.caption)
                        }
                    }
                }
            } else {
                Section(l10n.t("import.plainText.section")) {
                    TextEditor(text: $viewModel.plainTextInput)
                        .frame(minHeight: 150)
                        .font(.system(.body, design: .monospaced))
                        .overlay(alignment: .topLeading) {
                            if viewModel.plainTextInput.isEmpty {
                                Text(l10n.t("import.plainText.placeholder"))
                                    .foregroundStyle(.tertiary)
                                    .padding(.top, 8)
                                    .padding(.leading, 4)
                                    .allowsHitTesting(false)
                            }
                        }

                    Picker(l10n.t("import.plainText.delimiter"), selection: $viewModel.plainTextOptions.delimiter) {
                        ForEach(delimiters, id: \.value) { item in
                            Text(l10n.t(item.labelKey)).tag(item.value)
                        }
                    }

                    Picker(l10n.t("import.plainText.order"), selection: $viewModel.plainTextOptions.columnOrder) {
                        ForEach(PlainTextColumnOrder.allCases) { order in
                            Text(l10n.t(order.localizationKey)).tag(order)
                        }
                    }

                    Toggle(
                        l10n.t("import.plainText.stripNumbers"),
                        isOn: $viewModel.plainTextOptions.stripLeadingTrackNumbers
                    )

                    Button(l10n.t("import.sample.plainText")) {
                        viewModel.loadSamplePlainText()
                    }
                    .buttonStyle(.bordered)
                    .font(.caption)
                }
            }

            if let errorMessage = viewModel.errorMessage {
                Section {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .font(.subheadline)
                }
            }

            Section {
                Button {
                    Task {
                        await viewModel.parseCurrentInput(
                            using: container.makePlaylistParser(),
                            l10n: l10n
                        ) { playlist in
                            container.flowState.startNewMigration(with: playlist)
                        }
                    }
                } label: {
                    HStack {
                        Spacer()
                        if viewModel.isParsing {
                            ProgressView()
                                .padding(.trailing, 6)
                        }
                        Text(viewModel.isParsing ? l10n.t("import.button.parsing") : l10n.t("import.button.parse"))
                            .fontWeight(.semibold)
                        Spacer()
                    }
                }
                .disabled(viewModel.isParsing)
            }
        }
        .navigationTitle("PlaylistBridge")
        .sheet(isPresented: $viewModel.showWebViewSheet) {
            QQWebViewSheet(
                targetURL: viewModel.pendingWebViewURL,
                onExtracted: { playlist in
                    viewModel.showWebViewSheet = false
                    container.flowState.startNewMigration(with: playlist)
                },
                onCancel: {
                    viewModel.showWebViewSheet = false
                }
            )
        }
    }
}
