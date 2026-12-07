import AppKit
import MurifloraKit

/// Connects Muriflora's MCP server to ChatGPT on the Mac. ChatGPT's Mac app runs local (stdio) MCP servers through
/// Codex, and shares Codex's config file, ~/.codex/config.toml, with the Codex command line: so setting it up there
/// covers both. ChatGPT on the web or a phone can't reach it, on purpose: the server only runs on this Mac.
@MainActor
enum ChatGPTSetup {
    typealias Status = ClaudeSetup.Status
    static let bundleID = "com.openai.chat"
    private static let home = FileManager.default.homeDirectoryForCurrentUser
    static var config: URL { home.appendingPathComponent(".codex/config.toml") }
    static var cliPath: String { ClaudeSetup.cliPath }
    static let name = ClaudeSetup.name

    static var appInstalled: Bool { NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil }
    static var running: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty }

    static var codexBinary: String? {
        let candidates = ["/opt/homebrew/bin/codex", "/usr/local/bin/codex", home.appendingPathComponent(".local/bin/codex").path]
        if let p = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) { return p }
        let out = ClaudeSetup.shell("command -v codex").trimmingCharacters(in: .whitespacesAndNewlines)
        return out.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: out) ? out : nil
    }

    private static var cached: (Date, Status)?
    static var status: Status {
        if let c = cached, Date().timeIntervalSince(c.0) < 10 { return c.1 }
        let s = readStatus()
        cached = (Date(), s)
        return s
    }
    static func refresh() { cached = nil }

    private static func readStatus() -> Status {
        let text = (try? String(contentsOf: config, encoding: .utf8)) ?? ""
        guard appInstalled || !text.isEmpty || FileManager.default.fileExists(atPath: config.deletingLastPathComponent().path) else { return .notInstalled }
        guard let command = CodexConfig.command(in: text) else { return .missing }
        return command == cliPath ? .ready : .stale
    }

    static var tomlSnippet: String { CodexConfig.table(command: cliPath) }
    static var codexAdd: String { "codex mcp add \(name) -- \"\(cliPath)\" mcp" }

    /// With the codex command, its own `codex mcp add`; otherwise Muriflora's table is written into the config
    /// file, keeping everything else (the old file is saved as config.before-muriflora.toml). Returns an error, or nil.
    static func setUp() -> String? {
        refresh()
        if let codex = codexBinary {
            if status == .stale { _ = ClaudeSetup.runTool(codex, ["mcp", "remove", name]) }
            if status != .ready { _ = ClaudeSetup.runTool(codex, ["mcp", "add", name, "--", cliPath, "mcp"]) }
            refresh()
            if status == .ready { return nil }   // otherwise write the file ourselves
        }
        let fm = FileManager.default
        var text = (try? String(contentsOf: config, encoding: .utf8)) ?? ""
        if !text.isEmpty {
            let backup = config.deletingPathExtension().appendingPathExtension("before-muriflora.toml")
            try? fm.removeItem(at: backup)
            try? fm.copyItem(at: config, to: backup)
        } else {
            try? fm.createDirectory(at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        text = CodexConfig.merge(text, command: cliPath)
        do {
            try text.write(to: config, atomically: true, encoding: .utf8)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: config.path)
        } catch {
            return "Couldn't write \(config.path): \(error.localizedDescription)"
        }
        refresh()
        return status == .ready ? nil : "Wrote \(config.path), but couldn't read Muriflora back from it."
    }

    /// ChatGPT loads MCP servers when it starts.
    static func restart() {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first, let url = app.bundleURL else { return }
        app.terminate()
        Task {
            for _ in 0..<40 where !app.isTerminated { try? await Task.sleep(for: .milliseconds(250)) }
            try? await NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }
}
