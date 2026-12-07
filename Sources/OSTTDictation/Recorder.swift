import AVFoundation

/// Records the default input device to a 16 kHz mono WAV, what OSTT
/// transcribes, reports the input level for the pill's meter, and optionally
/// forwards each converted 16 kHz mono s16le PCM chunk for live streaming.
final class Recorder: @unchecked Sendable {
    /// The level from 0 to 1, about every 50 ms, on the main queue.
    var onLevel: ((Float) -> Void)?
    /// Raw 16 kHz mono signed 16-bit little-endian PCM chunks, delivered in
    /// order on the recorder's serial queue.
    var onPCMChunk: (@Sendable (Data) -> Void)?

    private let engine = AVAudioEngine()
    private let queue = DispatchQueue(label: "ostt-dictate.recorder")
    private var file: AVAudioFile?
    private var peak: Float = 0
    private var lastLevel = Date.distantPast
    private var writeError: Error?
    private var wroteAudio = false

    func start(writingTo url: URL) throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw Failure("No microphone is available.") }
        guard let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: format, to: target) else {
            throw Failure("Could not set up the recording format.")
        }
        file = try AVAudioFile(forWriting: url, settings: target.settings, commonFormat: .pcmFormatInt16, interleaved: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)

        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            guard let self else { return }
            self.measure(buffer)
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * 16000 / format.sampleRate) + 32
            guard let converted = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
            var supplied = false
            var error: NSError?
            converter.convert(to: converted, error: &error) { _, status in
                if supplied {
                    status.pointee = .noDataNow
                    return nil
                }
                supplied = true
                status.pointee = .haveData
                return buffer
            }
            if let error {
                self.queue.async { if self.writeError == nil { self.writeError = error } }
                return
            }
            guard converted.frameLength > 0 else { return }
            // The tap's buffer is reused; the converted one is ours to keep.
            self.queue.async {
                guard let file = self.file else { return }
                do {
                    try file.write(from: converted)
                    self.wroteAudio = true
                } catch {
                    if self.writeError == nil { self.writeError = error }
                }
                if let onPCMChunk = self.onPCMChunk, let channel = converted.int16ChannelData?[0] {
                    let byteCount = Int(converted.frameLength) * MemoryLayout<Int16>.size
                    if byteCount > 0 {
                        onPCMChunk(Data(bytes: channel, count: byteCount))
                    }
                }
            }
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            file = nil
            throw Failure("Could not start the microphone: \(error.localizedDescription)")
        }
    }

    /// Stops recording; the WAV is complete and all PCM chunks have been
    /// delivered when this returns.
    @discardableResult func stop() -> Error? {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        // Releasing the file writes its header.
        return queue.sync {
            file = nil
            onPCMChunk = nil
            if let writeError { return writeError }
            return wroteAudio ? nil : Failure("No audio was recorded. Check the microphone in System Settings and try again.")
        }
    }

    private func measure(_ buffer: AVAudioPCMBuffer) {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
        var sum: Float = 0
        for i in 0..<Int(buffer.frameLength) { sum += samples[i] * samples[i] }
        let rms = (sum / Float(buffer.frameLength)).squareRoot()
        peak = max(peak, rms)
        let now = Date()
        guard now.timeIntervalSince(lastLevel) >= 0.05 else { return }
        lastLevel = now
        // -60 dB and below is silence; 0 dB fills the bar.
        let decibels = 20 * log10(max(peak, 1e-6))
        let level = min(1, max(0, (decibels + 60) / 60))
        peak = 0
        DispatchQueue.main.async { self.onLevel?(level) }
    }
}
