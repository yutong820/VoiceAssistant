import CoreML
import Foundation
import WhisperKit

/// Wraps WhisperKit: loads the model once, then turns 16 kHz samples into cleaned-up text.
actor Transcriber {
    private var kit: WhisperKit?

    enum TranscriberError: LocalizedError {
        case notLoaded
        var errorDescription: String? { tr("模型还没加载好", "The model is not loaded yet") }
    }

    var isLoaded: Bool { kit != nil }

    /// Loads the model, downloading it first if needed. `onProgress` gets the download fraction (0...1).
    func load(config: AppConfig, onProgress: (@Sendable (Double) -> Void)? = nil) async throws {
        try FileManager.default.createDirectory(at: AppConfig.modelsDirectory, withIntermediateDirectories: true)
        let folder = try await Self.modelFolder(for: config.model, onProgress: onProgress)
        let compute = ModelComputeOptions(
            audioEncoderCompute: config.encoderCompute == "gpu" ? .cpuAndGPU : .cpuAndNeuralEngine
        )
        let whisperConfig = WhisperKitConfig(
            model: config.model,
            downloadBase: AppConfig.modelsDirectory,
            modelFolder: folder.path,
            tokenizerFolder: AppConfig.modelsDirectory,
            computeOptions: compute,
            verbose: false,
            prewarm: true,
            load: true,
            download: false
        )
        kit = try await WhisperKit(whisperConfig)
    }

    /// Folder of a fully downloaded model. A small marker file records a finished download, so later
    /// launches work offline and an interrupted download is resumed instead of used half-done.
    static func modelFolder(for model: String, onProgress: (@Sendable (Double) -> Void)?) async throws -> URL {
        let marker = AppConfig.modelsDirectory.appendingPathComponent("\(model).ready")
        if let path = try? String(contentsOf: marker, encoding: .utf8),
           FileManager.default.fileExists(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        Log.write("Downloading model \(model)")
        let folder = try await WhisperKit.download(
            variant: model,
            downloadBase: AppConfig.modelsDirectory,
            progressCallback: { progress in onProgress?(progress.fractionCompleted) }
        )
        try folder.path.write(to: marker, atomically: true, encoding: .utf8)
        Log.write("Model downloaded to \(folder.path)")
        return folder
    }

    /// Whisper's language guess, kept when it is one of `allowed` or when Whisper is very sure
    /// (a colleague, or you, switching to a language not in the list). Otherwise the first of `allowed`.
    /// - Parameter preferred: the language you were just speaking. An unsure guess of another language
    ///   does not switch away from it; only a confident one does.
    func detectLanguage(_ samples: [Float], allowed: [String],
                        preferred: String? = nil) async throws -> (language: String, confidence: Float) {
        guard let kit else { throw TranscriberError.notLoaded }
        let (top, logProbs) = try await kit.detectLangauge(audioArray: samples)
        let confidence = exp(logProbs[top] ?? -.infinity)
        // Language ID on a few seconds of audio is shaky and readily names exotic languages, so a language
        // outside your list needs more confidence and more audio than one in it.
        let seconds = Double(samples.count) / AudioRecorder.sampleRate
        let trusted = allowed.contains(top)
            ? confidence >= Self.confidentLanguageThreshold
            : confidence >= Self.outsideListThreshold && seconds >= Self.outsideListMinSeconds
        let chosen: String
        if trusted || top == preferred {
            chosen = top
        } else if let preferred {
            chosen = preferred // an unsure guess of another language: stay with what you were speaking
        } else if allowed.contains(top) {
            chosen = top
        } else {
            chosen = allowed.first ?? top
        }
        if ProcessInfo.processInfo.environment["VA_DEBUG"] != nil {
            print(String(format: "  detected %@ (p=%.2f, %.1fs) -> %@", top, confidence, seconds, chosen))
        }
        // A fallback choice is a guess, not a confident detection.
        return (chosen, chosen == top ? confidence : 0)
    }

    /// Above this probability a detection is trusted: a language outside your list is used, and a switch
    /// away from the language you were just speaking is accepted.
    static let confidentLanguageThreshold: Float = 0.8
    /// A language not in your list is only used with this much confidence over at least this much audio.
    static let outsideListThreshold: Float = 0.9
    static let outsideListMinSeconds: Double = 8

    /// The language to decode `samples` in (fixed, or detected among the configured ones; nil lets Whisper
    /// choose) and how sure that choice is (1 when fixed).
    func resolveLanguage(_ samples: [Float], config: AppConfig,
                         preferred: String? = nil) async throws -> (language: String?, confidence: Float) {
        switch config.languages.count {
        case 0: return (nil, 0)
        case 1: return (config.languages[0], 1)
        default:
            let detected = try await detectLanguage(samples, allowed: config.languages, preferred: preferred)
            return (detected.language, detected.confidence)
        }
    }

    /// - Parameters:
    ///   - language: language to decode in; nil resolves it from the config (detecting if needed).
    ///   - stop: when set, decoding is abandoned at the next token (used to drop stale previews).
    func transcribe(_ samples: [Float], config: AppConfig, language: String? = nil, preferredLanguage: String? = nil,
                    stop: StopFlag? = nil) async throws -> Transcript {
        guard let kit else { throw TranscriberError.notLoaded }

        let resolved: String?
        let confidence: Float
        if let language {
            (resolved, confidence) = (language, 1)
        } else {
            (resolved, confidence) = try await resolveLanguage(samples, config: config, preferred: preferredLanguage)
        }
        let auto = resolved == nil
        var options = DecodingOptions(
            task: .transcribe,
            language: resolved,
            temperature: 0,
            // Retrying at higher temperatures rarely rescues dictation and costs ~1 s per retry.
            temperatureFallbackCount: 2,
            usePrefillPrompt: true,
            detectLanguage: auto,
            skipSpecialTokens: true,
            withoutTimestamps: true
        )
        let prompt = config.prompt(for: resolved).trimmingCharacters(in: .whitespacesAndNewlines)
        if !prompt.isEmpty, let tokenizer = kit.tokenizer {
            let tokens = tokenizer.encode(text: " " + prompt)
                .filter { $0 < tokenizer.specialTokens.specialTokenBegin }
            // Whisper's prompt window is about half of its 448-token context.
            options.promptTokens = Array(tokens.suffix(220))
        }
        // Whisper sees 30 s at a time; split longer dictation at pauses.
        if samples.count > Int(AudioRecorder.sampleRate * 29) {
            options.chunkingStrategy = .vad
        }

        let callback: TranscriptionCallback? = stop.map { flag in { _ in flag.isSet ? false : nil } }
        let results = try await kit.transcribe(audioArray: samples, decodeOptions: options, callback: callback)
        if stop?.isSet == true { return Transcript(text: "", language: resolved, languageConfidence: confidence) }
        if ProcessInfo.processInfo.environment["VA_DEBUG"] != nil {
            for r in results {
                for seg in r.segments {
                    print(String(format: "  seg %.2f-%.2f T=%.1f logp=%.2f nospeech=%.2f cr=%.2f | %@",
                                 seg.start, seg.end, seg.temperature, seg.avgLogprob, seg.noSpeechProb,
                                 seg.compressionRatio, seg.text))
                }
            }
        }
        let raw = results.map(\.text).joined(separator: " ")
        let language = resolved ?? results.first?.language
        return Transcript(text: TextCleaner.clean(raw, config: config, language: language), language: language,
                          languageConfidence: confidence)
    }
}

struct Transcript: Sendable {
    var text: String
    var language: String?
    /// How sure the language choice was: 1 when given or fixed, the detection probability otherwise.
    var languageConfidence: Float = 0
}

/// Thread-safe one-way switch shared between the UI and a running transcription.
final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

enum TextCleaner {
    /// Phrases Whisper tends to invent on silence or noise (learned from subtitle data).
    private static let hallucinations = [
        "字幕由Amara.org社区提供", "字幕由 Amara.org 社区提供", "请不吝点赞 订阅 转发 打赏支持明镜与点点栏目",
        "谢谢观看", "感谢观看", "Thank you for watching.", "Thanks for watching!",
    ]

    static func clean(_ text: String, config: AppConfig, language: String?) -> String {
        var t = text
        // Remove any leftover special tokens like <|zh|>.
        t = t.replacingOccurrences(of: "<\\|[^|]*\\|>", with: "", options: .regularExpression)
        t = t.trimmingCharacters(in: .whitespacesAndNewlines)
        if hallucinations.contains(t) { return "" }

        if config.simplifiedChinese, language?.hasPrefix("zh") ?? true {
            t = t.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? t
        }
        for (from, to) in config.allReplacements.sorted(by: { $0.key.count > $1.key.count }) {
            t = replace(from, with: to, in: t)
        }
        return t
    }

    /// Case-insensitive replacement that never matches inside a longer English word
    /// ("eco" does not touch "economy"). Chinese text around the match is fine ("ECO回波").
    static func replace(_ key: String, with replacement: String, in text: String) -> String {
        guard !key.isEmpty else { return text }
        // Word-boundary guards only apply to keys that start/end with a Latin letter or digit.
        func guardClass(_ c: Character?) -> String? {
            guard let c, c.isASCII else { return nil }
            if c.isNumber { return "A-Za-z0-9" }
            if c.isLetter { return "A-Za-z" }
            return nil
        }
        let before = guardClass(key.first).map { "(?<![\($0)])" } ?? ""
        let after = guardClass(key.last).map { "(?![\($0)])" } ?? ""
        let pattern = before + NSRegularExpression.escapedPattern(for: key) + after
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return text }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, range: range,
                                              withTemplate: NSRegularExpression.escapedTemplate(for: replacement))
    }

    /// Sample index just after the last audible 20 ms frame (plus a short margin for trailing consonants).
    static func speechEnd(_ samples: [Float]) -> Int {
        var overallPeak: Float = 0
        for s in samples { overallPeak = max(overallPeak, abs(s)) }
        let threshold = max(0.015, overallPeak * 0.08)
        let frame = Int(AudioRecorder.sampleRate * 0.02)
        var end = samples.count
        while end > 0 {
            let start = max(0, end - frame)
            var peak: Float = 0
            for i in start..<end { peak = max(peak, abs(samples[i])) }
            if peak >= threshold { break }
            end = start
        }
        return min(samples.count, end + Int(AudioRecorder.sampleRate * 0.15))
    }

    /// True if the clip is too short or too quiet to contain speech.
    static func isSilent(_ samples: [Float]) -> Bool {
        if samples.count < Int(AudioRecorder.sampleRate * 0.3) { return true }
        var peak: Float = 0
        for s in samples { peak = max(peak, abs(s)) }
        return peak < 0.01
    }
}
