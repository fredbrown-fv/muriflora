import AVFoundation
import MurifloraKit
import Speech

/// Transcribes one audio track while it records, with Apple's SpeechAnalyzer. Times are seconds into the track,
/// which (because the writer pads gaps with silence) is seconds into the recording.
final class LiveTranscriber: @unchecked Sendable {
    let track: String
    private let module: SpeechTranscriber
    private let analyzer: SpeechAnalyzer
    private let input: AsyncStream<AnalyzerInput>
    private let cont: AsyncStream<AnalyzerInput>.Continuation
    private let target: AVAudioFormat
    private var converter: AVAudioConverter?
    private var results: Task<Void, Error>?
    private var fed = 0

    private init(track: String, module: SpeechTranscriber, target: AVAudioFormat) {
        self.track = track
        self.module = module
        self.target = target
        analyzer = SpeechAnalyzer(modules: [module])
        (input, cont) = AsyncStream<AnalyzerInput>.makeStream()
    }

    static func start(track: String, onWords: @escaping @Sendable ([Word]) -> Void) async throws -> LiveTranscriber {
        let module = Transcriber.makeModule()
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) else {
            throw MurifloraError("No audio format for the speech model.")
        }
        let live = LiveTranscriber(track: track, module: module, target: format)
        live.results = Task {
            for try await result in module.results {
                var words: [Word] = []
                for run in result.text.runs {
                    guard let range = run.audioTimeRange else { continue }
                    let text = String(result.text[run.range].characters)
                    guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
                    words.append(Word(text: text, start: range.start.seconds, end: range.end.seconds))
                }
                if !words.isEmpty { onWords(words) }
            }
        }
        try await live.analyzer.start(inputSequence: live.input)
        return live
    }

    /// Called on the audio queue with each buffer the track writer writes.
    func feed(_ buffer: AVAudioPCMBuffer) {
        if converter == nil || converter!.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: target)
        }
        guard let converter else { return }
        let ratio = target.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 1024
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
        var given = false
        var err: NSError?
        converter.convert(to: out, error: &err) { _, status in
            if given { status.pointee = .noDataNow; return nil }
            given = true
            status.pointee = .haveData
            return buffer
        }
        if err == nil, out.frameLength > 0 { fed += 1; cont.yield(AnalyzerInput(buffer: out)) }
    }

    /// Stops after transcribing everything fed so far.
    /// Returns false if the speech engine didn't finish in time (what it had already transcribed is kept).
    func finish(timeout: Double = 60) async -> Bool {
        cont.finish()
        // A track that never got audio (e.g. no microphone access): Apple's analyzer would wait forever.
        guard fed > 0 else {
            await analyzer.cancelAndFinishNow()
            results?.cancel()
            return true
        }
        let analyzer = self.analyzer, results = self.results
        return await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                try? await analyzer.finalizeAndFinishThroughEndOfInput()
                _ = try? await results?.value
                return true
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(timeout))
                return false
            }
            let done = await group.next() ?? false
            group.cancelAll()
            if !done { await analyzer.cancelAndFinishNow(); results?.cancel() }
            return done
        }
    }
}

/// Groups recognized words into speech lines with names, and writes them to the event log.
final class LiveLines: @unchecked Sendable {
    private let log: EventLog
    private let lock = NSLock()
    private var timeline: [TimelineEntry] = []
    var onLine: ((String) -> Void)?

    init(log: EventLog) { self.log = log }

    func addTimeline(_ e: TimelineEntry) { lock.lock(); timeline.append(e); lock.unlock() }

    private var themWords: [Word] = []
    private var pendingMe: [(arrived: Date, words: [Word])] = []

    /// Zoom-track words are written at once; mic words wait a few seconds, until Zoom's words for the same moment
    /// are in, so room echo can be dropped (see Merger.dropEcho).
    func words(_ words: [Word], track: String) {
        lock.lock()
        if track == "me" { pendingMe.append((Date(), words)); lock.unlock(); return }
        themWords.append(contentsOf: words)
        let merger = Merger(timeline: timeline)
        lock.unlock()
        emit(merger.merge(me: [], them: words), track: "them")
    }

    /// Writes mic words that have waited long enough (all of them when `all`).
    func flushMine(all: Bool = false) {
        lock.lock()
        let cutoff = Date().addingTimeInterval(-6)
        let ready = pendingMe.filter { all || $0.arrived < cutoff }
        pendingMe.removeFirst(ready.count)
        let them = themWords
        let merger = Merger(timeline: timeline)
        lock.unlock()
        for batch in ready {
            let kept = Merger.dropEcho(me: batch.words, them: them)
            emit(merger.merge(me: kept, them: []), track: "me")
        }
    }

    private func emit(_ lines: [Line], track: String) {
        for l in lines where !l.text.isEmpty {
            log.append(Entry(id: "s-\(track)-\(Int(l.start * 1000))", kind: .speech, t: l.start, end: l.end,
                             who: l.speaker, text: l.text))
            onLine?("\(l.speaker): \(l.text)")
        }
    }
}
