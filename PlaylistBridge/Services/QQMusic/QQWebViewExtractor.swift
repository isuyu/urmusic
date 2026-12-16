import Foundation
import Observation
import WebKit
#if canImport(UIKit)
import UIKit
#endif

/// Tier-2 QQ Music playlist extractor powered by WKWebView and `Resources/qq_extract.js`.
@Observable
@MainActor
public final class QQWebViewExtractor: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    public enum Phase: Equatable, Sendable {
        case idle
        case loadingPage
        case extracting(foundCount: Int, scrollStep: Int)
        case completed(SourcePlaylist)
        case failed(String)
    }

    private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
        weak var target: (any WKScriptMessageHandler)?

        init(target: any WKScriptMessageHandler) {
            self.target = target
        }

        func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            target?.userContentController(userContentController, didReceive: message)
        }
    }

    private static let messageHandlerName = "qqPlaylistBridge"

    public private(set) var phase: Phase = .idle
    public private(set) var currentURL: URL?
    public let webView: WKWebView

    private var hasInjectedScript = false
    private var didAutoExtractForCurrentLoad = false
    private var autoExtractTask: Task<Void, Never>?
    private var completionHandler: ((Result<SourcePlaylist, Error>) -> Void)?

    public override init() {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.defaultWebpagePreferences.allowsContentJavaScript = true

        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: config)
        webView.customUserAgent = QQLinkResolver.mobileUserAgent
        webView.allowsBackForwardNavigationGestures = false
        self.webView = webView

        super.init()

        let proxy = WeakScriptMessageHandler(target: self)
        config.userContentController.add(proxy, name: Self.messageHandlerName)
        webView.navigationDelegate = self
    }

    public static func loadExtractionScript(bundle: Bundle = .main) throws -> String {
        guard let scriptURL = bundle.url(forResource: "qq_extract", withExtension: "js") else {
            throw PlaylistParseError.networkError("Missing qq_extract.js resource in app bundle.")
        }
        return try String(contentsOf: scriptURL, encoding: .utf8)
    }

    public func load(url: URL, onResult: ((Result<SourcePlaylist, Error>) -> Void)? = nil) {
        autoExtractTask?.cancel()
        autoExtractTask = nil
        if let onResult {
            completionHandler = onResult
        }
        hasInjectedScript = false
        didAutoExtractForCurrentLoad = false
        currentURL = url
        phase = .loadingPage

        var request = URLRequest(url: url)
        request.setValue(QQLinkResolver.mobileUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        webView.load(request)
    }

    public func reload() {
        guard let url = currentURL ?? webView.url else { return }
        load(url: url)
    }

    public func triggerExtraction() {
        autoExtractTask?.cancel()
        autoExtractTask = nil

        if case .completed = phase {
            return
        }

        phase = .extracting(foundCount: 0, scrollStep: 0)

        Task { [weak self] in
            guard let self else { return }
            do {
                if !self.hasInjectedScript {
                    let script = try Self.loadExtractionScript()
                    _ = try await self.webView.evaluateJavaScript(script)
                    self.hasInjectedScript = true
                }

                let rawResult = try await self.webView.callAsyncJavaScript(
                    "return await window.__playlistBridgeExtract(opts);",
                    arguments: [
                        "opts": [
                            "maxSteps": 22,
                            "stepDelayMs": 380,
                            "stableLimit": 3
                        ]
                    ],
                    in: nil,
                    in: .page
                )

                if case .completed = self.phase {
                    return
                }
                if let payload = rawResult as? [String: Any] {
                    self.handleScriptPayload(payload)
                }
            } catch {
                if case .completed = self.phase {
                    return
                }
                self.failExtraction(with: error.localizedDescription)
            }
        }
    }

    public func cancelAndCleanup() {
        autoExtractTask?.cancel()
        autoExtractTask = nil
        webView.evaluateJavaScript("window.__playlistBridgeAbort = true;", completionHandler: nil)
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.configuration.userContentController.removeScriptMessageHandler(forName: Self.messageHandlerName)
        if let handler = completionHandler {
            completionHandler = nil
            handler(.failure(CancellationError()))
        }
    }

    public static func extractHeadless(
        url: URL,
        timeoutSeconds: Double = 25
    ) async throws -> SourcePlaylist {
        let extractor = QQWebViewExtractor()
        #if canImport(UIKit)
        let hiddenHost = attachHiddenWebViewIfPossible(extractor.webView)
        #endif

        defer {
            extractor.cancelAndCleanup()
            #if canImport(UIKit)
            hiddenHost?.removeFromSuperview()
            #endif
        }

        return try await withThrowingTaskGroup(of: SourcePlaylist.self) { group in
            group.addTask { @MainActor in
                try await withCheckedThrowingContinuation { continuation in
                    var resumed = false
                    extractor.load(url: url) { result in
                        guard !resumed else { return }
                        resumed = true
                        continuation.resume(with: result)
                    }
                }
            }

            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                throw PlaylistParseError.noTracksExtracted
            }

            guard let first = try await group.next() else {
                throw PlaylistParseError.noTracksExtracted
            }
            group.cancelAll()
            return first
        }
    }

    // MARK: - WKNavigationDelegate

    public func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url,
              let scheme = url.scheme?.lowercased() else {
            decisionHandler(.cancel)
            return
        }

        // Allow only HTTP(S) and blank pages; block qqmusic:// / itms-apps:// universal-link hijacks.
        if scheme == "http" || scheme == "https" || scheme == "about" {
            decisionHandler(.allow)
        } else {
            decisionHandler(.cancel)
        }
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        currentURL = webView.url ?? currentURL
        hasInjectedScript = false

        guard !didAutoExtractForCurrentLoad else { return }
        didAutoExtractForCurrentLoad = true

        autoExtractTask?.cancel()
        autoExtractTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled else { return }
            self?.triggerExtraction()
        }
    }

    public func webView(
        _ webView: WKWebView,
        didFail navigation: WKNavigation!,
        withError error: Error
    ) {
        handleNavigationError(error)
    }

    public func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        handleNavigationError(error)
    }

    // MARK: - WKScriptMessageHandler

    public func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard message.name == Self.messageHandlerName,
              let payload = message.body as? [String: Any] else {
            return
        }
        handleScriptPayload(payload)
    }

    // MARK: - Private

    private func handleScriptPayload(_ payload: [String: Any]) {
        let status = (payload["status"] as? String ?? "").lowercased()
        switch status {
        case "progress":
            if case .completed = phase { return }
            let count = payload["extractedCount"] as? Int ?? 0
            let step = payload["scrollStep"] as? Int ?? 0
            phase = .extracting(foundCount: count, scrollStep: step)

        case "success":
            do {
                let playlist = try QQPlaylistJSONDecoder.decodeWebViewPayload(
                    payload,
                    fallbackURL: currentURL ?? webView.url
                )
                phase = .completed(playlist)
                if let handler = completionHandler {
                    completionHandler = nil
                    handler(.success(playlist))
                }
            } catch {
                failExtraction(with: error.localizedDescription)
            }

        case "empty":
            failExtraction(with: "No tracks found on page.")

        case "error":
            let message = payload["message"] as? String ?? "JavaScript extraction failed."
            failExtraction(with: message)

        default:
            break
        }
    }

    private func handleNavigationError(_ error: Error) {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            return
        }
        failExtraction(with: error.localizedDescription)
    }

    private func failExtraction(with message: String) {
        phase = .failed(message)
        if let handler = completionHandler {
            completionHandler = nil
            handler(.failure(PlaylistParseError.noTracksExtracted))
        }
    }

    #if canImport(UIKit)
    private static func attachHiddenWebViewIfPossible(_ webView: WKWebView) -> UIView? {
        guard let windowScene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first,
              let window = windowScene.windows.first(where: { $0.isKeyWindow }) ?? windowScene.windows.first else {
            return nil
        }
        let container = UIView(frame: CGRect(x: -1000, y: -1000, width: 390, height: 844))
        container.isHidden = true
        container.alpha = 0.01
        container.isUserInteractionEnabled = false
        webView.frame = container.bounds
        container.addSubview(webView)
        window.addSubview(container)
        return container
    }
    #endif
}
