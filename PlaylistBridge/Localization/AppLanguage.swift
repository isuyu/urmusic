import Foundation

/// App display language preference.
public enum AppLanguage: String, CaseIterable, Identifiable, Codable, Sendable {
    case system
    case zhHans = "zh-Hans"
    case en

    public var id: String { rawValue }

    public var localizationKey: String {
        switch self {
        case .system: return "settings.language.system"
        case .zhHans: return "settings.language.zhHans"
        case .en: return "settings.language.en"
        }
    }
}
