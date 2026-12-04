import AVFoundation
import Foundation

/// `VoiceAssistant --transcribe a.wav b.aiff ...` transcribes files with the current config and prints
/// timings. Used to test models and prompts without the hotkey, overlay or any permissions.
enum CLITest {
    static func run(files: [String]) async -> Int32 {
        let config = AppConfig.load()
        let transcriber = Transcriber()
        print("Loading \(config.model) (encoder: \(config.encoderCompute), languages: \(config.languages))…")
        let loadStart = Date()
        do {
            try await transcriber.load(config: config)
        } catch {
            print("Model load failed: \(error)")
            return 1
        }
        print(String(format: "Loaded in %.1fs", Date().timeIntervalSince(loadStart)))

        for path in files {
            do {
                let samples = try readSamples(URL(fileURLWithPath: path))
                let duration = Double(samples.count) / AudioRecorder.sampleRate
                let start = Date()
                let result = try await transcriber.transcribe(samples, config: config)
                print(String(format: "[%@] audio %.2fs, transcribe %.2fs, lang %@\n  %@",
                             (path as NSString).lastPathComponent, duration, Date().timeIntervalSince(start),
                             result.language ?? "?", result.text))
            } catch {
                print("[\(path)] failed: \(error)")
            }
        }
        return 0
    }

    /// Plays `path` into a DictationSession in real time, as if spoken, then "releases the key" at the end.
    @MainActor
    static func simulate(path: String) async -> Int32 {
        let config = AppConfig.load()
        let transcriber = Transcriber()
        do {
            try await transcriber.load(config: config)
            let samples = try readSamples(URL(fileURLWithPath: path))
            let source = SimulatedSource(samples: samples)
            let session = DictationSession(recorder: source, transcriber: transcriber, config: config)
            var previews = 0
            session.onPreview = { _ in previews += 1 }
            session.start()
            while source.isRecording { try await Task.sleep(for: .milliseconds(50)) }
            let released = Date()
            let (text, via) = try await session.finish(samples: samples)
            print(String(format: "audio %.1fs, previews %d, wait %.2fs via %@\n  %@",
                         Double(samples.count) / AudioRecorder.sampleRate, previews,
                         Date().timeIntervalSince(released), via, text))
            return 0
        } catch {
            print("failed: \(error)")
            return 1
        }
    }

    /// Reads any audio file AVFoundation understands and converts it to 16 kHz mono Float32.
    static func readSamples(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: AudioRecorder.sampleRate,
                                   channels: 1, interleaved: false)!
        guard let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                           frameCapacity: AVAudioFrameCount(file.length)),
              let converter = AVAudioConverter(from: file.processingFormat, to: target) else { return [] }
        try file.read(into: input)
        let capacity = AVAudioFrameCount(Double(input.frameLength) * target.sampleRate / file.processingFormat.sampleRate) + 1024
        guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return [] }
        var supplied = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if supplied {
                status.pointee = .endOfStream
                return nil
            }
            supplied = true
            status.pointee = .haveData
            return input
        }
        if let error { throw error }
        return Array(UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength)))
    }
}

/// Releases a file's samples at real-time speed.
@MainActor
final class SimulatedSource: AudioSource {
    private let samples: [Float]
    private let started = Date()
    init(samples: [Float]) { self.samples = samples }

    private var available: Int {
        min(samples.count, Int(Date().timeIntervalSince(started) * AudioRecorder.sampleRate))
    }
    var isRecording: Bool { available < samples.count }
    func snapshot() -> [Float] { Array(samples[0..<available]) }
}
