import AppKit
import ApplicationServices

/// Reads Zoom's meeting chat, meeting title and participant count through Accessibility (Zoom 7.2.5).
///
/// Chat panel layout: AXTable "Chat list" → AXRow → cell (id ZMTextMessageCellView / ZMGiphyMessageCellView) with
/// children: sender (AXUnknown holding an AXLink), time (AXStaticText "3:14 PM"), text (AXUnknown holding an
/// AXTextArea). A follow-on message from the same sender has no sender or time. Zoom only builds rows that are on
/// screen, so the chat panel must be open; new messages appear at the bottom.
final class ZoomChat {
    struct Message: Equatable, Hashable {
        var sender: String
        var text: String
        var clock: String
    }

    let reader = ZoomReader()

    func attr(_ e: AXUIElement, _ n: String) -> AnyObject? {
        var v: AnyObject?
        return AXUIElementCopyAttributeValue(e, n as CFString, &v) == .success ? v : nil
    }
    func str(_ e: AXUIElement, _ n: String) -> String? { attr(e, n) as? String }
    func kids(_ e: AXUIElement) -> [AXUIElement] { (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] }

    func find(_ e: AXUIElement, depth: Int = 0, budget: inout Int, _ pred: (AXUIElement) -> Bool) -> AXUIElement? {
        budget -= 1
        guard budget > 0 else { return nil }
        if pred(e) { return e }
        guard depth < 12 else { return nil }
        for k in kids(e) { if let f = find(k, depth: depth + 1, budget: &budget, pred) { return f } }
        return nil
    }

    var window: AXUIElement? {
        reader.meetingWindows().first { (str($0, kAXTitleAttribute))?.hasPrefix("Zoom Meeting") == true }
            ?? reader.meetingWindows().first
    }

    /// The meeting topic Zoom shows in its top bar ("Cycle Planning - Telephony").
    func meetingTitle() -> String? {
        guard let w = window else { return nil }
        var budget = 800
        let b = find(w, budget: &budget) { self.str($0, "AXIdentifier") == "MeetingTopBarInfoButton" }
        return b.flatMap { str($0, kAXDescriptionAttribute) }.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// "Open participants panel, closed, 11 participants" → 11
    func participantCount() -> Int? {
        guard let w = window else { return nil }
        var budget = 800
        guard let b = find(w, budget: &budget, { self.str($0, "AXIdentifier") == "participant" }),
              let d = str(b, kAXDescriptionAttribute) else { return nil }
        let words = d.replacingOccurrences(of: ",", with: " ").split(separator: " ")
        guard let i = words.lastIndex(where: { $0.hasPrefix("participant") }), i > 0 else { return nil }
        return Int(words[i - 1])
    }

    /// Presses Zoom's chat button if the chat panel is closed. Returns true when the panel is (now) open.
    @discardableResult
    func openChatPanel() -> Bool {
        guard let w = window else { return false }
        var budget = 800
        guard let b = find(w, budget: &budget, { self.str($0, "AXIdentifier") == "chat" }) else { return false }
        let d = str(b, kAXDescriptionAttribute) ?? ""
        if d.hasPrefix("Close chat") { return true }
        return AXUIElementPerformAction(b, kAXPressAction as CFString) == .success
    }

    /// Messages currently on screen in the chat panel, oldest first; nil when the panel isn't open.
    /// A follow-on message whose sender has scrolled off the top is left out, unless `anySender` (then its sender is "").
    func visibleMessages(anySender: Bool = false) -> [Message]? {
        guard let w = window else { return nil }
        var budget = 1500
        guard let table = find(w, budget: &budget, {
            (self.str($0, kAXRoleAttribute) == "AXTable") && (self.str($0, kAXDescriptionAttribute)?.hasPrefix("Chat list") == true)
        }) else { return nil }
        var out: [Message] = []
        var lastSender = "", lastClock = ""
        for row in kids(table) {
            for cell in kids(row) {
                let id = str(cell, "AXIdentifier") ?? ""
                guard id.hasPrefix("ZM"), id.hasSuffix("MessageCellView") else { continue }
                // In order: [profile button] [sender] [time] [text] [link preview]. The sender and time are left out
                // of a follow-on message from the same person. Whatever comes before the time is the sender.
                var sender: String?, clock: String?, text: String?
                let parts = kids(cell)
                let timeAt = parts.firstIndex { str($0, kAXRoleAttribute) == "AXStaticText" }
                for (i, part) in parts.enumerated() {
                    let role = str(part, kAXRoleAttribute) ?? ""
                    guard role != "AXButton" else { continue }
                    var value = str(part, kAXValueAttribute) ?? str(part, kAXDescriptionAttribute)
                    // a link's preview card: its text is in the description ("Title Description/n")
                    if value == "\u{FFFC}", let d = str(part, kAXDescriptionAttribute) {
                        value = d.replacingOccurrences(of: "/n", with: "").trimmingCharacters(in: .whitespaces)
                    }
                    if role == "AXStaticText" { clock = value; continue }
                    guard role == "AXUnknown", let v = value, v != "\u{FFFC}", !v.isEmpty else { continue }
                    if let t = timeAt, i < t { sender = sender ?? v }
                    else if text == nil { text = v }
                }
                // Zoom also sums the row up in its description: "Sender, text, 3:14 PM" ("text, " for a follow-on).
                // That's the most reliable reading when the parts come in a different order (your own linked message).
                if let d = str(cell, kAXDescriptionAttribute), !d.isEmpty {
                    var rest = d
                    if let r = rest.range(of: #", (\d{1,2}:\d{2}([ \x{202F}\x{00A0}]?[AP]M)?)?$"#, options: .regularExpression) {
                        let tail = rest[r].dropFirst(2)
                        if !tail.isEmpty { clock = String(tail) }
                        rest = String(rest[..<r.lowerBound])
                    }
                    if timeAt != nil, let comma = rest.range(of: ", ") {
                        sender = String(rest[..<comma.lowerBound]); rest = String(rest[comma.upperBound...])
                    }
                    if !rest.isEmpty { text = rest }
                }
                if id.contains("Giphy") { text = "[GIF]" }
                let s = sender ?? lastSender, c = clock ?? lastClock
                lastSender = s; lastClock = c
                guard let t = text?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty, anySender || !s.isEmpty else { continue }
                out.append(Message(sender: s, text: t, clock: c))
            }
        }
        return out
    }
}

/// Turns repeated looks at the chat panel into a list of new messages (each reported once).
struct ChatTracker {
    private var seen: [ZoomChat.Message: Int] = [:]

    mutating func seed(_ known: [ZoomChat.Message]) { for m in known { seen[m, default: 0] += 1 } }

    mutating func newMessages(in visible: [ZoomChat.Message]) -> [ZoomChat.Message] {
        var counts: [ZoomChat.Message: Int] = [:]
        var fresh: [ZoomChat.Message] = []
        for m in visible {
            counts[m, default: 0] += 1
            if counts[m]! > seen[m, default: 0] { fresh.append(m); seen[m] = counts[m]! }
        }
        return fresh
    }
}

/// Join/leave events from who Zoom shows in the call.
/// Zoom only lists people whose tiles (or Participants-panel rows) are on screen, so someone counts as gone only
/// after 15 s unseen, and only while Zoom's participant count is below the number we think are present: switching
/// views or gallery pages doesn't make people "leave".
struct PresenceTracker {
    private(set) var present: [String: Double] = [:]   // name → last seen
    private var started = false
    var leaveAfter: Double = 15

    mutating func seed(_ names: [String], at t: Double) {
        for n in names where !n.isEmpty { present[n] = t }
        started = true
    }

    mutating func update(names: [String], count: Int?, at t: Double) -> [(kind: String, who: String, initial: Bool)] {
        var out: [(String, String, Bool)] = []
        for n in names {
            if present[n] == nil { out.append(("join", n, !started)) }
            present[n] = t
        }
        started = true
        if let count, count < present.count {
            let gone = present.filter { t - $0.value >= leaveAfter }.sorted { $0.value < $1.value }
            for (n, _) in gone.prefix(present.count - count) {
                present[n] = nil
                out.append(("leave", n, false))
            }
        }
        return out
    }
}
