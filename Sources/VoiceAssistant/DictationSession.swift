import Foundation

/// One utterance, from key press to final text.
///
/// While recording it keeps re-transcribing the not-yet-committed audio for the live preview.
/// Once that audio grows long, the part before a pause is transcribed once more as a final
/// "commit", so that on release only the last stretch is left to do, however long you talk.
/// On release the latest preview is reused when it already heard everything that was said.
/// Where a session reads audio from: the microphone, or a file played back in real time for testing.
@MainActor
protocol AudioSource: AnyObject {
    var isRecording: Bool { get }
    func snapshot() -> [Float]
}

extension AudioRecorder: AudioSource {}

@MainActor
final class DictationSession {
    /// Called with the full text heard so far (committed + preview).
    var onPreview: ((String) -> Void)?

    private let recorder: AudioSource
    private let transcriber: Transcriber
    private let config: AppConfig

    private enum Kind: String { case preview, commit }

    private final class Pass {
        let kind: Kind
        let start: Int
        let end: Int
        let stop = StopFlag()
        var task: Task<Transcript, Never>!
        init(kind: Kind, start: Int, end: Int) {
            self.kind = kind
            self.start = start
            self.end = end
        }
    }

    private var loop: Task<Void, Never>?
    private var running: Pass?
    private var lastPreview: (pass: Pass, text: String)?
    private var committedText = ""
    private var committedEnd = 0
    /// Language of the uncommitted stretch, fixed once it was detected confidently; reset at each commit.
    private var language: String?
    /// Language of the last committed stretch: kept unless the next one is confidently another language.
    private var previousLanguage: String?
    private var finishing = false

    private static let sampleRate = AudioRecorder.sampleRate
    /// Start looking for a pause to commit at once this much uncommitted audio has piled up.
    private static let commitAfterSeconds = 15.0
    /// Never let uncommitted audio exceed Whisper's 30 s window.
    private static let maxChunkSeconds = 27.0
    private static let languageLockSeconds = 3.0
    private static let languageLockConfidence: Float = 0.8

    init(recorder: AudioSource, transcriber: Transcriber, config: AppConfig) {
        self.recorder = recorder
        self.transcriber = transcriber
        self.config = config
    }

    func start() {
        loop = Task { [weak self] in await self?.run() }
    }

    /// Abandons the utterance (e.g. the hotkey turned out to be part of a shortcut).
    func cancel() {
        finishing = true
        loop?.cancel()
        running?.stop.set()
    }

    // MARK: - While recording

    private func run() async {
        var lastPreviewCount = 0
        while !finishing, recorder.isRecording, !Task.isCancelled {
            let samples = recorder.snapshot()
            let pending = samples.count - committedEnd

            if Double(pending) >= Self.sampleRate * Self.commitAfterSeconds,
               let cut = Self.findCut(samples, from: committedEnd) {
                await runPass(.commit, samples, start: committedEnd, end: cut)
                continue
            }

            let enoughNew = samples.count - lastPreviewCount >= Int(Self.sampleRate * 0.3)
            guard Double(pending) >= Self.sampleRate * 0.6, enoughNew,
                  !TextCleaner.isSilent(Array(samples[committedEnd...])) else {
                try? await Task.sleep(for: .milliseconds(100))
                continue
            }
            await runPass(.preview, samples, start: committedEnd, end: samples.count)
            lastPreviewCount = samples.count
        }
    }

    private func makePass(_ kind: Kind, _ samples: [Float], start: Int, end: Int) -> Pass {
        let pass = Pass(kind: kind, start: start, end: end)
        let chunk = Array(samples[start..<end])
        let language = self.language
        let preferred = self.previousLanguage
        let config = self.config
        let transcriber = self.transcriber
        pass.task = Task.detached {
            (try? await transcriber.transcribe(chunk, config: config, language: language, preferredLanguage: preferred,
                                               stop: pass.stop))
                ?? Transcript(text: "", language: language)
        }
        return pass
    }

    private func runPass(_ kind: Kind, _ samples: [Float], start: Int, end: Int) async {
        let pass = makePass(kind, samples, start: start, end: end)
        running = pass
        let result = await pass.task.value
        guard !finishing else { return } // finish() picks the pass up itself
        running = nil
        if pass.stop.isSet { return }
        lockLanguage(result, heard: pass.end - pass.start)

        switch kind {
        case .commit:
            committedText = Self.join(committedText, result.text)
            committedEnd = pass.end
            lastPreview = nil
            // The next stretch may be in another language (switching at a pause): detect it afresh.
            previousLanguage = result.language ?? previousLanguage
            language = nil
            Log.write(String(format: "Committed %.1fs chunk (%@)", Double(pass.end - pass.start) / Self.sampleRate,
                             result.language ?? "?"))
        case .preview:
            lastPreview = (pass, result.text)
            onPreview?(Self.join(committedText, result.text))
        }
    }

    /// Fixes the utterance's language once a detection over enough audio was confident. Early, unsure
    /// guesses are not locked in, so later passes (with more audio) can still get it right.
    private func lockLanguage(_ result: Transcript, heard sampleCount: Int) {
        guard language == nil, let detected = result.language,
              Double(sampleCount) >= Self.sampleRate * Self.languageLockSeconds,
              result.languageConfidence >= Self.languageLockConfidence else { return }
        language = detected
        Log.write(String(format: "Language locked: %@ (p=%.2f)", detected, result.languageConfidence))
    }

    // MARK: - Finish

    /// Produces the final text for `samples` (everything recorded), reusing work already done.
    /// Returns the text and how it was obtained, for the log.
    func finish(samples: [Float]) async throws -> (text: String, source: String) {
        finishing = true
        loop?.cancel()
        var committedText = self.committedText
        var committedEnd = self.committedEnd

        // A commit in flight is needed either way.
        if let pass = running, pass.kind == .commit {
            let result = await pass.task.value
            committedText = Self.join(committedText, result.text)
            committedEnd = pass.end
            previousLanguage = result.language ?? previousLanguage
            language = nil
            running = nil
        }

        let speechEnd = TextCleaner.speechEnd(samples)
        if speechEnd <= committedEnd {
            return (committedText, "committed")
        }
        if let preview = lastPreview, preview.pass.start == committedEnd, preview.pass.end >= speechEnd {
            running?.stop.set()
            return (Self.join(committedText, preview.text), "preview")
        }
        if let pass = running, pass.kind == .preview, pass.start == committedEnd, pass.end >= speechEnd {
            let result = await pass.task.value
            return (Self.join(committedText, result.text), "running-preview")
        }

        running?.stop.set()
        let tail = Array(samples[committedEnd...])
        let result = try await transcriber.transcribe(tail, config: config, language: language,
                                                      preferredLanguage: previousLanguage)
        return (Self.join(committedText, result.text), committedEnd > 0 ? "tail" : "full")
    }

    // MARK: - Helpers

    /// Joins two transcript pieces: a space between Latin-script words, nothing between Chinese.
    static func join(_ a: String, _ b: String) -> String {
        guard let last = a.last else { return b }
        guard let first = b.first else { return a }
        let needsSpace = last.isASCII && !last.isWhitespace && first.isASCII && (first.isLetter || first.isNumber)
        return needsSpace ? a + " " + b : a + b
    }

    /// A good place to cut the audio after `start`: the middle of the latest pause (≥0.3 s) that
    /// leaves a chunk of at least 5 s and at most `maxChunkSeconds`, and is not in the last second
    /// (you may still be mid-word there). If there is no pause and the chunk is already too long,
    /// falls back to the quietest moment.
    static func findCut(_ samples: [Float], from start: Int) -> Int? {
        let frame = Int(sampleRate * 0.02)
        let regionEnd = min(samples.count - Int(sampleRate * 1.0), start + Int(sampleRate * maxChunkSeconds))
        let minCut = start + Int(sampleRate * 5)
        guard regionEnd > minCut else { return nil }

        let frameCount = (regionEnd - start) / frame
        var peaks = [Float](repeating: 0, count: frameCount)
        var overall: Float = 0
        for f in 0..<frameCount {
            var peak: Float = 0
            let base = start + f * frame
            for i in base..<(base + frame) { peak = max(peak, abs(samples[i])) }
            peaks[f] = peak
            overall = max(overall, peak)
        }
        let threshold = max(0.015, overall * 0.08)
        let minRun = 15 // 0.3 s

        var best: Int?
        var runLength = 0
        for f in 0..<frameCount {
            if peaks[f] < threshold {
                runLength += 1
                if runLength >= minRun {
                    let cut = start + (f - runLength / 2) * frame
                    if cut >= minCut { best = cut }
                }
            } else {
                runLength = 0
            }
        }
        if let best { return best }

        // No pause: only cut when the chunk would otherwise overflow, at the quietest 100 ms.
        guard samples.count - start >= Int(sampleRate * maxChunkSeconds) else { return nil }
        let window = 5
        var quietest = (index: frameCount - window, level: Float.infinity)
        let firstCandidate = max(0, (minCut - start) / frame)
        for f in stride(from: firstCandidate, to: frameCount - window, by: 1) {
            let level = peaks[f..<(f + window)].reduce(0, +)
            if level < quietest.level { quietest = (f, level) }
        }
        return start + (quietest.index + window / 2) * frame
    }
}
