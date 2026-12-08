import Foundation

/// User settings, shared by the menu-bar app and the `muriflora-cli` command (~/Documents/Muriflora/settings.json).
public struct Settings: Codable, Equatable, Sendable {
    /// Days to keep audio (me.caf / them.caf) after a meeting.
    public var audioDays: Int = 7
    /// Days to keep transcripts and notes on this Mac.
    public var transcriptDays: Int = 365
    /// When a transcript ages out, also move its Google Doc to the Drive trash.
    public var archiveDeletesDrive: Bool = false
    /// Open Zoom's chat panel when recording starts, so chat can be captured.
    public var openChatPanel: Bool = true
    /// Stop recording by itself after this many minutes with no sound on either track (paused time counts);
    /// 0 = never. For a recording left running after the meeting.
    public var silenceStopMinutes: Int = 30
    /// While you're muted in Zoom, leave your mic out of the recording. Other meeting apps aren't read, so their
    /// recordings always keep the mic.
    public var micOffWhenZoomMuted: Bool = true
    /// Upload each finished meeting to Google Drive as a Google Doc.
    public var driveEnabled: Bool = false
    /// Folder path in Drive, created by Muriflora ("Muriflora/Transcripts").
    public var driveFolder: String = "Muriflora Transcripts"
    /// Google OAuth client (Desktop app type) from Google Cloud Console.
    public var googleClientID: String = ""
    /// Folder ID once created (so renaming/moving the folder in Drive keeps working).
    public var driveFolderID: String?
    public var driveFolderIDFor: String?

    /// Telling people in the meeting that it's being transcribed (a note in Zoom's chat).
    public enum NoticeMode: String, Codable, CaseIterable, Sendable {
        /// Post the note unless it's already in the chat (from you or anyone else using Muriflora).
        case ifMissing
        /// Post the note every time transcription starts.
        case always
        /// Don't post by yourself: remind me, with a button to post it.
        case ask
        /// No note and no reminder.
        case off
    }
    public var noticeMode: NoticeMode = .ifMissing
    /// How many recent chat messages to look through for an earlier note.
    public var noticeLookback: Int = 100
    /// The note. The word "Muriflora" in it links to a short page about Muriflora (added at the end if missing).
    public var noticeText: String = Settings.defaultNoticeText
    public static let defaultNoticeText = "Transcription by Muriflora"
    public static let noticeLink = "https://fredbrown-fv.github.io/muriflora/?from=zoom"
    /// The chat message's text.
    public var noticeMessage: String {
        let t = noticeText.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return Settings.defaultNoticeText }
        return t.range(of: "Muriflora", options: .caseInsensitive) == nil ? t + " · Muriflora" : t
    }
    /// The same message with the link written out, where a linked word isn't possible.
    public var noticePlain: String { noticeMessage + " " + Settings.noticeLink }

    /// AI assistants (Claude, or any MCP client) may read meetings through `muriflora-cli mcp`. Off: the server
    /// offers no tools and says it's switched off, so no client config needs editing.
    public var assistantAccess: Bool = true
    /// Other names people use for Muriflora when asking an assistant ("check my Flora notes").
    /// "Muriflora" itself is always understood.
    public var nicknames: [String] = Settings.defaultNicknames
    public static let defaultNicknames = ["Flora", "Muri"]
    /// "Muriflora" and the nicknames, tidied: no blanks, no repeats (case ignored), at most 10 nicknames.
    public var assistantNames: [String] { ["Muriflora"] + Settings.tidy(nicknames) }
    public static func tidy(_ names: [String]) -> [String] {
        var seen: Set<String> = ["muriflora"], out: [String] = []
        for n in names {
            let t = n.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\"", with: "")
            guard !t.isEmpty, t.count <= 40, seen.insert(t.lowercased()).inserted else { continue }
            out.append(t)
        }
        return Array(out.prefix(10))
    }

    /// Clean up each transcript and write notes with an AI assistant when a meeting ends. Off by default: it
    /// uses the assistant's tokens and sends the whole transcript to the assistant's company.
    public var aiEnabled: Bool = false
    /// Which assistant does it.
    public var aiProvider: AIProvider = .claude
    /// Product names, people and jargon, with what they mean, so the clean-up spells and hears them right.
    public var vocabulary: [Term] = []
    /// Words you corrected in a transcript and asked Muriflora to remember ("Ford" → "forward").
    public var learned: [WordFix] = []

    public struct Term: Codable, Equatable, Sendable {
        public var term: String
        public var meaning: String
        public init(term: String, meaning: String = "") { self.term = term; self.meaning = meaning }
    }

    /// "Lead Docket — our intake CRM" lines, one term per line, as typed on the settings page.
    public static func parseTerms(_ text: String) -> [Term] {
        var seen = Set<String>()
        return text.split(separator: "\n").compactMap { raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { return nil }
            // the first separator wins: "Term — meaning", "Term – meaning", "Term - meaning" or "Term: meaning"
            let cut = ["—", " – ", " - ", ":"].compactMap { line.range(of: $0) }.min { $0.lowerBound < $1.lowerBound }
            let term = (cut.map { String(line[..<$0.lowerBound]) } ?? line).trimmingCharacters(in: .whitespaces)
            let meaning = cut.map { String(line[$0.upperBound...]).trimmingCharacters(in: .whitespaces) } ?? ""
            guard !term.isEmpty, term.count <= 80, seen.insert(term.lowercased()).inserted else { return nil }
            return Term(term: term, meaning: String(meaning.prefix(300)))
        }.prefix(500).map { $0 }
    }
    public static func termsText(_ terms: [Term]) -> String {
        terms.map { $0.meaning.isEmpty ? $0.term : "\($0.term) — \($0.meaning)" }.joined(separator: "\n")
    }

    /// Adds a remembered correction (newest wins for the same heard words).
    public mutating func learn(_ fix: WordFix) {
        let from = fix.from.trimmingCharacters(in: .whitespacesAndNewlines), to = fix.to.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !from.isEmpty, !to.isEmpty, from.lowercased() != to.lowercased() else { return }
        learned.removeAll { $0.from.lowercased() == from.lowercased() }
        learned.append(WordFix(from: from, to: to))
        if learned.count > 500 { learned.removeFirst(learned.count - 500) }
    }

    public init() {}

    public static func load() -> Settings {
        guard let d = try? Data(contentsOf: Paths.settings),
              let s = try? JSONDecoder.muriflora.decode(Settings.self, from: d) else { return Settings() }
        return s
    }

    public func save() throws {
        try FileManager.default.createDirectory(at: Paths.root, withIntermediateDirectories: true)
        try JSONEncoder.muriflora.encode(self).write(to: Paths.settings, options: .atomic)
    }

    // decode tolerantly: missing keys keep their defaults
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Settings()
        audioDays = (try? c.decode(Int.self, forKey: .audioDays)) ?? d.audioDays
        transcriptDays = (try? c.decode(Int.self, forKey: .transcriptDays)) ?? d.transcriptDays
        archiveDeletesDrive = (try? c.decode(Bool.self, forKey: .archiveDeletesDrive)) ?? d.archiveDeletesDrive
        openChatPanel = (try? c.decode(Bool.self, forKey: .openChatPanel)) ?? d.openChatPanel
        silenceStopMinutes = (try? c.decode(Int.self, forKey: .silenceStopMinutes)) ?? d.silenceStopMinutes
        micOffWhenZoomMuted = (try? c.decode(Bool.self, forKey: .micOffWhenZoomMuted)) ?? d.micOffWhenZoomMuted
        driveEnabled = (try? c.decode(Bool.self, forKey: .driveEnabled)) ?? d.driveEnabled
        driveFolder = (try? c.decode(String.self, forKey: .driveFolder)) ?? d.driveFolder
        googleClientID = (try? c.decode(String.self, forKey: .googleClientID)) ?? d.googleClientID
        driveFolderID = try? c.decode(String.self, forKey: .driveFolderID)
        driveFolderIDFor = try? c.decode(String.self, forKey: .driveFolderIDFor)
        noticeMode = (try? c.decode(NoticeMode.self, forKey: .noticeMode)) ?? d.noticeMode
        noticeLookback = (try? c.decode(Int.self, forKey: .noticeLookback)) ?? d.noticeLookback
        noticeText = (try? c.decode(String.self, forKey: .noticeText)) ?? d.noticeText
        assistantAccess = (try? c.decode(Bool.self, forKey: .assistantAccess)) ?? d.assistantAccess
        nicknames = (try? c.decode([String].self, forKey: .nicknames)) ?? d.nicknames
        aiEnabled = (try? c.decode(Bool.self, forKey: .aiEnabled)) ?? d.aiEnabled
        aiProvider = (try? c.decode(AIProvider.self, forKey: .aiProvider)) ?? d.aiProvider
        vocabulary = (try? c.decode([Term].self, forKey: .vocabulary)) ?? d.vocabulary
        learned = (try? c.decode([WordFix].self, forKey: .learned)) ?? d.learned
        if noticeText == "📝 Muriflora is transcribing this meeting for my notes." { noticeText = d.noticeText }   // the 0.4 note
    }
}

/// One row of the meeting list (~/Documents/Muriflora/index.json).
public struct IndexEntry: Codable, Identifiable, Equatable, Sendable {
    public var id: String             // session folder name
    public var title: String
    public var start: Date
    public var minutes: Int
    public var people: [String]
    public var hasAudio: Bool
    public var local: Bool            // transcript still on this Mac
    public var driveFileID: String?
    public var driveURL: String?
    /// when the Drive copy was last written; nil = never uploaded
    public var driveSynced: Date?
    /// edits saved after the last upload
    public var driveStale: Bool?

    public var dir: URL { Paths.root.appendingPathComponent(id) }
    /// recording.json present: being recorded now, or the recorder died before finishing
    public var unfinished: Bool? = nil
}

public enum MeetingIndex {
    public static func load() -> [IndexEntry] {
        guard let d = try? Data(contentsOf: Paths.index),
              let list = try? JSONDecoder.muriflora.decode([IndexEntry].self, from: d) else { return [] }
        return list
    }

    public static func save(_ list: [IndexEntry]) throws {
        try FileManager.default.createDirectory(at: Paths.root, withIntermediateDirectories: true)
        let sorted = list.sorted { $0.start > $1.start }
        try JSONEncoder.muriflora.encode(sorted).write(to: Paths.index, options: .atomic)
    }

    /// Re-reads every session folder into the index, keeping Drive links and rows for meetings now only on Drive.
    @discardableResult
    public static func rebuild() -> [IndexEntry] {
        let old = Dictionary(load().map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let fm = FileManager.default
        let dirs = ((try? fm.contentsOfDirectory(at: Paths.root, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.hasDirectoryPath && $0.lastPathComponent.first?.isNumber == true }
        var out: [String: IndexEntry] = [:]
        for d in dirs {
            let s = Session(dir: d)
            guard !s.entries.isEmpty || ((try? fm.contentsOfDirectory(atPath: d.path)) ?? []).contains(where: { $0.hasSuffix(".caf") }) else { continue }
            var e = IndexEntry(id: s.id, title: s.title, start: s.startDate, minutes: Int((s.duration / 60).rounded()),
                               people: s.people,
                               hasAudio: ((try? fm.contentsOfDirectory(atPath: d.path)) ?? []).contains { $0.hasSuffix(".caf") },
                               local: true,
                               unfinished: fm.fileExists(atPath: d.appendingPathComponent("recording.json").path) ? true : nil)
            if let o = old[s.id] { e.driveFileID = o.driveFileID; e.driveURL = o.driveURL; e.driveSynced = o.driveSynced; e.driveStale = o.driveStale }
            out[s.id] = e
        }
        for (id, o) in old where out[id] == nil && o.driveFileID != nil {
            var o = o; o.local = false; o.hasAudio = false; out[id] = o
        }
        let list = Array(out.values)
        try? save(list)
        return list.sorted { $0.start > $1.start }
    }

    public static func update(_ id: String, _ change: (inout IndexEntry) -> Void) {
        var list = load()
        guard let i = list.firstIndex(where: { $0.id == id }) else { return }
        change(&list[i])
        try? save(list)
    }
}

/// Muriflora's table in Codex's config.toml (used by ChatGPT's Mac app and the Codex command line), edited as
/// text so everything else in the file stays exactly as it was.
public enum CodexConfig {
    public static let name = "muriflora"

    public static func table(command: String) -> String {
        let p = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "[mcp_servers.\(name)]\ncommand = \"\(p)\"\nargs = [\"mcp\"]"
    }

    /// The command Muriflora's table runs, nil when there's no table ("" when it has no command).
    public static func command(in text: String) -> String? {
        guard let s = section(in: text) else { return nil }
        for line in s.lines {
            let t = line.trimmingCharacters(in: .whitespaces)
            guard let eq = t.firstIndex(of: "="), t[..<eq].trimmingCharacters(in: .whitespaces) == "command" else { continue }
            return unquote(t[t.index(after: eq)...].trimmingCharacters(in: .whitespaces)) ?? ""
        }
        return ""
    }

    /// The file with Muriflora's table added or replaced at the end.
    public static func merge(_ text: String, command: String) -> String {
        var lines = text.isEmpty ? [] : text.components(separatedBy: "\n")
        if let s = section(in: text) {
            lines.removeSubrange(s.range)
            // its sub-tables ([mcp_servers.muriflora.env] …) go too
            while let i = lines.firstIndex(where: { isHeader($0, under: true) }) {
                var end = i + 1
                while end < lines.count, !lines[end].trimmingCharacters(in: .whitespaces).hasPrefix("[") { end += 1 }
                lines.removeSubrange(i..<end)
            }
        }
        while lines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeLast() }
        return (lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n\n") + table(command: command) + "\n"
    }

    private static func isHeader(_ line: String, under: Bool = false) -> Bool {
        var t = line.trimmingCharacters(in: .whitespaces)
        if let hash = t.firstIndex(of: "#") { t = t[..<hash].trimmingCharacters(in: .whitespaces) }
        let names = [name, "\"\(name)\"", "'\(name)'"]
        return names.contains { under ? t.hasPrefix("[mcp_servers.\($0).") : t == "[mcp_servers.\($0)]" }
    }

    private static func section(in text: String) -> (range: Range<Int>, lines: [String])? {
        let lines = text.components(separatedBy: "\n")
        guard let start = lines.firstIndex(where: { isHeader($0) }) else { return nil }
        var end = start + 1
        while end < lines.count, !lines[end].trimmingCharacters(in: .whitespaces).hasPrefix("[") { end += 1 }
        return (start..<end, Array(lines[start..<end]))
    }

    private static func unquote(_ v: String) -> String? {
        guard let q = v.first, q == "\"" || q == "'" else { return nil }
        var out = "", escaped = false
        for ch in v.dropFirst() {
            if q == "\"" && escaped { out.append(ch); escaped = false; continue }
            if q == "\"" && ch == "\\" { escaped = true; continue }
            if ch == q { return out }
            out.append(ch)
        }
        return nil
    }
}
