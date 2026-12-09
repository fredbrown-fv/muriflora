import AppKit
import MurifloraKit
import ServiceManagement
import WebKit

/// Muriflora: a regular app (Dock, ⌘Tab) with a menu-bar item that flashes when a meeting isn't recorded.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let core = Core()
    var window: NSWindow!
    var web: WebUI!
    var status: StatusItemController!
    private var timer: Timer?
    private(set) var safeMode = false

    func leaveSafeMode() { safeMode = false }

    func applicationDidFinishLaunching(_ note: Notification) {
        // `Muriflora --print-diagnostics`: what Report a Problem would include, for checking or for support
        if CommandLine.arguments.contains("--print-diagnostics") {
            core.reloadIndex()
            print(Feedback.diagnostics(core: core)); exit(0)
        }
        // regression tests (tools/regress.sh) run their own copy beside yours, with their own folder and preferences
        let testing = AppRegress.on
        if testing { Prefs.shared.startMode = .off }
        // one copy only (login, the Dock and the crash-restart agent can all start it)
        let mine = ProcessInfo.processInfo.processIdentifier
        if !testing, let other = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
            .first(where: { $0.processIdentifier != mine }) {
            other.activate()
            exit(0)
        }
        if !testing {
            safeMode = LaunchGuard.checkCrashLoop()
            LoginItem.migrate()
        }
        Appearance.apply(Prefs.shared.appearance)

        web = WebUI(core: core)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 760),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        window.title = "Muriflora"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.minSize = NSSize(width: 820, height: 520)
        // the page fills the window; a native strip over its empty top band lets you drag the window
        let content = NSView(frame: window.contentRect(forFrameRect: window.frame))
        web.view.frame = content.bounds
        web.view.autoresizingMask = [.width, .height]
        content.addSubview(web.view)
        let strip = DragStrip(frame: NSRect(x: 0, y: content.bounds.height - DragStrip.height, width: content.bounds.width, height: DragStrip.height))
        strip.autoresizingMask = [.width, .minYMargin]
        content.addSubview(strip)
        window.contentView = content
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.setFrameAutosaveName("MurifloraMain")
        if window.frame.origin == .zero { window.center() }

        status = StatusItemController(symbolName: "camera.macro", accessibilityLabel: "Muriflora", tint: NSColor(red: 0.05, green: 0.6, blue: 0.65, alpha: 1))
        status.menuProvider = { [unowned self] in self.menu() }

        core.onChange = { [weak self] in self?.refresh() }
        // the chat note needs an answer: bring the window up without taking the keyboard from Zoom
        core.onNoticeNeeded = { [weak self] in
            guard let self else { return }
            NSApp.setActivationPolicy(.regular)
            window.orderFrontRegardless()
        }
        Updates.shared.onChange = { [weak self] in self?.refresh() }
        Updates.shared.busy = { [weak self] in self.map { $0.core.isRecording || $0.core.phase == .finishing } ?? false }
        NSApp.mainMenu = buildMainMenu()
        core.reloadIndex()
        core.runArchive()
        if testing { Task { exit(await AppRegress.run(self) ? 0 : 1) }; return }
        core.recoverOnLaunch(safeMode: safeMode)
        if safeMode {
            core.nudge.problem("Muriflora keeps crashing, so automatic recording is paused.")
            core.problem = "Muriflora restarted several times after crashing, so it won't resume or start recordings by itself until you click Resume in Settings."
        }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.core.runArchive() }
        }
        Task { await core.uploadPending() }
        // look for a new version shortly after launch, then once a day
        Timer.scheduledTimer(withTimeInterval: 15, repeats: false) { _ in Task { @MainActor in await Updates.shared.check() } }
        Timer.scheduledTimer(withTimeInterval: 24 * 3600, repeats: true) { _ in Task { @MainActor in await Updates.shared.check() } }
        if !LaunchGuard.launchedAtLogin { showWindow() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showWindow()
        return true
    }

    func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        if core.isRecording {
            let a = NSAlert()
            a.messageText = "A meeting is being recorded"
            a.informativeText = "Quitting keeps the recorder running: it finishes by itself when the Zoom meeting ends, and Muriflora picks it up again when you reopen it."
            a.addButton(withTitle: "Quit")
            a.addButton(withTitle: "Stop recording and quit")
            a.addButton(withTitle: "Cancel")
            switch a.runModal() {
            case .alertSecondButtonReturn: core.stop()
            case .alertThirdButtonReturn: return .terminateCancel
            default: break
            }
        }
        LaunchGuard.cleanExit()
        return .terminateNow
    }

    func showWindow() {
        NSApp.setActivationPolicy(.regular)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    /// Brings the window forward on one of the page's screens: home, settings, about.
    func showPage(_ page: String) {
        showWindow()
        web.send("route", ["page": page])
    }

    private var tickCount = 0
    private func tick() {
        tickCount += 1
        if safeMode {
            core.nudge.alarm.stop()
        } else {
            core.tick()
        }
        if tickCount % 2 == 0 { web.tick() }
        if tickCount % 5 == 0 { Updates.shared.whenIdle() }
        if tickCount % 60 == 0 {   // a quiet moment to install an update: nothing recording, no meeting on
            Updates.shared.autoInstallIfReady(idle: !safeMode && core.phase == .idle && !core.inMeeting && core.nudge.state == .quiet)
        }
        refreshStatus()
    }

    func refresh() {
        web.pushState()
        refreshStatus()
    }

    private func refreshStatus() {
        let n = core.nudge
        func clock() -> [TitlePart] {
            guard let s = core.startedAt else { return [] }
            let t = Int(Date().timeIntervalSince(s))
            return [.time(t >= 3600 ? "\(t / 3600)h\(String(format: "%02d", t / 60 % 60))" : String(format: "%d:%02d", t / 60, t % 60))]
        }
        switch n.state {
        case .recording:
            if core.paused { status.update(title: [.text("Paused")], detail: "Transcription paused", level: .idle); break }
            status.update(title: clock(), detail: core.talking.isEmpty ? "Recording" : "Recording · \(core.talking) is talking", level: .idle)
        case .asking:
            status.update(title: "Rec?", detail: "A Zoom meeting is on and isn't being recorded. Click for options.", level: .attention)
        case .missed:
            status.update(title: "Off", detail: "This Zoom meeting isn't being recorded.", level: .missed)
        case .problem:
            status.update(title: "!", detail: n.problemText ?? "", level: .missed)
        case .snoozed:
            status.update(title: n.snooze.title, detail: n.snooze.detail, level: .idle)
        case .quiet:
            status.update(title: core.phase == .finishing ? "…" : "", detail: core.phase == .finishing ? "Writing the transcript" : "Muriflora", level: .idle)
        }
    }

    private func menu() -> NSMenu {
        let b = MenuBuilder()
        let n = core.nudge
        if core.isRecording {
            if core.paused {
                b.label("Paused: nothing is being transcribed", symbol: "pause.circle.fill")
            } else {
                b.label(core.talking.isEmpty ? "Recording" : "Recording · \(core.talking) talking", symbol: "record.circle.fill")
            }
            b.action("Live transcript", symbol: "text.bubble") { [unowned self] in showWindow(); if let d = core.sessionDir { web.open(d.lastPathComponent) } }
            if core.paused {
                b.action("Resume transcribing", symbol: "play.circle") { [unowned self] in core.resume() }
            } else {
                b.action("Pause", symbol: "pause.circle") { [unowned self] in core.pause() }
            }
            b.action("Stop and write transcript", symbol: "stop.circle") { [unowned self] in core.requestStop() }
            if core.notice != .posted && core.notice != .posting {
                b.action(core.notice.alreadyText ?? "Tell people: post a note in Zoom's chat", symbol: "text.bubble.badge.clock") { [unowned self] in core.postNotice() }
            }
        } else if core.phase == .finishing {
            b.label("Writing the transcript…", symbol: "ellipsis.circle")
            if let s = core.stopStarted, Date().timeIntervalSince(s) > 90 {
                b.action("Force stop and finish from the audio", symbol: "xmark.octagon") { [unowned self] in core.forceStop() }
            }
        } else {
            b.action(core.inMeeting ? "Record this Zoom meeting" : "Start recording", symbol: "record.circle") { [unowned self] in core.start() }
            if n.state == .asking || n.state == .missed {
                b.action("Not this meeting", symbol: "bell.slash") { n.decline(); self.refreshStatus() }
            }
        }
        if let p = n.problemText {
            b.separator()
            b.label(truncate(p, 70), symbol: "exclamationmark.triangle")
            b.action("Dismiss", symbol: "xmark") { [unowned self] in n.clearProblem(); core.problem = nil; refresh() }
        }
        b.separator()
        b.action("Open Muriflora", symbol: "macwindow", key: "o") { [unowned self] in showWindow() }
        b.action("Find meetings…", symbol: "magnifyingglass") { [unowned self] in showPage("home"); web.send("focusSearch", [:]) }
        b.separator()
        b.choice("When a Zoom meeting starts", symbol: "bell", options: [
            ("Flash and beep until I start recording", Prefs.StartMode.ask),
            ("Start recording automatically", Prefs.StartMode.auto),
            ("Do nothing", Prefs.StartMode.off),
        ], selected: Prefs.shared.startMode) { [unowned self] m in Prefs.shared.startMode = m; refresh() }
        b.action(n.profile.muted ? "Unmute alert sounds" : "Mute alert sounds (flash only)", symbol: n.profile.muted ? "speaker.wave.2" : "speaker.slash") {
            n.profile.muted.toggle(); n.alarm.stop()
        }
        b.snooze(n.snooze) { [unowned self] in refreshStatus() }
        b.action("Settings…", symbol: "gearshape", key: ",") { [unowned self] in showPage("settings") }
        b.separator()
        if let u = Updates.shared.available {
            if let v = Updates.shared.installing {
                b.label("Installing Muriflora \(v)…", symbol: "arrow.down.circle")
            } else {
                b.action("\(Updates.shared.updateVerb) Muriflora \(u.version)…", symbol: "arrow.down.circle") {
                    if Updates.shared.canInstall { Updates.shared.install() } else { NSWorkspace.shared.open(u.url) }
                }
            }
        }
        b.action("Report a Problem or Idea…", symbol: "exclamationmark.bubble") { [unowned self] in showPage("feedback") }
        b.action("About Muriflora", symbol: "info.circle") { [unowned self] in showPage("about") }
        b.action("Quit Muriflora", key: "q") { NSApp.terminate(nil) }
        return b.menu
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.orderOut(nil)
        return false
    }
}

/// Open at login, and automatic restart if the app crashes: a launch agent inside the app bundle
/// (KeepAlive only on a crash, so quitting stays quit; launchd waits 30 s between restarts).
enum LoginItem {
    static let agent = SMAppService.agent(plistName: "local.muriflora.agent.plist")

    static var enabled: Bool { agent.status == .enabled }

    static func set(_ on: Bool) {
        if on { try? agent.register() } else { try? agent.unregister() }
    }

    /// Earlier builds used a plain login item; switch to the agent once.
    static func migrate() {
        if SMAppService.mainApp.status == .enabled { try? SMAppService.mainApp.unregister() }
        if !AppDefaults.store.bool(forKey: "agentAsked") {
            AppDefaults.store.set(true, forKey: "agentAsked")
            set(true)
        }
    }
}

/// Notices when the app keeps crashing, so it stops trying to resume recordings automatically.
enum LaunchGuard {
    static var launchedAtLogin: Bool { ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] == "local.muriflora.agent" }

    /// true = safe mode (3+ unclean exits in 10 minutes).
    static func checkCrashLoop() -> Bool {
        let d = AppDefaults.store
        var crashes = (d.array(forKey: "crashTimes") as? [Double]) ?? []
        if d.object(forKey: "running") as? Bool == true { crashes.append(Date().timeIntervalSince1970) }
        crashes = crashes.filter { Date().timeIntervalSince1970 - $0 < 600 }
        d.set(crashes, forKey: "crashTimes")
        d.set(true, forKey: "running")
        return crashes.count >= 3 && !d.bool(forKey: "safeModeOverride")
    }

    static func cleanExit() { AppDefaults.store.set(false, forKey: "running") }

    static func leaveSafeMode() {
        AppDefaults.store.set([Double](), forKey: "crashTimes")
    }
}
