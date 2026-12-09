import MurifloraKit
import AppKit

/// The window's top strip. WKWebView ignores CSS `-webkit-app-region: drag`, so a native view over the
/// page's empty top band moves the window (and double-click zooms or minimizes, as System Settings says).
final class DragStrip: NSView {
    static let height: CGFloat = 34
    override var mouseDownCanMoveWindow: Bool { true }
    override func mouseDown(with event: NSEvent) {
        guard event.clickCount == 2 else { window?.performDrag(with: event); return }
        switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") ?? "Maximize" {
        case "Minimize": window?.performMiniaturize(nil)
        case "None": break
        default: window?.performZoom(nil)
        }
    }
}

/// Light, dark, or follow the system. The page follows too: WKWebView reports the app's appearance to CSS
/// as `prefers-color-scheme`.
enum Appearance: String, CaseIterable {
    case system, light, dark
    var name: String { ["system": "Match System", "light": "Light", "dark": "Dark"][rawValue]! }

    @MainActor static func apply(_ a: Appearance) {
        switch a {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

/// The color schemes the page offers (App/web/style.css has the colors).
enum Themes {
    static let all: [(id: String, name: String)] = [
        ("beach", "Day at the Beach"), ("sunset", "Sunset Boardwalk"), ("seaglass", "Sea Glass"),
        ("wallflower", "Wallflower Garden"), ("mushroom", "Mushroom Grove"), ("fairy", "Fairy Glen"),
        ("terminal", "Terminal"),
    ]
}

/// Version, and update checks against the GitHub releases of the repository the app was built from
/// (make-app.sh writes it into Info.plist as MurifloraRepo, from the git remote).
@MainActor
final class Updates {
    static let shared = Updates()
    var onChange: (() -> Void)?

    enum Status: Equatable {
        case idle, checking, upToDate, notSetUp, noReleases
        case available(version: String, url: URL, notes: String)
        case failed(String)
    }
    private(set) var status: Status = .idle
    private(set) var lastChecked: Date?

    private func info(_ key: String) -> String { Bundle.main.object(forInfoDictionaryKey: key) as? String ?? "" }
    /// The full version, early releases included ("0.7.0-beta.2"); CFBundleShortVersionString keeps only the numbers.
    var version: String {
        let full = info("MurifloraVersion"), short = info("CFBundleShortVersionString")
        return !full.isEmpty ? full : short.isEmpty ? "dev" : short
    }
    var isEarlyBuild: Bool { version.contains("-") }
    /// "Update to" or, when leaving early releases for an older regular release, "Switch to".
    var updateVerb: String { available.map { Self.newer($0.version, than: version) } == false ? "Switch to" : "Update to" }
    var build: String { info("CFBundleVersion") }
    var commit: String { info("MurifloraCommit") }
    var repo: String { info("MurifloraRepo") }
    var repoURL: URL? { repo.isEmpty ? nil : URL(string: "https://github.com/\(repo)") }

    var available: (version: String, url: URL)? {
        if case let .available(v, u, _) = status { return (v, u) }
        return nil
    }

    var statusText: String {
        switch status {
        case .idle: return ""
        case .checking: return "Checking…"
        case .upToDate: return "You're up to date."
        case .notSetUp: return "Update checks start once this app's code is on GitHub: make-app.sh reads the repository from the git remote."
        case .noReleases: return "No releases are published on GitHub yet."
        case let .available(v, _, _):
            return Self.newer(v, than: version) ? "Version \(v) is available." : "You're on an early release. Version \(v) is the current regular release."
        case let .failed(e): return "Couldn't check for updates: \(e)"
        }
    }

    var notes: String { if case let .available(_, _, n) = status { return n }; return "" }

    /// A published release on this Mac's channel (regular, or early too).
    struct Release {
        let version: String, tag: String, url: URL, notes: String, date: Date?, early: Bool
    }
    /// The channel's recent releases, newest first: what's new since yours, and earlier ones to go back to.
    private(set) var releases: [Release] = []
    /// Releases after yours, up to the one offered: their notes together say everything you'd get.
    var whatsNew: [Release] {
        guard let a = available, Self.newer(a.version, than: version) else { return releases.filter { $0.version == available?.version } }
        return releases.filter { Self.newer($0.version, than: version) && !Self.newer($0.version, than: a.version) }
    }

    /// Regular releases, or early releases too (GitHub "pre-releases"). Early releases come first to the people who
    /// opt in, so new work can be tried before everyone gets it; each one is later published again as a regular release.
    enum Channel: String { case regular, early }
    var channel: Channel {
        get { Channel(rawValue: AppDefaults.store.string(forKey: "updateChannel") ?? "") ?? .regular }
        set { AppDefaults.store.set(newValue.rawValue, forKey: "updateChannel"); onChange?(); Task { await check() } }
    }

    func check() async {
        guard !repo.isEmpty, let api = URL(string: "https://api.github.com/repos/\(repo)/releases?per_page=30") else {
            status = .notSetUp; onChange?(); return
        }
        status = .checking; onChange?()
        var req = URLRequest(url: api, timeoutInterval: 20)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("Muriflora-update-check", forHTTPHeaderField: "User-Agent")
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            lastChecked = Date()
            if code == 404 { status = .noReleases; onChange?(); return }
            guard code == 200, let list = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
                status = .failed("GitHub answered \(code)."); onChange?(); return
            }
            let releases = list.filter { $0["draft"] as? Bool != true && $0["tag_name"] is String }
            let dates = ISO8601DateFormatter()
            self.releases = releases.filter { channel == .early || $0["prerelease"] as? Bool != true }
                .sorted { Self.newer(Self.ver($0), than: Self.ver($1)) }
                .prefix(15)
                .map { r in
                    Release(version: Self.ver(r), tag: r["tag_name"] as? String ?? "", url: URL(string: r["html_url"] as? String ?? "") ?? repoURL!,
                            notes: r["body"] as? String ?? "", date: (r["published_at"] as? String).flatMap { dates.date(from: $0) },
                            early: r["prerelease"] as? Bool == true)
                }
            let pick = { (early: Bool) in
                releases.filter { early || $0["prerelease"] as? Bool != true }
                    .max { Self.newer(Self.ver($1), than: Self.ver($0)) }
            }
            guard let j = pick(channel == .early) else { status = .noReleases; onChange?(); return }
            let latest = Self.ver(j)
            latestTag = j["tag_name"] as? String ?? ""
            let page = URL(string: j["html_url"] as? String ?? "") ?? repoURL!
            let notes = j["body"] as? String ?? ""
            if Self.newer(latest, than: version) {
                status = .available(version: latest, url: page, notes: notes)
            } else if channel == .regular, isEarlyBuild, latest != version, j["prerelease"] as? Bool != true {
                // left early releases: offer the regular release, even though it's older
                status = .available(version: latest, url: page, notes: notes)
            } else {
                status = .upToDate
            }
        } catch {
            status = .failed(error.localizedDescription)
        }
        onChange?()
    }

    // MARK: installing an update

    /// The git checkout this app was built from (make-app.sh writes it into Info.plist). Updating means
    /// fast-forwarding it to the release tag and running make-app.sh again, which reinstalls and re-signs the app.
    var source: String { info("MurifloraSource") }
    var canInstall: Bool {
        let fm = FileManager.default
        return !source.isEmpty && fm.fileExists(atPath: source + "/.git") && fm.isExecutableFile(atPath: source + "/tools/make-app.sh")
    }
    private var latestTag = ""
    private(set) var installing: String?
    private(set) var installError: String?

    /// Off by default, so a release can't reach anyone's Mac without them choosing to install it (if the
    /// GitHub account were ever compromised). When on, a newer release installs itself while nothing is recorded.
    var autoUpdate: Bool {
        get { AppDefaults.store.object(forKey: "autoUpdate") as? Bool ?? false }
        set { AppDefaults.store.set(newValue, forKey: "autoUpdate"); onChange?() }
    }

    static var logURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Muriflora/update.log")
    }

    /// Called every minute: installs an available update when auto-update is on and the app is idle.
    /// A version that failed to install is tried again only after a day, so a broken build can't loop.
    func autoInstallIfReady(idle: Bool) {
        guard autoUpdate, idle, installing == nil, canInstall, let v = available?.version else { return }
        // went back to an earlier release: don't put back the one that was left; a newer one installs as usual
        if let skip = AppDefaults.store.string(forKey: "skipThrough"), !Self.newer(v, than: skip) { return }
        let failed = AppDefaults.store.dictionary(forKey: "updateFailed") as? [String: Double] ?? [:]
        if let t = failed[v], Date().timeIntervalSince1970 - t < 24 * 3600 { return }
        install()
    }

    func install() {
        guard let v = available?.version else { return }
        install(version: v, tag: latestTag.isEmpty ? "v" + v : latestTag)
    }

    /// Installs any release from the list, earlier ones included (a release that broke something can be left).
    func install(release v: String) {
        guard let r = releases.first(where: { $0.version == v }) else { return }
        if let newest = releases.first?.version, Self.newer(newest, than: v) {
            AppDefaults.store.set(newest, forKey: "skipThrough")   // going back: automatic updates leave it there
        } else {
            AppDefaults.store.removeObject(forKey: "skipThrough")
        }
        install(version: r.version, tag: r.tag)
    }

    /// True while a recording is going or its transcript is being written (set by the app delegate). An install
    /// asked for then waits; so does the restart at the end of one, if a meeting started while it was building.
    var busy: () -> Bool = { false }
    /// A version asked for while recording: it installs once the recording ends.
    private(set) var waiting: String?
    private var waitingTag = ""
    /// The new build is in place but a recording started meanwhile: reopen once it ends.
    private(set) var relaunchWaiting = false

    /// Called every few seconds: starts a waiting install, or the waiting restart, once nothing is recorded.
    func whenIdle() {
        guard !busy() else { return }
        if relaunchWaiting { relaunch(); return }
        if let v = waiting { waiting = nil; install(version: v, tag: waitingTag) }
    }

    func cancelWaiting() { waiting = nil; onChange?() }

    func install(version v: String, tag: String) {
        guard installing == nil, !relaunchWaiting else { return }
        // never mid-recording: the update replaces the recorder's own files and reopens the app
        if busy() { waiting = v; waitingTag = tag; installError = nil; onChange?(); return }
        guard canInstall else { return }
        waiting = nil
        installing = v; installError = nil; onChange?()
        let src = source, log = Self.logURL
        Task.detached {
            try? FileManager.default.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: log.path) { FileManager.default.createFile(atPath: log.path, contents: nil) }
            let out = try? FileHandle(forWritingTo: log)
            out?.seekToEndOfFile()
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/zsh")
            p.arguments = ["-lc", """
                set -e
                echo "== $(date): updating to $TAG"
                cd "$SRC"
                git fetch --quiet --tags --force origin
                # the copy is Muriflora's own: move it to the release, early or regular, ahead or behind
                git checkout --quiet --force -B main "refs/tags/$TAG"
                tools/make-app.sh
                """]
            p.environment = ProcessInfo.processInfo.environment.merging(["SRC": src, "TAG": tag]) { $1 }
            p.standardOutput = out; p.standardError = out
            var ok = false
            if (try? p.run()) != nil { p.waitUntilExit(); ok = p.terminationStatus == 0 }
            try? out?.close()
            await MainActor.run {
                if !ok { Updates.shared.installFailed(v) }
                else if Updates.shared.busy() {   // a meeting started while it built: reopen after the recording
                    Updates.shared.installing = nil
                    Updates.shared.relaunchWaiting = true
                    Updates.shared.onChange?()
                } else { Updates.shared.relaunch() }
            }
        }
    }

    private func installFailed(_ v: String) {
        var failed = AppDefaults.store.dictionary(forKey: "updateFailed") as? [String: Double] ?? [:]
        failed[v] = Date().timeIntervalSince1970
        AppDefaults.store.set(failed, forKey: "updateFailed")
        installing = nil
        installError = "Couldn't install \(v). The details are in ~/Library/Logs/Muriflora/update.log."
        onChange?()
    }

    /// The new build is already in place: quit, and open it again once this process has gone.
    private func relaunch() {
        let pid = ProcessInfo.processInfo.processIdentifier
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while kill -0 \(pid) 2>/dev/null; do sleep 0.3; done; open \"$APP\""]
        p.environment = ["APP": Bundle.main.bundlePath]
        try? p.run()
        NSApp.terminate(nil)
    }

    private static func ver(_ release: [String: Any]) -> String {
        (release["tag_name"] as? String ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
    }

    static func newer(_ a: String, than b: String) -> Bool { Versions.newer(a, than: b) }
}

/// A menu item that runs a closure, with its title, checkmark and enabled state worked out when shown
/// (and when its shortcut is pressed).
@MainActor
final class MenuAction: NSObject, NSMenuItemValidation {
    let run: () -> Void
    var enabled: () -> Bool = { true }
    var title: (() -> String)?
    var checked: (() -> Bool)?
    var hidden: (() -> Bool)?
    init(_ run: @escaping () -> Void) { self.run = run }
    @objc func fire(_ sender: Any?) { run() }
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if let t = title { item.title = t() }
        if let c = checked { item.state = c() ? .on : .off }
        if let h = hidden { item.isHidden = h() }
        return enabled()
    }
}

@MainActor
extension NSMenu {
    @discardableResult
    func add(_ title: String, key: String = "", mods: NSEvent.ModifierFlags = .command,
             enabled: (() -> Bool)? = nil, dynamicTitle: (() -> String)? = nil, checked: (() -> Bool)? = nil,
             hidden: (() -> Bool)? = nil, _ run: @escaping () -> Void) -> NSMenuItem {
        let a = MenuAction(run)
        if let enabled { a.enabled = enabled }
        a.title = dynamicTitle; a.checked = checked; a.hidden = hidden
        let item = NSMenuItem(title: title, action: #selector(MenuAction.fire(_:)), keyEquivalent: key)
        item.keyEquivalentModifierMask = mods
        item.target = a
        item.representedObject = a   // keeps the target alive
        addItem(item)
        return item
    }

    /// A standard item that goes to whatever has focus (text editing in the page, window commands).
    @discardableResult
    func std(_ title: String, _ action: Selector, key: String = "", mods: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = mods
        addItem(item)
        return item
    }

    func sub(_ title: String) -> NSMenu {
        let m = NSMenu(title: title)
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = m
        addItem(item)
        return m
    }

    func sep() { addItem(.separator()) }
}
