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
    var version: String { info("CFBundleShortVersionString").isEmpty ? "dev" : info("CFBundleShortVersionString") }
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
        case let .available(v, _, _): return "Version \(v) is available."
        case let .failed(e): return "Couldn't check for updates: \(e)"
        }
    }

    var notes: String { if case let .available(_, _, n) = status { return n }; return "" }

    func check() async {
        guard !repo.isEmpty, let api = URL(string: "https://api.github.com/repos/\(repo)/releases/latest") else {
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
            guard code == 200, let j = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tag = j["tag_name"] as? String else { status = .failed("GitHub answered \(code)."); onChange?(); return }
            let latest = tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
            let page = URL(string: j["html_url"] as? String ?? "") ?? repoURL!
            status = Self.newer(latest, than: version) ? .available(version: latest, url: page, notes: j["body"] as? String ?? "") : .upToDate
        } catch {
            status = .failed(error.localizedDescription)
        }
        onChange?()
    }

    /// "0.10" is newer than "0.9".
    static func newer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }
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
