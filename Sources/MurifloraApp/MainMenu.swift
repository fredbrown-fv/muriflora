import AppKit
import MurifloraKit

/// The menus at the top of the screen while Muriflora is the active app.
extension AppDelegate {
    func buildMainMenu() -> NSMenu {
        let main = NSMenu()

        // Muriflora
        let app = main.sub("Muriflora")
        app.add("About Muriflora") { [unowned self] in showPage("about") }
        app.add("Check for Updates…", dynamicTitle: {
            Updates.shared.available.map { "\(Updates.shared.updateVerb) \($0.version)…" } ?? "Check for Updates…"
        }) { [unowned self] in
            showPage("about")
            if Updates.shared.available != nil && Updates.shared.canInstall { Updates.shared.install() }
            else if let u = Updates.shared.available { NSWorkspace.shared.open(u.url) }
            else { Task { await Updates.shared.check() } }
        }
        app.sep()
        app.add("Settings…", key: ",") { [unowned self] in showPage("settings") }
        app.sep()
        let services = app.sub("Services")
        NSApp.servicesMenu = services
        app.sep()
        app.std("Hide Muriflora", #selector(NSApplication.hide(_:)), key: "h")
        app.std("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), key: "h", mods: [.command, .option])
        app.std("Show All", #selector(NSApplication.unhideAllApplications(_:)))
        app.sep()
        app.std("Quit Muriflora", #selector(NSApplication.terminate(_:)), key: "q")

        // File
        let file = main.sub("File")
        file.add("Start Recording", key: "r",
                 enabled: { [unowned self] in core.phase == .idle || core.phase == .failed },
                 dynamicTitle: { [unowned self] in core.inMeeting ? "Record This Zoom Meeting" : "Start Recording" }) { [unowned self] in core.start() }
        file.add("Pause Transcribing", key: "p", mods: [.command, .option], enabled: { [unowned self] in core.isRecording && core.phase == .recording },
                 dynamicTitle: { [unowned self] in core.paused ? "Resume Transcribing" : "Pause Transcribing" }) { [unowned self] in
            core.paused ? core.resume() : core.pause()
        }
        file.add("Stop and Write Transcript", key: ".", enabled: { [unowned self] in core.isRecording }) { [unowned self] in core.requestStop() }
        file.add("Live Transcript", key: "l", mods: [.command, .shift], enabled: { [unowned self] in core.isRecording && core.sessionDir != nil }) { [unowned self] in
            showWindow(); if let d = core.sessionDir { web.open(d.lastPathComponent) }
        }
        file.add("Not This Meeting", enabled: { [unowned self] in core.nudge.state == .asking || core.nudge.state == .missed }) { [unowned self] in
            core.nudge.decline(); refresh()
        }
        file.sep()
        file.add("Find Meetings…", key: "f", mods: [.command, .shift]) { [unowned self] in showPage("home"); web.send("focusSearch", [:]) }
        file.add("Open Meetings Folder") { NSWorkspace.shared.open(Paths.root) }
        file.add("Rewrite Notes with Claude", enabled: { [unowned self] in web.openMeetingDir != nil && !web.openMeetingIsLive }) { [unowned self] in
            if let d = web.openMeetingDir { core.rewriteNotes(d) }
        }
        file.add("Show Meeting in Finder", enabled: { [unowned self] in web.openMeetingDir != nil }) { [unowned self] in
            if let d = web.openMeetingDir { NSWorkspace.shared.activateFileViewerSelecting([d]) }
        }
        file.sep()
        file.std("Close Window", #selector(NSWindow.performClose(_:)), key: "w")

        // Edit: these go to the page, so copy and paste work in the transcript and in text boxes
        let edit = main.sub("Edit")
        edit.std("Undo", Selector(("undo:")), key: "z")
        edit.std("Redo", Selector(("redo:")), key: "z", mods: [.command, .shift])
        edit.sep()
        edit.std("Cut", #selector(NSText.cut(_:)), key: "x")
        edit.std("Copy", #selector(NSText.copy(_:)), key: "c")
        edit.std("Paste", #selector(NSText.paste(_:)), key: "v")
        edit.std("Select All", #selector(NSText.selectAll(_:)), key: "a")
        edit.sep()
        edit.add("Find in Meeting", key: "f") { [unowned self] in showWindow(); web.send("focusFilter", [:]) }

        // View
        let view = main.sub("View")
        for (i, v) in [("transcript", "Transcript"), ("withChat", "Transcript + Chat"), ("chat", "Chat"), ("notes", "Notes")].enumerated() {
            view.add(v.1, key: "\(i + 1)", enabled: { [unowned self] in web.openMeetingDir != nil }) { [unowned self] in
                showWindow(); web.send("view", ["view": v.0])
            }
        }
        view.sep()
        let look = view.sub("Appearance")
        for a in Appearance.allCases {
            look.add(a.name, checked: { Prefs.shared.appearance == a }) { [unowned self] in Prefs.shared.appearance = a; refresh() }
        }
        let theme = view.sub("Color Scheme")
        for t in Themes.all {
            theme.add(t.name, checked: { Prefs.shared.theme == t.id }) { [unowned self] in Prefs.shared.theme = t.id; refresh() }
        }
        view.sep()
        view.add("Bigger Text", key: "=") { [unowned self] in web.stepTextSize(0.1) }   // ⌘+ too (the page catches it)
        view.add("Smaller Text", key: "-") { [unowned self] in web.stepTextSize(-0.1) }
        view.add("Actual Text Size", dynamicTitle: { "Actual Text Size (\(Int((Prefs.shared.textSize * 100).rounded()))%)" }) { [unowned self] in web.stepTextSize(0) }
        view.sep()
        view.std("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), key: "f", mods: [.command, .control])

        // Go
        let go = main.sub("Go")
        go.add("Command Palette…", key: "p") { [unowned self] in showWindow(); web.send("palette", [:]) }
        // VS Code's ⇧⌘P works too (shown while ⇧ is held)
        go.add("Command Palette…", key: "p", mods: [.command, .shift]) { [unowned self] in showWindow(); web.send("palette", [:]) }.isAlternate = true
        go.sep()
        go.add("All Meetings", key: "0") { [unowned self] in showPage("home") }
        go.add("Newer Meeting", key: "[") { [unowned self] in showWindow(); web.send("nav", ["to": "newer"]) }
        go.add("Older Meeting", key: "]") { [unowned self] in showWindow(); web.send("nav", ["to": "older"]) }
        go.add("Meeting Being Recorded", key: "l", enabled: { [unowned self] in core.isRecording && core.sessionDir != nil }) { [unowned self] in
            showWindow(); if let d = core.sessionDir { web.open(d.lastPathComponent) }
        }
        go.sep()
        go.add("Settings", key: ",", mods: [.command, .option]) { [unowned self] in showPage("settings") }

        // Window
        let win = main.sub("Window")
        win.std("Minimize", #selector(NSWindow.performMiniaturize(_:)), key: "m")
        win.std("Zoom", #selector(NSWindow.performZoom(_:)))
        win.sep()
        win.add("Muriflora", key: "1", mods: [.command, .option]) { [unowned self] in showWindow() }
        win.sep()
        win.std("Bring All to Front", #selector(NSApplication.arrangeInFront(_:)))
        NSApp.windowsMenu = win

        // Help
        let help = main.sub("Help")
        help.add("About the Name “Muriflora”") { [unowned self] in showPage("about") }
        help.add("Muriflora on GitHub", hidden: { Updates.shared.repoURL == nil }) {
            if let u = Updates.shared.repoURL { NSWorkspace.shared.open(u) }
        }
        help.add("Accessibility Options…") { [unowned self] in showPage("settings"); web.send("settingsCat", ["cat": "access"]) }
        help.add("Keyboard Shortcuts", key: "/") { [unowned self] in showWindow(); web.send("palette", ["mode": "keys"]) }
        help.add("Report a Problem or Idea…") { [unowned self] in showPage("feedback") }
        help.sep()
        help.add("Check Permissions…") { [unowned self] in showPage("settings") }
        help.add("Connect an AI Assistant to Your Meetings…") { [unowned self] in
            ClaudeSetup.refresh(); showPage("settings"); web.send("scrollTo", ["id": "claudeCard"])
        }
        NSApp.helpMenu = help

        return main
    }
}
