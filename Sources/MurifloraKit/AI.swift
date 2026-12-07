import Foundation

/// The AI assistants Muriflora can use to clean up a transcript and write notes. Each one runs as its own
/// command-line tool on this Mac, signed in with the user's own account: Muriflora never holds a key or password.
public enum AIProvider: String, Codable, CaseIterable, Sendable {
    case claude, codex, gemini

    public var name: String {
        switch self {
        case .claude: return "Claude"
        case .codex: return "ChatGPT (Codex)"
        case .gemini: return "Gemini"
        }
    }

    /// The company the transcript goes to.
    public var company: String {
        switch self {
        case .claude: return "Anthropic"
        case .codex: return "OpenAI"
        case .gemini: return "Google"
        }
    }

    public var command: String {
        switch self {
        case .claude: return "claude"
        case .codex: return "codex"
        case .gemini: return "gemini"
        }
    }

    /// How to get the command, for the settings page.
    public var installHint: String {
        switch self {
        case .claude: return "Install Claude Code (claude.com/claude-code) and sign in once by running claude."
        case .codex: return "Install the ChatGPT app or the Codex command line, then sign in once with codex login."
        case .gemini: return "Install the Gemini command line (github.com/google-gemini/gemini-cli) and sign in once by running gemini."
        }
    }

    /// Where each tool usually lives, besides PATH.
    var usualPlaces: [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let common = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "\(home)/.npm-global/bin", "\(home)/.bun/bin"]
        switch self {
        case .claude: return (common + ["\(home)/.claude/local"]).map { "\($0)/claude" }
        case .codex: return common.map { "\($0)/codex" }
            + ["/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
               "\(home)/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"]
        case .gemini: return common.map { "\($0)/gemini" }
        }
    }

    /// The tool's path: PATH, the usual places, then your shell's PATH (apps don't get the one Terminal has).
    public func path() -> String? {
        let fm = FileManager.default
        let envPath = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map { "\($0)/\(command)" }
        if let p = (envPath + usualPlaces).first(where: { fm.isExecutableFile(atPath: $0) }) { return p }
        for flags in ["-lc", "-ilc"] {
            let out = AI.run("/bin/zsh", [flags, "command -v \(command)"], timeout: 5).trimmingCharacters(in: .whitespacesAndNewlines)
            if let line = out.split(separator: "\n").last.map(String.init), line.hasPrefix("/"), fm.isExecutableFile(atPath: line) { return line }
        }
        return nil
    }

    /// Which assistants are on this Mac now. Takes a moment (it may ask your shell): don't call on the main thread.
    public static func available() -> [AIProvider: String] {
        var out: [AIProvider: String] = [:]
        for p in allCases { if let path = p.path() { out[p] = path } }
        return out
    }
}

/// What one request used, as the tool reported it.
public struct AIUsage: Codable, Equatable, Sendable {
    public var inputTokens: Int?
    public var outputTokens: Int?
    public var model: String?
    public var total: Int? { inputTokens == nil && outputTokens == nil ? nil : (inputTokens ?? 0) + (outputTokens ?? 0) }
    public init(inputTokens: Int? = nil, outputTokens: Int? = nil, model: String? = nil) {
        self.inputTokens = inputTokens; self.outputTokens = outputTokens; self.model = model
    }
}

/// One AI step on a meeting, kept in the meeting's ai.json so it's clear what AI did, with what, and when.
public struct AIRun: Codable, Equatable, Sendable {
    public enum Task: String, Codable, Sendable { case cleanup, notes }
    public var task: Task
    public var provider: AIProvider
    public var at: Date
    public var usage: AIUsage
    /// cleanup: how many words were fixed
    public var fixes: Int?
    public init(task: Task, provider: AIProvider, at: Date, usage: AIUsage, fixes: Int? = nil) {
        self.task = task; self.provider = provider; self.at = at; self.usage = usage; self.fixes = fixes
    }

    public static func load(_ dir: URL) -> [AIRun] {
        guard let d = try? Data(contentsOf: dir.appendingPathComponent("ai.json")) else { return [] }
        return (try? JSONDecoder.muriflora.decode([AIRun].self, from: d)) ?? []
    }

    /// Adds a run, replacing an earlier one of the same task (a re-run of the notes replaces the old record).
    public static func record(_ run: AIRun, in dir: URL) throws {
        var runs = load(dir).filter { $0.task != run.task }
        runs.append(run)
        try JSONEncoder.muriflora.encode(runs).write(to: dir.appendingPathComponent("ai.json"), options: .atomic)
    }
}

public struct AIError: LocalizedError { public let errorDescription: String?; public init(_ m: String) { errorDescription = m } }

public enum AI {
    /// One text-in, text-out request. `system` is the fixed instructions; `prompt` (the meeting) goes through
    /// stdin, never on the command line where other programs could see it.
    public static func ask(_ provider: AIProvider, system: String, prompt: String) throws -> (text: String, usage: AIUsage) {
        guard let tool = provider.path() else {
            throw AIError("Couldn't find the \(provider.command) command for \(provider.name). \(provider.installHint)")
        }
        // a new empty folder: no project's instruction files (CLAUDE.md, AGENTS.md, GEMINI.md) get picked up,
        // and there's nothing in it for a tool to read
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("muriflora-ai-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let model = ProcessInfo.processInfo.environment["MURIFLORA_AI_MODEL"].flatMap { $0.isEmpty ? nil : $0 }
            ?? (provider == .claude ? ProcessInfo.processInfo.environment["MURIFLORA_CLAUDE_MODEL"].flatMap { $0.isEmpty ? nil : $0 } : nil)

        var args: [String]
        var input = prompt
        switch provider {
        case .claude:
            args = ["-p", "--output-format", "json", "--system-prompt", system,
                    "--tools", "",                // text in, text out: no file, shell or web access
                    "--strict-mcp-config",        // no MCP servers
                    "--disable-slash-commands",   // no skills
                    "--no-session-persistence"]   // not saved as a Claude Code session
        case .codex:
            // Codex has no "no tools" switch: read-only sandbox, no user config (so no MCP servers), nothing saved
            args = ["exec", "--json", "--ephemeral", "--skip-git-repo-check", "--sandbox", "read-only",
                    "--ignore-user-config", "--color", "never", "-C", work.path, system]
        case .gemini:
            args = ["-p", system, "--output-format", "json"]
            input = prompt
        }
        if let model { args += provider == .codex ? ["-m", model] : ["--model", model] }

        let (status, out, err) = try exec(tool, args, input: input, cwd: work)
        guard status == 0 else {
            let msg = (err.isEmpty ? out : err).trimmingCharacters(in: .whitespacesAndNewlines)
            throw AIError("\(provider.command) stopped with an error (\(status)): \(String(msg.suffix(600)))")
        }
        let result: (text: String, usage: AIUsage)
        switch provider {
        case .claude: result = parseClaude(out)
        case .codex: result = parseCodex(out)
        case .gemini: result = parseGemini(out)
        }
        guard !result.text.isEmpty else { throw AIError("\(provider.name) gave an empty answer.") }
        return result
    }

    // MARK: reading each tool's answer

    static func json(_ s: String) -> [String: Any]? {
        guard let a = s.firstIndex(of: "{"), let b = s.lastIndex(of: "}"), a < b else { return nil }
        return (try? JSONSerialization.jsonObject(with: Data(s[a...b].utf8))) as? [String: Any]
    }
    static func int(_ v: Any?) -> Int? { (v as? Int) ?? (v as? Double).map { Int($0) } }

    /// `claude -p --output-format json`: {"result": "...", "usage": {...}, "modelUsage": {"model-id": ...}}
    public static func parseClaude(_ out: String) -> (text: String, usage: AIUsage) {
        guard let d = json(out) else { return (out.trimmingCharacters(in: .whitespacesAndNewlines), AIUsage()) }
        let u = d["usage"] as? [String: Any] ?? [:]
        let input = ["input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens"].compactMap { int(u[$0]) }
        let model = (d["modelUsage"] as? [String: Any])?.keys.sorted().first
        return ((d["result"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                AIUsage(inputTokens: input.isEmpty ? nil : input.reduce(0, +), outputTokens: int(u["output_tokens"]), model: model))
    }

    /// `codex exec --json`: one event per line; the answer is the last agent_message, the tokens in turn.completed.
    public static func parseCodex(_ out: String) -> (text: String, usage: AIUsage) {
        var text = "", inTok = 0, outTok = 0, sawUsage = false
        var model: String?
        for line in out.split(separator: "\n") {
            guard let d = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else { continue }
            if let item = d["item"] as? [String: Any], item["type"] as? String == "agent_message", let t = item["text"] as? String { text = t }
            if d["type"] as? String == "turn.completed", let u = d["usage"] as? [String: Any] {
                sawUsage = true
                inTok += int(u["input_tokens"]) ?? 0
                outTok += int(u["output_tokens"]) ?? 0
            }
            if let m = d["model"] as? String { model = m }
        }
        return (text.trimmingCharacters(in: .whitespacesAndNewlines),
                sawUsage ? AIUsage(inputTokens: inTok, outputTokens: outTok, model: model) : AIUsage(model: model))
    }

    /// `gemini -p --output-format json`: {"response": "...", "stats": {"models": {"name": {"tokens": {...}}}}}
    public static func parseGemini(_ out: String) -> (text: String, usage: AIUsage) {
        guard let d = json(out) else { return (out.trimmingCharacters(in: .whitespacesAndNewlines), AIUsage()) }
        let models = (d["stats"] as? [String: Any])?["models"] as? [String: Any] ?? [:]
        var inTok = 0, outTok = 0, saw = false
        for (_, m) in models {
            guard let t = (m as? [String: Any])?["tokens"] as? [String: Any] else { continue }
            saw = true
            inTok += int(t["prompt"]) ?? int(t["input"]) ?? 0
            outTok += (int(t["candidates"]) ?? int(t["output"]) ?? 0) + (int(t["thoughts"]) ?? 0)
        }
        return ((d["response"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                saw ? AIUsage(inputTokens: inTok, outputTokens: outTok, model: models.keys.sorted().first) : AIUsage(model: models.keys.sorted().first))
    }

    // MARK: running a tool

    /// Runs a tool, writing `input` to its stdin, and waits (up to 10 minutes).
    static func exec(_ tool: String, _ args: [String], input: String, cwd: URL) throws -> (Int32, String, String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = args
        process.currentDirectoryURL = cwd
        let inPipe = Pipe(), outPipe = Pipe(), errPipe = Pipe()
        process.standardInput = inPipe
        process.standardOutput = outPipe
        process.standardError = errPipe
        try process.run()
        // read on other threads so a big answer can't deadlock against the input being written
        var outData = Data(), errData = Data()
        let group = DispatchGroup()
        group.enter(); DispatchQueue.global().async { outData = outPipe.fileHandleForReading.readDataToEndOfFile(); group.leave() }
        group.enter(); DispatchQueue.global().async { errData = errPipe.fileHandleForReading.readDataToEndOfFile(); group.leave() }
        inPipe.fileHandleForWriting.write(Data(input.utf8))
        try? inPipe.fileHandleForWriting.close()
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async { process.waitUntilExit(); done.signal() }
        if done.wait(timeout: .now() + 600) == .timedOut {
            process.terminate()
            throw AIError("\(URL(fileURLWithPath: tool).lastPathComponent) took more than 10 minutes and was stopped.")
        }
        group.wait()
        return (process.terminationStatus, String(decoding: outData, as: UTF8.self), String(decoding: errData, as: UTF8.self))
    }

    /// A quick command's output (for finding tools).
    static func run(_ tool: String, _ args: [String], timeout: Double) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return "" }
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async { p.waitUntilExit(); done.signal() }
        if done.wait(timeout: .now() + timeout) == .timedOut { p.terminate(); return "" }
        return String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    }
}
