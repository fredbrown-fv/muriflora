import AVFoundation
import Foundation
import MurifloraKit

/// `muriflora-cli regress`: recording end to end, run before every release (tools/regress.sh).
///
/// Runs the real `record` command, as the app does, in a throwaway folder (MURIFLORA_ROOT) with settings that never
/// touch Zoom's chat. Your words come from a speech file (MURIFLORA_TEST_MIC) instead of the microphone, so the
/// tests are quiet and give the same words every time; one last test uses the real mic.
enum Regress {
    nonisolated(unsafe) static var failures: [String] = []

    static func check(_ ok: Bool, _ name: String, _ detail: @autoclosure () -> String = "") {
        print((ok ? "  ✓ " : "  ✗ ") + name + (ok || detail().isEmpty ? "" : "  — " + detail()))
        if !ok { failures.append(name) }
    }

    /// A throwaway Muriflora folder: no chat note, no chat panel, no AI.
    static func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("muriflora-regress-\(getpid())-\(Int(Date().timeIntervalSince1970))")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var s = Settings()
        s.noticeMode = .off
        s.openChatPanel = false
        s.aiEnabled = false
        let enc = JSONEncoder(); enc.outputFormatting = .prettyPrinted
        try enc.encode(s).write(to: root.appendingPathComponent("settings.json"))
        return root
    }

    /// The speech the test "mic" reads out, made with macOS's own voice.
    static func makeSpeech(in dir: URL) throws -> URL {
        let url = dir.appendingPathComponent("speech.aiff")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        p.arguments = ["-r", "170", "-o", url.path,
                       "Good morning everyone. Today we will review the release plan for the new phone features. "
                       + "The intake team finished testing yesterday and the results look good. "
                       + "Next we need to confirm the launch date with the support team. "
                       + "Please send any open questions before Friday."]
        try p.run(); p.waitUntilExit()
        guard p.terminationStatus == 0, FileManager.default.fileExists(atPath: url.path) else { throw MurifloraError("`say` couldn't make the test speech") }
        return url
    }

    /// A `record` child process and what it has printed.
    final class Recording {
        let process = Process()
        private let lock = NSLock()
        private var text = ""
        var output: String { lock.lock(); defer { lock.unlock() }; return text }

        /// zoomMuted: "from-to" seconds into the recording when Zoom says you're muted.
        /// out: where the meeting folder goes (default root). Folders are named by the minute, so a recording
        /// started in the same minute as another needs its own; settings always come from root.
        init(root: URL, mic: URL?, silenceStop: Double = 25, zoomMuted: String? = nil, out: URL? = nil) throws {
            process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
            let out = out ?? root
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            process.arguments = ["record", "--out", out.path, "--install-model"]
            var env = ProcessInfo.processInfo.environment
            env["MURIFLORA_ROOT"] = root.path
            env["MURIFLORA_REGRESS"] = "1"
            env["MURIFLORA_TEST_MIC"] = mic?.path
            env["MURIFLORA_SILENCE_SECONDS"] = String(silenceStop)   // short, so the silence stop can be tested
            env["MURIFLORA_TEST_ZOOM_MUTED"] = zoomMuted
            process.environment = env
            let pipe = Pipe()
            process.standardOutput = pipe; process.standardError = pipe
            pipe.fileHandleForReading.readabilityHandler = { [weak self] h in
                let d = h.availableData
                guard let self, !d.isEmpty else { return }
                self.lock.lock(); self.text += String(decoding: d, as: UTF8.self); self.lock.unlock()
            }
            try process.run()
        }

        /// The meeting folder, once the recorder has said where it is.
        var dir: URL? {
            guard let line = output.split(separator: "\n").first(where: { $0.hasPrefix("● Recording to ") }) else { return nil }
            return URL(fileURLWithPath: String(line.dropFirst("● Recording to ".count)))
        }

        func signal(_ sig: Int32) { kill(process.processIdentifier, sig) }

        /// Stops the recorder if it is still going (a failed test must not leave one running).
        func end() {
            guard process.isRunning else { return }
            signal(SIGINT)
            if !wait(until: { !self.process.isRunning }, timeout: 60) { process.terminate() }
        }
    }

    @discardableResult
    static func wait(until ok: () -> Bool, timeout: Double) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if ok() { return true }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return ok()
    }

    static func speech(_ dir: URL) -> [Entry] {
        Session(dir: dir).entries.filter { $0.kind == .speech && !($0.text ?? "").isEmpty }
    }
    static func live(_ dir: URL) -> [[String: Any]] {
        guard let d = try? Data(contentsOf: dir.appendingPathComponent("live.json")),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [] }
        return o["lines"] as? [[String: Any]] ?? []
    }
    static func seconds(_ url: URL) -> Double {
        guard let f = try? AVAudioFile(forReading: url) else { return 0 }
        return Double(f.length) / f.processingFormat.sampleRate
    }
    static func peak(_ url: URL, from: Double, to: Double) -> Float {
        guard to > from, let f = try? AVAudioFile(forReading: url) else { return -1 }
        let sr = f.processingFormat.sampleRate
        f.framePosition = AVAudioFramePosition(from * sr)
        let n = AVAudioFrameCount((to - from) * sr)
        guard let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: n), (try? f.read(into: b, frameCount: n)) != nil,
              let d = b.floatChannelData?[0] else { return -1 }
        var m: Float = 0
        for i in 0..<Int(b.frameLength) { m = max(m, abs(d[i])) }
        return m
    }
    /// How macOS lists a process: "Foreground" has a Dock icon, "BackgroundOnly" doesn't.
    static func appType(_ pid: Int32) -> String? {
        let p = Process(); let pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/lsappinfo")
        p.arguments = ["list"]
        p.standardOutput = pipe
        guard (try? p.run()) != nil else { return nil }
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        guard let line = out.split(separator: "\n").first(where: { $0.contains("pid = \(pid) ") }),
              let r = line.range(of: "type=\"") else { return nil }
        return line[r.upperBound...].split(separator: "\"").first.map(String.init)
    }

    /// Recording time now, from the recorder's own start.
    static func elapsed(_ dir: URL) -> Double { seconds(dir.appendingPathComponent("me.caf")) }

    static func run() -> Bool {
        print("Recording (test speech in place of the mic, no Zoom chat):")
        let root: URL, mic: URL
        do { root = try makeRoot(); mic = try makeSpeech(in: root) }
        catch { check(false, "set up a test folder and test speech", error.localizedDescription); return false }
        defer { try? FileManager.default.removeItem(at: root) }
        guard let rec = try? Recording(root: root, mic: mic) else { check(false, "start the recorder"); return false }
        defer { rec.end() }

        // 1–3 starting
        check(wait(until: { rec.dir != nil }, timeout: 30), "record: starts and says where it's recording", rec.output.suffix(300).description)
        guard let dir = rec.dir else { return false }
        check(wait(until: { rec.output.contains("◇ mic: test audio") }, timeout: 5), "record: mic comes from the test speech")
        check(FileManager.default.fileExists(atPath: dir.appendingPathComponent("recording.json").path), "record: marks the meeting as being recorded")
        check(appType(rec.process.processIdentifier) == "BackgroundOnly", "record: no Dock icon of its own (it isn't a second Muriflora app)",
              appType(rec.process.processIdentifier) ?? "not known to macOS")

        // 4–5 words become lines while recording, with no Zoom meeting to read speakers from
        check(wait(until: { !speech(dir).isEmpty }, timeout: 40), "live: your words become lines without a Zoom meeting")
        let who = speech(dir).first?.who ?? ""
        check(!who.isEmpty && who != "Unknown speaker", "live: your lines carry your name", "got “\(who)”")

        // 6–9 pause, at a moment words are being said
        wait(until: { !live(dir).isEmpty }, timeout: 15)
        let linesBefore = speech(dir).count
        let saying = live(dir).compactMap { $0["text"] as? String }.joined(separator: " ")
        rec.signal(SIGUSR1)
        let pausedAt = elapsed(dir)
        check(wait(until: { rec.output.contains("⏸ Paused") }, timeout: 5), "pause: the recorder confirms")
        check(Session(dir: dir).entries.contains { $0.kind == .meta && $0.text == "paused" }, "pause: marked in the transcript")
        // what was being said stays: still on screen, or finished into a line
        Thread.sleep(forTimeInterval: 0.6)
        let kept = !live(dir).isEmpty || speech(dir).count > linesBefore
        check(saying.isEmpty || kept, "pause: words being said stay on screen")
        Thread.sleep(forTimeInterval: 9)
        let lateLines = speech(dir).filter { $0.t > pausedAt + 3 }
        check(lateLines.isEmpty, "pause: nothing said while paused is transcribed", lateLines.first?.text ?? "")
        let state = (try? Data(contentsOf: dir.appendingPathComponent("recording.json"))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        check(state?["paused"] as? Bool == true, "pause: remembered if the app restarts")

        // 10–11 resume
        let linesAtResume = speech(dir).count
        rec.signal(SIGUSR2)
        let resumedAt = elapsed(dir)
        check(wait(until: { rec.output.contains("▶ Resumed") }, timeout: 5), "resume: the recorder confirms")
        check(wait(until: { speech(dir).count > linesAtResume && speech(dir).contains { $0.t > resumedAt - 1 } }, timeout: 40),
              "resume: words are transcribed again")

        // 12–16 stop
        check(!rec.output.contains("■ No sound for"), "silence: doesn't stop while there's sound (pauses under the limit)")
        rec.signal(SIGINT)
        let stopped = wait(until: { !rec.process.isRunning }, timeout: 120)
        check(stopped && rec.process.terminationStatus == 0, "stop: finishes within 2 minutes", stopped ? "exit \(rec.process.terminationStatus)" : "still running")
        let transcript = (try? String(contentsOf: dir.appendingPathComponent("transcript.md"), encoding: .utf8)) ?? ""
        // the pause cuts into the script, so look for a real transcript with some of its words, not all of them
        let heard = ["morning", "review", "release", "plan", "phone", "intake", "testing", "launch", "support", "questions", "friday"]
            .filter { transcript.lowercased().contains($0) }
        let words = transcript.split { $0.isWhitespace }.count
        check(heard.count >= 2 && words >= 25, "stop: transcript written with the words said", "\(words) words, found \(heard)")
        check(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("recording.json").path), "stop: no longer marked as being recorded")
        let me = seconds(dir.appendingPathComponent("me.caf")), them = seconds(dir.appendingPathComponent("them.caf"))
        check(me > 12 && abs(me - them) < 1.5, "stop: mic and Zoom tracks are both written and line up", String(format: "mic %.1f s, Zoom %.1f s", me, them))
        let quiet = peak(dir.appendingPathComponent("me.caf"), from: pausedAt + 1, to: resumedAt - 1)
        check(quiet >= 0 && quiet < 0.0001, "pause: the mic track is silent while paused", "peak \(quiet)")

        // 17–18 a recording left paused stops by itself once nothing has been heard for the limit (here 12 s)
        print("Recording (left paused, stops by itself after 12 s with no sound):")
        guard let idle = try? Recording(root: root, mic: mic, silenceStop: 12) else { check(false, "silence: start the recorder"); return false }
        defer { idle.end() }
        if wait(until: { idle.dir.map { !speech($0).isEmpty } ?? false }, timeout: 40) { idle.signal(SIGUSR1) }
        let ended = wait(until: { !idle.process.isRunning }, timeout: 90)
        check(ended && idle.output.contains("■ No sound for"), "silence: a recording with no sound stops by itself", ended ? "exit \(idle.process.terminationStatus)" : "still running")
        let idleText = idle.dir.flatMap { try? String(contentsOf: $0.appendingPathComponent("transcript.md"), encoding: .utf8) } ?? ""
        check(ended && idle.process.terminationStatus == 0 && !idleText.isEmpty, "silence: and still writes the transcript")

        // 19–23 muted in Zoom for the first 15 s: the mic is left out, then comes back on unmute
        print("Recording (muted in Zoom for the first 15 s):")
        guard let muted = try? Recording(root: root, mic: mic, zoomMuted: "0-15", out: root.appendingPathComponent("muted")) else { check(false, "zoom mute: start the recorder"); return false }
        defer { muted.end() }
        check(wait(until: { muted.output.contains("◇ mic off") }, timeout: 30), "zoom mute: the mic is left out while muted in Zoom")
        check(wait(until: { muted.output.contains("◇ mic on") }, timeout: 40), "zoom mute: and comes back on unmute")
        let mDir = muted.dir
        let back = wait(until: { mDir.map { speech($0).contains { $0.t > 15 } } ?? false }, timeout: 40)
        check(back, "zoom mute: your words are transcribed again after unmuting")
        muted.end()
        if let mDir {
            let mine = Identity.myName(in: [])
            let early = speech(mDir).filter { $0.t < 14 && $0.who == mine }
            check(early.isEmpty, "zoom mute: nothing you said while muted is in the transcript",
                  early.first.map { String(format: "at %.1f s: ", $0.t) + ($0.text ?? "") } ?? "")
            let q = peak(mDir.appendingPathComponent("me.caf"), from: 1, to: 14)
            check(q >= 0 && q < 0.0001, "zoom mute: the mic track is silent while muted", "peak \(q)")
            let mMe = seconds(mDir.appendingPathComponent("me.caf")), mThem = seconds(mDir.appendingPathComponent("them.caf"))
            check(abs(mMe - mThem) < 1.5, "zoom mute: the tracks still line up", String(format: "mic %.1f s, Zoom %.1f s", mMe, mThem))
        }

        // 24 the real microphone, through voice processing
        print("Recording (real microphone, a few seconds):")
        guard let real = try? Recording(root: root, mic: nil) else { check(false, "real mic: start the recorder"); return false }
        defer { real.end() }
        let started = wait(until: { real.output.contains("◇ mic:") }, timeout: 30)
        check(started && real.output.contains("◇ mic: voice processing"), "real mic: recorded through voice processing (keeps the call out)",
              real.output.split(separator: "\n").first { $0.hasPrefix("◇ mic:") }.map(String.init) ?? "no mic line")
        Thread.sleep(forTimeInterval: 6)
        real.end()
        let realMe = real.dir.map { seconds($0.appendingPathComponent("me.caf")) } ?? 0
        check(realMe > 4, "real mic: sound is recorded", String(format: "%.1f s", realMe))
        return failures.isEmpty
    }
}
