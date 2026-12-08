import AVFoundation
import CoreMedia
import ScreenCaptureKit

/// Host-clock seconds; audio timestamps and the speaker timeline share this clock.
func hostNow() -> Double { CMClockGetTime(CMClockGetHostTimeClock()).seconds }

/// Writes one audio track to a file, padding gaps with silence so file time stays in step with the host clock.
final class TrackWriter {
    let url: URL
    private let sessionStart: Double
    private var file: AVAudioFile?
    private var framesWritten: AVAudioFramePosition = 0
    private(set) var peak: Float = 0
    /// Every buffer written, silence included, in file order: feeds live transcription.
    var onBuffer: ((AVAudioPCMBuffer) -> Void)?
    /// Paused: sound is written as silence, so time keeps running in the file but nothing is heard or transcribed.
    /// Only touched on the recorder's audio queue.
    var muted = false
    /// Host-clock time sound was last heard on this track (not while paused). Starts at the recording's start.
    var lastSound: Double { soundLock.lock(); defer { soundLock.unlock() }; return heard }
    private var heard: Double
    private let soundLock = NSLock()
    /// Louder than this counts as sound (about −40 dBFS): speech, not the hiss of a quiet room.
    static let soundLevel: Float = 0.01

    init(url: URL, sessionStart: Double) {
        self.url = url
        self.sessionStart = sessionStart
        heard = sessionStart
    }

    func append(_ sb: CMSampleBuffer) {
        guard sb.isValid, sb.numSamples > 0,
              let desc = sb.formatDescription,
              var asbd = desc.audioStreamBasicDescription,
              let format = AVAudioFormat(streamDescription: &asbd),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(sb.numSamples))
        else { return }
        buffer.frameLength = AVAudioFrameCount(sb.numSamples)
        do {
            try sb.copyPCMData(fromRange: 0..<sb.numSamples, into: buffer.mutableAudioBufferList)
        } catch {
            fputs("audio copy error (\(url.lastPathComponent)): \(error)\n", stderr)
            return
        }
        write(buffer, at: sb.presentationTimeStamp.seconds)
    }

    /// Writes a buffer that was heard at host-clock time `time`.
    func write(_ buffer: AVAudioPCMBuffer, at time: Double) {
        let format = buffer.format
        do {
            if muted {
                for b in UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList) {
                    if let d = b.mData { memset(d, 0, Int(b.mDataByteSize)) }
                }
            }
            if file == nil {
                file = try AVAudioFile(forWriting: url, settings: format.settings,
                                       commonFormat: format.commonFormat, interleaved: format.isInterleaved)
            }
            guard let file else { return }
            // Pad any gap (Zoom sends nothing while everyone is quiet) so time in the file matches the clock.
            var pts = time
            if !pts.isFinite || abs(pts - hostNow()) > 10 { pts = hostNow() }
            let expected = AVAudioFramePosition(max(0, pts - sessionStart) * format.sampleRate)
            let gap = expected - framesWritten
            if gap > AVAudioFramePosition(format.sampleRate * 0.05),
               let silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(gap)) {
                silence.frameLength = AVAudioFrameCount(gap) // buffers start zeroed
                try file.write(from: silence)
                framesWritten += gap
                onBuffer?(silence)
            }
            try file.write(from: buffer)
            framesWritten += AVAudioFramePosition(buffer.frameLength)
            onBuffer?(buffer)
            if let ch = buffer.floatChannelData?[0] {
                var loud: Float = 0
                for i in 0..<Int(buffer.frameLength) { loud = max(loud, abs(ch[i])) }
                peak = max(peak, loud)
                if !muted, loud > TrackWriter.soundLevel { soundLock.lock(); heard = hostNow(); soundLock.unlock() }
            }
        } catch {
            fputs("audio write error (\(url.lastPathComponent)): \(error)\n", stderr)
        }
    }

    var seconds: Double { Double(framesWritten) / 48_000 } // tracks are written at 48 kHz; still valid after close()

    func close() { file = nil }
}

/// Captures Zoom's audio (everyone else) and your microphone (you) as two separate files with ScreenCaptureKit.
final class Recorder: NSObject, SCStreamOutput, SCStreamDelegate {
    let sessionStart: Double
    let them: TrackWriter
    let me: TrackWriter
    private var stream: SCStream?
    private let queue = DispatchQueue(label: "muriflora.audio")
    private var voiceMic: VoiceMic?
    private var fileMic: FileMic?
    /// How the mic is being recorded, for the log.
    private(set) var micMode = ""

    /// segment > 1: a recording resumed after an interruption writes me.2.caf, them.2.caf, …
    init(dir: URL, segment: Int = 1) {
        sessionStart = hostNow()
        them = TrackWriter(url: dir.appendingPathComponent(Segments.file("them", segment)), sessionStart: sessionStart)
        me = TrackWriter(url: dir.appendingPathComponent(Segments.file("me", segment)), sessionStart: sessionStart)
    }

    /// allAudio: capture every app's sound (minus this one) instead of only Zoom's.
    /// rawMic: record the microphone as it is, without removing the call's sound from it.
    func start(allAudio: Bool, rawMic: Bool = false) async throws {
        // The mic, through macOS's voice processing (as in FaceTime): it removes what the speakers play, so
        // without headphones the call doesn't end up in your track too. If it can't start, the plain mic.
        func mic(_ processed: Bool) -> VoiceMic {
            VoiceMic(processed: processed) { [weak self] buffer, time in
                guard let self else { return }
                self.queue.async { self.me.write(buffer, at: time) }
            }
        }
        var why = ""
        // regression tests feed a speech file in place of the microphone (MURIFLORA_TEST_MIC)
        if let file = ProcessInfo.processInfo.environment["MURIFLORA_TEST_MIC"] {
            let f = FileMic(url: URL(fileURLWithPath: file)) { [weak self] buffer, time in
                guard let self else { return }
                self.queue.async { self.me.write(buffer, at: time) }
            }
            try f.start(); fileMic = f; micMode = "test audio from \(URL(fileURLWithPath: file).lastPathComponent)"
        }
        if !rawMic, fileMic == nil {
            let v = mic(true)
            do { try v.start(); voiceMic = v; micMode = "voice processing (the call's sound is removed)" }
            catch { why = " (voice processing didn't start: \(error.localizedDescription))" }
        }
        if voiceMic == nil, fileMic == nil {
            // plain mic through the same path; ScreenCaptureKit's own mic comes back empty while another
            // recorder has voice processing on, so that's only the last resort
            let v = mic(false)
            do { try v.start(); voiceMic = v; micMode = "plain" + (rawMic ? " (as asked)" : why) }
            catch { micMode = "plain, through screen capture" + why }
        }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let display = content.displays.first else { throw MurifloraError("No display found for ScreenCaptureKit.") }
        let filter: SCContentFilter
        if allAudio {
            filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
        } else {
            let zoom = content.applications.filter { $0.bundleIdentifier == ZoomReader.bundleID }
            if ProcessInfo.processInfo.environment["MURIFLORA_REGRESS"] != nil {
                // tests capture no app at all, so the Zoom track is silence (a real meeting going on in Zoom
                // must not end up in the tests' transcripts)
                filter = SCContentFilter(display: display, excludingApplications: content.applications, exceptingWindows: [])
            } else {
                guard !zoom.isEmpty else { throw MurifloraError("Zoom isn't running. Start your Zoom meeting first (or use --all-audio).") }
                filter = SCContentFilter(display: display, including: zoom, exceptingWindows: [])
            }
        }
        let cfg = SCStreamConfiguration()
        cfg.capturesAudio = true
        cfg.captureMicrophone = voiceMic == nil && fileMic == nil   // the last resort; never beside the test speech
        cfg.excludesCurrentProcessAudio = true
        cfg.sampleRate = 48_000
        cfg.channelCount = 1
        // We need no video: keep it as small and slow as allowed.
        cfg.width = 2
        cfg.height = 2
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        let s = SCStream(filter: filter, configuration: cfg, delegate: self)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try s.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        try s.addStreamOutput(self, type: .microphone, sampleHandlerQueue: queue)
        try await s.startCapture()
        stream = s
    }

    /// Only touched on `queue`.
    private var paused = false
    private var micLeftOut = false

    /// Pause or resume both tracks.
    func setPaused(_ p: Bool) {
        queue.async { [self] in paused = p; them.muted = p; me.muted = p || micLeftOut }
    }

    /// Leave the mic out (written as silence) while you're muted in Zoom; the call's track carries on.
    func setMicLeftOut(_ out: Bool) {
        queue.async { [self] in micLeftOut = out; me.muted = paused || out }
    }

    func stop() async {
        voiceMic?.stop()
        voiceMic = nil
        fileMic?.stop()
        fileMic = nil
        try? await stream?.stopCapture()
        stream = nil
        queue.sync {
            them.close()
            me.close()
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        switch type {
        case .audio: them.append(sb)
        case .microphone: me.append(sb)
        default: break
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        fputs("capture stopped: \(error.localizedDescription)\n", stderr)
    }
}

/// The microphone through macOS's voice processing: echo cancellation against everything the Mac plays (Zoom
/// included), noise suppression and level control. Measured on a call through speakers (2026-12-07): the other
/// side's speech fell from about −48 dB to below −90 dB in the mic, while speech over the top of it was kept.
final class VoiceMic {
    private let engine = AVAudioEngine()
    private let deliver: (AVAudioPCMBuffer, Double) -> Void
    private var observer: NSObjectProtocol?
    private let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false)!
    private var converter: AVAudioConverter?

    private let processed: Bool

    init(processed: Bool = true, deliver: @escaping (AVAudioPCMBuffer, Double) -> Void) { self.processed = processed; self.deliver = deliver }

    func start() throws {
        let input = engine.inputNode
        if processed {
            try input.setVoiceProcessingEnabled(true)
            // don't turn other apps (Zoom) down while we listen
            input.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
        }
        try tap()
        engine.prepare()
        try engine.start()
        // the input device changed (headphones plugged in, another mic picked): start again on the new one
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
            guard let self else { return }
            self.engine.inputNode.removeTap(onBus: 0)
            do { try self.tap(); self.engine.prepare(); try self.engine.start() }
            catch { fputs("mic restart failed: \(error.localizedDescription)\n", stderr) }
        }
    }

    /// Voice processing hands over several channels; the first is the processed voice (and the plain mic's first
    /// channel is the mic).
    private func tap() throws {
        let input = engine.inputNode
        let fmt = input.outputFormat(forBus: 0)
        guard fmt.channelCount > 0, fmt.sampleRate > 0 else { throw MurifloraError("No microphone input.") }
        let one = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: fmt.sampleRate, channels: 1, interleaved: false)!
        converter = fmt.sampleRate == 48_000 ? nil : AVAudioConverter(from: one, to: mono)
        input.installTap(onBus: 0, bufferSize: 4800, format: fmt) { [weak self] buf, when in
            guard let self, buf.frameLength > 0, let src = buf.floatChannelData?[0],
                  let first = AVAudioPCMBuffer(pcmFormat: one, frameCapacity: buf.frameLength) else { return }
            first.frameLength = buf.frameLength
            first.floatChannelData![0].update(from: src, count: Int(buf.frameLength))
            // when the buffer was heard, on the host clock the rest of the recording uses
            let time = when.isHostTimeValid ? AVAudioTime.seconds(forHostTime: when.hostTime) : hostNow() - Double(buf.frameLength) / fmt.sampleRate
            if let conv = self.converter {
                guard let out = AVAudioPCMBuffer(pcmFormat: self.mono, frameCapacity: AVAudioFrameCount(Double(buf.frameLength) * 48_000 / fmt.sampleRate) + 64) else { return }
                var given = false
                _ = conv.convert(to: out, error: nil) { _, st in
                    if given { st.pointee = .noDataNow; return nil }
                    given = true; st.pointee = .haveData; return first
                }
                if out.frameLength > 0 { self.deliver(out, time) }
            } else {
                self.deliver(first, time)
            }
        }
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }
}

/// For regression tests: plays a speech file into the mic track in real time, over and over with 3 s of silence
/// between, and silence once stopped, as if someone at the Mac kept reading it out.
final class FileMic {
    private let samples: [Float]
    private let deliver: (AVAudioPCMBuffer, Double) -> Void
    private let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "file-mic"))
    private let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false)!
    private var pos = 0

    init(url: URL, deliver: @escaping (AVAudioPCMBuffer, Double) -> Void) {
        self.deliver = deliver
        var s: [Float] = []
        if let f = try? AVAudioFile(forReading: url), let src = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)),
           (try? f.read(into: src)) != nil, let conv = AVAudioConverter(from: f.processingFormat, to: fmt),
           let out = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(Double(f.length) * 48_000 / f.processingFormat.sampleRate) + 4800) {
            var given = false
            _ = conv.convert(to: out, error: nil) { _, st in
                if given { st.pointee = .endOfStream; return nil }
                given = true; st.pointee = .haveData; return src
            }
            s = Array(UnsafeBufferPointer(start: out.floatChannelData![0], count: Int(out.frameLength)))
        }
        samples = s + [Float](repeating: 0, count: 3 * 48_000)
    }

    func start() throws {
        guard samples.count > 3 * 48_000 else { throw MurifloraError("Couldn't read the test audio file.") }
        let chunk = 4_800   // 0.1 s
        timer.schedule(deadline: .now() + 0.1, repeating: 0.1)
        timer.setEventHandler { [self] in
            let b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(chunk))!
            b.frameLength = AVAudioFrameCount(chunk)
            let d = b.floatChannelData![0]
            for i in 0..<chunk { d[i] = samples[(pos + i) % samples.count] }
            pos = (pos + chunk) % samples.count
            deliver(b, hostNow() - 0.1)
        }
        timer.resume()
    }

    func stop() { timer.cancel() }
}

struct MurifloraError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// A meeting recorded in pieces (the recorder was interrupted and resumed). segments.json lists each piece and
/// how many seconds after the meeting's start it began, so every piece's times line up on one clock.
struct Segments: Codable {
    struct Piece: Codable { var n: Int; var offset: Double }
    var pieces: [Piece] = [Piece(n: 1, offset: 0)]

    static func file(_ track: String, _ n: Int) -> String { n == 1 ? "\(track).caf" : "\(track).\(n).caf" }

    static func load(_ dir: URL) -> Segments {
        guard let d = try? Data(contentsOf: dir.appendingPathComponent("segments.json")),
              let s = try? JSONDecoder().decode(Segments.self, from: d) else { return Segments() }
        return s
    }
    func save(_ dir: URL) throws { try JSONEncoder().encode(self).write(to: dir.appendingPathComponent("segments.json")) }
}
