import AppKit
import ApplicationServices
import AVFoundation
import MurifloraKit

/// Everything the app does, apart from the screens: runs the recorder, watches Zoom, nudges, recovers.
@MainActor
final class Core {
    enum Phase: String { case idle, starting, recording, finishing, failed }

    // live state, pushed to the window and the menu
    var phase: Phase = .idle { didSet { changed() } }
    var problem: String?
    var talking = ""
    var people = 0
    var warning: String?
    var sessionDir: URL?
    var startedAt: Date?
    var stopStarted: Date?
    var driveStatus: String?
    var index: [IndexEntry] = []
    var inMeeting = false
    var log: [String] = []

    var onChange: (() -> Void)?
    private var titleCache: (Date, String?) = (.distantPast, nil)
    var meetingTitle: String? {
        if Date().timeIntervalSince(titleCache.0) > 20 { titleCache = (Date(), ZoomWatch.meetingTitle()) }
        return titleCache.1
    }
    private var changeQueued = false
    func changed() {
        guard !changeQueued else { return }
        changeQueued = true
        DispatchQueue.main.async { [weak self] in self?.changeQueued = false; self?.onChange?() }
    }

    // the recorder: our child process, or one we found still running after a restart
    private var process: Process?
    private var adoptedPID: pid_t?
    private var adoptedWatch: DispatchSourceProcess?
    private var buffer = ""
    private var userStopped = false
    private var segmentStarted = Date()

    let prefs = Prefs.shared
    let nudge = MeetingNudge()

    // MARK: paths

    var cliPath: String {
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/muriflora-cli").path
        if FileManager.default.isExecutableFile(atPath: bundled) { return bundled }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents/code/muriflora/.build/release/MurifloraCLI").path
    }

    var isRecording: Bool { process != nil || adoptedPID != nil }

    // MARK: start / stop

    func start(continuing dir: URL? = nil) {
        guard !isRecording else { return }
        guard Permissions.current().allGranted else {
            problem = "Grant the permissions first."
            phase = .failed
            return
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: cliPath)
        p.arguments = ["record", "--install-model"] + (dir.map { ["--continue", $0.path] } ?? [])
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            Task { @MainActor in self?.consume(text) }
        }
        p.terminationHandler = { [weak self] proc in
            let status = proc.terminationStatus, reason = proc.terminationReason
            Task { @MainActor in self?.recorderEnded(status: status, signaled: reason == .uncaughtSignal) }
        }
        do {
            try p.run()
            process = p
            userStopped = false
            segmentStarted = Date()
            phase = .starting
            problem = nil
            warning = nil
            stopStarted = nil
            if dir == nil { talking = ""; people = 0; sessionDir = nil; startedAt = Date(); log = [] }
            nudge.recordingStarted()
        } catch {
            problem = "Couldn't start the recorder: \(error.localizedDescription)"
            phase = .failed
        }
    }

    func stop() {
        userStopped = true
        stopStarted = Date()
        if let process, process.isRunning { process.interrupt() }
        else if let pid = adoptedPID { kill(pid, SIGINT) }
        else { return }
        phase = .finishing
    }

    /// If finishing hangs: end the recorder; the audio and live transcript are already on disk.
    func forceStop() {
        let dir = sessionDir
        userStopped = true
        if let process { process.terminate() } else if let pid = adoptedPID { kill(pid, SIGTERM) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self else { return }
            if let p = self.process, p.isRunning { kill(p.processIdentifier, SIGKILL) }
            if let pid = self.adoptedPID { kill(pid, SIGKILL) }
            _ = dir   // recorderEnded() sees recording.json still there and finishes from the audio
        }
    }

    private func consume(_ text: String) {
        buffer += text
        while let nl = buffer.firstIndex(of: "\n") {
            let line = String(buffer[..<nl])
            buffer = String(buffer[buffer.index(after: nl)...])
            handle(line.trimmingCharacters(in: .whitespaces))
        }
    }

    private func handle(_ line: String) {
        guard !line.isEmpty else { return }
        log.append(line)
        if log.count > 300 { log.removeFirst(log.count - 300) }
        if let dir = sessionDir { appendLog(dir, line) }
        if line.hasPrefix("● Recording to ") {
            sessionDir = URL(fileURLWithPath: String(line.dropFirst("● Recording to ".count)))
            if let dir = sessionDir { appendLog(dir, "--- recorder started (segment) \(Date())") }
            phase = .recording
            reloadIndex()
        } else if line.hasPrefix("["), let r = line.range(of: "talking: ") {
            let parts = line[r.upperBound...].components(separatedBy: "   |   ")
            talking = parts.first.map { $0 == "nobody marked" ? "" : $0.replacingOccurrences(of: #" \(.*\)$"#, with: "", options: .regularExpression) } ?? ""
            if parts.count > 1 {
                people = parts[1].replacingOccurrences(of: "in call: ", with: "").split(separator: ",").count
            }
            changed()
        } else if line.hasPrefix("Transcribing") || line.hasPrefix("Writing notes") || line.hasPrefix("■") {
            if phase == .recording { phase = .finishing; stopStarted = stopStarted ?? Date() }
            changed()
        } else if line.hasPrefix("⚠") {
            warning = String(line.dropFirst()).trimmingCharacters(in: .whitespaces)
            changed()
        } else if line.hasPrefix("error:") {
            problem = String(line.dropFirst("error:".count)).trimmingCharacters(in: .whitespaces)
            changed()
        }
    }

    private func appendLog(_ dir: URL, _ line: String) {
        let url = dir.appendingPathComponent("recorder.log")
        guard let h = try? FileHandle(forWritingTo: url) else { try? (line + "\n").write(to: url, atomically: false, encoding: .utf8); return }
        h.seekToEndOfFile(); h.write(Data((line + "\n").utf8)); try? h.close()
    }

    // MARK: the recorder ended

    private func recorderEnded(status: Int32, signaled: Bool) {
        process = nil
        adoptedPID = nil
        adoptedWatch = nil
        let dir = sessionDir
        let clean = dir.map { !FileManager.default.fileExists(atPath: $0.appendingPathComponent("recording.json").path) } ?? true
        if clean || userStopped {
            if !clean, let dir { finishFromAudio(dir); return }   // force-stopped
            phase = (status == 0 || userStopped || clean) ? .idle : .failed
            if phase == .failed { problem = "The recorder stopped with an error (\(status)). See recorder.log." }
            finishedSession(dir)
            return
        }
        // It died mid-meeting.
        if let dir { appendLog(dir, "--- recorder died (status \(status), signal \(signaled)) after \(Int(Date().timeIntervalSince(segmentStarted))) s") }
        guard let dir else { phase = .failed; problem = "The recorder stopped unexpectedly."; return }
        recover(dir)
    }

    /// Resume a meeting whose recorder died, carefully: back off, and give up when it keeps dying.
    func recover(_ dir: URL) {
        var r = Recovery.load(dir)
        let lived = Date().timeIntervalSince(segmentStarted)
        r.failures += 1
        if lived < 60 { r.quickFailures += 1 }
        try? r.save(dir)
        let meetingOn = ZoomWatch.meetingWindowOpen()
        let reason: String? =
            !meetingOn ? "the Zoom meeting has ended" :
            r.failures > Recovery.maxResumes ? "it has failed \(r.failures) times in this meeting" :
            r.quickFailures >= 2 ? "it keeps failing right after starting, so something is wrong" : nil
        if let reason {
            appendLog(dir, "--- not resuming: \(reason)")
            problem = reason == "the Zoom meeting has ended" ? nil
                : "Recording stopped and won't restart: \(reason). The meeting so far is saved. See recorder.log in its folder."
            finishFromAudio(dir)
            if problem != nil { nudge.problem(problem!) }
            return
        }
        let wait = [5.0, 20, 60][min(r.failures - 1, 2)]
        warning = "The recorder stopped unexpectedly. Resuming in \(Int(wait)) s (attempt \(r.failures) of \(Recovery.maxResumes))."
        phase = .starting
        appendLog(dir, "--- resuming in \(Int(wait)) s")
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self, !self.isRecording, ZoomWatch.meetingWindowOpen() else {
                self?.finishFromAudio(dir); return
            }
            self.sessionDir = dir
            self.start(continuing: dir)
        }
    }

    /// Writes the transcript from the saved audio (all pieces), then notes; used after a crash or force stop.
    func finishFromAudio(_ dir: URL) {
        phase = .finishing
        let p = Process()
        p.executableURL = URL(fileURLWithPath: cliPath)
        p.arguments = ["transcribe", dir.path]
        p.terminationHandler = { _ in
            try? FileManager.default.removeItem(at: dir.appendingPathComponent("recording.json"))
            Task { @MainActor in
                self.phase = self.problem == nil ? .idle : .failed
                self.finishedSession(dir)
            }
        }
        do { try p.run() } catch { phase = .failed; problem = "Couldn't finish the meeting: \(error.localizedDescription)" }
    }

    private func finishedSession(_ dir: URL?) {
        startedAt = nil
        stopStarted = nil
        talking = ""
        reloadIndex()
        nudge.recordingStopped()
        if let id = dir?.lastPathComponent { Task { await upload(id) } }
    }

    // MARK: after an app restart

    /// Meetings marked as recording: adopt a recorder that's still running; finish or resume one that died.
    func recoverOnLaunch(safeMode: Bool) {
        for e in MeetingIndex.rebuild() where e.unfinished == true {
            let dir = e.dir
            let info = (try? Data(contentsOf: dir.appendingPathComponent("recording.json")))
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let pid = (info?["pid"] as? Int).map { pid_t($0) }
            if let pid, kill(pid, 0) == 0, isOurRecorder(pid) {
                adopt(pid: pid, dir: dir)
            } else if Date().timeIntervalSince(e.start) < 6 * 3600, !safeMode, ZoomWatch.meetingWindowOpen(), !isRecording {
                sessionDir = dir
                startedAt = e.start
                segmentStarted = .distantPast   // it ran a while before dying: not a quick failure
                recover(dir)
            } else {
                finishFromAudio(dir)
            }
        }
    }

    private func isOurRecorder(_ pid: pid_t) -> Bool {
        var buf = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 else { return false }
        return String(cString: buf).hasSuffix("/muriflora-cli")
    }

    /// A recorder from before the app restarted: follow it through its files, and stop it with a signal.
    private func adopt(pid: pid_t, dir: URL) {
        adoptedPID = pid
        sessionDir = dir
        startedAt = Session(dir: dir).startDate
        phase = .recording
        let src = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        src.setEventHandler { [weak self] in
            Task { @MainActor in self?.recorderEnded(status: 0, signaled: false) }
        }
        src.resume()
        adoptedWatch = src
        appendLog(dir, "--- app restarted; following the running recorder (pid \(pid))")
    }

    /// For an adopted recorder there's no output to read: take who's talking from the timeline file.
    func refreshAdopted() {
        guard adoptedPID != nil, let dir = sessionDir,
              let h = try? FileHandle(forReadingFrom: dir.appendingPathComponent("timeline.jsonl")) else { return }
        defer { try? h.close() }
        let end = (try? h.seekToEnd()) ?? 0
        try? h.seek(toOffset: end > 2000 ? end - 2000 : 0)
        guard let data = try? h.readToEnd(), let text = String(data: data, encoding: .utf8),
              let last = text.split(separator: "\n").last,
              let json = try? JSONSerialization.jsonObject(with: Data(last.utf8)) as? [String: Any],
              let reading = json["reading"] as? [String: Any] else { return }
        talking = (reading["speaking"] as? [String])?.first ?? ""
        people = (reading["participants"] as? [String])?.count ?? 0
    }

    // MARK: meetings

    func tick() {
        let now = ZoomWatch.inMeeting()
        if now != inMeeting {
            inMeeting = now
            changed()
        }
        nudge.tick(inMeeting: now, recording: isRecording, core: self)
        if adoptedPID != nil { refreshAdopted(); changed() }
        if phase == .recording || phase == .finishing { changed() }   // the clock
    }

    func reloadIndex() { index = MeetingIndex.rebuild(); changed() }

    // MARK: Drive

    func upload(_ id: String) async {
        let s = Settings.load()
        guard s.driveEnabled, Drive.shared.isConnected else { return }
        let session = Session(dir: Paths.root.appendingPathComponent(id))
        guard session.hasSpeech || !session.visible(.chat).isEmpty else { return }
        let existing = MeetingIndex.load().first { $0.id == id }?.driveFileID
        do {
            driveStatus = "Saving to Google Drive…"; changed()
            let (fid, link) = try await Drive.shared.upload(session, existing: existing)
            MeetingIndex.update(id) { $0.driveFileID = fid; $0.driveURL = link; $0.driveSynced = Date(); $0.driveStale = false }
            driveStatus = "Saved to Google Drive."
        } catch {
            MeetingIndex.update(id) { $0.driveStale = true }
            driveStatus = "Drive upload failed: \(error.localizedDescription)"
        }
        index = MeetingIndex.load().sorted { $0.start > $1.start }
        changed()
    }

    func uploadPending() async {
        for e in MeetingIndex.rebuild() where e.local && e.unfinished != true && (e.driveFileID == nil || e.driveStale == true) { await upload(e.id) }
    }

    private var syncTasks: [String: Task<Void, Never>] = [:]
    func sessionEdited(_ s: Session) {
        MeetingIndex.update(s.id) { $0.title = s.title; if $0.driveFileID != nil { $0.driveStale = true } }
        index = MeetingIndex.load().sorted { $0.start > $1.start }
        changed()
        guard sessionDir != s.dir || !isRecording else { return }
        syncTasks[s.id]?.cancel()
        syncTasks[s.id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled else { return }
            await self?.upload(s.id)
        }
    }

    func rewriteNotes(_ dir: URL) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: cliPath)
        p.arguments = ["summarize", dir.path]
        p.terminationHandler = { _ in Task { @MainActor in self.driveStatus = "Notes rewritten."; self.changed(); await self.upload(dir.lastPathComponent) } }
        try? p.run()
        driveStatus = "Rewriting notes with Claude…"
        changed()
    }

    // MARK: archive

    func runArchive() {
        let s = Settings.load()
        let fm = FileManager.default
        var dropDrive: [String] = []
        for e in MeetingIndex.rebuild() where e.unfinished != true && e.dir != sessionDir {
            let age = Date().timeIntervalSince(e.start) / 86400
            if e.local {
                if age > Double(s.transcriptDays) {
                    try? fm.trashItem(at: e.dir, resultingItemURL: nil)
                    if s.archiveDeletesDrive, let id = e.driveFileID { dropDrive.append(id) }
                } else if age > Double(s.audioDays) {
                    for f in (try? fm.contentsOfDirectory(atPath: e.dir.path)) ?? [] where f.hasSuffix(".caf") {
                        try? fm.trashItem(at: e.dir.appendingPathComponent(f), resultingItemURL: nil)
                    }
                }
            } else if age > Double(s.transcriptDays), s.archiveDeletesDrive, let id = e.driveFileID {
                dropDrive.append(id)
            }
        }
        var list = MeetingIndex.rebuild()
        if !dropDrive.isEmpty {
            list.removeAll { !$0.local && dropDrive.contains($0.driveFileID ?? "") }
            try? MeetingIndex.save(list)
            Task { for id in dropDrive { try? await Drive.shared.trash(id) } }
        }
        index = list.sorted { $0.start > $1.start }
        changed()
    }
}

/// How many times the recorder died in one meeting (recovery.json in its folder).
struct Recovery: Codable {
    static let maxResumes = 3
    var failures = 0
    var quickFailures = 0
    static func load(_ dir: URL) -> Recovery {
        (try? Data(contentsOf: dir.appendingPathComponent("recovery.json"))).flatMap { try? JSONDecoder().decode(Recovery.self, from: $0) } ?? Recovery()
    }
    func save(_ dir: URL) throws { try JSONEncoder().encode(self).write(to: dir.appendingPathComponent("recovery.json")) }
}

/// Is a Zoom meeting going on? Zoom's meeting window (Accessibility), or Zoom holding the microphone.
enum ZoomWatch {
    static let bundleID = "us.zoom.xos"

    static func meetingWindowOpen() -> Bool {
        guard AXIsProcessTrusted(),
              let zoom = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else { return false }
        let app = AXUIElementCreateApplication(zoom.processIdentifier)
        var v: AnyObject?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &v) == .success, let wins = v as? [AXUIElement] else { return false }
        return wins.contains { w in
            var t: AnyObject?, i: AnyObject?
            AXUIElementCopyAttributeValue(w, kAXTitleAttribute as CFString, &t)
            AXUIElementCopyAttributeValue(w, "AXIdentifier" as CFString, &i)
            let title = t as? String ?? "", id = i as? String ?? ""
            return id.hasPrefix("zm.meeting") || title.hasPrefix("Zoom Meeting") || title.hasPrefix("Zoom Webinar")
        }
    }

    /// The meeting topic from Zoom's top bar, e.g. "Cycle Planning - Telephony".
    static func meetingTitle() -> String? {
        guard AXIsProcessTrusted(),
              let zoom = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else { return nil }
        func attr(_ e: AXUIElement, _ n: String) -> AnyObject? { var v: AnyObject?; return AXUIElementCopyAttributeValue(e, n as CFString, &v) == .success ? v : nil }
        var budget = 600
        func find(_ e: AXUIElement, _ depth: Int) -> String? {
            budget -= 1
            guard budget > 0, depth < 10 else { return nil }
            if attr(e, "AXIdentifier") as? String == "MeetingTopBarInfoButton" { return attr(e, kAXDescriptionAttribute) as? String }
            for k in (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] { if let f = find(k, depth + 1) { return f } }
            return nil
        }
        for w in (attr(AXUIElementCreateApplication(zoom.processIdentifier), kAXWindowsAttribute) as? [AXUIElement]) ?? [] {
            if let t = find(w, 0), !t.isEmpty { return t }
        }
        return nil
    }

    static func inMeeting() -> Bool { meetingWindowOpen() || MicUsage.zoomInCall(MicUsage.appsUsingInput()) }
}

struct Permissions: Equatable {
    var accessibility: Bool
    var screen: Bool
    var microphone: Bool
    var allGranted: Bool { accessibility && screen && microphone }

    static func current() -> Permissions {
        Permissions(accessibility: AXIsProcessTrusted(), screen: CGPreflightScreenCaptureAccess(),
                    microphone: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized)
    }

    static func openPane(_ pane: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }

    static func request(_ kind: String) {
        switch kind {
        case "accessibility":
            let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
            openPane("Privacy_Accessibility")
        case "screen":
            if !CGRequestScreenCaptureAccess() { openPane("Privacy_ScreenCapture") }
        default:
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                AVCaptureDevice.requestAccess(for: .audio) { _ in }
            } else { openPane("Privacy_Microphone") }
        }
    }
}
