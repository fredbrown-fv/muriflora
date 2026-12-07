import AVFoundation
import Foundation

/// Reading and writing audio for the echo check (`muriflora-cli echo`).
enum Echo {
    static let rate = 16_000.0

    /// Part of a recording, as 16 kHz mono.
    static func read(_ url: URL, from: Double, seconds: Double) throws -> [Float] {
        let f = try AVAudioFile(forReading: url)
        let sr = f.processingFormat.sampleRate
        let start = AVAudioFramePosition(from * sr)
        guard start < f.length else { return [] }
        f.framePosition = start
        let count = AVAudioFrameCount(min(Double(f.length - start), seconds * sr))
        let src = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: count)!
        try f.read(into: src, frameCount: count)
        let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Echo.rate, channels: 1, interleaved: false)!
        let conv = AVAudioConverter(from: f.processingFormat, to: fmt)!
        let out = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(Double(count) * Echo.rate / sr) + 4096)!
        var given = false
        _ = conv.convert(to: out, error: nil) { _, st in
            if given { st.pointee = .endOfStream; return nil }
            given = true; st.pointee = .haveData; return src
        }
        return Array(UnsafeBufferPointer(start: out.floatChannelData![0], count: Int(out.frameLength)))
    }

    /// Writes 16 kHz mono audio.
    static func write(_ samples: [Float], to url: URL) throws {
        let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Echo.rate, channels: 1, interleaved: false)!
        let f = try AVAudioFile(forWriting: url, settings: fmt.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(max(1, samples.count)))!
        b.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { b.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        try f.write(from: b)
    }
}
