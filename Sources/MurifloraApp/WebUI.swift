import AppKit
import MurifloraKit
import ServiceManagement
import WebKit

/// The main window is a web page (App/web) in a WKWebView. The page sends commands with
/// `webkit.messageHandlers.muriflora.postMessage({cmd, …})`; the app answers with `Muriflora.receive(type, data)`.
@MainActor
final class WebUI: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    let core: Core
    let view: WKWebView
    private var ready = false
    private var openID: String?
    private var openSession: Session?
    private var undo: [(id: String, edit: EntryEdit?, title: String??)] = []
    private var lastEventsSize: UInt64 = 0
    private var searchCache: [String: (Date, String)] = [:]
    /// AI assistants found on this Mac (provider → path); nil until the first look, which runs off the main thread
    private var aiFound: [AIProvider: String]?
    private var aiLooking = false

    /// Looks for the AI assistants' command-line tools, then refreshes the page.
    func detectAI() {
        guard !aiLooking else { return }
        aiLooking = true
        Task.detached {
            let found = AIProvider.available()
            await MainActor.run { self.aiFound = found; self.aiLooking = false; self.pushState() }
        }
    }
    private var claudeMessage: String?
    private var chatgptMessage: String?

    init(core: Core) {
        self.core = core
        let cfg = WKWebViewConfiguration()
        let ucc = WKUserContentController()
        cfg.userContentController = ucc
        view = WKWebView(frame: .zero, configuration: cfg)
        super.init()
        ucc.add(self, name: "muriflora")
        view.navigationDelegate = self
        view.setValue(false, forKey: "drawsBackground")
        let dir = Self.webDir
        view.loadFileURL(dir.appendingPathComponent("index.html"), allowingReadAccessTo: dir)
        view.pageZoom = Prefs.shared.textSize
        let t = Timer(timeInterval: 0.3, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.liveTick() } }
        RunLoop.main.add(t, forMode: .common)
    }

    /// Settings → Accessibility → Text size, and View → Bigger / Smaller Text: the whole window scales.
    func applyTextSize() { view.pageZoom = Prefs.shared.textSize }
    func stepTextSize(_ by: Double) {
        var a = Prefs.shared.a11y
        a["textSize"] = by == 0 ? 1.0 : (Prefs.shared.textSize + by)
        Prefs.shared.a11y = a
        applyTextSize(); pushState()
    }

    private var lastLiveStamp: Date?
    private var lastReload = Date.distantPast

    /// Several times a second while the open meeting is being recorded: the words being spoken now (live.json),
    /// and new finished lines as soon as they're written.
    private func liveTick() {
        guard ready, openMeetingIsLive, let s = openSession else {
            if lastLiveStamp != nil { lastLiveStamp = nil; send("partial", ["lines": []]) }
            return
        }
        let url = s.dir.appendingPathComponent("live.json")
        let stamp = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        if Date().timeIntervalSince(lastReload) > 0.6 {
            let size = (try? FileManager.default.attributesOfItem(atPath: s.eventsURL.path)[.size] as? UInt64) ?? 0
            if size != lastEventsSize { lastEventsSize = size; lastReload = Date(); reloadOpen() }
        }
        guard stamp != lastLiveStamp else { return }
        lastLiveStamp = stamp ?? .distantPast
        let lines = stamp == nil ? [] : (try? Data(contentsOf: url))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["lines"] ?? []
        send("partial", ["lines": lines])
    }

    static var cliPath: String { Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/muriflora-cli").path }

    var openMeetingDir: URL? { openSession?.dir }
    var openMeetingIsLive: Bool { openSession != nil && core.sessionDir == openSession?.dir && core.isRecording }

    static var webDir: URL {
        if let d = ProcessInfo.processInfo.environment["MURIFLORA_WEB"] { return URL(fileURLWithPath: d) }
        let bundled = Bundle.main.resourceURL!.appendingPathComponent("web")
        if FileManager.default.fileExists(atPath: bundled.appendingPathComponent("index.html").path) { return bundled }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents/code/muriflora/App/web")
    }

    // links open in the browser, not in the app window
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        if let url = action.request.url, url.scheme == "https" || url.scheme == "http" {
            NSWorkspace.shared.open(url)
            decisionHandler(.cancel)
        } else { decisionHandler(.allow) }
    }

    // MARK: app → page

    func send(_ type: String, _ data: Any) {
        guard ready, let json = try? JSONSerialization.data(withJSONObject: data),
              let text = String(data: json, encoding: .utf8) else { return }
        view.evaluateJavaScript("Muriflora.receive(\(Self.quote(type)), \(text))")
    }

    static func quote(_ s: String) -> String {
        let d = try! JSONSerialization.data(withJSONObject: [s])
        return String(String(data: d, encoding: .utf8)!.dropFirst().dropLast())
    }

    static let iso = ISO8601DateFormatter()

    func pushState() {
        let p = Permissions.current()
        let n = core.nudge
        let s = Settings.load()
        let state: [String: Any] = [
            "phase": core.phase.rawValue,
            "paused": core.paused,
            "problem": core.problem ?? NSNull(),
            "warning": core.warning ?? NSNull(),
            "talking": core.talking,
            "people": core.people,
            "elapsed": core.startedAt.map { Int(Date().timeIntervalSince($0)) } ?? 0,
            "session": core.sessionDir?.lastPathComponent ?? NSNull(),
            "inMeeting": core.inMeeting,
            "nudge": "\(n.state)",
            "slowStop": core.stopStarted.map { Date().timeIntervalSince($0) > 90 } ?? false,
            "driveStatus": core.driveStatus ?? NSNull(),
            "notice": noticeState(),
            "permissions": ["accessibility": p.accessibility, "screen": p.screen, "microphone": p.microphone],
            "meetings": core.index.map { e -> [String: Any] in
                ["id": e.id, "title": e.title, "start": Self.iso.string(from: e.start), "minutes": e.minutes,
                 "people": e.people, "local": e.local, "drive": e.driveURL ?? NSNull(),
                 "unfinished": e.unfinished == true, "hasAudio": e.hasAudio]
            },
            "settings": [
                "audioDays": s.audioDays, "transcriptDays": s.transcriptDays, "archiveDeletesDrive": s.archiveDeletesDrive,
                "openChatPanel": s.openChatPanel, "micOffWhenZoomMuted": s.micOffWhenZoomMuted, "silenceStopMinutes": s.silenceStopMinutes, "driveEnabled": s.driveEnabled, "driveFolder": s.driveFolder,
                "noticeMode": s.noticeMode.rawValue, "noticeLookback": s.noticeLookback, "noticeText": s.noticeText,
                "noticeDefault": Settings.defaultNoticeText,
                "assistantAccess": s.assistantAccess, "nicknames": Settings.tidy(s.nicknames),
                "aiEnabled": s.aiEnabled, "aiProvider": s.aiProvider.rawValue,
                "vocabulary": Settings.termsText(s.vocabulary),
                "learned": s.learned.map { ["from": $0.from, "to": $0.to] },
                "aiProviders": AIProvider.allCases.map { p -> [String: Any] in
                    ["id": p.rawValue, "name": p.name, "company": p.company, "install": p.installHint,
                     "found": aiFound.map { found -> Any in found[p] != nil } ?? NSNull(), "path": (aiFound?[p]).map { $0 as Any } ?? NSNull()]
                },
                "defaultNicknames": Settings.defaultNicknames, "noticeLink": Settings.noticeLink,
                "googleClientID": s.googleClientID, "hasSecret": Drive.shared.clientSecret != nil,
                "driveConnected": Drive.shared.isConnected,
                "startMode": Prefs.shared.startMode.rawValue, "soundDelay": Prefs.shared.soundDelay,
                "a11y": Prefs.shared.a11y,
                "theme": Prefs.shared.theme, "appearance": Prefs.shared.appearance.rawValue, "atLogin": LoginItem.enabled,
                "themes": Themes.all.map { ["id": $0.id, "name": $0.name] },
                "alert": ["sound": n.profile.sound.rawValue, "volume": n.profile.volume, "muted": n.profile.muted,
                          "burstPlays": n.profile.burstPlays, "repeatEvery": n.profile.repeatEvery,
                          "silenceAfter": n.profile.silenceAfter, "speaks": n.profile.speaks, "phrase": n.profile.phrase],
                "sounds": Sound.allCases.map { ["id": $0.rawValue, "name": $0.name] },
                "snoozedUntil": (n.snooze.until.map { Self.iso.string(from: $0) as Any }) ?? NSNull(),
            ],
        ]
        var full = state
        let u = Updates.shared
        full["app"] = [
            "version": u.version, "build": u.build, "commit": u.commit, "repo": u.repo,
            "updateStatus": u.statusText, "checking": u.status == .checking,
            "autoUpdate": u.autoUpdate, "channel": u.channel.rawValue, "updateVerb": u.updateVerb, "earlyBuild": u.isEarlyBuild, "canInstall": u.canInstall, "installing": u.installing ?? NSNull(), "installWaiting": u.waiting ?? NSNull(), "relaunchWaiting": u.relaunchWaiting,
            "installError": u.installError ?? NSNull(),
            "update": u.available.map { ["version": $0.version, "url": $0.url.absoluteString, "notes": u.notes] as Any } ?? NSNull(),
            "whatsNew": u.whatsNew.map { Self.releaseInfo($0) },
            "releases": u.releases.map { Self.releaseInfo($0) },
            "skipThrough": AppDefaults.store.string(forKey: "skipThrough") ?? NSNull(),
            "lastChecked": u.lastChecked.map { Self.iso.string(from: $0) as Any } ?? NSNull(),
            "mcpCommand": "\"\(Self.cliPath)\" mcp", "cliPath": Self.cliPath,
            "mcpAdd": "claude mcp add --scope user muriflora -- \"\(Self.cliPath)\" mcp",
            "mcpDesktop": "\"muriflora\": { \"command\": \"\(Self.cliPath)\", \"args\": [\"mcp\"] }",
        ]
        let c = ClaudeSetup.state()
        full["claude"] = [
            "code": c.code.rawValue, "desktop": c.desktop.rawValue, "desktopRunning": ClaudeSetup.desktopRunning,
            "chatgpt": ChatGPTSetup.status.rawValue, "chatgptRunning": ChatGPTSetup.running,
            "chatgptToml": ChatGPTSetup.tomlSnippet, "codexAdd": ChatGPTSetup.codexAdd, "codexConfig": "~/.codex/config.toml", "chatgptMessage": chatgptMessage ?? NSNull(),
            "prompt": ClaudeSetup.needsSetup && !Prefs.shared.claudePromptDismissed,
            "message": claudeMessage ?? NSNull(),
        ]
        send("state", full)
    }

    private func noticeState() -> [String: Any] {
        switch core.notice {
        case .none: return ["state": "none"]
        case .posting: return ["state": "posting"]
        case .posted: return ["state": "posted"]
        case .alreadyThere(let by): return ["state": "already", "detail": by]
        case .ask(let why): return ["state": "ask", "detail": why]
        case .failed(let why): return ["state": "failed", "detail": why]
        case .toldThemMyself: return ["state": "self"]
        case .off: return ["state": "off"]
        }
    }

    /// Every 2 s: state, plus new lines of the open meeting if it's being recorded.
    func tick() {
        pushState()
        guard let s = openSession else { return }
        let size = (try? FileManager.default.attributesOfItem(atPath: s.eventsURL.path)[.size] as? UInt64) ?? 0
        if size != lastEventsSize { lastEventsSize = size; reloadOpen() }
    }

    func open(_ id: String) {
        openID = id
        openSession = Session(dir: Paths.root.appendingPathComponent(id))
        undo = []
        lastEventsSize = (try? FileManager.default.attributesOfItem(atPath: openSession!.eventsURL.path)[.size] as? UInt64) ?? 0
        send("route", ["page": "meeting", "id": id])
        sendMeeting()
    }

    private func reloadOpen() {
        guard var s = openSession else { return }
        let edits = s.edits
        s.reload()
        s.edits = edits
        openSession = s
        sendMeeting()
    }

    private func sendMeeting() {
        guard let s = openSession else { return }
        let live = core.sessionDir == s.dir && core.isRecording
        let entries = s.visible(.withChat).map { e -> [String: Any] in
            var d: [String: Any] = ["id": e.id, "kind": e.kind.rawValue, "t": e.t]
            if let v = e.who { d["who"] = v }
            if let v = e.text { d["text"] = v }
            if let v = e.clock { d["clock"] = v }
            // words Claude's cleanup changed, so the transcript can show what was heard
            if let raw = s.entries.first(where: { $0.id == e.id }), let c = s.fixes(raw) {
                d["fixes"] = c.fixes.map { ["from": $0.from, "to": $0.to] }
            }
            return d
        }
        let drive = core.index.first { $0.id == s.id }?.driveURL
        send("meeting", [
            "id": s.id, "title": s.title, "start": Self.iso.string(from: s.startDate), "minutes": Int(s.duration / 60),
            "people": s.people, "entries": entries, "summary": s.summary ?? NSNull(), "drive": drive ?? NSNull(),
            "live": live, "canUndo": !undo.isEmpty,
            "hasChat": s.entries.contains { $0.kind == .chat },
            "aiEnabled": Settings.load().aiEnabled,
            "ai": AIRun.load(s.dir).map { r -> [String: Any] in
                ["task": r.task.rawValue, "provider": r.provider.name, "at": Self.iso.string(from: r.at),
                 "tokens": r.usage.total ?? NSNull(), "input": r.usage.inputTokens ?? NSNull(),
                 "output": r.usage.outputTokens ?? NSNull(), "model": r.usage.model ?? NSNull(), "fixes": r.fixes ?? NSNull()]
            },
        ])
    }

    // MARK: edits

    private func change(_ id: String, _ apply: (inout EntryEdit) -> Void) {
        guard var s = openSession else { return }
        let before = s.edits.entries[id]
        var e = before ?? EntryEdit()
        apply(&e)
        s.edits.entries[id] = e
        undo.append((id, before, nil))
        save(s)
    }

    private func save(_ s: Session) {
        openSession = s
        try? s.saveEdits()
        try? s.writeExports()
        core.sessionEdited(s)
        searchCache[s.id] = nil
        sendMeeting()
    }

    // MARK: search

    private func searchText(_ id: String) -> String {
        let dir = Paths.root.appendingPathComponent(id)
        let stamp = ["events.jsonl", "edits.json", "transcript.md"].compactMap {
            try? dir.appendingPathComponent($0).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        }.max() ?? .distantPast
        if let c = searchCache[id], c.0 == stamp { return c.1 }
        let t = Session(dir: dir).searchText
        searchCache[id] = (stamp, t)
        return t
    }

    private func search(_ q: String) -> [[String: Any]] {
        let words = q.lowercased().split(separator: " ").map(String.init)
        guard !words.isEmpty else { return [] }
        return core.index.compactMap { e in
            let head = (e.title + " " + e.people.joined(separator: " ")).lowercased()
            let body = e.local ? searchText(e.id) : ""
            let lower = body.lowercased()
            guard words.allSatisfy({ head.contains($0) || lower.contains($0) }) else { return nil }
            let line = body.split(separator: "\n").first { l in words.contains { l.lowercased().contains($0) } }
            return ["id": e.id, "snippet": line.map { String($0.prefix(220)) } ?? ""]
        }
    }

    // MARK: page → app

    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let m = message.body as? [String: Any], let cmd = m["cmd"] as? String else { return }
        let str: (String) -> String = { m[$0] as? String ?? "" }
        switch cmd {
        case "ready":
            ready = true
            detectAI()
            pushState()
            if let id = openID { open(id) }
        case "start": core.start()
        case "stop": core.requestStop()
        case "textStep": stepTextSize(m["by"] as? Double ?? 0)
        case "pause": core.pause()
        case "resume": core.resume()
        case "forceStop": core.forceStop()
        case "decline": core.nudge.decline()
        case "dismissProblem": core.nudge.clearProblem(); core.problem = nil; LaunchGuard.leaveSafeMode()
            (NSApp.delegate as? AppDelegate)?.leaveSafeMode()
        case "open": open(str("id"))
        case "noticePost": core.postNotice()
        case "feedbackDiag": send("diagnostics", ["text": Feedback.diagnostics(core: core)])
        case "feedbackOpen":
            Feedback.open(kind: str("kind"), text: str("text"),
                          diagnostics: (m["diag"] as? Bool ?? false) ? Feedback.diagnostics(core: core) : nil)
        case "noticeSelf": core.toldThemMyself()
        case "edit":
            let id = str("id"), text = str("text")
            let original = openSession?.entries.first { $0.id == id }?.text
            change(id) { $0.text = text == original ? nil : text }
        case "speaker":
            change(str("id")) { $0.who = str("who") }
        case "renameFrom":
            guard let s = openSession, let from = s.visible(.withChat).first(where: { $0.id == str("id") }) else { return }
            for e in s.visible(.withChat) where e.t >= from.t && e.who == from.who && e.kind == .speech {
                change(e.id) { $0.who = str("who") }
            }
        case "delete": change(str("id")) { $0.deleted = true }
        case "undo":
            guard var s = openSession, let last = undo.popLast() else { return }
            if let t = last.title { s.edits.title = t } else { s.edits.entries[last.id] = last.edit }
            save(s)
        case "title":
            guard var s = openSession else { return }
            undo.append(("", nil, .some(s.edits.title)))
            s.edits.title = str("text").isEmpty ? nil : str("text")
            save(s)
        case "rewriteNotes": if let s = openSession { core.rewriteNotes(s.dir) }
        case "aiDetect": detectAI()
        case "learn":
            var st = Settings.load(); st.learn(WordFix(from: str("from"), to: str("to"))); try? st.save(); pushState()
        case "forget":
            var st = Settings.load(); st.learned.removeAll { $0.from == str("from") && $0.to == str("to") }; try? st.save(); pushState()
        case "folder": NSWorkspace.shared.open(openSession?.dir ?? Paths.root)
        case "driveOpen": if let u = URL(string: str("url")) { NSWorkspace.shared.open(u) }
        case "search": send("search", ["q": str("q"), "results": search(str("q"))])
        case "permission": Permissions.request(str("kind"))
        case "claudeSetup":
            let which = str("which")
            claudeMessage = nil
            var errors: [String] = []
            if which == "chatgpt" {
                if let e = ChatGPTSetup.setUp() { chatgptMessage = e }
                else { chatgptMessage = ChatGPTSetup.running ? "ChatGPT picks it up when it restarts." : "Connected. Use it in a Codex conversation in ChatGPT." }
                pushState(); return
            }
            let c = ClaudeSetup.state()
            if (which == "code" || which == "all"), c.code == .missing || c.code == .stale, let e = ClaudeSetup.setUpCode() { errors.append(e) }
            if (which == "desktop" || which == "all"), c.desktop == .missing || c.desktop == .stale, let e = ClaudeSetup.setUpDesktop() { errors.append(e) }
            let after = ClaudeSetup.state()
            if !errors.isEmpty { claudeMessage = errors.joined(separator: " ") }
            else if after.desktop == .ready && ClaudeSetup.desktopRunning && (which == "desktop" || which == "all") {
                claudeMessage = "Claude Desktop picks it up when it restarts."
            } else { claudeMessage = "Connected. Ask Claude about your meetings." }
            pushState()
        case "chatgptRestart": ChatGPTSetup.restart(); chatgptMessage = "Restarting ChatGPT…"; pushState()
        case "claudeRestartDesktop": ClaudeSetup.restartDesktop(); claudeMessage = "Restarting Claude Desktop…"; pushState()
        case "claudeDismiss": Prefs.shared.claudePromptDismissed = true; pushState()
        case "copy":
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(str("text"), forType: .string)
        case "checkUpdates": Task { await Updates.shared.check() }
        case "installUpdate": Updates.shared.install()
        case "installRelease": Updates.shared.install(release: str("version"))
        case "cancelInstall": Updates.shared.cancelWaiting()
        case "openURL": if let u = URL(string: str("url")), u.scheme == "https" { NSWorkspace.shared.open(u) }
        case "settings":
            guard let v = m["values"] as? [String: Any] else { return }
            applySettings(v)
            pushState()
        case "connectDrive":
            if !str("secret").isEmpty { Drive.shared.clientSecret = str("secret") }
            var s = Settings.load(); s.googleClientID = str("clientID").trimmingCharacters(in: .whitespaces); try? s.save()
            Task {
                do { try await Drive.shared.connect(clientID: s.googleClientID); core.driveStatus = "Connected to Google Drive." }
                catch { core.driveStatus = error.localizedDescription }
                pushState()
            }
            core.driveStatus = "Finish signing in in your browser…"
            pushState()
        case "disconnectDrive": Drive.shared.disconnect(); core.driveStatus = "Disconnected from Google Drive."; pushState()
        case "uploadPending": Task { await core.uploadPending() }
        case "previewSound": core.nudge.alarm.previewSound()
        case "previewVoice": core.nudge.alarm.previewVoice()
        case "snooze":
            let minutes = m["minutes"] as? Double ?? 0
            if minutes > 0 { core.nudge.snooze.snooze(for: minutes * 60) } else { core.nudge.snooze.resume() }
            pushState()
        default: break
        }
    }

    private static func releaseInfo(_ r: Updates.Release) -> [String: Any] {
        ["version": r.version, "url": r.url.absoluteString, "notes": r.notes, "early": r.early,
         "date": r.date.map { iso.string(from: $0) as Any } ?? NSNull()]
    }

    private func applySettings(_ v: [String: Any]) {
        var s = Settings.load()
        if let x = v["audioDays"] as? Int { s.audioDays = max(1, x) }
        if let x = v["transcriptDays"] as? Int { s.transcriptDays = max(1, x) }
        if let x = v["archiveDeletesDrive"] as? Bool { s.archiveDeletesDrive = x }
        if let x = v["openChatPanel"] as? Bool { s.openChatPanel = x }
        if let x = v["micOffWhenZoomMuted"] as? Bool { s.micOffWhenZoomMuted = x }
        if let x = v["silenceStopMinutes"] as? Int { s.silenceStopMinutes = min(600, max(0, x)) }
        if let x = v["driveEnabled"] as? Bool { s.driveEnabled = x }
        if let x = v["driveFolder"] as? String { s.driveFolder = x }
        if let x = v["googleClientID"] as? String { s.googleClientID = x }
        if let x = v["noticeMode"] as? String, let m = Settings.NoticeMode(rawValue: x) { s.noticeMode = m }
        if let x = v["noticeLookback"] as? Int { s.noticeLookback = min(1000, max(1, x)) }
        if let x = v["noticeText"] as? String { s.noticeText = x }
        if let x = v["assistantAccess"] as? Bool { s.assistantAccess = x }
        if let x = v["nicknames"] as? [String] { s.nicknames = Settings.tidy(x) }
        if let x = v["aiEnabled"] as? Bool { s.aiEnabled = x }
        if let x = v["aiProvider"] as? String, let p = AIProvider(rawValue: x) { s.aiProvider = p }
        if let x = v["vocabulary"] as? String { s.vocabulary = Settings.parseTerms(x) }
        try? s.save()
        if let x = v["startMode"] as? String, let mode = Prefs.StartMode(rawValue: x) { Prefs.shared.startMode = mode }
        if let x = v["soundDelay"] as? Double { Prefs.shared.soundDelay = x }
        if let x = v["theme"] as? String { Prefs.shared.theme = x }
        if let a = v["a11y"] as? [String: Any] {
            var cur = Prefs.shared.a11y
            for (k, x) in a { cur[k] = x }
            Prefs.shared.a11y = cur
            applyTextSize()
        }
        if let x = v["autoUpdate"] as? Bool { Updates.shared.autoUpdate = x }
        if let x = v["earlyReleases"] as? Bool { Updates.shared.channel = x ? .early : .regular }
        if let x = v["appearance"] as? String, let a = Appearance(rawValue: x) { Prefs.shared.appearance = a }
        if let x = v["atLogin"] as? Bool { LoginItem.set(x) }
        if let a = v["alert"] as? [String: Any] {
            let p = core.nudge.profile
            if let x = a["sound"] as? String, let snd = Sound(rawValue: x) { p.sound = snd }
            if let x = a["volume"] as? Double { p.volume = x }
            if let x = a["muted"] as? Bool { p.muted = x }
            if let x = a["burstPlays"] as? Int { p.burstPlays = x }
            if let x = a["repeatEvery"] as? Double { p.repeatEvery = x }
            if let x = a["silenceAfter"] as? Double { p.silenceAfter = x }
            if let x = a["speaks"] as? Bool { p.speaks = x }
            if let x = a["phrase"] as? String { p.phrase = x }
            core.nudge.alarm.stop()
        }
    }
}
