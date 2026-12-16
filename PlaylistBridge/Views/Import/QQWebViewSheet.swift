import SwiftUI
import WebKit
#if canImport(UIKit)
import UIKit
#endif

struct QQWebViewSheet: View {
    @Environment(LocalizationManager.self) private var l10n

    let targetURL: URL?
    let onExtracted: (SourcePlaylist) -> Void
    let onCancel: () -> Void

    @State private var extractor = QQWebViewExtractor()
    @State private var didDeliverResult = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                statusBanner

                Divider()

                #if canImport(UIKit)
                QQWebViewRepresentable(webView: extractor.webView)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                #else
                Spacer()
                #endif

                Divider()

                bottomControls
            }
            .navigationTitle(l10n.t("webview.navTitle"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(l10n.t("common.cancel")) {
                        extractor.cancelAndCleanup()
                        onCancel()
                    }
                }
            }
            .onAppear {
                didDeliverResult = false
                if let targetURL {
                    extractor.load(url: targetURL)
                }
            }
            .onDisappear {
                extractor.cancelAndCleanup()
            }
            .onChange(of: extractor.phase) { _, newPhase in
                if case .completed(let playlist) = newPhase, !didDeliverResult {
                    didDeliverResult = true
                    onExtracted(playlist)
                }
            }
        }
    }

    @ViewBuilder
    private var statusBanner: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                switch extractor.phase {
                case .idle, .loadingPage:
                    ProgressView()
                        .controlSize(.small)
                    Text(l10n.t("webview.status.loading"))
                        .font(.subheadline.weight(.medium))

                case .extracting(let foundCount, let scrollStep):
                    ProgressView()
                        .controlSize(.small)
                    Text(l10n.t("webview.status.extracting", [
                        "count": "\(foundCount)",
                        "step": "\(scrollStep)"
                    ]))
                    .font(.subheadline.weight(.medium))

                case .completed(let playlist):
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(l10n.t("webview.status.completed", ["count": "\(playlist.tracks.count)"]))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.green)

                case .failed(let message):
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(2)
                }
                Spacer()
            }

            Text(l10n.t("webview.hint.banner"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private var bottomControls: some View {
        HStack(spacing: 12) {
            Button {
                extractor.reload()
            } label: {
                Label(l10n.t("webview.button.reload"), systemImage: "arrow.clockwise")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)

            Button {
                extractor.triggerExtraction()
            } label: {
                Label(l10n.t("webview.button.extractNow"), systemImage: "wand.and.stars")
                    .fontWeight(.semibold)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
        }
        .padding()
        .background(.bar)
    }
}

#if canImport(UIKit)
private struct QQWebViewRepresentable: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView {
        webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
    }
}
#endif
