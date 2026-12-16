import Foundation
import Observation

/// Runtime bilingual localization manager supporting instant in-app switching
/// between Simplified Chinese (`zh-Hans`) and English (`en`), defaulting to system language.
@Observable
@MainActor
public final class LocalizationManager {
    private static let storageKey = "playlistbridge.appLanguage"

    private let userDefaults: UserDefaults
    private let baseBundle: Bundle
    private let preferredLanguagesProvider: () -> [String]

    public var language: AppLanguage {
        didSet {
            userDefaults.set(language.rawValue, forKey: Self.storageKey)
        }
    }

    public init(
        userDefaults: UserDefaults = .standard,
        bundle: Bundle = .main,
        preferredLanguagesProvider: @escaping () -> [String] = { Locale.preferredLanguages }
    ) {
        self.userDefaults = userDefaults
        self.baseBundle = bundle
        self.preferredLanguagesProvider = preferredLanguagesProvider
        if let raw = userDefaults.string(forKey: Self.storageKey),
           let saved = AppLanguage(rawValue: raw) {
            self.language = saved
        } else {
            self.language = .system
        }
    }

    /// Resolved `.lproj` code used for looking up localized strings.
    public var effectiveLanguageCode: String {
        switch language {
        case .system:
            let preferred = preferredLanguagesProvider().first?.lowercased() ?? "en"
            return preferred.hasPrefix("zh") ? "zh-Hans" : "en"
        case .zhHans:
            return "zh-Hans"
        case .en:
            return "en"
        }
    }

    /// SwiftUI `.environment(\.locale, ...)` value.
    public var effectiveLocale: Locale {
        switch language {
        case .system:
            return .autoupdatingCurrent
        case .zhHans:
            return Locale(identifier: "zh-Hans")
        case .en:
            return Locale(identifier: "en")
        }
    }

    /// Translates `key` in the active language bundle and substitutes `{name}` placeholders.
    public func t(_ key: String, _ replacements: [String: String] = [:]) -> String {
        let code = effectiveLanguageCode
        let targetBundle = localizedBundle(for: code) ?? baseBundle
        var resolved = targetBundle.localizedString(forKey: key, value: nil, table: "Localizable")

        if resolved == key, code != "en", let fallbackBundle = localizedBundle(for: "en") {
            resolved = fallbackBundle.localizedString(forKey: key, value: nil, table: "Localizable")
        }

        guard !replacements.isEmpty else { return resolved }

        var output = resolved
        for (placeholder, value) in replacements {
            output = output.replacingOccurrences(of: "{\(placeholder)}", with: value)
        }
        return output
    }

    private func localizedBundle(for languageCode: String) -> Bundle? {
        guard let path = baseBundle.path(forResource: languageCode, ofType: "lproj") else {
            return nil
        }
        return Bundle(path: path)
    }
}
