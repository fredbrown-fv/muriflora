import Accelerate
import AppKit
import AVFoundation
import CoreGraphics
import Foundation
import MurifloraKit

/// A flag shared between threads.
final class Atomic<T>: @unchecked Sendable {
    private var value: T
    private let lock = NSLock()
    init(_ v: T) { value = v }
    func get() -> T { lock.lock(); defer { lock.unlock() }; return value }
    func set(_ v: T) { lock.lock(); value = v; lock.unlock() }
}

let usage = """
Muriflora: local Zoom transcripts with real speaker names.

usage: muriflora-cli <command> [options]

  setup                     Guided first-run setup: walks you through each macOS permission
  check                     Show permissions, Zoom and speech-model status (changes nothing)
  probe [--raw]             Read Zoom's meeting window once (--raw dumps its accessibility tree)
  watch                     Print who Zoom shows as talking, live (Ctrl-C to stop)
  record [--out DIR] [--all-audio] [--raw-mic] [--install-model] [--no-summary]
                            Record mic + Zoom audio, transcribing live (events.jsonl), with Zoom's chat
                            and joins/leaves; on Ctrl-C write transcript.md, chat.md, then notes (summary.md)
  transcribe SESSION_DIR [--install-model] [--no-summary]
                            Re-run transcription, naming and notes on a saved session
  record --continue SESSION_DIR
                            Resume an interrupted recording into the same meeting
  finish SESSION_DIR        Write transcript.md and notes from a session's live log
  summarize SESSION_DIR [--ai NAME]
                            Re-write summary.md from a session's transcript (with your edits)
  cleanup SESSION_DIR [--list] [--undo] [--ai NAME]
                            Fix misheard words ("Ford" → "forward") with AI, then re-write transcript.md
                            (--list: show the fixes; --undo: drop them)
  ai                        Which AI assistants are on this Mac, and the AI clean-up setting

  With AI clean-up on (Settings → AI clean-up), each meeting's transcript is checked for misheard words and
  notes are written when it ends (skip with --no-summary or --no-cleanup). --ai claude|codex|gemini picks the
  assistant for one command. AI use (which, when, tokens) is kept in the meeting's ai.json.
  notice [--check]          Post the "this meeting is being transcribed" note in Zoom's chat now
                            (--check: only report whether the chat already has one)
  scenario OUT_DIR [--script FILE] [--echo 0.3] [--seed N]
                            Make a test meeting from a script with macOS voices (see tools/transcript-test)
  simulate DIR [--segment N] [--from S] [--seconds N] [--speed 4] [--out NAME]
                            Play a meeting's audio through live transcription, as during the call (DIR/NAME)
  score DIR [--sim NAME]    Echo duplicates, and against truth.json: word errors and wrong names
  echo DIR [--from S] [--seconds N] [--words]
                            How many words in a stretch of the mic track are the call coming through the speakers
  echo-probe [--seconds N] [--out DIR]
                            During a call: record the plain mic, the voice-processed mic and Zoom side by side

  The mic is recorded through macOS's voice processing, which removes the call's sound from it (no headphones
  needed). --raw-mic records it as it is.
  mcp                       Read-only MCP server (stdio) so Claude can list, search and read your meetings

Notes use the Claude Code CLI (`claude -p`) and your existing Claude sign-in.
Set MURIFLORA_CLAUDE_MODEL to pick a model (default: Claude Code's default).
"""

let args = Array(CommandLine.arguments.dropFirst())
func flag(_ name: String) -> Bool { args.contains(name) }
func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}

func fail(_ message: String) -> Never {
    fputs("error: \(message)\n", stderr)
    exit(1)
}

func describe(_ r: ZoomReading) -> String {
    let speaking = r.speaking.isEmpty ? "nobody marked" : r.speaking.joined(separator: ", ") + " (\(r.source ?? "?"))"
    return "talking: \(speaking)   |   in call: \(r.participants.joined(separator: ", "))   |   you: \(r.me ?? "?")"
}

// MARK: - commands

func check() async {
    let host = Setup.hostApp()?.name ?? "this app"
    print("Permissions belong to:              \(host)")
    print("Accessibility (read Zoom's names):  \(Setup.accessibility ? "on" : "OFF")")
    print("Screen & System Audio Recording:    \(Setup.screenRecording ? "on" : "OFF")")
    print("Microphone:                         \(Setup.microphone == .authorized ? "on" : "OFF")")
    let reader = ZoomReader()
    if reader.zoomApp == nil {
        print("Zoom:                               not running")
    } else {
        let meetings = reader.meetingWindows().count
        print("Zoom:                               running, \(meetings) meeting window(s)")
    }
    print("Speech model (en-US):               \(await Transcriber.modelStatus())")
    print("Your name:                          \(Identity.myName(in: reader.read()?.participants ?? []))")
    reader.restore()
    if !(Setup.accessibility && Setup.screenRecording && Setup.microphone == .authorized) {
        print("\nRun `muriflora-cli setup` to switch on what's missing.")
    }
}

func probe() {
    let reader = ZoomReader()
    guard ZoomReader.isTrusted(prompt: false) else { fail("Accessibility permission isn't on yet. Run `muriflora-cli setup`.") }
    guard reader.zoomApp != nil else { fail("Zoom isn't running.") }
    if flag("--raw") {
        let tree = reader.dump()
        print(tree.isEmpty ? "No meeting window. Zoom windows:\n  " + reader.allWindowTitles().joined(separator: "\n  ") : tree)
        return
    }
    // the first read asks Zoom for screen-reader detail; give it a moment before the reading that counts
    _ = reader.read()
    Thread.sleep(forTimeInterval: 1)
    let reading = reader.read()
    reader.restore()
    guard let reading else {
        fail("No Zoom meeting window found. Zoom windows:\n  " + reader.allWindowTitles().joined(separator: "\n  "))
    }
    print(describe(reading))
}

/// Polls Zoom twice a second; calls `onChange` whenever who's talking or who's in the call changes.
func startSpeakerPoll(sessionStart: Double, onEntry: @escaping (TimelineEntry, Bool) -> Void) -> Thread {
    let thread = Thread {
        let reader = ZoomReader()
        let checker = Setup.screenRecording ? BorderCheck() : nil
        if checker == nil { print("(Screen Recording is off: no green-border check, so Gallery view can't name speakers. Run `muriflora-cli setup`.)") }
        var last: ZoomReading?
        while !Thread.current.isCancelled {
            if var r = reader.read() {
                if !r.speaking.isEmpty { r.source = "zoom" }
                // Zoom's green edge around the talking tile beats everything else;
                // with no green edge, one big tile among small ones is the speaker.
                if let checker {
                    let done = DispatchSemaphore(value: 0)
                    nonisolated(unsafe) var border: BorderCheck.Result?
                    Task { border = try? await checker.check(); done.signal() }
                    done.wait()
                    if let b = border, let who = b.speaker {
                        if b.how == "green edge" { r.speaking = [who]; r.source = "green edge" }
                        else if r.speaking.isEmpty { r.speaking = [who]; r.source = b.how }
                    }
                }
                let entry = TimelineEntry(t: hostNow() - sessionStart, reading: r)
                onEntry(entry, r != last)
                last = r
            }
            Thread.sleep(forTimeInterval: 0.5)
        }
        reader.restore() // switch Zoom's screen-reader detail back off
    }
    thread.start()
    return thread
}

func waitForCtrlC() async {
    signal(SIGINT, SIG_IGN)
    await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
        let src = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        src.setEventHandler {
            src.cancel()
            cont.resume()
        }
        src.resume()
        signalSources.append(src)
    }
}
nonisolated(unsafe) var signalSources: [DispatchSourceSignal] = []

func watch() async {
    guard ZoomReader.isTrusted(prompt: false) else { fail("Accessibility permission isn't on yet. Run `muriflora-cli setup`.") }
    print("Watching Zoom… (Ctrl-C to stop)")
    let start = hostNow()
    let t = startSpeakerPoll(sessionStart: start) { entry, changed in
        if changed { print(String(format: "[%7.1fs] ", entry.t) + describe(entry.reading)) }
    }
    await waitForCtrlC()
    t.cancel()
    try? await Task.sleep(for: .milliseconds(700))
}

func record() async {
    guard ZoomReader.isTrusted(prompt: false) else { fail("Accessibility permission isn't on yet. Run `muriflora-cli setup`.") }
    guard Setup.screenRecording else { fail("Screen & System Audio Recording isn't on yet. Run `muriflora-cli setup`.") }
    do { try await Transcriber.ensureModel(install: flag("--install-model")) } catch { fail(error.localizedDescription) }
    let settings = Settings.load()

    let stamp = DateFormatter()
    stamp.dateFormat = "yyyy-MM-dd_HHmm"
    let base = option("--out").map { URL(fileURLWithPath: $0) } ?? Paths.root
    // --continue DIR: the recorder was interrupted mid-meeting; record the rest into the same meeting
    let resuming = option("--continue").map { URL(fileURLWithPath: $0) }
    let dir = resuming ?? base.appendingPathComponent(stamp.string(from: Date()))
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

    let log: EventLog
    do { log = try EventLog(url: dir.appendingPathComponent("events.jsonl")) } catch { fail("Couldn't write to \(dir.path)") }
    let chat = ZoomChat()
    if settings.openChatPanel { chat.openChatPanel() }
    var title = chat.meetingTitle()
    var segment = 1
    var offset = 0.0
    var chatTracker = ChatTracker()
    var presence = PresenceTracker()
    if let resuming {
        let before = Session(dir: resuming)
        var segs = Segments.load(resuming)
        segment = (segs.pieces.map(\.n).max() ?? 1) + 1
        offset = Date().timeIntervalSince(before.startDate)
        segs.pieces.append(.init(n: segment, offset: offset))
        try? segs.save(resuming)
        // don't report chat and people we already have as new
        chatTracker.seed(before.entries.filter { $0.kind == .chat }.map { ZoomChat.Message(sender: $0.who ?? "", text: $0.text ?? "", clock: $0.clock ?? "") })
        var here: [String] = []
        for e in before.entries where e.kind == .join || e.kind == .leave {
            if e.kind == .join { here.append(e.who ?? "") } else { here.removeAll { $0 == e.who } }
        }
        presence.seed(here, at: offset)
        log.append(Entry(id: "meta-resume-\(segment)", kind: .meta, t: offset, text: "resumed"))
    } else {
        log.append(Entry(id: "meta-start", kind: .meta, t: 0, title: title, start: Date()))
    }
    RecordingState.write(dir, segment: segment)

    // live transcription: both tracks are transcribed while they record
    let lines = LiveLines(log: log, liveURL: dir.appendingPathComponent("live.json"))
    lines.clearLive()
    lines.onLine = { print("» \($0)") }
    let recorder = Recorder(dir: dir, segment: segment)
    var live: [LiveTranscriber] = []
    do {
        let shift: ([Word]) -> [Word] = { $0.map { Word(text: $0.text, start: $0.start + offset, end: $0.end + offset) } }
        let me = try await LiveTranscriber.start(track: "me", onWords: { lines.words(shift($0), track: "me") },
                                                 onPartial: { lines.partial(shift($0), track: "me") })
        let them = try await LiveTranscriber.start(track: "them", onWords: { lines.words(shift($0), track: "them") },
                                                   onPartial: { lines.partial(shift($0), track: "them") },
                                                   onFinalized: { [offset] in lines.finalized(track: "them", through: $0 + offset) })
        recorder.me.onBuffer = { me.feed($0) }
        recorder.them.onBuffer = { [weak recorder] in
            them.feed($0)
            if let r = recorder { lines.fed(track: "them", through: r.them.seconds + offset) }
        }
        live = [me, them]
    } catch {
        print("(Live transcription unavailable: \(error.localizedDescription). The transcript will be written after the call.)")
    }
    let zoomMute = watchZoomMute(recorder)   // before the mic starts: if you're already muted, nothing gets in
    do { try await recorder.start(allAudio: flag("--all-audio"), rawMic: flag("--raw-mic")) } catch { fail("Couldn't start recording: \(error.localizedDescription)") }
    print("◇ mic: \(recorder.micMode)")

    let timelineURL = dir.appendingPathComponent("timeline.jsonl")
    // a resumed recording adds to the timeline: the earlier piece's speaker marks are still needed to re-transcribe it
    if resuming == nil || !FileManager.default.fileExists(atPath: timelineURL.path) {
        FileManager.default.createFile(atPath: timelineURL.path, contents: nil)
    }
    let timelineFile = try! FileHandle(forWritingTo: timelineURL)
    timelineFile.seekToEndOfFile()
    let encoder = JSONEncoder()
    print("● Recording to \(dir.path)")
    print("  Ctrl-C to stop and transcribe.\n")
    var tick = 0
    // pause / resume: the app sends SIGUSR1 / SIGUSR2. While paused the audio is written as silence (so times stay
    // right), nothing is transcribed, and chat isn't kept.
    let paused = Atomic(false)
    let now = { hostNow() - recorder.sessionStart + offset }
    func setPaused(_ p: Bool) {
        guard paused.get() != p else { return }
        paused.set(p)
        recorder.setPaused(p)   // words already heard still finish and stay on screen
        let t = now()
        log.append(Entry(id: "meta-\(p ? "pause" : "unpause")-\(Int(t * 1000))", kind: .meta, t: t, text: p ? "paused" : "unpaused"))
        RecordingState.write(dir, segment: segment, paused: p)
        print(p ? "⏸ Paused" : "▶ Resumed")
    }
    for (sig, p) in [(SIGUSR1, true), (SIGUSR2, false)] {
        signal(sig, SIG_IGN)
        let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
        src.setEventHandler { setPaused(p) }
        src.resume()
        signalSources.append(src)
    }
    // tell people in the meeting (once per meeting, not when resuming), a few seconds in, off the poll thread
    let noticeBusy = Atomic(false)
    if resuming == nil {
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
            noticeBusy.set(true)
            let result = chat.runNotice(Settings.load())
            noticeBusy.set(false)
            print(result.line)
        }
    }
    // your words become lines on their own clock, not the Zoom poll's: with no meeting window to read, the poll
    // never runs, and they'd stay "being said" forever
    let flushQueue = DispatchQueue(label: "flush-mine")
    let flusher = DispatchSource.makeTimerSource(queue: flushQueue)
    flusher.schedule(deadline: .now() + 0.5, repeating: 0.5)
    flusher.setEventHandler { lines.flushMine(); lines.writeLive() }
    flusher.resume()
    // times count from the meeting's start (a resumed recording starts `offset` seconds in)
    let poll = startSpeakerPoll(sessionStart: recorder.sessionStart - offset) { entry, changed in
        if let data = try? encoder.encode(entry) {
            timelineFile.write(data)
            timelineFile.write(Data("\n".utf8))
        }
        lines.addTimeline(entry)
        if changed { print(String(format: "[%7.1fs] ", entry.t) + describe(entry.reading)) }
        tick += 1
        if tick == 30, recorder.me.seconds == 0 {
            print("⚠ No microphone audio yet: your own words won't be in the transcript. Check that Muriflora is on in System Settings → Privacy & Security → Microphone, then stop and start again.")
        }
        if tick == 120, recorder.them.seconds == 0 {
            print("⚠ No Zoom audio yet. If others are talking, check Screen & System Audio Recording for Muriflora.")
        }
        // who joined or left
        for ev in presence.update(names: entry.reading.participants, count: tick % 4 == 0 ? chat.participantCount() : nil, at: entry.t) {
            log.append(Entry(id: "\(ev.kind)-\(Int(entry.t * 1000))-\(ev.who)", kind: ev.kind == "join" ? .join : .leave,
                             t: ev.initial ? 0 : entry.t, who: ev.who, text: ev.initial ? "in call at start" : nil))
            print("◦ \(ev.who) \(ev.kind == "join" ? (ev.initial ? "in call" : "joined") : "left")")
        }
        // chat, about once a second; messages already there when recording began go at the top
        if tick % 2 == 0, !noticeBusy.get(), let visible = chat.visibleMessages() {
            let fresh = chatTracker.newMessages(in: visible)
            let t = tick <= 2 && resuming == nil ? 0 : entry.t
            // while paused: seen (so not kept later either), not kept
            for (i, m) in fresh.enumerated() where !paused.get() {
                log.append(Entry(id: "c-\(Int(entry.t * 1000))-\(i)", kind: .chat, t: t, who: m.sender, text: m.text, clock: m.clock))
                print("💬 \(m.sender): \(m.text)")
            }
        }
        // meeting title, every ~10 s
        if tick % 20 == 1, let now = chat.meetingTitle(), now != title {
            title = now
            log.append(Entry(id: "meta-title-\(tick)", kind: .meta, t: entry.t, title: now))
        }
    }
    let autoStop = flag("--no-auto-stop") ? nil : watchForMeetingEnd()
    let silenceStop = watchForSilence(recorder)
    await waitForCtrlC()
    autoStop?.cancel()
    silenceStop.cancel()
    zoomMute.cancel()
    poll.cancel()
    flusher.cancel(); flushQueue.sync {}
    lines.clearLive()
    try? await Task.sleep(for: .milliseconds(700))
    await recorder.stop()
    try? timelineFile.close()
    print(String(format: "\n■ Stopped. Zoom audio %.0fs (peak %.2f), mic %.0fs (peak %.2f).",
                 recorder.them.seconds, recorder.them.peak, recorder.me.seconds, recorder.me.peak))
    if live.isEmpty {
        log.close()
        await transcribe(dir)
        RecordingState.clear(dir)
        return
    }
    print("Transcribing on-device…")
    var complete = true
    for l in live where !(await l.finish()) {
        complete = false
        print("⚠ The speech engine didn't finish the \(l.track == "me" ? "mic" : "Zoom") track in time; re-transcribing from the audio.")
    }
    lines.flushMine(all: true)
    log.close()
    if !complete { await transcribe(dir); RecordingState.clear(dir); return }
    finishSession(dir)
    RecordingState.clear(dir)
}

/// When Zoom's meeting window has been gone for ~15 s, stop as if Ctrl-C was pressed. Only once a meeting
/// window has been seen, so recording before joining (or with --all-audio) isn't cut short.
func watchForMeetingEnd() -> Thread {
    let t = Thread {
        let reader = ZoomReader()
        var seen = false, missing = 0
        while !Thread.current.isCancelled {
            if reader.meetingWindows().isEmpty {
                missing += 1
                if seen, missing >= 8 {
                    print("■ The Zoom meeting ended: finishing up.")
                    kill(getpid(), SIGINT)
                    return
                }
            } else { seen = true; missing = 0 }
            Thread.sleep(forTimeInterval: 2)
        }
    }
    t.start()
    return t
}

/// After Settings → "Stop after this long with no sound" (30 minutes unless changed) with nothing heard on either
/// track, paused time included, stop as if Ctrl-C was pressed: a recording left running isn't kept for hours.
/// The setting is read again each time, so changing it during a recording counts.
func watchForSilence(_ recorder: Recorder) -> Thread {
    let t = Thread {
        while !Thread.current.isCancelled {
            Thread.sleep(forTimeInterval: 5)
            // MURIFLORA_SILENCE_SECONDS: the regression tests' shorter limit
            let limit = ProcessInfo.processInfo.environment["MURIFLORA_SILENCE_SECONDS"].flatMap(Double.init)
                ?? Double(Settings.load().silenceStopMinutes) * 60
            guard limit > 0 else { continue }
            let quiet = hostNow() - max(recorder.me.lastSound, recorder.them.lastSound)
            if quiet >= limit {
                let mins = Int((quiet / 60).rounded())
                print(mins >= 1 ? "■ No sound for \(mins) minute\(mins == 1 ? "" : "s"): finishing up." : "■ No sound for \(Int(quiet)) seconds: finishing up.")
                kill(getpid(), SIGINT)
                return
            }
        }
    }
    t.start()
    return t
}

/// recording.json marks a meeting whose recorder is running (pid) or died before finishing (pid gone).
enum RecordingState {
    static func write(_ dir: URL, segment: Int, paused: Bool = false) {
        var info: [String: Any] = ["pid": Int(getpid()), "segment": segment, "started": ISO8601DateFormatter().string(from: Date())]
        if paused { info["paused"] = true }
        if let d = try? JSONSerialization.data(withJSONObject: info) { try? d.write(to: dir.appendingPathComponent("recording.json")) }
    }
    static func clear(_ dir: URL) { try? FileManager.default.removeItem(at: dir.appendingPathComponent("recording.json")) }
}

/// Writes transcript.md / chat.md from the event log (plus any edits). With AI clean-up on (Settings → AI
/// clean-up, or --ai NAME), first fixes misheard words, then writes notes from the cleaned transcript.
func finishSession(_ dir: URL) {
    let ai = aiChoice(asked: false)
    if let ai, !flag("--no-summary") && !flag("--no-cleanup") { cleanUp(dir, ai) }
    let session = Session(dir: dir)
    do { try session.writeExports() } catch { fail("Couldn't write the transcript: \(error.localizedDescription)") }
    let n = session.visible(.transcript).filter { $0.kind == .speech }.count
    print("✓ \(n) lines → \(dir.appendingPathComponent("transcript.md").path)")
    if flag("--no-summary") { return }
    if let ai { summarize(dir, ai) }
    else {
        print("AI clean-up is off, so there are no notes and misheard words stay as heard. To turn it on: Muriflora → Settings → AI clean-up.")
    }
}

/// The assistant to use: --ai NAME, else the one in Settings. When the command didn't ask for AI (the end of a
/// meeting), nil unless AI clean-up is switched on.
func aiChoice(asked: Bool) -> AIProvider? {
    if let name = option("--ai") {
        guard let p = AIProvider(rawValue: name.lowercased()) else {
            fail("Unknown assistant “\(name)”: use \(AIProvider.allCases.map(\.rawValue).joined(separator: ", ")).")
        }
        return p
    }
    let s = Settings.load()
    return asked || s.aiEnabled ? s.aiProvider : nil
}

/// Re-transcribes a saved session from its audio files, replacing the speech lines (chat and joins stay).
func transcribe(_ dir: URL) async {
    do {
        try await Transcriber.ensureModel(install: flag("--install-model"))
        let timeline = (try? String(contentsOf: dir.appendingPathComponent("timeline.jsonl"), encoding: .utf8))?
            .split(separator: "\n")
            .compactMap { try? JSONDecoder().decode(TimelineEntry.self, from: Data($0.utf8)) } ?? []
        print("Transcribing on-device…")
        let fm = FileManager.default
        var me: [Word] = [], them: [Word] = []
        for piece in Segments.load(dir).pieces {
            let shift: ([Word]) -> [Word] = { $0.map { Word(text: $0.text, start: $0.start + piece.offset, end: $0.end + piece.offset) } }
            let meURL = dir.appendingPathComponent(Segments.file("me", piece.n)), themURL = dir.appendingPathComponent(Segments.file("them", piece.n))
            if fm.fileExists(atPath: meURL.path) { me += shift(try await Transcriber.transcribe(meURL)) }
            if fm.fileExists(atPath: themURL.path) { them += shift(try await Transcriber.transcribe(themURL)) }
        }
        let merger = Merger(timeline: timeline)
        let mine = merger.merge(me: Merger.dropEcho(me: me, them: them), them: []), theirs = merger.merge(me: [], them: them)

        let eventsURL = dir.appendingPathComponent("events.jsonl")
        let kept = Session.readEvents(eventsURL).filter { $0.kind != .speech }
        guard !me.isEmpty || !them.isEmpty || kept.isEmpty else {
            print("No audio to transcribe: keeping the live transcript.")
            finishSession(dir)
            return
        }
        try? fm.removeItem(at: eventsURL)
        let log = try EventLog(url: eventsURL)
        kept.forEach(log.append)
        for (track, ls) in [("me", mine), ("them", theirs)] {
            for l in ls where !l.text.isEmpty {
                log.append(Entry(id: "s-\(track)-\(Int(l.start * 1000))", kind: .speech, t: l.start, end: l.end, who: l.speaker, text: l.text))
            }
        }
        log.close()
    } catch {
        fail("Transcription failed: \(error.localizedDescription)")
    }
    finishSession(dir)
}

/// The pass for misheard words (cleanup.json). A failure leaves the transcript as recorded.
func cleanUp(_ dir: URL, _ ai: AIProvider) {
    guard Session(dir: dir).hasSpeech else { return }
    print("Checking for misheard words with \(ai.name)…")
    do {
        let r = try Cleaner.clean(dir, provider: ai, settings: Settings.load())
        try? AIRun.record(AIRun(task: .cleanup, provider: ai, at: Date(), usage: r.usage, fixes: r.fixes), in: dir)
        let n = r.fixes
        print("✓ \(n == 0 ? "No misheard words found" : "Fixed \(n) misheard word\(n == 1 ? "" : "s")") (originals kept in cleanup.json)\(tokens(r.usage))")
    } catch {
        fputs("Clean-up skipped (the transcript is unchanged): \(error.localizedDescription)\n", stderr)
    }
}

func tokens(_ u: AIUsage) -> String { u.total.map { " · \($0.formatted()) tokens" } ?? "" }

func summarize(_ dir: URL, _ ai: AIProvider) {
    let session = Session(dir: dir)
    guard session.hasSpeech else {
        print("Transcript is empty: skipping the notes.")
        return
    }
    print("Writing notes with \(ai.name)…")
    do {
        let (notes, usage) = try Summarizer.summarize(transcript: session.markdown(.withChat), title: session.title, provider: ai, settings: Settings.load())
        let out = dir.appendingPathComponent("summary.md")
        try "# Notes: \(session.title)\n\n\(notes)\n".write(to: out, atomically: true, encoding: .utf8)
        try? AIRun.record(AIRun(task: .notes, provider: ai, at: Date(), usage: usage), in: dir)
        print("✓ Notes → \(out.path)\(tokens(usage))")
    } catch {
        fputs("Notes failed (the transcript is still saved): \(error.localizedDescription)\n", stderr)
    }
}

/// Checks the Zoom parsing and name matching with made-up data (no permissions, Zoom or speech model needed).
func selfTest() {
    var failures = 0
    func expect(_ ok: Bool, _ what: String) {
        print((ok ? "  ✓ " : "  ✗ ") + what)
        if !ok { failures += 1 }
    }
    let t1 = ZoomReader.parseTile("Ana Ruiz (Host), Computer audio unmuted, Video off, Active speaker")
    expect(t1?.name == "Ana Ruiz" && t1?.talking == true, "tile with host tag and active speaker")
    let t2 = ZoomReader.parseTile("Sam Rivera (Host, me), Computer audio muted, Video on")
    expect(t2?.name == "Sam Rivera" && t2?.isMe == true && t2?.talking == false, "my own tile")
    let t3 = ZoomReader.parseTile("Smith, Jo, Computer audio unmuted, Video on, Reaction: Raise hand")
    expect(t3?.name == "Smith, Jo", "name containing a comma, plus a reaction")
    expect(ZoomReader.parseTile("Gallery view") == nil, "non-tile ignored")
    let t4 = ZoomReader.parseTile("Lee Okafor, Computer audio unmuted, Video on, active speaker")
    expect(t4?.talking == true && t4?.muted == false, "lower-case active speaker mark (Zoom 7.1.9, per Nook)")
    let t5 = ZoomReader.parseTile("Lee Okafor, Computer audio unmuted")
    expect(t5?.name == "Lee Okafor" && t5?.muted == false, "Speaker view's big tile (no video field)")
    expect(ZoomReader.parseTile("Robin Hale, Computer audio muted, Video on")?.muted == true, "muted tile")
    expect(ZoomMute.parse("Unmute my audio") == true && ZoomMute.parse("Mute my audio") == false, "zoom mute: the toolbar's audio button (Zoom 7.2.5)")
    expect(ZoomMute.parse("Audio options") == nil && ZoomMute.parse("Mute") == false, "zoom mute: other buttons don't count")
    expect(ZoomReader.parseTalkingLabel("Talking: Dana Lee") == "Dana Lee", "floating window Talking: label")

    func reading(_ speaking: [String]) -> ZoomReading {
        ZoomReading(participants: ["Sam Rivera", "Ana Ruiz", "Dana Lee"], speaking: speaking, me: "Sam Rivera")
    }
    let merger = Merger(timeline: [
        TimelineEntry(t: 0, reading: reading([])),
        TimelineEntry(t: 1.5, reading: reading(["Ana Ruiz"])),
        TimelineEntry(t: 5.5, reading: reading(["Dana Lee"])),
    ])
    let them = [Word(text: "Hi", start: 1.0, end: 1.3), Word(text: " everyone", start: 1.3, end: 1.8),
                Word(text: " Thanks", start: 5.2, end: 5.6), Word(text: " Ana", start: 5.6, end: 6.0)]
    let me = [Word(text: "Morning", start: 3.0, end: 3.5)]
    let lines = merger.merge(me: me, them: them)
    expect(lines.map(\.speaker) == ["Ana Ruiz", "Sam Rivera", "Dana Lee"], "names follow Zoom's speaker mark: \(lines.map(\.speaker))")
    expect(lines.first?.text == "Hi everyone", "words joined into lines")
    let two = Merger(timeline: [TimelineEntry(t: 0, reading: ZoomReading(participants: ["Sam Rivera", "Ana Ruiz"], speaking: [], me: "Sam Rivera"))])
    expect(two.speaker(at: 10) == "Ana Ruiz", "two-person call: the other person, with no mark needed")
    let echo = Merger.dropEcho(me: [Word(text: " doesn't", start: 3.2, end: 3.5), Word(text: " Right", start: 9, end: 9.3)],
                               them: [Word(text: "doesn't", start: 3.0, end: 3.3)])
    expect(echo.map(\.text) == [" Right"], "room echo of Zoom's audio dropped from the mic track")
    func ws(_ text: String, _ at: Double) -> [Word] {
        text.split(separator: " ").enumerated().map { Word(text: " " + $1, start: at + Double($0) * 0.3, end: at + Double($0) * 0.3 + 0.25) }
    }
    let heardDifferently = Merger.dropEcho(me: ws("we just continuing with the", 10) + ws("Sounds good to me", 20),
                                           them: ws("we just continue where they", 9.9))
    expect(heardDifferently.map(\.text).joined() == " Sounds good to me", "echo heard a little differently dropped, your own words kept: \(heardDifferently.map(\.text).joined())")
    let talkingOver = Merger.dropEcho(me: ws("hold on that is not what I meant", 10), them: ws("so the plan for today", 10))
    expect(talkingOver.count == 8, "talking over someone keeps your words")
    let mid = Merger(timeline: [TimelineEntry(t: 0, reading: reading(["Ana Ruiz"])), TimelineEntry(t: 3.4, reading: reading(["Dana Lee"]))])
    let phrase = [Word(text: "Yes.", start: 1.0, end: 1.3), Word(text: " Because", start: 1.5, end: 1.8),
                  Word(text: " they", start: 1.8, end: 2.0), Word(text: " want", start: 2.0, end: 2.3),
                  Word(text: " their", start: 2.3, end: 2.6), Word(text: " customers", start: 2.6, end: 3.2)]
    expect(Set(mid.speakers(phrase).dropFirst()).count == 1, "a phrase isn't cut in two by a late speaker mark: \(mid.speakers(phrase))")
    var ct = ChatTracker()
    let m1 = ZoomChat.Message(sender: "Ana", text: "hi", clock: "3:14 PM"), m2 = ZoomChat.Message(sender: "Ana", text: "ok", clock: "3:15 PM")
    _ = ct.newMessages(in: [m1])
    expect(ct.newMessages(in: [m1, m2]) == [m2] && ct.newMessages(in: [m2]).isEmpty, "each chat message reported once")
    var pt = PresenceTracker()
    _ = pt.update(names: ["A", "B", "C"], count: 3, at: 0)
    let viewSwitch = pt.update(names: ["A"], count: 3, at: 30)
    let left = pt.update(names: ["A", "B"], count: 2, at: 60)
    expect(viewSwitch.isEmpty && left.map(\.who) == ["C"], "leave needs Zoom's count to drop: \(left.map(\.who))")
    // paragraphs: one speaker's results join until a pause, a long run, or someone else talks
    do {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mf-para-\(getpid())")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let log = try! EventLog(url: dir.appendingPathComponent("events.jsonl"))
        let lines = LiveLines(log: log, liveURL: dir.appendingPathComponent("live.json"))
    lines.clearLive()
        func say(_ text: String, _ start: Double, _ end: Double) {
            let ws = text.split(separator: " ").enumerated().map { i, w in
                let step = (end - start) / Double(text.split(separator: " ").count)
                return Word(text: (i == 0 ? "" : " ") + w, start: start + Double(i) * step, end: start + Double(i + 1) * step)
            }
            lines.words(ws, track: "them")
        }
        say("So the plan is", 0, 1.5); say("we ship on Friday.", 1.8, 3); say("Then we test.", 3.5, 5)   // one paragraph
        say("After a pause.", 9, 10)                                                                   // pause: new
        for i in 0..<12 { say("Point number \(i) is here.", 10.5 + Double(i) * 2.5, 12.5 + Double(i) * 2.5) } // long: splits
        log.close()
        let speech = Session(dir: dir).entries.filter { $0.kind == .speech }
        expect(speech.first?.text == "So the plan is we ship on Friday. Then we test.", "back-to-back results join: \(speech.first?.text ?? "-")")
        expect(speech.count >= 3 && speech.count <= 4, "pause and length break paragraphs: \(speech.map { Int($0.t) })")
        expect(speech.allSatisfy { ($0.end ?? $0.t) - $0.t < Paragraphs.hard + 3 }, "no paragraph runs far past the limit")
        try? FileManager.default.removeItem(at: dir)
    }
    do { // Codex / ChatGPT config: add, replace, keep everything else
        let cmd = "/Users/a b/Applications/Muriflora.app/Contents/MacOS/muriflora-cli"
        let other = "model = \"gpt-5\"\n\n[mcp_servers.other]\ncommand = \"x\"\n"
        let added = CodexConfig.merge(other, command: cmd)
        expect(added.hasPrefix(other) && CodexConfig.command(in: added) == cmd, "codex config: added, rest kept")
        let old = "[mcp_servers.muriflora]\ncommand = \"/old/cli\" # old copy\nargs = [\"mcp\"]\n\n[mcp_servers.muriflora.env]\nA = \"1\"\n\n[profiles.x]\nmodel = \"o3\"\n"
        expect(CodexConfig.command(in: old) == "/old/cli", "codex config: reads an old command")
        let fixed = CodexConfig.merge(old, command: cmd)
        expect(CodexConfig.command(in: fixed) == cmd && !fixed.contains("/old/cli") && !fixed.contains("muriflora.env")
               && fixed.contains("[profiles.x]") && fixed.components(separatedBy: "[mcp_servers.muriflora]").count == 2,
               "codex config: replaced once, other tables kept")
        expect(CodexConfig.command(in: "") == nil && CodexConfig.merge("", command: cmd).hasPrefix("[mcp_servers.muriflora]"), "codex config: new file")
        for (a, b) in [("0.10", "0.9"), ("0.7.0", "0.7.0-beta.3"), ("0.7.0-beta.10", "0.7.0-beta.2"), ("0.7.0-beta.1", "0.6.0"), ("0.7.0-rc.1", "0.7.0-beta.4")] {
            expect(Versions.newer(a, than: b) && !Versions.newer(b, than: a), "versions: \(a) is newer than \(b)")
        }
        expect(!Versions.newer("0.7.0", than: "0.7.0"), "versions: same isn't newer")
        expect(Cleaner.apply("Ford", "forward", to: "so we can move Ford with it") == "so we can move forward with it", "cleanup: a misheard word is fixed")
        expect(Cleaner.apply("Ford", "forward", to: "Fordham is fine") == nil, "cleanup: only whole words")
        expect(Cleaner.apply("we", "the whole sentence is now different", to: "we said") == nil, "cleanup: a long rewrite is refused")
        expect(Settings.parseTerms("Lead Docket — our intake CRM\nLOIS: the AI assistant\nCall Capture - saves calls\nlead docket\n\nZoom").map(\.term) == ["Lead Docket", "LOIS", "Call Capture", "Zoom"], "ai: words to know, one per line, no repeats")
        expect(Settings.parseTerms("LOIS: the AI assistant").first?.meaning == "the AI assistant", "ai: a term's meaning")
        let older = try? JSONDecoder.muriflora.decode(Settings.self, from: Data(#"{"audioDays": 3}"#.utf8))
        expect(older?.micOffWhenZoomMuted == true, "settings: mic left out while muted in Zoom, for settings saved before it existed")
        expect(older?.silenceStopMinutes == 30 && older?.audioDays == 3, "settings: stop after 30 minutes with no sound, for settings saved before it existed")
        expect(AI.parseCodex("{\"type\":\"item.completed\",\"item\":{\"type\":\"agent_message\",\"text\":\"[]\"}}\n{\"type\":\"turn.completed\",\"usage\":{\"input_tokens\":100,\"output_tokens\":5}}").usage.total == 105, "ai: Codex's answer and tokens")
        expect(AI.parseClaude("{\"result\":\"hi\",\"usage\":{\"input_tokens\":2,\"cache_creation_input_tokens\":10,\"output_tokens\":3}}").usage.total == 15, "ai: Claude's answer and tokens")
        expect(AI.parseGemini("{\"response\":\"hi\",\"stats\":{\"models\":{\"gemini-x\":{\"tokens\":{\"prompt\":7,\"candidates\":2}}}}}").usage.total == 9, "ai: Gemini's answer and tokens")
        var learnS = Settings(); learnS.learn(WordFix(from: "Ford", to: "forward")); learnS.learn(WordFix(from: "ford", to: "forward"))
        expect(learnS.learned.count == 1, "ai: a remembered fix isn't kept twice")
        expect((try? Cleaner.parse("```json\n[{\"line\": 2, \"from\": \"Ford\", \"to\": \"forward\"}]\n```"))?.first?.line == 2, "cleanup: reply in a code fence")
    }
    print(failures == 0 ? "all passed" : "\(failures) failed")
    exit(failures == 0 ? 0 : 1)
}

/// Test: every half second, which tile has Zoom's green edge (or is the one big tile).
func borderTest() async {
    guard Setup.accessibility else { fail("Accessibility isn't on. Run `muriflora-cli setup`.") }
    guard Setup.screenRecording else { fail("Screen & System Audio Recording isn't on. Run `muriflora-cli setup`.") }
    let seconds = Double(option("--seconds") ?? "40") ?? 40
    let checker = BorderCheck()
    let start = Date()
    var last = ""
    while Date().timeIntervalSince(start) < seconds {
        let t0 = Date()
        do {
            if let r = try await checker.check() {
                let scores = r.tiles.map { "\($0.tile.name) \(Int($0.green * 100))%" }.joined(separator: ", ")
                let line = "speaker: \(r.speaker ?? "-") (\(r.how))   [\(scores)]"
                let ms = Int(Date().timeIntervalSince(t0) * 1000)
                if line != last || flag("--all") { print(String(format: "[%5.1fs] ", Date().timeIntervalSince(start)) + line + "  (\(ms) ms)") }
                last = line
            } else { print("no meeting window/tiles") }
        } catch { print("capture failed: \(error.localizedDescription)") }
        try? await Task.sleep(for: .milliseconds(500))
    }
}

// MARK: - entry

// The MCP server for Claude reads files only: no window server, no permissions, nothing else on stdout.
if args.first == "mcp" { MCPServer.run(); exit(0) }

// window-server connection, needed for the green-border captures. The recorder runs from inside Muriflora.app, so
// without this macOS takes it for a second copy of the app: another Dock icon, bouncing because it never finishes
// launching.
NSApplication.shared.setActivationPolicy(.prohibited)
signal(SIGPIPE, SIG_IGN) // if the menu-bar app goes away, keep recording instead of dying on the closed pipe
setvbuf(stdout, nil, _IOLBF, 0) // line by line, so the menu-bar app sees each update as it happens

switch args.first {
case "setup": await Setup.run()
case "check": await check()
case "probe": probe()
case "mute": // debug: whether Zoom says you're muted, as the recorder sees it
    let m = ZoomMute()
    let v = m.isMuted()
    print(v.map { $0 ? "muted in Zoom" : "not muted in Zoom" } ?? "can't tell (no Zoom meeting, or an unknown toolbar)")
case "selftest": selfTest()
case "regress":  // recording end to end, before a release (tools/regress.sh)
    exit(Regress.run() ? 0 : 1)
case "chat": // debug: what the chat reader sees right now (reads only)
    let c = ZoomChat()
    print("title: \(c.meetingTitle() ?? "-")   participants: \(c.participantCount().map(String.init) ?? "-")")
    if let m = c.visibleMessages() { print("\(m.count) messages on screen; last 3:"); m.suffix(3).forEach { print("  [\($0.clock)] \($0.sender): \($0.text.prefix(60))") } }
    else { print("chat panel not open") }
case "chatpost": // debug: post TEXT in Zoom's chat (for testing; Zoom's chat must be open)
    print(ZoomChat().post(args.dropFirst().joined(separator: " ")) ? "posted" : "failed")
case "livetest": // debug: stream an audio file through live transcription in 100 ms chunks
    let file = try! AVAudioFile(forReading: URL(fileURLWithPath: args[1]))
    let seconds = Double(option("--seconds") ?? "60") ?? 60
    let t0 = Date()
    nonisolated(unsafe) var n = 0
    let live = try! await LiveTranscriber.start(track: "me", onWords: { ws in
        n += ws.count
        print(String(format: "+%.1fs wall: %.1f–%.1f ", Date().timeIntervalSince(t0), ws.first!.start, ws.last!.end) + ws.map(\.text).joined())
    }, onPartial: { ws in
        guard let f = ws.first else { return }
        print(String(format: "  ~ +%.1fs wall: from %.1f ", Date().timeIntervalSince(t0), f.start) + ws.map(\.text).joined())
    })
    let chunk = AVAudioFrameCount(file.processingFormat.sampleRate / 10)
    while Double(file.framePosition) / file.processingFormat.sampleRate < seconds {
        let b = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunk)!
        try? file.read(into: b, frameCount: chunk)
        if b.frameLength == 0 { break }
        live.feed(b)
        try? await Task.sleep(for: .milliseconds(flag("--realtime") ? 100 : 20))
    }
    await live.finish()
    print("words: \(n)")
case "words": // debug: word timings of an audio file, one per line [--from S --seconds N] [--plain]
    var url = URL(fileURLWithPath: args[1])
    let from = Double(option("--from") ?? "0") ?? 0
    if let n = option("--seconds").flatMap(Double.init) { url = try! Sim.clip(url, from: from, seconds: n) }
    let ws = (try? await Transcriber.transcribe(url)) ?? []
    if flag("--plain") { print(ws.map(\.text).joined()) }
    else { for w in ws { print(String(format: "%.2f\t%.2f\t", w.start + from, w.end + from) + w.text) } }
case "scenario":
    guard args.count > 1 else { fail("usage: muriflora-cli scenario OUT_DIR [--script FILE]") }
    let path = option("--script") ?? "tools/transcript-test/standup.txt"
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { fail("no script at \(path)") }
    do {
        try Sim.scenario(script: Script(text), dir: URL(fileURLWithPath: args[1]),
                         echo: Float(option("--echo") ?? "0.3") ?? 0.3, seed: UInt64(option("--seed") ?? "7") ?? 7)
    } catch { fail("\(error)") }
case "simulate":
    guard args.count > 1 else { fail("usage: muriflora-cli simulate DIR") }
    let dir = URL(fileURLWithPath: args[1])
    let out = dir.appendingPathComponent(option("--out") ?? "sim")
    do {
        try await Sim.simulate(dir: dir, out: out, segment: Int(option("--segment") ?? "1") ?? 1,
                               from: Double(option("--from") ?? "0") ?? 0, seconds: option("--seconds").flatMap(Double.init),
                               speed: Double(option("--speed") ?? "4") ?? 4)
    } catch { fail("\(error)") }
    Score.run(dir: dir, events: out.appendingPathComponent("events.jsonl"))
case "echo-probe":   // record the raw mic, the mic through Apple's voice processing, and Zoom, side by side
    let out = URL(fileURLWithPath: option("--out") ?? FileManager.default.temporaryDirectory.appendingPathComponent("mf-probe").path)
    try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    let secs = Double(option("--seconds") ?? "60") ?? 60
    let rec = Recorder(dir: out)
    try await rec.start(allAudio: false, rawMic: true)
    let engine = AVAudioEngine()
    let input = engine.inputNode
    try input.setVoiceProcessingEnabled(true)
    input.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
    let fmt = input.outputFormat(forBus: 0)
    let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: fmt.sampleRate, channels: 1, interleaved: false)!
    let vpFile = try AVAudioFile(forWriting: out.appendingPathComponent("vp.caf"), settings: mono.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
    let vpStart = hostNow() - rec.sessionStart
    input.installTap(onBus: 0, bufferSize: 4800, format: fmt) { buf, _ in
        // keep channel 0 (voice processing may hand over more than one)
        guard let m = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: buf.frameLength) else { return }
        m.frameLength = buf.frameLength
        m.floatChannelData![0].update(from: buf.floatChannelData![0], count: Int(buf.frameLength))
        try? vpFile.write(from: m)
    }
    try engine.start()
    print(String(format: "recording %.0f s: raw mic, voice-processed mic (%.0f Hz, %d ch, starts %.2f s in) and Zoom → %@", secs, fmt.sampleRate, fmt.channelCount, vpStart, out.path))
    try await Task.sleep(for: .seconds(secs))
    engine.stop(); input.removeTap(onBus: 0)
    await rec.stop()
    try? "{\"vpStart\": \(vpStart)}".write(to: out.appendingPathComponent("probe.json"), atomically: true, encoding: .utf8)
    print("done")
case "echo":   // how much of the call got into a meeting's mic track
    guard args.count > 1 else { fail("usage: muriflora-cli echo DIR [--from S] [--seconds N] [--words] [--mic FILE --mic-start S]") }
    let d = URL(fileURLWithPath: args[1])
    let from = Double(option("--from") ?? "0") ?? 0, secs = Double(option("--seconds") ?? "120") ?? 120
    // a meeting recorded in pieces (me.caf, me.2.caf…): the piece that holds `from`
    let piece = Segments.load(d).pieces.last { $0.offset <= from } ?? Segments.load(d).pieces[0]
    // --mic FILE --mic-start S: compare another mic recording (e.g. the probe's vp.caf, which started S s in)
    var mic = try Echo.read(option("--mic").map { d.appendingPathComponent($0) } ?? d.appendingPathComponent(Segments.file("me", piece.n)),
                            from: max(0, from - piece.offset - (Double(option("--mic-start") ?? "0") ?? 0)), seconds: secs)
    if let ms = Double(option("--mic-start") ?? ""), from < ms { mic = [Float](repeating: 0, count: Int((ms - from) * Echo.rate)) + mic }
    let ref = try Echo.read(d.appendingPathComponent(Segments.file("them", piece.n)), from: from - piece.offset, seconds: secs)
    guard mic.count > 16_000, ref.count > 16_000 else { fail("No audio there: the meeting's pieces are \(Segments.load(d).pieces.map { "\(Int($0.offset)) s" })") }
    let tag = "\(getpid())", tmp = FileManager.default.temporaryDirectory
    let rawURL = tmp.appendingPathComponent("mf-echo-mic-\(tag).caf"), themURL = tmp.appendingPathComponent("mf-echo-them-\(tag).caf")
    try Echo.write(mic, to: rawURL); try Echo.write(ref, to: themURL)
    defer { try? FileManager.default.removeItem(at: rawURL); try? FileManager.default.removeItem(at: themURL) }
    fputs("transcribing Zoom's audio…\n", stderr)
    let them = try await Transcriber.transcribe(themURL)
    for (name, url) in [("mic", rawURL)] {
        fputs("transcribing \(name)…\n", stderr)
        let words = try await Transcriber.transcribe(url)
        let mask = Merger.echoMask(me: words, them: them)
        let echo = mask.filter { $0 }.count
        print("\(name): \(words.count) words, \(echo) of them echo of the call")
        if flag("--words") {
            print("   " + zip(words, mask).map { $1 ? "[\($0.text)]" : $0.text }.joined(separator: " "))
        }
    }
case "score":
    guard args.count > 1 else { fail("usage: muriflora-cli score DIR [--sim NAME]") }
    let dir = URL(fileURLWithPath: args[1])
    Score.run(dir: dir, events: option("--sim").map { dir.appendingPathComponent($0).appendingPathComponent("events.jsonl") }
              ?? dir.appendingPathComponent("events.jsonl"))
case "border": await borderTest()
case "watch": await watch()
case "record": await record()
case "notice": // post the note in Zoom's chat now (--check: only say what the settings would do, without posting)
    let chat = ZoomChat()
    var s = Settings.load()
    if CommandLine.arguments.contains("--check") {
        chat.openChatPanel()
        let recent = chat.recentMessages(limit: s.noticeLookback)
        let earlier = recent.last(where: ZoomChat.isNotice)
        print("read \(recent.count) messages; " + (earlier.map { "note already there, from \($0.sender)" } ?? "no note yet"))
    } else {
        s.noticeMode = .always
        print(chat.runNotice(s).line)
    }
case "transcribe":
    guard args.count > 1 else { fail("usage: muriflora-cli transcribe SESSION_DIR") }
    await transcribe(URL(fileURLWithPath: args[1]))
case "finish": // write transcript and notes from the live log (e.g. after the recorder died)
    guard args.count > 1 else { fail("usage: muriflora-cli finish SESSION_DIR") }
    let d = URL(fileURLWithPath: args[1]); finishSession(d); RecordingState.clear(d)
case "ai":
    let s = Settings.load(), found = AIProvider.available()
    print("AI clean-up: \(s.aiEnabled ? "on, with \(s.aiProvider.name)" : "off")")
    for p in AIProvider.allCases {
        print("  \(found[p] != nil ? "✓" : "✗") \(p.name.padding(toLength: 16, withPad: " ", startingAt: 0)) \(found[p] ?? p.installHint)")
    }
    print("  \(s.vocabulary.count) terms, \(s.learned.count) remembered corrections")
case "cleanup":
    guard args.count > 1 else { fail("usage: muriflora-cli cleanup SESSION_DIR [--list] [--undo]") }
    let d = URL(fileURLWithPath: args[1])
    if flag("--undo") {
        try? FileManager.default.removeItem(at: Session(dir: d).cleanupURL)
        print("✓ Fixes removed: the transcript shows what was heard")
    } else if !flag("--list") {
        cleanUp(d, aiChoice(asked: true)!)
    }
    let s = Session(dir: d)
    for e in s.entries where e.kind == .speech {
        guard let c = s.fixes(e) else { continue }
        print("  \(Session.stamp(e.t))  " + c.fixes.map { "\($0.from) → \($0.to)" }.joined(separator: ", "))
        if flag("--list") { print("      heard: \(c.heard)\n      now:   \(c.text)") }
    }
    do { try s.writeExports() } catch { fail("Couldn't write the transcript: \(error.localizedDescription)") }
case "summarize":
    guard args.count > 1 else { fail("usage: muriflora-cli summarize SESSION_DIR") }
    summarize(URL(fileURLWithPath: args[1]), aiChoice(asked: true)!)
default: print(usage)
}
