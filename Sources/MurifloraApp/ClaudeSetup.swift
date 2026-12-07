import AppKit

/// Connects Muriflora's read-only MCP server (`muriflora-cli mcp`) to Claude, like the permission checks do
/// for macOS: it looks at Claude Code's and Claude Desktop's own config files to see whether Muriflora is
/// set up (and points at this copy of the app), and sets it up when the user clicks.
@MainActor
enum ClaudeSetup {
    enum Status: String { case notInstalled, missing, stale, ready }

    static var cliPath: String { Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/muriflora-cli").path }
    static let name = "muriflora"
    private static let home = FileManager.default.homeDirectoryForCurrentUser

    // MARK: Claude Code (~/.claude.json, user scope; also used by the Code tab in the Claude app)

    static var claudeBinary: String? {
        let candidates = [".local/bin/claude", ".claude/local/claude"].map { home.appendingPathComponent($0).path }
            + ["/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
        if let p = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) { return p }
        // installed somewhere else on the user's PATH: ask a login shell
        let out = run("/bin/zsh", ["-lc", "command -v claude"]).out.trimmingCharacters(in: .whitespacesAndNewlines)
        return out.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: out) ? out : nil
    }

    private static var codeConfig: URL { home.appendingPathComponent(".claude.json") }

    static var codeStatus: Status {
        let config = readJSON(codeConfig)
        guard config != nil || cachedBinary != nil else { return .notInstalled }
        guard let entry = (config?["mcpServers"] as? [String: Any])?[name] as? [String: Any] else { return .missing }
        return entry["command"] as? String == cliPath ? .ready : .stale
    }

    /// `claude mcp add` (the supported way to change Claude Code's config). Returns an error message, or nil.
    static func setUpCode() -> String? {
        guard let claude = claudeBinary else {
            return "Couldn't find the claude command. Install Claude Code (claude.com/claude-code), then try again."
        }
        if codeStatus == .stale { _ = run(claude, ["mcp", "remove", "--scope", "user", name]) }
        let r = run(claude, ["mcp", "add", "--scope", "user", name, "--", cliPath, "mcp"])
        refresh()
        return codeStatus == .ready ? nil : "Claude Code didn't accept it: \(r.err.isEmpty ? r.out : r.err)"
    }

    // MARK: Claude Desktop (~/Library/Application Support/Claude/claude_desktop_config.json)

    private static var desktopConfig: URL { home.appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json") }
    static var desktopInstalled: Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.anthropic.claudefordesktop") != nil
            || FileManager.default.fileExists(atPath: desktopConfig.deletingLastPathComponent().path)
    }

    static var desktopStatus: Status {
        guard desktopInstalled else { return .notInstalled }
        guard let entry = ((readJSON(desktopConfig)?["mcpServers"]) as? [String: Any])?[name] as? [String: Any] else { return .missing }
        return entry["command"] as? String == cliPath ? .ready : .stale
    }

    /// Adds Muriflora under mcpServers, keeping everything else in the file (a copy of the old file is kept
    /// next to it). Claude Desktop reads the file when it starts.
    static func setUpDesktop() -> String? {
        let fm = FileManager.default
        var config: [String: Any] = [:]
        if fm.fileExists(atPath: desktopConfig.path) {
            guard let c = readJSON(desktopConfig) else {
                return "Claude Desktop's config file isn't valid JSON, so it was left alone. Fix it in Claude → Settings → Developer → Edit Config."
            }
            config = c
            let backup = desktopConfig.deletingPathExtension().appendingPathExtension("before-muriflora.json")
            try? fm.removeItem(at: backup)
            try? fm.copyItem(at: desktopConfig, to: backup)
        } else {
            try? fm.createDirectory(at: desktopConfig.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        var servers = config["mcpServers"] as? [String: Any] ?? [:]
        servers[name] = ["command": cliPath, "args": ["mcp"]]
        config["mcpServers"] = servers
        do {
            let data = try JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            try data.write(to: desktopConfig, options: .atomic)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: desktopConfig.path)
        } catch {
            return "Couldn't write Claude Desktop's config: \(error.localizedDescription)"
        }
        refresh()
        return nil
    }

    static var desktopRunning: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: "com.anthropic.claudefordesktop").isEmpty }

    /// Claude Desktop loads MCP servers at launch.
    static func restartDesktop() {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.anthropic.claudefordesktop").first,
              let url = app.bundleURL else { return }
        app.terminate()
        Task {
            for _ in 0..<40 where !app.isTerminated { try? await Task.sleep(for: .milliseconds(250)) }
            try? await NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    // MARK: cached state for the page (read at most every 10 s)

    private static var cached: (Date, Status, Status)?
    private static var cachedBinary: String?
    private static var binaryLooked = false

    static func state() -> (code: Status, desktop: Status) {
        if let c = cached, Date().timeIntervalSince(c.0) < 10 { return (c.1, c.2) }
        if !binaryLooked { binaryLooked = true; cachedBinary = claudeBinary }
        let s = (codeStatus, desktopStatus)
        cached = (Date(), s.0, s.1)
        return s
    }

    static func refresh() { cached = nil; binaryLooked = false; ChatGPTSetup.refresh() }

    /// Something can be set up, and isn't.
    static var needsSetup: Bool {
        let s = state()
        return [s.code, s.desktop].contains { $0 == .missing || $0 == .stale }
    }

    // MARK: helpers

    private static func readJSON(_ url: URL) -> [String: Any]? {
        guard let d = try? Data(contentsOf: url) else { return nil }
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
    }

    static func runTool(_ exe: String, _ args: [String]) -> (out: String, err: String) { run(exe, args) }
    /// A login shell's answer, so commands installed on the user's PATH are found.
    static func shell(_ command: String) -> String { run("/bin/zsh", ["-lc", command]).out }

    private static func run(_ exe: String, _ args: [String]) -> (out: String, err: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        let o = Pipe(), e = Pipe()
        p.standardOutput = o; p.standardError = e
        do { try p.run() } catch { return ("", error.localizedDescription) }
        let out = o.fileHandleForReading.readDataToEndOfFile(), err = e.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (String(decoding: out, as: UTF8.self), String(decoding: err, as: UTF8.self))
    }
}
