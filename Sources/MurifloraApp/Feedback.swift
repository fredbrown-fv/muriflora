import AppKit
import MurifloraKit

/// Help → Report a Problem: opens the Muriflora feedback Google Form in the browser, filled in with what the user
/// wrote and, if they chose, diagnostics. The form needs a Google sign-in and only its owner sees responses.
/// Nothing is sent from the app itself: the user reviews everything in the form and submits it there.
@MainActor
enum Feedback {
    static let form = "https://docs.google.com/forms/d/e/1FAIpQLSdemEUfFIbUM8unOoLFEn0MBQeG9Ze-P3IFAl0avFOwX5FeUw/viewform"
    static let kinds = ["broken": "Something isn't working", "idea": "An idea or request", "other": "Something else"]
    private static let kindField = "entry.218601568", textField = "entry.1704538428", diagField = "entry.943767936"

    static func open(kind: String, text: String, diagnostics: String?) {
        var c = URLComponents(string: form)!
        var items = [URLQueryItem(name: "usp", value: "pp_url")]
        if let k = kinds[kind] { items.append(URLQueryItem(name: kindField, value: k)) }
        if !text.isEmpty { items.append(URLQueryItem(name: textField, value: text)) }
        if let d = diagnostics, !d.isEmpty { items.append(URLQueryItem(name: diagField, value: d)) }
        c.queryItems = items
        // a long link can be refused: keep it well under browsers' and Google's limits
        if let url = c.url, url.absoluteString.count < 7000 { NSWorkspace.shared.open(url); return }
        c.queryItems = items.filter { $0.name != diagField }
        if let url = c.url { NSWorkspace.shared.open(url) }
    }

    /// Technical details only: versions, permissions, settings, and the latest recording's own messages.
    /// Nothing anyone said or typed, no meeting names or people, no secrets; your home folder shows as ~.
    static func diagnostics(core: Core) -> String {
        let u = Updates.shared, p = Permissions.current(), s = Settings.load(), c = ClaudeSetup.state()
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let zoom = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "us.zoom.xos")
            .flatMap { Bundle(url: $0)?.infoDictionary?["CFBundleShortVersionString"] as? String } ?? "not found"
        var out = [
            "Muriflora \(u.version) (build \(u.build), \(u.commit)) beta",
            "macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion), Zoom \(zoom)",
            "Permissions: accessibility \(p.accessibility ? "on" : "OFF"), screen \(p.screen ? "on" : "OFF"), microphone \(p.microphone ? "on" : "OFF")",
            "Now: \(core.phase.rawValue)\(core.inMeeting ? ", in a Zoom meeting" : "")",
            "Settings: start \(Prefs.shared.startMode.rawValue), note \(s.noticeMode.rawValue)/\(s.noticeLookback), chat panel \(s.openChatPanel), "
                + "Drive \(s.driveEnabled), audio \(s.audioDays) d, transcripts \(s.transcriptDays) d, auto-update \(u.autoUpdate)",
            "Claude: Code \(c.code.rawValue), Desktop \(c.desktop.rawValue)",
            "Updates: \(u.statusText)\(u.installError.map { " / last install error: \($0)" } ?? "")",
            "Meetings: \(core.index.count)",
        ]
        if let problem = core.problem { out.append("Problem shown: \(problem)") }
        if let last = core.index.max(by: { $0.start < $1.start }) {
            out.append("Last recording: \(last.minutes) min, \(last.people.count) people, \(last.unfinished == true ? "unfinished" : "finished")")
            out += recorderLog(Paths.root.appendingPathComponent(last.id))
        }
        return out.joined(separator: "\n").replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }

    /// The recorder's status lines from a meeting's log; everything that carries words or names is left out.
    private static func recorderLog(_ dir: URL) -> [String] {
        guard let text = try? String(contentsOf: dir.appendingPathComponent("recorder.log"), encoding: .utf8) else { return [] }
        let kept = text.split(separator: "\n").map(String.init).compactMap { line -> String? in
            if line.hasPrefix("◇ notice: ") { return line.split(separator: " ").prefix(3).joined(separator: " ") } // not who posted it
            let keep = ["---", "⚠", "error", "■", "●", "Transcribing", "Writing notes", "(Live transcription", "capture stopped",
                        "audio write error", "Couldn't", "The speech engine"]
            return keep.contains(where: { line.hasPrefix($0) }) ? String(line.prefix(200)) : nil
        }
        return kept.isEmpty ? [] : ["Recorder log (status lines only):"] + kept.suffix(25)
    }
}
