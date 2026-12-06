import Foundation

enum AppLanguage {
    static func text(_ key: String) -> String {
        text(key, language: UserDefaults.standard.string(forKey: "interfaceLanguage") ?? "system")
    }

    static func text(_ key: String, language: String, bundle: Bundle = .main) -> String {
        let preferred = language == "system" ? Locale.preferredLanguages.first ?? "" : language
        let components = preferred.replacingOccurrences(of: "_", with: "-").split(separator: "-")
        let first = components.first?.lowercased() ?? ""
        let tag: String
        switch first {
        case "zh":
            let traditional = components.dropFirst().contains { ["hant", "tw", "hk", "mo"].contains($0.lowercased()) }
            tag = traditional ? "zh-Hant" : "zh-Hans"
        case "en", "it", "ja": tag = first
        default: return key
        }
        guard let url = bundle.url(forResource: tag, withExtension: "lproj"),
              let localized = Bundle(url: url) else { return key }
        return localized.localizedString(forKey: key, value: key, table: nil)
    }

    static func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: text(key), locale: .current, arguments: arguments)
    }
}
