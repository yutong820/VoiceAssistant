import Foundation

/// Menu and overlay language. English, or Chinese when configured or when macOS runs in Chinese.
enum UILanguage {
    nonisolated(unsafe) static var chinese = false

    static func apply(_ config: AppConfig) {
        switch config.uiLanguage {
        case "zh": chinese = true
        case "en": chinese = false
        default: chinese = Locale.preferredLanguages.first?.hasPrefix("zh") ?? false
        }
    }
}

/// Picks the Chinese or English version of a UI string.
func tr(_ zh: String, _ en: String) -> String {
    UILanguage.chinese ? zh : en
}

enum AppInfo {
    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }
}
