import AppKit
import ApplicationServices

/// One look at the Zoom desktop app: who is in the call, who Zoom marks as talking, and which tile is you.
struct ZoomReading: Codable, Equatable {
    var participants: [String]
    var speaking: [String]
    var me: String?
    /// Which signal named the speaker: "green edge", "zoom", "big tile" (for checking accuracy later)
    var source: String? = nil
}

/// Reads Zoom's meeting window through macOS Accessibility.
///
/// Zoom draws each video tile as an AXTabGroup whose description reads
/// "Name, Computer audio unmuted, Video off" and gains ", Active speaker" on the person talking.
/// Zoom only marks an active speaker once three or more people are in the call.
/// The floating video window shown while someone shares their screen says "Talking: Name".
final class ZoomReader {
    static let bundleID = "us.zoom.xos"

    private let attributeKeys = [
        kAXRoleAttribute, kAXDescriptionAttribute, kAXTitleAttribute,
        kAXValueAttribute, kAXIdentifierAttribute, kAXChildrenAttribute, kAXSizeAttribute,
    ] as [String] as CFArray

    var zoomApp: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).first
    }

    static func isTrusted(prompt: Bool) -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([key: prompt] as CFDictionary)
    }

    /// The Zoom windows that hold a meeting.
    func meetingWindows() -> [AXUIElement] {
        guard let app = zoomApp else { return [] }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(axApp, 0.5)
        guard let windows = attr(axApp, kAXWindowsAttribute) as? [AXUIElement] else { return [] }
        return windows.filter { w in
            let title = (attr(w, kAXTitleAttribute) as? String) ?? ""
            let ident = (attr(w, kAXIdentifierAttribute) as? String) ?? ""
            return ident.hasPrefix("zm.meeting") || title.hasPrefix("Zoom Meeting")
                || title.hasPrefix("Zoom Webinar") || title == "zoom floating video window"
        }
    }

    /// Windows we've asked for screen-reader detail, to switch back off when we stop.
    private var enhanced: [AXUIElement] = []

    /// Zoom only adds ", active speaker" to the talking person's tile once a screen reader asks for it,
    /// by setting AXEnhancedUserInterface on the meeting *window* (found by Cora; the app element rejects it).
    private func enhance(_ w: AXUIElement) {
        guard !enhanced.contains(where: { CFEqual($0, w) }) else { return }
        if AXUIElementSetAttributeValue(w, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue) == .success {
            enhanced.append(w)
        } else {
            enhanced.append(w) // unsupported: don't keep retrying every half second
        }
    }

    /// Switches Zoom's screen-reader detail back off. Call when watching or recording ends.
    func restore() {
        for w in enhanced { AXUIElementSetAttributeValue(w, "AXEnhancedUserInterface" as CFString, kCFBooleanFalse) }
        enhanced = []
    }

    /// Titles of all Zoom windows, to help when no meeting window is found.
    func allWindowTitles() -> [String] {
        guard let app = zoomApp else { return [] }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        guard let windows = attr(axApp, kAXWindowsAttribute) as? [AXUIElement] else { return [] }
        return windows.map { w in
            let title = (attr(w, kAXTitleAttribute) as? String) ?? "(untitled)"
            let ident = (attr(w, kAXIdentifierAttribute) as? String) ?? "-"
            return "\(title)  [id: \(ident)]"
        }
    }

    func read() -> ZoomReading? {
        let windows = meetingWindows()
        guard !windows.isEmpty else { return nil }
        var participants: [String] = []
        var speaking: [String] = []
        var me: String?
        var speakerView = false
        var tiles: [(name: String, area: Double, muted: Bool)] = []
        let deadline = Date().addingTimeInterval(2)
        func add(_ name: String) { if !participants.contains(name) { participants.append(name) } }
        for w in windows {
            enhance(w)
            var budget = 2500
            var listDepth: Int? // inside the Participants panel's list while deeper than this
            walk(w, depth: 0, budget: &budget, deadline: deadline) { node in
                if let d = listDepth, node.depth <= d { listDepth = nil }
                if node.role == "AXTabGroup", let d = node.description, let tile = Self.parseTile(d) {
                    add(tile.name)
                    tiles.append((tile.name, node.area, tile.muted))
                    if tile.talking, !speaking.contains(tile.name) { speaking.append(tile.name) }
                    if tile.isMe { me = tile.name }
                    return false // a tile's children are only buttons
                }
                // Zoom 7.2.5: the View button reads "View options, Speaker" in Speaker view
                if node.role == "AXButton", let d = node.description, d.hasPrefix("View options, Speaker") {
                    speakerView = true
                }
                // The Participants panel (when open) lists everyone, not just the tiles on this page
                if node.role == "AXOutline", (node.description ?? node.title) == "Participants list" {
                    listDepth = node.depth
                } else if listDepth != nil, node.role == "AXStaticText", let text = node.value ?? node.title {
                    let (name, tags) = Self.stripTags(text)
                    if !name.isEmpty, name.count <= 60 {
                        add(name)
                        if tags.contains("me") { me = name }
                    }
                }
                for text in [node.value, node.title, node.description].compactMap({ $0 }) {
                    if let name = Self.parseTalkingLabel(text), !speaking.contains(name) { speaking.append(name) }
                }
                return true
            }
        }
        // Fallbacks when Zoom marks no one (ideas from Nook's Zoom reader), strongest first:
        // 1. Speaker view: the one big tile is whoever is talking, unless they're muted.
        if speaking.isEmpty, speakerView, let big = tiles.max(by: { $0.area < $1.area }),
           tiles.filter({ $0.area >= big.area * 0.8 }).count == 1, !big.muted {
            speaking.append(big.name)
        }
        // 2. Exactly one other person unmuted, in any view.
        if speaking.isEmpty {
            let mine = me ?? Identity.myName(in: participants)
            let open = Set(tiles.filter { !$0.muted && $0.name != mine }.map(\.name))
            if open.count == 1, let only = open.first { speaking.append(only) }
        }
        if me == nil, !participants.isEmpty {
            let guess = Identity.myName(in: participants)
            if participants.contains(guess) { me = guess }
        }
        return ZoomReading(participants: participants, speaking: speaking, me: me)
    }

    /// The meeting windows' accessibility tree as indented text, for calibrating against a new Zoom version.
    func dump(maxDepth: Int = 14) -> String {
        var out = ""
        let deadline = Date().addingTimeInterval(5)
        for w in meetingWindows() {
            var budget = 3000
            walk(w, depth: 0, budget: &budget, deadline: deadline, maxDepth: maxDepth) { node in
                let parts = [
                    node.role,
                    node.title.map { "title=\"\($0)\"" },
                    node.description.map { "desc=\"\($0)\"" },
                    node.value.map { "value=\"\($0)\"" },
                    node.identifier.map { "id=\($0)" },
                ].compactMap { $0 }
                out += String(repeating: "  ", count: node.depth) + parts.joined(separator: " ") + "\n"
                return true
            }
        }
        return out
    }

    // MARK: - Parsing Zoom's words (English Zoom UI)

    private static let audioStates: Set<String> = [
        "computer audio unmuted", "computer audio muted", "no audio connected",
        "phone audio unmuted", "phone audio muted", "audio unmuted", "audio muted",
    ]
    private static let tagWords: Set<String> = ["host", "co-host", "cohost", "me", "guest", "participant"]

    /// "Ana Ruiz (Host), Computer audio unmuted, Video off, Active speaker" → Ana Ruiz, talking
    static func parseTile(_ description: String) -> (name: String, talking: Bool, isMe: Bool, muted: Bool)? {
        let fields = description.components(separatedBy: ", ")
        guard fields.count >= 2,
              let state = fields.firstIndex(where: { audioStates.contains($0.lowercased()) }),
              state > 0 else { return nil }
        let talking = fields[state...].contains { $0.lowercased() == "active speaker" }
        let (name, tags) = stripTags(fields[..<state].joined(separator: ", "))
        guard !name.isEmpty else { return nil }
        let muted = fields[state].lowercased().hasSuffix(" muted") || fields[state].lowercased() == "no audio connected"
        return (name, talking, tags.contains("me"), muted)
    }

    /// "Talking: Ana Ruiz" → Ana Ruiz
    static func parseTalkingLabel(_ text: String) -> String? {
        guard text.hasPrefix("Talking:") else { return nil }
        let name = stripTags(String(text.dropFirst("Talking:".count))).name
        return name.isEmpty || name.count > 60 ? nil : name
    }

    /// Removes Zoom's own trailing tags: "Ana Ruiz (Host, me)" → ("Ana Ruiz", ["host", "me"])
    static func stripTags(_ raw: String) -> (name: String, tags: [String]) {
        var name = raw.trimmingCharacters(in: .whitespaces)
        var tags: [String] = []
        while name.hasSuffix(")"), let open = name.lastIndex(of: "(") {
            let inner = name[name.index(after: open)..<name.index(before: name.endIndex)]
            let words = inner.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            guard !words.isEmpty, words.allSatisfy({ tagWords.contains($0) }) else { break }
            tags += words
            name = String(name[..<open]).trimmingCharacters(in: .whitespaces)
        }
        return (name, tags)
    }

    // MARK: - Accessibility tree walking

    private struct Node {
        let role: String
        let title: String?
        let description: String?
        let value: String?
        let identifier: String?
        let depth: Int
        var area: Double = 0
    }

    /// Visits the tree depth-first; `visit` returns false to skip an element's children.
    private func walk(_ e: AXUIElement, depth: Int, budget: inout Int, deadline: Date, maxDepth: Int = 14,
                      visit: (Node) -> Bool) {
        budget -= 1
        guard budget > 0, Date() < deadline else { return }
        var raw: CFArray?
        AXUIElementCopyMultipleAttributeValues(e, attributeKeys, AXCopyMultipleAttributeOptions(rawValue: 0), &raw)
        let vals = (raw as? [AnyObject]) ?? []
        func at(_ i: Int) -> AnyObject? {
            guard i < vals.count else { return nil }
            let v = vals[i]
            if CFGetTypeID(v) == AXValueGetTypeID(), AXValueGetType(v as! AXValue) == .axError { return nil }
            return v
        }
        func text(_ i: Int) -> String? {
            guard let s = at(i) as? String, !s.isEmpty else { return nil }
            return s.count > 300 ? String(s.prefix(300)) : s
        }
        let role = text(0) ?? ""
        // never copy what someone types
        let value = (role == "AXTextField" || role == "AXTextArea") ? nil : text(3)
        var node = Node(role: role, title: text(2), description: text(1), value: value, identifier: text(4), depth: depth)
        if let v = at(6), CFGetTypeID(v) == AXValueGetTypeID() {
            var size = CGSize.zero
            if AXValueGetValue(v as! AXValue, .cgSize, &size) { node.area = Double(size.width * size.height) }
        }
        guard visit(node), depth < maxDepth, let kids = at(5) as? [AXUIElement] else { return }
        for k in kids {
            guard budget > 0 else { break }
            walk(k, depth: depth + 1, budget: &budget, deadline: deadline, maxDepth: maxDepth, visit: visit)
        }
    }

    private func attr(_ e: AXUIElement, _ name: String) -> AnyObject? {
        var v: AnyObject?
        return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }
}
