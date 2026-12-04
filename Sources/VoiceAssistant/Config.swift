import Foundation

/// Personal settings, stored as JSON in ~/Library/Application Support/VoiceAssistant/config.json.
/// Every field has a default, so an old or partial config file still loads.
/// Prompts and replacements shared by the group live in the bundled glossary (see `Glossary`);
/// the ones here are personal additions that win over the shared ones.
struct AppConfig: Codable {
    /// WhisperKit model folder name in argmaxinc/whisperkit-coreml.
    var model = "large-v3-v20240930_turbo"
    /// Languages you speak (Whisper codes: zh, en, fr, de, it, ...). Each utterance is detected as one of
    /// these. One entry fixes the language; an empty list lets Whisper pick any language.
    var languages = AppConfig.defaultLanguages()
    /// Menu and overlay language: "auto" (follow macOS), "en" or "zh".
    var uiLanguage = "auto"
    /// rightOption, rightCommand or fn.
    var hotkey = "rightOption"
    /// "hold": record while the key is held. "toggle": press once to start, again to stop.
    var mode = "hold"
    /// Compute units for the audio encoder: "ane" (Neural Engine) or "gpu".
    var encoderCompute = "ane"
    /// Personal prompt per language, replacing the shared one: an example sentence in your own style
    /// with your most frequent terms. Keep it short; every word adds a little latency.
    var prompts: [String: String] = [:]
    /// Personal replacements, applied together with the shared glossary's, e.g. "k空间": "k-space".
    var replacements: [String: String] = [:]
    /// Convert Traditional Chinese output to Simplified.
    var simplifiedChinese = true
    /// Put the previous clipboard content back after pasting.
    var restoreClipboard = true
    /// Keep a WAV of every utterance in recordings/ (local only), to tune prompts and models on real speech.
    var saveRecordings = false

    init() {}

    private enum LegacyKeys: String, CodingKey { case initialPrompt }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppConfig()
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? d.model
        languages = try c.decodeIfPresent([String].self, forKey: .languages) ?? d.languages
        uiLanguage = try c.decodeIfPresent(String.self, forKey: .uiLanguage) ?? d.uiLanguage
        hotkey = try c.decodeIfPresent(String.self, forKey: .hotkey) ?? d.hotkey
        mode = try c.decodeIfPresent(String.self, forKey: .mode) ?? d.mode
        encoderCompute = try c.decodeIfPresent(String.self, forKey: .encoderCompute) ?? d.encoderCompute
        prompts = try c.decodeIfPresent([String: String].self, forKey: .prompts) ?? d.prompts
        replacements = try c.decodeIfPresent([String: String].self, forKey: .replacements) ?? d.replacements
        simplifiedChinese = try c.decodeIfPresent(Bool.self, forKey: .simplifiedChinese) ?? d.simplifiedChinese
        restoreClipboard = try c.decodeIfPresent(Bool.self, forKey: .restoreClipboard) ?? d.restoreClipboard
        saveRecordings = try c.decodeIfPresent(Bool.self, forKey: .saveRecordings) ?? d.saveRecordings

        // Version 0.1 had a single Chinese `initialPrompt`; keep it as the personal zh prompt
        // unless it is just the old default (now in the shared glossary).
        let legacy = try decoder.container(keyedBy: LegacyKeys.self)
        if let old = try legacy.decodeIfPresent(String.self, forKey: .initialPrompt),
           prompts["zh"] == nil, old != Glossary.shared.prompts["zh"] {
            prompts["zh"] = old
        }
    }

    /// Your macOS language plus English, e.g. ["fr", "en"] on a French system.
    static func defaultLanguages() -> [String] {
        var result: [String] = []
        for identifier in Locale.preferredLanguages {
            let code = String(identifier.prefix { $0 != "-" && $0 != "_" })
            if !code.isEmpty, !result.contains(code) { result.append(code) }
            if result.count == 1 { break }
        }
        if !result.contains("en") { result.append("en") }
        return result
    }

    /// The prompt for `language`: personal if set, else the shared one.
    func prompt(for language: String?) -> String {
        guard let language else { return "" }
        return prompts[language] ?? Glossary.shared.prompts[language] ?? ""
    }

    /// Shared replacements overlaid with personal ones.
    var allReplacements: [String: String] {
        Glossary.shared.replacements.merging(replacements) { _, personal in personal }
    }

    static var supportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("VoiceAssistant", isDirectory: true)
    }

    static var fileURL: URL { supportDirectory.appendingPathComponent("config.json") }

    static var recordingsDirectory: URL { supportDirectory.appendingPathComponent("recordings", isDirectory: true) }

    static var modelsDirectory: URL { supportDirectory.appendingPathComponent("models", isDirectory: true) }

    /// Loads the config, writing a default file the first time.
    static func load() -> AppConfig {
        let fm = FileManager.default
        try? fm.createDirectory(at: supportDirectory, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: fileURL) {
            do {
                return try JSONDecoder().decode(AppConfig.self, from: data)
            } catch {
                Log.write("Config parse error, using defaults: \(error)")
                return AppConfig()
            }
        }
        let config = AppConfig()
        config.save()
        return config
    }

    func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        if let data = try? encoder.encode(self) {
            try? data.write(to: AppConfig.fileURL, options: .atomic)
        }
    }
}

/// The group's shared prompts and replacements, shipped inside the app (glossary/mri.json in the repo).
struct Glossary: Decodable {
    var prompts: [String: String] = [:]
    var replacements: [String: String] = [:]

    static let shared: Glossary = {
        let candidates = [
            Bundle.main.url(forResource: "Glossary", withExtension: "json"),
            // Running from `swift build` output during development.
            URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .appendingPathComponent("../../glossary/mri.json").standardizedFileURL,
        ]
        for case let url? in candidates {
            guard let data = try? Data(contentsOf: url) else { continue }
            do {
                return try JSONDecoder().decode(Glossary.self, from: data)
            } catch {
                Log.write("Glossary parse error in \(url.path): \(error)")
            }
        }
        Log.write("No shared glossary found")
        return Glossary()
    }()
}

enum Log {
    static let url: URL = {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("VoiceAssistant.log")
    }()

    private static let queue = DispatchQueue(label: "VoiceAssistant.log")
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()

    static func write(_ message: String) {
        let line = "\(formatter.string(from: Date())) \(message)\n"
        queue.async {
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile()
                handle.write(line.data(using: .utf8)!)
                try? handle.close()
            } else {
                try? line.data(using: .utf8)!.write(to: url)
            }
        }
    }
}
