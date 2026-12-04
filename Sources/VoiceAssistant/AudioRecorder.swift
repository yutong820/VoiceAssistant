import AVFoundation

/// Records the default microphone and converts it to 16 kHz mono Float32, the format Whisper expects.
/// The engine only runs while recording, so the mic indicator is off the rest of the time.
final class AudioRecorder {
    static let sampleRate: Double = 16_000

    /// Called on the audio thread with the RMS level (0...1) of each buffer.
    var onLevel: ((Float) -> Void)?

    private let engine = AVAudioEngine()
    private let targetFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: AudioRecorder.sampleRate,
                                             channels: 1, interleaved: false)!
    private var converter: AVAudioConverter?
    private var samples: [Float] = []
    private let lock = NSLock()
    private var engineRunning = false
    private var warming = false
    /// True while capturing for the user (not during warm-up).
    var isRecording: Bool { engineRunning && !warming }
    private var startTime: Date?
    /// Time from `start()` to the first audio buffer, i.e. how much speech a cold start can cut off.
    private(set) var firstBufferDelay: TimeInterval?

    enum RecorderError: LocalizedError {
        case noInput
        var errorDescription: String? { tr("没有可用的麦克风输入", "No microphone input available") }
    }

    /// Starts and briefly runs the engine once, so the first real recording doesn't lose its start
    /// to the slow first-time audio device setup.
    func warmUp() {
        guard !engineRunning else { return }
        do {
            try start()
            warming = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self, self.warming else { return }
                self.warming = false
                _ = self.stop()
                Log.write(String(format: "Mic warm-up done, first buffer after %.0f ms", (self.firstBufferDelay ?? -1) * 1000))
            }
        } catch {
            Log.write("Mic warm-up failed: \(error)")
        }
    }

    func start() throws {
        if warming {
            // A real recording began during warm-up: keep the running engine.
            warming = false
            lock.withLock { samples.removeAll(keepingCapacity: true) }
            firstBufferDelay = nil
            startTime = Date()
            return
        }
        guard !engineRunning else { return }
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else { throw RecorderError.noInput }
        converter = AVAudioConverter(from: inputFormat, to: targetFormat)
        lock.withLock { samples.removeAll(keepingCapacity: true) }
        firstBufferDelay = nil
        startTime = Date()
        input.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, _ in
            self?.process(buffer)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw error
        }
        engineRunning = true
    }

    /// Copy of everything captured so far, without stopping.
    func snapshot() -> [Float] {
        lock.withLock { samples }
    }

    /// Stops recording and returns everything captured since `start()`.
    func stop() -> [Float] {
        guard engineRunning else { return [] }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        engineRunning = false
        warming = false
        return lock.withLock { samples }
    }

    private func process(_ buffer: AVAudioPCMBuffer) {
        guard let converter else { return }
        let ratio = targetFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return }

        var supplied = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if supplied {
                status.pointee = .noDataNow
                return nil
            }
            supplied = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, let channel = output.floatChannelData, output.frameLength > 0 else { return }

        let chunk = Array(UnsafeBufferPointer(start: channel[0], count: Int(output.frameLength)))
        lock.withLock {
            if samples.isEmpty, let startTime { firstBufferDelay = Date().timeIntervalSince(startTime) }
            samples.append(contentsOf: chunk)
        }

        var sum: Float = 0
        for s in chunk { sum += s * s }
        onLevel?(sqrt(sum / Float(chunk.count)))
    }

    /// Writes 16 kHz mono samples as a 16-bit WAV file.
    static func writeWAV(_ samples: [Float], to url: URL) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
        ]
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false)!
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        try file.write(from: buffer)
    }
}
