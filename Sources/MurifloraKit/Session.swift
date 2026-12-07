import Foundation

// A meeting session on disk (~/Documents/Muriflora/<yyyy-MM-dd_HHmm>/):
//   events.jsonl   append-only log the recorder writes: speech lines, chat, joins/leaves, meeting info
//   edits.json     your fixes (text, speaker, deletions, title), kept apart so recording and editing never clash
//   transcript.md / chat.md / summary.md   exports, re-written after edits
//   me.caf, them.caf   audio, removed by the archive rule after a few days

public enum EntryKind: String, Codable, Sendable { case speech, chat, join, leave, meta }

public struct Entry: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var kind: EntryKind
    /// seconds from the start of the recording
    public var t: Double
    public var end: Double?
    public var who: String?
    public var text: String?
    /// chat: the time Zoom shows next to the message ("3:14 PM")
    public var clock: String?
    /// meta: meeting title / wall-clock start
    public var title: String?
    public var start: Date?

    public init(id: String, kind: EntryKind, t: Double, end: Double? = nil, who: String? = nil, text: String? = nil,
                clock: String? = nil, title: String? = nil, start: Date? = nil) {
        self.id = id; self.kind = kind; self.t = t; self.end = end; self.who = who; self.text = text
        self.clock = clock; self.title = title; self.start = start
    }
}

public struct EntryEdit: Codable, Equatable, Sendable {
    public var text: String?
    public var who: String?
    public var deleted: Bool?
    public init(text: String? = nil, who: String? = nil, deleted: Bool? = nil) { self.text = text; self.who = who; self.deleted = deleted }
}

public struct Edits: Codable, Equatable, Sendable {
    public var title: String?
    public var entries: [String: EntryEdit] = [:]
    public init() {}
}

/// One word or phrase the cleanup pass changed: what speech-to-text heard, and what was meant.
public struct WordFix: Codable, Equatable, Sendable {
    public var from: String
    public var to: String
    public init(from: String, to: String) { self.from = from; self.to = to }
}

/// cleanup.json: Claude's fixes for misheard words, kept apart from the recording and from your edits.
/// The recorded text in events.jsonl is never changed, and your own edit of a line wins over a fix.
public struct Cleanup: Codable, Equatable, Sendable {
    public struct Line: Codable, Equatable, Sendable {
        /// the recorded text this was made from: a fix is dropped if the line was re-transcribed since
        public var heard: String
        public var text: String
        public var fixes: [WordFix]
        public init(heard: String, text: String, fixes: [WordFix]) { self.heard = heard; self.text = text; self.fixes = fixes }
    }
    public var entries: [String: Line] = [:]
    public init() {}
}

public enum TranscriptView: String, CaseIterable, Identifiable, Sendable {
    case transcript = "Transcript"
    case withChat = "Transcript + chat"
    case chat = "Chat only"
    public var id: String { rawValue }

    public func shows(_ k: EntryKind) -> Bool {
        switch self {
        case .transcript: return k == .speech || k == .join || k == .leave || k == .meta
        case .withChat: return true
        case .chat: return k == .chat
        }
    }
}

public enum Paths {
    public static var root: URL {
        if let o = ProcessInfo.processInfo.environment["MURIFLORA_ROOT"] { return URL(fileURLWithPath: o) }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents/Muriflora")
    }
    public static var index: URL { root.appendingPathComponent("index.json") }
    public static var settings: URL { root.appendingPathComponent("settings.json") }
}

public struct Session: Sendable {
    public let dir: URL
    public var id: String { dir.lastPathComponent }
    public var entries: [Entry] = []
    public var edits = Edits()
    public var cleanup = Cleanup()

    public init(dir: URL) {
        self.dir = dir
        reload()
    }

    public var eventsURL: URL { dir.appendingPathComponent("events.jsonl") }
    public var editsURL: URL { dir.appendingPathComponent("edits.json") }
    public var cleanupURL: URL { dir.appendingPathComponent("cleanup.json") }

    public mutating func reload() {
        entries = Session.readEvents(eventsURL)
        if entries.isEmpty { entries = Session.importLegacy(dir.appendingPathComponent("transcript.md")) }
        if let d = try? Data(contentsOf: editsURL), let e = try? JSONDecoder.muriflora.decode(Edits.self, from: d) { edits = e }
        cleanup = Cleanup()
        if let d = try? Data(contentsOf: cleanupURL), let c = try? JSONDecoder.muriflora.decode(Cleanup.self, from: d) { cleanup = c }
    }

    /// The cleanup pass's fixes for a line, if they still apply (the line wasn't re-transcribed or edited by you).
    public func fixes(_ e: Entry) -> Cleanup.Line? {
        guard let c = cleanup.entries[e.id], c.heard == e.text, edits.entries[e.id]?.text == nil else { return nil }
        return c
    }

    public static func readEvents(_ url: URL) -> [Entry] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        let dec = JSONDecoder.muriflora
        // a later line with the same id replaces the earlier one (re-transcription)
        var byID: [String: Int] = [:]
        var out: [Entry] = []
        for line in text.split(separator: "\n") {
            guard let e = try? dec.decode(Entry.self, from: Data(line.utf8)) else { continue }
            if let i = byID[e.id] { out[i] = e } else { byID[e.id] = out.count; out.append(e) }
        }
        return out.sorted { $0.t < $1.t }
    }

    /// Sessions recorded before events.jsonl existed: read the markdown transcript back in.
    static func importLegacy(_ url: URL) -> [Entry] {
        guard let md = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        var out: [Entry] = []
        let re = try! NSRegularExpression(pattern: #"^\*\*\[(\d+):(\d+):(\d+)\] (.+?):\*\* (.*)$"#)
        for line in md.split(separator: "\n").map(String.init) {
            let ns = line as NSString
            guard let m = re.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { continue }
            let n = (1...3).map { Double(ns.substring(with: m.range(at: $0))) ?? 0 }
            let t = n[0] * 3600 + n[1] * 60 + n[2]
            out.append(Entry(id: "legacy-\(out.count)", kind: .speech, t: t,
                             who: ns.substring(with: m.range(at: 4)), text: ns.substring(with: m.range(at: 5))))
        }
        return out
    }

    // MARK: derived

    /// The line a recording event shows in the transcript, or nil for one that shows nothing.
    public static func metaNote(_ e: Entry) -> String? {
        switch e.text {
        case "resumed": return "Recording resumed after an interruption"
        case "paused": return "Transcription paused"
        case "unpaused": return "Transcription resumed"
        default: return nil
        }
    }

    public var meta: Entry? { entries.last { $0.kind == .meta && $0.start != nil } }
    public var zoomTitle: String? { entries.last { $0.kind == .meta && $0.title != nil }?.title }

    public var startDate: Date {
        if let s = meta?.start { return s }
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd_HHmm"; f.locale = Locale(identifier: "en_US_POSIX")
        return f.date(from: id) ?? (try? dir.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
    }

    public var title: String {
        if let t = edits.title, !t.isEmpty { return t }
        if let t = zoomTitle, !t.isEmpty { return t }
        let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .short
        return "Meeting \(f.string(from: startDate))"
    }

    public var duration: Double { entries.map { $0.end ?? $0.t }.max() ?? 0 }

    /// Entries with your edits applied; deleted ones dropped unless asked for.
    public func visible(_ view: TranscriptView, includeDeleted: Bool = false) -> [Entry] {
        entries.compactMap { e in
            guard view.shows(e.kind), e.kind != .meta || Session.metaNote(e) != nil else { return nil }
            var e = e
            if let c = fixes(e) { e.text = c.text }
            if let ed = edits.entries[e.id] {
                if ed.deleted == true && !includeDeleted { return nil }
                if let t = ed.text { e.text = t }
                if let w = ed.who { e.who = w }
            }
            return e
        }
    }

    public func isDeleted(_ id: String) -> Bool { edits.entries[id]?.deleted == true }

    public var people: [String] {
        var seen: [String] = []
        for e in visible(.withChat) { if let w = e.who, !seen.contains(w), w != "Unknown speaker" { seen.append(w) } }
        return seen
    }

    public func saveEdits() throws {
        let enc = JSONEncoder.muriflora
        try enc.encode(edits).write(to: editsURL, options: .atomic)
    }

    // MARK: export

    public static func stamp(_ t: Double) -> String {
        let s = Int(t)
        return String(format: "%02d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
    }

    public func markdown(_ view: TranscriptView, heading: Bool = true) -> String {
        var out = heading ? "# \(title)\n\n" : ""
        if heading {
            let f = DateFormatter(); f.dateStyle = .full; f.timeStyle = .short
            out += "_\(f.string(from: startDate)) · \(Int(duration / 60)) min_\n\n"
        }
        // consecutive speech from one person within a few seconds reads as one paragraph
        var lastWho: String?, lastEnd = -Double.infinity, paraText = "", paraStart = 0.0
        // everyone already there when recording started: one line
        let atStart = visible(view).filter { $0.kind == .join && $0.text == "in call at start" }
        if !atStart.isEmpty {
            out += "_In the call when recording started: \(atStart.compactMap(\.who).joined(separator: ", "))_\n\n"
        }
        for e in visible(view) where !(e.kind == .join && e.text == "in call at start") {
            switch e.kind {
            case .speech:
                let text = e.text ?? ""
                if e.who == lastWho, out.hasSuffix("\n\n"),
                   Paragraphs.continues(text: paraText, from: paraStart, to: lastEnd, start: e.t, end: e.end ?? e.t) {
                    out.removeLast(2)
                    out += " \(text)\n\n"
                    paraText += " " + text
                } else {
                    out += "**[\(Session.stamp(e.t))] \(e.who ?? "Unknown speaker"):** \(text)\n\n"
                    paraText = text; paraStart = e.t
                }
                lastWho = e.who; lastEnd = e.end ?? e.t
            case .chat:
                out += "> 💬 **[\(e.clock ?? Session.stamp(e.t))] \(e.who ?? "?"):** \(e.text ?? "")\n\n"
                lastWho = nil
            case .join:
                out += e.text == "in call at start"
                    ? "_\(e.who ?? "?") was in the call when recording started_\n\n"
                    : "_[\(Session.stamp(e.t))] \(e.who ?? "?") joined_\n\n"
                lastWho = nil
            case .leave:
                out += "_[\(Session.stamp(e.t))] \(e.who ?? "?") left_\n\n"; lastWho = nil
            case .meta:
                if let note = Session.metaNote(e) { out += "_[\(Session.stamp(e.t))] \(note)_\n\n"; lastWho = nil }
            }
        }
        return out
    }

    /// Plain text for keyword search (title + every line).
    public var searchText: String {
        ([title] + visible(.withChat).compactMap { [$0.who, $0.text].compactMap { $0 }.joined(separator: " ") })
            .joined(separator: "\n")
    }

    public var hasSpeech: Bool { visible(.transcript).contains { $0.kind == .speech } }

    /// Writes transcript.md and (if there was chat) chat.md from the log plus your edits.
    public func writeExports() throws {
        try markdown(.transcript).write(to: dir.appendingPathComponent("transcript.md"), atomically: true, encoding: .utf8)
        let chatURL = dir.appendingPathComponent("chat.md")
        if visible(.chat).isEmpty { try? FileManager.default.removeItem(at: chatURL) }
        else { try markdown(.chat).write(to: chatURL, atomically: true, encoding: .utf8) }
    }

    public var summary: String? { try? String(contentsOf: dir.appendingPathComponent("summary.md"), encoding: .utf8) }

    /// The notes without their "# Notes: title" heading.
    public var notesBody: String? {
        guard let s = summary?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        let lines = s.split(separator: "\n", omittingEmptySubsequences: false)
        let body = lines.first?.hasPrefix("# ") == true ? lines.dropFirst().joined(separator: "\n") : s
        return body.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// For a meeting without notes: the start, the end and evenly spread lines between, about `words` words in
    /// all, each with its time and speaker, so an assistant can tell what it was about without the whole thing.
    public func excerpt(words cap: Int = 500) -> String {
        let lines = visible(.transcript).filter { $0.kind == .speech && !($0.text ?? "").isEmpty }
        let count = { (e: Entry) in (e.text ?? "").split(separator: " ").count }
        let total = lines.map(count).reduce(0, +)
        let show = { (e: Entry) in "[\(Session.stamp(e.t))] \(e.who ?? "Unknown speaker"): \(e.text ?? "")" }
        if total <= cap { return lines.map(show).joined(separator: "\n") }
        // about 15% from the start, 10% from the end, the rest spread through the middle (meetings open and
        // close with small talk); a long line in the middle is cut to its first 40 words
        var clipped = Set<Int>()
        var pick = Set<Int>(), used = 0
        func take(_ i: Int, budget: Int) -> Bool {
            guard !pick.contains(i) else { return true }
            let n = count(lines[i])
            guard used + n <= budget || used == 0 else { return false }
            pick.insert(i); used += n; return true
        }
        var i = 0
        while i < lines.count, used < cap * 15 / 100, take(i, budget: cap * 15 / 100) { i += 1 }
        let afterStart = i
        var j = lines.count - 1, endUsed = 0
        let startUsed = used
        while j >= afterStart, endUsed < cap / 10 {
            let n = count(lines[j]); if endUsed + n > cap / 10 && endUsed > 0 { break }
            pick.insert(j); endUsed += n; used += n; j -= 1
        }
        let middle = Array(afterStart...max(afterStart, j)).filter { $0 < lines.count && !pick.contains($0) }
        if !middle.isEmpty {
            // split the middle into even stretches and take the fullest line of each that fits: short replies
            // ("Yeah.") say little about what a meeting was about
            let left = max(0, cap - startUsed - endUsed)
            let buckets = max(1, min(middle.count, left / 36))
            for k in 0..<buckets {
                let part = middle[(k * middle.count / buckets)..<((k + 1) * middle.count / buckets)]
                guard let best = part.max(by: { count(lines[$0]) < count(lines[$1]) }), count(lines[best]) >= 4 else { continue }
                let n = min(40, count(lines[best]))
                guard used + n <= cap else { break }
                pick.insert(best); used += n
                if count(lines[best]) > 40 { clipped.insert(best) }
            }
        }
        var out: [String] = [], last = -1
        for k in pick.sorted() {
            if last >= 0 && k != last + 1 { out.append("…") }
            var e = lines[k]
            if clipped.contains(k) { e.text = (e.text ?? "").split(separator: " ").prefix(40).joined(separator: " ") + " …" }
            out.append(show(e)); last = k
        }
        return out.joined(separator: "\n")
    }
}

/// Appends entries to events.jsonl from any thread.
public final class EventLog: @unchecked Sendable {
    private let handle: FileHandle
    private let lock = NSLock()
    private let enc = JSONEncoder.muriflora

    public init(url: URL) throws {
        if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
        handle = try FileHandle(forWritingTo: url)
        handle.seekToEndOfFile()
    }

    public func append(_ e: Entry) {
        guard var data = try? enc.encode(e) else { return }
        data.append(0x0A)
        lock.lock(); defer { lock.unlock() }
        handle.write(data)
    }

    public func close() { lock.lock(); try? handle.close(); lock.unlock() }
}

public extension JSONDecoder {
    static var muriflora: JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }
}
public extension JSONEncoder {
    static var muriflora: JSONEncoder {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]; return e
    }
}

/// When one person's speech runs on into the same paragraph, and when it starts a new one (with its own time).
/// Everything that writes or shows a transcript uses this, so lines read the same everywhere.
public enum Paragraphs {
    /// A pause this long (seconds) starts a new paragraph.
    public static let pause = 2.0
    /// After this long, or this many words, break at the end of the next sentence.
    public static let soft = 20.0, softWords = 60
    /// After this long, or this many words, break even mid-sentence.
    public static let hard = 35.0, hardWords = 110

    /// Whether speech starting at `start` (by the same person) carries on the paragraph so far.
    public static func continues(text: String, from: Double, to: Double, start: Double, end: Double) -> Bool {
        guard start - to < pause else { return false }
        let words = text.split(whereSeparator: \.isWhitespace).count
        let length = end - from
        if length >= hard || words >= hardWords { return false }
        let sentenceDone = text.last.map { ".?!".contains($0) } ?? false
        if sentenceDone && (length >= soft || words >= softWords) { return false }
        return true
    }
}
