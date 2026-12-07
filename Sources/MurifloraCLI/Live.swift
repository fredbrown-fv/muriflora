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

    /// onWords gets finished words; onPartial the words still being spoken (empty when they've been finished);
    /// onFinalized how far into the track (seconds) every result is final.
    static func start(track: String, onWords: @escaping @Sendable ([Word]) -> Void,
                      onPartial: @escaping @Sendable ([Word]) -> Void = { _ in },
                      onFinalized: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> LiveTranscriber {
        let module = Transcriber.makeModule(live: true)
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
                let done = result.resultsFinalizationTime.seconds
                if done.isFinite { onFinalized(done) }
                if result.isFinal {
                    onPartial([])
                    if !words.isEmpty { onWords(words) }
                } else if words.isEmpty {
                    // a guess without word times yet: the whole result's span
                    let text = String(result.text.characters).trimmingCharacters(in: .whitespaces)
                    onPartial(text.isEmpty ? [] : [Word(text: text, start: result.range.start.seconds, end: result.range.end.seconds)])
                } else { onPartial(words) }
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

    /// live.json beside the log: the words still being spoken, for the app to show before they're final.
    private let liveURL: URL?
    private var partials: [String: (words: [Word], at: Date)] = [:]
    private var lastLiveWrite = Date.distantPast
    private var liveWritten = false

    /// The clock mic words wait by. The simulator (`muriflora-cli simulate`) runs it on audio time.
    let clock: () -> Date

    init(log: EventLog, liveURL: URL? = nil, clock: @escaping () -> Date = Date.init) {
        self.log = log; self.liveURL = liveURL; self.clock = clock
    }

    /// The words a track is still hearing (empty once they're final).
    func partial(_ words: [Word], track: String) {
        lock.lock()
        // silence can come back as a lone "." that never settles: only words count
        let real = words.contains { $0.text.contains { $0.isLetter || $0.isNumber } }
        partials[track] = real ? (words, clock()) : nil
        let due = clock().timeIntervalSince(lastLiveWrite) > 0.2
        lock.unlock()
        if due { writeLive() }
    }

    /// Writes live.json: one line per track with what's being said now. Your mic shows words still waiting for the
    /// echo check too, but not while Zoom's track is hearing someone (then it's likely their echo).
    func writeLive() {
        guard let liveURL else { return }
        lock.lock()
        lastLiveWrite = clock()
        // a guess the engine stopped updating without finishing it is stale
        partials = partials.filter { clock().timeIntervalSince($0.value.at) < 8 }
        let merger = Merger(timeline: timeline)
        var out: [[String: Any]] = []
        func join(_ w: [Word]) -> String { w.map(\.text).joined().trimmingCharacters(in: .whitespaces) }
        if let p = partials["them"], let first = p.words.first {
            out.append(["track": "them", "who": merger.speaker(at: first.start), "t": first.start, "text": join(p.words)])
        }
        let zoomBusy = partials["them"].map { clock().timeIntervalSince($0.at) < 1.5 } ?? false
        if !zoomBusy {
            let waiting = Merger.dropEcho(me: pendingMe.flatMap(\.words), them: themWords)
            let hearing = partials["me"]?.words ?? []
            if let first = (waiting + hearing).first {
                let text = [join(waiting), join(hearing)].filter { !$0.isEmpty }.joined(separator: " ")
                out.append(["track": "me", "who": merger.myName, "t": first.start, "text": text])
            }
        }
        let wrote = liveWritten
        liveWritten = !out.isEmpty
        lock.unlock()
        guard !out.isEmpty || wrote else { return }
        if let d = try? JSONSerialization.data(withJSONObject: ["lines": out]) { try? d.write(to: liveURL, options: .atomic) }
    }

    /// Nothing is being said (paused or stopped): clears live.json.
    func clearLive() {
        lock.lock(); partials = [:]; liveWritten = false; lock.unlock()
        if let liveURL { try? FileManager.default.removeItem(at: liveURL) }
    }

    func addTimeline(_ e: TimelineEntry) { lock.lock(); timeline.append(e); lock.unlock() }

    private var themWords: [Word] = []
    private var pendingMe: [(arrived: Date, words: [Word])] = []
    /// Mic words already written (the last few seconds' worth), for the next echo check. Only flushMine touches it.
    private var recentMe: [Word] = []
    /// How far (seconds of meeting time) Zoom's recognizer has finished everything, and how far its audio has been
    /// fed to it, and when it was last fed.
    private var themFinal = -Double.infinity, themFed = -Double.infinity
    private var themFedAt = Date.distantPast

    func finalized(track: String, through t: Double) {
        guard track == "them" else { return }
        lock.lock(); themFinal = max(themFinal, t); lock.unlock()
    }

    func fed(track: String, through t: Double) {
        guard track == "them" else { return }
        lock.lock(); themFed = max(themFed, t); themFedAt = clock(); lock.unlock()
    }

    /// Zoom-track words are written at once; mic words wait until Zoom's recognizer has finished the same moment,
    /// so room echo can be dropped (see Merger.dropEcho). A fixed wait wasn't enough: Zoom's engine can take 10 s
    /// or more to finish a long sentence, and an echo let through before then showed up under your name too.
    func words(_ words: [Word], track: String) {
        lock.lock()
        if track == "me" { pendingMe.append((clock(), words)); lock.unlock(); return }
        themWords.append(contentsOf: words)
        let merger = Merger(timeline: timeline)
        lock.unlock()
        emit(merger.merge(me: [], them: words), track: "them")
    }

    /// Whether Zoom's words for the moment mic words end at `end` are all in. Call with the lock held.
    private func zoomCaughtUp(to end: Double, arrived: Date) -> Bool {
        let now = clock()
        let waited = now.timeIntervalSince(arrived)
        if waited > 30 { return true }                 // never hold your words longer than this
        if themFinal >= end + 0.3 { return true }      // Zoom's recognizer has finished past them
        // Zoom's recognizer is still on something that began before these words ended: its words aren't in yet
        if let p = partials["them"], now.timeIntervalSince(p.at) < 8, let s = p.words.first?.start, s < end + 0.5 { return false }
        // nothing pending on Zoom's side: it was quiet then (it sends no audio while no one talks)
        let zoomQuiet = now.timeIntervalSince(themFedAt) > 2
        return waited > 1.5 && (zoomQuiet || themFed >= end + 4)
    }

    /// Writes mic words whose echo check can be made (all of them when `all`), in order.
    func flushMine(all: Bool = false) {
        lock.lock()
        let count = all ? pendingMe.count
            : (pendingMe.firstIndex { !zoomCaughtUp(to: $0.words.last?.end ?? 0, arrived: $0.arrived) } ?? pendingMe.count)
        let ready = Array(pendingMe.prefix(count))
        pendingMe.removeFirst(count)
        let them = themWords
        let merger = Merger(timeline: timeline)
        lock.unlock()
        for batch in ready {
            // judged with the mic's words just before: an echo burst can span two of the engine's results
            let before = recentMe.filter { $0.end > (batch.words.first?.start ?? 0) - 5 }
            let mask = Merger.echoMask(me: before + batch.words, them: them).suffix(batch.words.count)
            let kept = zip(batch.words, mask).filter { !$0.1 }.map(\.0)
            recentMe = before + batch.words
            emit(merger.merge(me: kept, them: []), track: "me")
        }
    }

    /// Each person's paragraph still being written. A new line from them carries it on (rewritten under the same id,
    /// so the log keeps the latest) until Paragraphs says to break, or someone else talks.
    private var openIDs: [String: String] = [:]
    private var openLines: [String: Line] = [:]

    private func emit(_ lines: [Line], track: String) {
        for l in lines where !l.text.isEmpty {
            lock.lock()
            // someone else talking closes their open paragraph, unless this line is from before it began
            for (who, o) in openLines where who != l.speaker && l.end > o.start { openLines[who] = nil; openIDs[who] = nil }
            var para = l, id = "s-\(track)-\(Int(l.start * 1000))"
            if let o = openLines[l.speaker], let oid = openIDs[l.speaker],
               Paragraphs.continues(text: o.text, from: o.start, to: o.end, start: l.start, end: l.end) {
                para = Line(speaker: l.speaker, start: o.start, text: o.text + " " + l.text, end: max(o.end, l.end))
                id = oid
            }
            openLines[l.speaker] = para; openIDs[l.speaker] = id
            lock.unlock()
            log.append(Entry(id: id, kind: .speech, t: para.start, end: para.end, who: para.speaker, text: para.text))
            onLine?("\(l.speaker): \(l.text)")
        }
    }
}
