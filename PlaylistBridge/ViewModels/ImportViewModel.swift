import Foundation
import Observation

@Observable
@MainActor
public final class ImportViewModel {
    public enum InputMode: String, CaseIterable, Identifiable {
        case shareLink
        case plainText

        public var id: String { rawValue }

        public var localizationKey: String {
            switch self {
            case .shareLink: return "import.mode.shareLink"
            case .plainText: return "import.mode.plainText"
            }
        }
    }

    public var inputMode: InputMode = .shareLink
    public var shareInputText: String = ""
    public var plainTextInput: String = ""
    public var plainTextOptions: PlainTextParseOptions = .default
    public var isParsing: Bool = false
    public var errorMessage: String?
    public var pendingWebViewURL: URL?
    public var showWebViewSheet: Bool = false

    public init() {}

    public func loadSampleShareLink() {
        inputMode = .shareLink
        shareInputText = "分享QQ音乐歌单《华语流行精选》：https://y.qq.com/n/ryqq/playlist/8801234567 @QQ音乐"
        errorMessage = nil
    }

    public func openWebViewDirectly(l10n: LocalizationManager) {
        errorMessage = nil
        let trimmed = shareInputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = l10n.t("import.error.empty")
            return
        }
        guard let url = QQLinkResolver.extractURL(from: trimmed) else {
            errorMessage = l10n.t("import.error.noURL")
            return
        }
        pendingWebViewURL = url
        showWebViewSheet = true
    }

    public func loadSamplePlainText() {
        inputMode = .plainText
        plainTextOptions = .default
        plainTextInput = """
        1. 晴天 - 周杰伦
        2. 浮夸 (Live) - 陈奕迅
        3. 珊瑚海 [feat. Lara梁心颐] - 周杰伦 / 梁心颐
        4. 富士山下（伴奏） - 陈奕迅
        5. 光年之外《太空旅客》电影中国区主题曲 - G.E.M. 邓紫棋
        6. 发如雪 - 周杰伦
        7. Cruel Summer - Taylor Swift
        8. 晚风与深夜电台 (Demo) - 独立卧室计划
        """
        errorMessage = nil
    }

    public func parseCurrentInput(
        using parser: any PlaylistParserProtocol,
        l10n: LocalizationManager,
        onParsed: (SourcePlaylist) -> Void
    ) async {
        errorMessage = nil
        isParsing = true
        defer { isParsing = false }

        do {
            let playlist: SourcePlaylist
            switch inputMode {
            case .shareLink:
                playlist = try await parser.parseFromShareText(shareInputText)
            case .plainText:
                playlist = try parser.parsePlainText(plainTextInput, options: plainTextOptions)
            }
            onParsed(playlist)
        } catch let parseError as PlaylistParseError {
            switch parseError {
            case .requiresWebViewFallback(let url):
                pendingWebViewURL = url
                showWebViewSheet = true
            default:
                errorMessage = localizedMessage(for: parseError, l10n: l10n)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func localizedMessage(for error: PlaylistParseError, l10n: LocalizationManager) -> String {
        switch error {
        case .emptyInput:
            return l10n.t("import.error.empty")
        case .noValidURLFound:
            return l10n.t("import.error.noURL")
        case .requiresWebViewFallback:
            return l10n.t("import.error.webViewNeeded")
        case .noTracksExtracted:
            return l10n.t("import.error.noTracks")
        case .invalidPlainTextFormat:
            return l10n.t("import.error.invalidText")
        case .networkError(let detail):
            return l10n.t("import.error.network", ["detail": detail])
        }
    }
}
