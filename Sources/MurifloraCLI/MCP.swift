import Foundation
import MurifloraKit

/// `muriflora-cli mcp`: a read-only Model Context Protocol server over stdin/stdout, so an AI assistant (Claude
/// Code, Claude Desktop, any MCP client) can list, search and read the meetings in ~/Documents/Muriflora.
/// Settings → AI assistants can switch it off and add nicknames for Muriflora. It never changes a file,
/// never records, and never touches the network. One JSON-RPC message per line, as MCP's stdio transport says.
enum MCPServer {
    static let version = "0.5"

    /// True when stdin or stdout is a TCP/IP connection (someone wrapped the server with socat, inetd or similar
    /// to reach it from the network). Pipes and local Unix sockets, which is how assistants start it, are fine.
    static func onNetwork() -> Bool {
        for fd in [STDIN_FILENO, STDOUT_FILENO] {
            var st = stat()
            guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFSOCK else { continue }
            var addr = sockaddr_storage(), len = socklen_t(MemoryLayout<sockaddr_storage>.size)
            let ok = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
            if ok == 0, addr.ss_family == sa_family_t(AF_INET) || addr.ss_family == sa_family_t(AF_INET6) { return true }
        }
        return false
    }

    static func run() {
        // Meetings stay on this Mac: the server only talks to the app that started it, never over a network.
        if onNetwork() {
            fputs("muriflora-cli mcp only runs for a local app over stdio, not over a network connection.\n", stderr)
            exit(2)
        }
        while let line = readLine(strippingNewline: true) {
            guard !line.isEmpty, let data = line.data(using: .utf8),
                  let msg = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                if !line.isEmpty { reply(id: NSNull(), error: (-32700, "Parse error")) }
                continue
            }
            let id = msg["id"]
            let method = msg["method"] as? String ?? ""
            let params = msg["params"] as? [String: Any] ?? [:]
            guard let id else { continue }   // a notification (e.g. notifications/initialized): no answer
            switch method {
            case "initialize":
                let asked = params["protocolVersion"] as? String ?? "2025-06-18"
                reply(id: id, result: [
                    "protocolVersion": asked,
                    "capabilities": ["tools": ["listChanged": false]],
                    "serverInfo": ["name": "muriflora", "title": "Muriflora meetings", "version": version],
                    "instructions": instructions(Settings.load()),
                ])
            case "ping": reply(id: id, result: [:])
            case "tools/list": reply(id: id, result: ["tools": Settings.load().assistantAccess ? tools(Settings.load()) : []])
            case "tools/call":
                guard Settings.load().assistantAccess else {
                    reply(id: id, result: ["content": [["type": "text", "text": offText]], "isError": true]); continue
                }
                let name = params["name"] as? String ?? ""
                let a = params["arguments"] as? [String: Any] ?? [:]
                do {
                    let text = try call(name, a)
                    reply(id: id, result: ["content": [["type": "text", "text": text]], "isError": false])
                } catch {
                    reply(id: id, result: ["content": [["type": "text", "text": "\(error.localizedDescription)"]], "isError": true])
                }
            default:
                reply(id: id, error: (-32601, "Method not found: \(method)"))
            }
        }
    }

    static let offText = "Muriflora's meetings are switched off for AI assistants. To turn them on: Muriflora → Settings → AI assistants."

    /// "Muriflora (also called Flora or Muri)"
    static func called(_ s: Settings) -> String {
        let nick = Array(s.assistantNames.dropFirst())
        guard !nick.isEmpty else { return "Muriflora" }
        let list = nick.count == 1 ? nick[0] : nick.dropLast().joined(separator: ", ") + " or " + nick.last!
        return "Muriflora (also called \(list))"
    }

    static func instructions(_ s: Settings) -> String {
        guard s.assistantAccess else {
            return offText + " Until then there are no tools; tell the user that if they ask about their meetings."
        }
        let names = s.assistantNames
        let examples = names.dropFirst().prefix(2).map { "\"my \($0) notes\", \"ask \($0)\"" }.joined(separator: ", ")
        return """
        \(called(s)) keeps meeting transcripts made on this Mac from Zoom calls, with speaker names taken from \
        Zoom, the meeting chat, joins and leaves, and notes written when each meeting ended. When the user says \
        any of these names: \(names.joined(separator: ", "))\(examples.isEmpty ? "" : " (\(examples))"), they mean these \
        meetings. For a topic across many meetings or weeks, start with meeting_summaries: each meeting's short \
        notes (decisions, action items), or a capped excerpt of the transcript when it has no notes. Find meetings \
        with list_meetings (by date or person) or search (words in titles, names, notes, transcripts and chat). \
        Read a meeting's notes with get_meeting, and what was actually said with get_transcript. Notes are a summary; check the transcript before quoting someone or stating a number or \
        decision. Times in transcripts are minutes:seconds from the start of the recording.
        """
    }

    // MARK: tools

    static let dateHelp = "YYYY-MM-DD (your local time zone), or an ISO 8601 date-time"
    /// Each description starts with the names, so a client that finds tools by searching for words finds these.
    static func tools(_ s: Settings) -> [[String: Any]] {
        let who = called(s) + " meetings. "
        return baseTools.map { t in var t = t; t["description"] = who + (t["description"] as? String ?? ""); return t }
    }

    static let baseTools: [[String: Any]] = [
        [
            "name": "list_meetings",
            "title": "List meetings",
            "description": "Lists recorded meetings, newest first, with id, title, date and time, length and attendees. Filter by date range and/or a person's name. Use the id with get_meeting, get_transcript or search.",
            "inputSchema": ["type": "object", "properties": [
                "from": ["type": "string", "description": "Only meetings on or after this date. " + dateHelp],
                "to": ["type": "string", "description": "Only meetings on or before this date (a date includes the whole day). " + dateHelp],
                "person": ["type": "string", "description": "Only meetings this person was in (part of a name is fine, case ignored)."],
                "limit": ["type": "integer", "description": "Most meetings to return (default 30, at most 200).", "minimum": 1, "maximum": 200],
            ]],
            "annotations": ["readOnlyHint": true, "openWorldHint": false],
        ],
        [
            "name": "search",
            "title": "Search meetings",
            "description": "Finds meetings whose title, attendees, notes, transcript or chat contain all the given words (case ignored), and returns the matching passages with their time and speaker. Use several words to narrow it; try other spellings if nothing matches, since transcripts are speech-to-text.",
            "inputSchema": ["type": "object", "required": ["query"], "properties": [
                "query": ["type": "string", "description": "Words to look for. A meeting matches when it contains every word somewhere; passages are lines containing any of them."],
                "from": ["type": "string", "description": "Only meetings on or after this date. " + dateHelp],
                "to": ["type": "string", "description": "Only meetings on or before this date. " + dateHelp],
                "person": ["type": "string", "description": "Only meetings this person was in."],
                "meeting_ids": ["type": "array", "items": ["type": "string"], "description": "Search only these meetings."],
                "limit": ["type": "integer", "description": "Most meetings to return (default 10, at most 50).", "minimum": 1, "maximum": 50],
                "passages_per_meeting": ["type": "integer", "description": "Most passages per meeting (default 5, at most 30).", "minimum": 1, "maximum": 30],
            ]],
            "annotations": ["readOnlyHint": true, "openWorldHint": false],
        ],
        [
            "name": "meeting_summaries",
            "title": "Summaries of many meetings",
            "description": "Returns the notes of many meetings at once (what it was about, decisions, action items, open questions), newest first: the place to start for a topic over weeks of meetings. A meeting without notes (AI clean-up was off) comes with an excerpt of its transcript instead: the start, the end and lines between, about 500 words. Filter by dates, a person, or words the meeting must contain. Then use get_transcript on the meetings that matter.",
            "inputSchema": ["type": "object", "properties": [
                "from": ["type": "string", "description": "Only meetings on or after this date. " + dateHelp],
                "to": ["type": "string", "description": "Only meetings on or before this date. " + dateHelp],
                "person": ["type": "string", "description": "Only meetings this person was in."],
                "query": ["type": "string", "description": "Only meetings whose title, people, notes, transcript or chat contain all these words (case ignored)."],
                "limit": ["type": "integer", "description": "Most meetings to return (default 20, at most 100).", "minimum": 1, "maximum": 100],
            ]],
            "annotations": ["readOnlyHint": true, "openWorldHint": false],
        ],
        [
            "name": "get_meeting",
            "title": "Get a meeting's notes",
            "description": "Returns one meeting's details and notes: title, date and time, length, attendees, who spoke and how much, how many chat messages, a Google Doc link if there is one, and the notes written at the end (summary, decisions, action items). Does not include the transcript: use get_transcript.",
            "inputSchema": ["type": "object", "required": ["id"], "properties": [
                "id": ["type": "string", "description": "Meeting id from list_meetings or search, e.g. 2026-12-04_1550."],
            ]],
            "annotations": ["readOnlyHint": true, "openWorldHint": false],
        ],
        [
            "name": "get_transcript",
            "title": "Get a meeting's transcript",
            "description": "Returns what was said in a meeting, one line per speaker turn with its time (minutes:seconds from the start) and the speaker's name from Zoom, including fixes the user made and misheard words corrected by AI clean-up. Long transcripts come in pages: pass next_offset back as offset to continue.",
            "inputSchema": ["type": "object", "required": ["id"], "properties": [
                "id": ["type": "string", "description": "Meeting id from list_meetings or search."],
                "view": ["type": "string", "enum": ["transcript", "with_chat", "chat"], "description": "transcript (speech, joins and leaves; the default), with_chat (speech and chat messages interleaved), or chat (chat only)."],
                "offset": ["type": "integer", "description": "Character offset to start at (from next_offset).", "minimum": 0],
                "max_chars": ["type": "integer", "description": "Page size in characters (default 40000, at least 2000).", "minimum": 2000],
            ]],
            "annotations": ["readOnlyHint": true, "openWorldHint": false],
        ],
    ]

    struct ToolError: LocalizedError { let errorDescription: String? ; init(_ m: String) { errorDescription = m } }

    static func call(_ name: String, _ a: [String: Any]) throws -> String {
        switch name {
        case "list_meetings": return try listMeetings(a)
        case "search": return try search(a)
        case "get_meeting": return try getMeeting(a)
        case "meeting_summaries": return try summaries(a)
        case "get_transcript": return try getTranscript(a)
        default: throw ToolError("Unknown tool: \(name)")
        }
    }

    // MARK: meetings on disk

    struct Meeting {
        let id: String, title: String, start: Date, minutes: Int, people: [String], live: Bool, driveURL: String?
        var dir: URL { Paths.root.appendingPathComponent(id) }
    }

    /// The index the app keeps, plus any session folder it doesn't list yet. Newest first.
    static func meetings() -> [Meeting] {
        let fm = FileManager.default
        var byID: [String: Meeting] = [:]
        for e in MeetingIndex.load() where e.local {
            byID[e.id] = Meeting(id: e.id, title: e.title, start: e.start, minutes: e.minutes, people: e.people,
                                 live: fm.fileExists(atPath: e.dir.appendingPathComponent("recording.json").path), driveURL: e.driveURL)
        }
        let dirs = (try? fm.contentsOfDirectory(at: Paths.root, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        for d in dirs where byID[d.lastPathComponent] == nil {
            guard fm.fileExists(atPath: d.appendingPathComponent("events.jsonl").path)
                    || fm.fileExists(atPath: d.appendingPathComponent("transcript.md").path) else { continue }
            let s = Session(dir: d)
            byID[s.id] = Meeting(id: s.id, title: s.title, start: s.startDate, minutes: Int(s.duration / 60), people: s.people,
                                 live: fm.fileExists(atPath: d.appendingPathComponent("recording.json").path), driveURL: nil)
        }
        return byID.values.sorted { $0.start > $1.start }
    }

    static func session(_ a: [String: Any]) throws -> (Meeting?, Session) {
        let id = (a["id"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        guard !id.isEmpty, !id.contains("/"), !id.contains(".."), id != "." else { throw ToolError("Give a meeting id from list_meetings or search.") }
        let dir = Paths.root.appendingPathComponent(id)
        guard FileManager.default.fileExists(atPath: dir.path) else { throw ToolError("No meeting with id \(id). Use list_meetings or search to find one.") }
        return (meetings().first { $0.id == id }, Session(dir: dir))
    }

    static func filtered(_ a: [String: Any]) throws -> [Meeting] {
        let from = try date(a["from"], endOfDay: false), to = try date(a["to"], endOfDay: true)
        let person = (a["person"] as? String)?.lowercased().trimmingCharacters(in: .whitespaces) ?? ""
        let ids = Set(a["meeting_ids"] as? [String] ?? [])
        return meetings().filter { m in
            (from.map { m.start >= $0 } ?? true) && (to.map { m.start <= $0 } ?? true)
                && (person.isEmpty || m.people.contains { $0.lowercased().contains(person) })
                && (ids.isEmpty || ids.contains(m.id))
        }
    }

    static func date(_ v: Any?, endOfDay: Bool) throws -> Date? {
        guard let s = (v as? String)?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        let day = DateFormatter(); day.locale = Locale(identifier: "en_US_POSIX"); day.dateFormat = "yyyy-MM-dd"
        if let d = day.date(from: s) {
            return endOfDay ? Calendar.current.date(byAdding: DateComponents(day: 1, second: -1), to: d) : d
        }
        let iso = ISO8601DateFormatter()
        if let d = iso.date(from: s) { return d }
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = iso.date(from: s) { return d }
        throw ToolError("Couldn't read the date “\(s)”: use YYYY-MM-DD.")
    }

    static let when: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "EEE d MMM yyyy, h:mm a zzz"; return f
    }()

    static func header(_ m: Meeting) -> String {
        "\(m.title)\n  id: \(m.id)\n  when: \(when.string(from: m.start)) · \(m.minutes) min\(m.live ? " · being recorded now" : "")"
            + (m.people.isEmpty ? "" : "\n  people: \(m.people.joined(separator: ", "))")
    }

    static func int(_ v: Any?, _ def: Int, _ lo: Int, _ hi: Int) -> Int { min(hi, max(lo, (v as? Int) ?? Int((v as? Double) ?? Double(def)))) }

    // MARK: list_meetings

    static func listMeetings(_ a: [String: Any]) throws -> String {
        let all = try filtered(a)
        let limit = int(a["limit"], 30, 1, 200)
        if all.isEmpty { return "No meetings match." }
        let shown = all.prefix(limit)
        var out = "\(all.count) meeting\(all.count == 1 ? "" : "s")" + (all.count > limit ? ", showing the newest \(limit)" : "") + ":\n\n"
        out += shown.map(header).joined(separator: "\n\n")
        return out
    }

    // MARK: search

    static func search(_ a: [String: Any]) throws -> String {
        let words = (a["query"] as? String ?? "").lowercased().split(whereSeparator: { $0 == " " || $0 == "," }).map(String.init).filter { !$0.isEmpty }
        guard !words.isEmpty else { throw ToolError("Give some words to search for.") }
        let limit = int(a["limit"], 10, 1, 50), per = int(a["passages_per_meeting"], 5, 1, 30)
        struct Hit { let m: Meeting; let passages: [String]; let count: Int }
        var hits: [Hit] = []
        for m in try filtered(a) {
            let s = Session(dir: m.dir)
            let lines = s.visible(.withChat).filter { $0.kind == .speech || $0.kind == .chat }
            let notes = s.summary ?? ""
            let everything = ([m.title, m.people.joined(separator: " "), notes] + lines.map { ($0.who ?? "") + " " + ($0.text ?? "") })
                .joined(separator: "\n").lowercased()
            guard words.allSatisfy({ everything.contains($0) }) else { continue }
            var passages: [String] = []
            var count = 0
            for e in lines {
                let text = e.text ?? ""
                let low = text.lowercased()
                guard words.contains(where: { low.contains($0) }) else { continue }
                count += 1
                if passages.count < per {
                    let what = e.kind == .chat ? "chat, \(e.clock ?? Session.stamp(e.t))" : Session.stamp(e.t)
                    passages.append("  [\(what)] \(e.who ?? "Unknown speaker"): \(clip(text, around: words, 320))")
                }
            }
            for l in notes.split(separator: "\n") where passages.count < per && words.contains(where: { l.lowercased().contains($0) }) {
                count += 1
                passages.append("  [notes] \(clip(String(l), around: words, 320))")
            }
            hits.append(Hit(m: m, passages: passages, count: count))
        }
        if hits.isEmpty { return "No meetings contain all of: \(words.joined(separator: ", ")). Try fewer words or other spellings." }
        hits.sort { $0.count != $1.count ? $0.count > $1.count : $0.m.start > $1.m.start }
        let shown = hits.prefix(limit)
        var out = "\(hits.count) meeting\(hits.count == 1 ? "" : "s") match" + (hits.count > limit ? ", showing \(limit)" : "") + ":\n\n"
        out += shown.map { h in
            header(h.m) + "\n  matching lines: \(h.count)" + (h.passages.isEmpty ? "  (the match is in the title or names)" : "\n" + h.passages.joined(separator: "\n"))
        }.joined(separator: "\n\n")
        return out
    }

    /// The part of a long line around the first match.
    static func clip(_ s: String, around words: [String], _ n: Int) -> String {
        guard s.count > n else { return s }
        let low = s.lowercased()
        let at = words.compactMap { low.range(of: $0)?.lowerBound }.min().map { low.distance(from: low.startIndex, to: $0) } ?? 0
        let start = max(0, min(at - n / 3, s.count - n))
        let a = s.index(s.startIndex, offsetBy: start), b = s.index(a, offsetBy: n)
        return (start > 0 ? "…" : "") + s[a..<b] + (b < s.endIndex ? "…" : "")
    }

    // MARK: meeting_summaries

    static func summaries(_ a: [String: Any]) throws -> String {
        let words = (a["query"] as? String ?? "").lowercased().split(whereSeparator: { $0 == " " || $0 == "," }).map(String.init)
        let limit = int(a["limit"], 20, 1, 100)
        var out: [String] = [], matched = 0
        for m in try filtered(a) {
            let s = Session(dir: m.dir)
            if !words.isEmpty {
                let all = ([m.title, m.people.joined(separator: " "), s.summary ?? "", s.searchText]).joined(separator: "\n").lowercased()
                guard words.allSatisfy({ all.contains($0) }) else { continue }
            }
            matched += 1
            guard out.count < limit else { continue }
            var block = header(m) + "\n\n"
            if let notes = s.notesBody {
                block += "Notes\(aiNote(s.dir, .notes)):\n\(notes)"
            } else {
                let ex = s.excerpt(words: 500)
                block += ex.isEmpty ? "No notes and no transcript." : "No notes (AI clean-up was off). Transcript excerpt, start, end and lines between:\n\(ex)"
            }
            out.append(block)
        }
        if out.isEmpty { return "No meetings match." }
        return "\(matched) meeting\(matched == 1 ? "" : "s")" + (matched > limit ? ", showing the newest \(limit)" : "") + ":\n\n"
            + out.joined(separator: "\n\n---\n\n")
    }

    /// " (written by Claude on 7 Dec 2026)", from the meeting's ai.json.
    static func aiNote(_ dir: URL, _ task: AIRun.Task) -> String {
        guard let r = AIRun.load(dir).last(where: { $0.task == task }) else { return "" }
        let f = DateFormatter(); f.dateStyle = .medium
        return " (written by \(r.provider.name) on \(f.string(from: r.at)))"
    }

    // MARK: get_meeting

    static func getMeeting(_ a: [String: Any]) throws -> String {
        let (m, s) = try session(a)
        let meeting = m ?? Meeting(id: s.id, title: s.title, start: s.startDate, minutes: Int(s.duration / 60), people: s.people, live: false, driveURL: nil)
        var talk: [String: Double] = [:]
        for e in s.visible(.transcript) where e.kind == .speech { talk[e.who ?? "Unknown speaker", default: 0] += max(1, (e.end ?? e.t) - e.t) }
        let total = max(1, talk.values.reduce(0, +))
        let speakers = talk.sorted { $0.value > $1.value }.map { "\($0.key) \(Int(($0.value / total * 100).rounded()))%" }
        let chats = s.entries.filter { $0.kind == .chat && !s.isDeleted($0.id) }.count
        var out = header(meeting)
        if !speakers.isEmpty { out += "\n  who talked (share of speaking time): \(speakers.joined(separator: ", "))" }
        out += "\n  chat messages: \(chats)"
        if let u = meeting.driveURL { out += "\n  Google Doc: \(u)" }
        out += "\n\n"
        if let notes = s.summary?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
            let by = aiNote(s.dir, .notes)
            out += "Notes (written by AI from the transcript\(by.isEmpty ? " when the meeting ended" : by)):\n\n" + notes
            if let c = AIRun.load(s.dir).last(where: { $0.task == .cleanup }), (c.fixes ?? 0) > 0 {
                out += "\n\n(\(c.fixes!) misheard words in the transcript were corrected by \(c.provider.name).)"
            }
        } else {
            out += meeting.live ? "No notes yet: the meeting is still being recorded. Use get_transcript for what's been said so far."
                                : "No notes for this meeting (AI clean-up was off). Use get_transcript to read it."
        }
        return out
    }

    // MARK: get_transcript

    static func getTranscript(_ a: [String: Any]) throws -> String {
        let (_, s) = try session(a)
        let view: TranscriptView
        switch a["view"] as? String ?? "transcript" {
        case "with_chat", "withChat": view = .withChat
        case "chat": view = .chat
        default: view = .transcript
        }
        let full = s.markdown(view)
        let offset = max(0, (a["offset"] as? Int) ?? 0)
        let size = max(2000, (a["max_chars"] as? Int) ?? 40000)
        guard offset < full.count else { return offset == 0 ? "This meeting has no transcript." : "No more text: the transcript is \(full.count) characters." }
        let start = full.index(full.startIndex, offsetBy: offset)
        var end = full.index(start, offsetBy: size, limitedBy: full.endIndex) ?? full.endIndex
        if end < full.endIndex, let nl = full[start..<end].lastIndex(of: "\n"), full.distance(from: start, to: nl) > size / 2 {
            end = full.index(after: nl)   // end the page at a line break
        }
        var out = String(full[start..<end])
        let next = full.distance(from: full.startIndex, to: end)
        if end < full.endIndex {
            out += "\n\n[\(next) of \(full.count) characters. More follows: call get_transcript again with offset \(next).]"
        }
        return out
    }

    // MARK: JSON-RPC out

    static func reply(id: Any, result: [String: Any]) { write(["jsonrpc": "2.0", "id": id, "result": result]) }
    static func reply(id: Any, error: (Int, String)) { write(["jsonrpc": "2.0", "id": id, "error": ["code": error.0, "message": error.1]]) }
    static func write(_ obj: [String: Any]) {
        guard let d = try? JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes]),
              let s = String(data: d, encoding: .utf8) else { return }
        FileHandle.standardOutput.write((s + "\n").data(using: .utf8)!)
    }
}
