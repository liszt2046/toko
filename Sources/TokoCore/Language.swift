import Foundation

/// The languages Toko speaks. Each text is written in both, side by side,
/// so that neither can be forgotten and the compiler checks it.
public enum Language: String, CaseIterable, Sendable {
    case chinese = "zh-Hant"
    case english = "en"

    /// The first language the person prefers that Toko has. All Chinese
    /// variants get Traditional Chinese, which is closer than English.
    public static func preferred(_ identifiers: [String] = Locale.preferredLanguages) -> Language {
        for identifier in identifiers {
            switch identifier.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first {
            case "zh", "yue": return .chinese
            case "en": return .english
            default: continue
            }
        }
        return .english
    }

    /// In its own language, so that it can be found whatever is shown now.
    public var name: String {
        switch self {
        case .chinese: return "繁體中文"
        case .english: return "English"
        }
    }

    public func text(_ chinese: String, _ english: String) -> String {
        self == .chinese ? chinese : english
    }
}

/// What the person chose in the menu: a language, or whatever macOS uses.
public enum LanguageChoice: Equatable, Hashable, Sendable {
    case system
    case fixed(Language)

    /// From what was saved. Anything unknown means the system's language.
    public init(saved: String?) {
        self = saved.flatMap(Language.init(rawValue:)).map(LanguageChoice.fixed) ?? .system
    }

    public var saved: String? {
        if case .fixed(let language) = self { return language.rawValue }
        return nil
    }

    public func language(preferred identifiers: [String] = Locale.preferredLanguages) -> Language {
        if case .fixed(let language) = self { return language }
        return .preferred(identifiers)
    }
}
