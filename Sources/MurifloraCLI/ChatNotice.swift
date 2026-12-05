import AppKit
import ApplicationServices
import MurifloraKit

/// Telling people in the meeting that it's being transcribed: a note in Zoom's chat, posted once per chat.
///
/// Before posting, the chat is checked for an earlier note (from you, or from anyone else using Muriflora), up to
/// `lookback` messages back. Zoom only builds the chat rows that are on screen, so older messages are reached by
/// scrolling the chat list up, and then it's scrolled back to the bottom.
extension ZoomChat {
    enum NoticeResult: Equatable {
        case posted
        case alreadyThere(by: String)
        case ask(reason: String)
        case failed(reason: String)
        case off

        /// One line for the app ("◇ notice: …").
        var line: String {
            switch self {
            case .posted: return "◇ notice: posted"
            case .alreadyThere(let by): return "◇ notice: already-there \(by)"
            case .ask(let reason): return "◇ notice: ask \(reason)"
            case .failed(let reason): return "◇ notice: failed \(reason)"
            case .off: return "◇ notice: off"
            }
        }
    }

    /// A message counts as a note if it names Muriflora (the default note always does, through its link).
    static func isNotice(_ m: Message) -> Bool { m.text.lowercased().contains("muriflora") }

    /// Does what the settings say. Opens the chat panel if needed (to read it, and to post).
    func runNotice(_ s: Settings) -> NoticeResult {
        if s.noticeMode == .off { return .off }
        guard window != nil else { return .ask(reason: "no Zoom meeting window") }
        openChatPanel()
        var visible: [Message]?
        for _ in 0..<10 { visible = visibleMessages(anySender: true); if visible != nil { break }; Thread.sleep(forTimeInterval: 0.3) }
        guard visible != nil else { return .ask(reason: "Zoom's chat isn't available") }
        if s.noticeMode != .always, let earlier = recentMessages(limit: s.noticeLookback).last(where: Self.isNotice) {
            return .alreadyThere(by: earlier.sender)
        }
        if s.noticeMode == .ask { return .ask(reason: "reminder") }
        if let to = recipient(), !to.lowercased().hasPrefix("message everyone") {
            return .failed(reason: "Zoom's chat is set to send to one person (\(to)), not everyone")
        }
        return postNotice(s) ? .posted : .failed(reason: "couldn't type into Zoom's chat")
    }

    // MARK: reading further back

    private func chatTable() -> AXUIElement? {
        guard let w = window else { return nil }
        var budget = 1500
        return find(w, budget: &budget) {
            (self.str($0, kAXRoleAttribute) == "AXTable") && (self.str($0, kAXDescriptionAttribute)?.hasPrefix("Chat list") == true)
        }
    }

    private func scrollBar(_ table: AXUIElement) -> AXUIElement? {
        var e: AXUIElement? = table
        for _ in 0..<3 {
            guard let cur = e else { return nil }
            if let bar = attr(cur, kAXVerticalScrollBarAttribute) { return (bar as! AXUIElement) }
            e = attr(cur, kAXParentAttribute).map { $0 as! AXUIElement }
        }
        return nil
    }

    /// Up to `limit` of the latest chat messages, oldest first. Scrolls up through the chat if it has to, then back.
    func recentMessages(limit: Int) -> [Message] {
        var all = visibleMessages(anySender: true) ?? []
        guard all.count < limit, let table = chatTable(), let bar = scrollBar(table),
              let start = attr(bar, kAXValueAttribute) as? Double, start > 0.001 else { return Array(all.suffix(limit)) }
        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(bar, kAXValueAttribute as CFString, &settable) == .success, settable.boolValue else {
            return Array(all.suffix(limit))
        }
        var pos = start
        var stalls = 0
        while all.count < limit, pos > 0.001, stalls < 3 {
            pos = max(0, pos - 0.08)
            AXUIElementSetAttributeValue(bar, kAXValueAttribute as CFString, pos as CFNumber)
            Thread.sleep(forTimeInterval: 0.15)
            let page = visibleMessages(anySender: true) ?? []
            let before = all.count
            all = Self.prepend(page, to: all)
            stalls = all.count == before ? stalls + 1 : 0
        }
        AXUIElementSetAttributeValue(bar, kAXValueAttribute as CFString, 1.0 as CFNumber)   // back to the newest
        return Array(all.suffix(limit))
    }

    /// Joins a page from further up onto what we have, using the overlap between them.
    static func prepend(_ page: [Message], to have: [Message]) -> [Message] {
        guard !page.isEmpty else { return have }
        guard !have.isEmpty else { return page }
        // the longest end of `page` that matches the start of `have`
        for n in stride(from: min(page.count, have.count), through: 1, by: -1)
        where Array(page.suffix(n)) == Array(have.prefix(n)) {
            return Array(page.dropLast(n)) + have
        }
        // no overlap: the page is entirely older (we scrolled further than a screen)
        return page + have
    }

    // MARK: posting

    /// Zoom's message box: an editable text area below the chat list.
    private func composeBox() -> AXUIElement? {
        guard let w = window, let table = chatTable() else { return nil }
        let tableFrame = frame(table)
        var found: [(AXUIElement, Int)] = []
        var budget = 3000
        func walk(_ e: AXUIElement, _ depth: Int) {
            budget -= 1
            guard budget > 0, depth < 14, !CFEqual(e, table) else { return }
            let role = str(e, kAXRoleAttribute) ?? ""
            if role == "AXTextArea" || role == "AXTextField" {
                var settable: DarwinBoolean = false
                AXUIElementIsAttributeSettable(e, kAXValueAttribute as CFString, &settable)
                if settable.boolValue {
                    let words = [kAXDescriptionAttribute, kAXPlaceholderValueAttribute, kAXTitleAttribute, "AXIdentifier", kAXHelpAttribute]
                        .compactMap { str(e, $0) }.joined(separator: " ").lowercased()
                    var score = 0
                    if words.contains("message") || words.contains("chat") { score += 2 }
                    if let t = tableFrame, let f = frame(e), f.minY >= t.maxY - 4, f.midX > t.minX, f.midX < t.maxX { score += 2 }
                    if !words.contains("search") { found.append((e, score)) }
                }
            }
            for k in kids(e) { walk(k, depth + 1) }
        }
        walk(w, 0)
        return found.filter { $0.1 >= 2 }.max { $0.1 < $1.1 }?.0
    }

    /// Who the message box sends to, as Zoom describes it ("Message everyone, Shift+Command+E").
    func recipient() -> String? { composeBox().flatMap { str($0, kAXDescriptionAttribute) } }

    /// Zoom's Send button next to the message box.
    private func sendButton(near box: AXUIElement) -> AXUIElement? {
        var e: AXUIElement? = box
        for _ in 0..<3 {
            guard let cur = e, let parent = attr(cur, kAXParentAttribute).map({ $0 as! AXUIElement }) else { return nil }
            if let b = kids(parent).first(where: { str($0, kAXRoleAttribute) == "AXButton" && str($0, kAXDescriptionAttribute) == "Send" }) { return b }
            e = parent
        }
        return nil
    }

    func send(_ box: AXUIElement, pid: pid_t) {
        if let b = sendButton(near: box), AXUIElementPerformAction(b, kAXPressAction as CFString) == .success { return }
        key(36, pid: pid)
    }

    private func frame(_ e: AXUIElement) -> CGRect? {
        guard let p = attr(e, kAXPositionAttribute), let s = attr(e, kAXSizeAttribute) else { return nil }
        var pt = CGPoint.zero, sz = CGSize.zero
        AXValueGetValue(p as! AXValue, .cgPoint, &pt)
        AXValueGetValue(s as! AXValue, .cgSize, &sz)
        return CGRect(origin: pt, size: sz)
    }

    private var zoomPID: pid_t? {
        NSRunningApplication.runningApplications(withBundleIdentifier: ZoomReader.bundleID).first?.processIdentifier
    }

    private func key(_ code: CGKeyCode, pid: pid_t, unicode: [UniChar]? = nil) {
        for down in [true, false] {
            guard let ev = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) else { continue }
            if let u = unicode { ev.keyboardSetUnicodeString(stringLength: u.count, unicodeString: u) }
            ev.postToPid(pid)
        }
    }

    /// Whether `text` now shows as the newest of your messages.
    private func appeared(_ text: String, before: Int) -> Bool {
        for _ in 0..<10 {
            Thread.sleep(forTimeInterval: 0.3)
            let now = visibleMessages(anySender: true) ?? []
            let head = String(text.prefix(30))
            if now.suffix(3).contains(where: { $0.text.hasPrefix(head) }) && (now.count > before || before >= 5) { return true }
        }
        return false
    }

    /// The note, with "Muriflora" linked to the page about it (Zoom's Add Link). If Zoom's link box can't be used, the
    /// address goes after the text instead.
    func postNotice(_ s: Settings) -> Bool {
        let text = s.noticeMessage
        guard let box = composeBox(), let pid = zoomPID,
              let word = text.range(of: "Muriflora", options: [.caseInsensitive, .backwards]) else { return post(s.noticePlain) }
        let draft = str(box, kAXValueAttribute) ?? ""
        guard draft.isEmpty else { return post(s.noticePlain) }   // don't disturb something half-typed
        let before = visibleMessages(anySender: true)?.count ?? 0
        AXUIElementSetAttributeValue(box, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(box, kAXValueAttribute as CFString, text as CFString)
        let start = text.utf16.distance(from: text.startIndex, to: word.lowerBound)
        var range = CFRange(location: start, length: text.utf16.distance(from: word.lowerBound, to: word.upperBound))
        if AXUIElementSetAttributeValue(box, kAXSelectedTextRangeAttribute as CFString, AXValueCreate(.cfRange, &range)!) == .success,
           addLink(Settings.noticeLink, near: box) {
            send(box, pid: pid)
            if appeared(text, before: before) || (str(box, kAXValueAttribute) ?? "").isEmpty { return true }
        }
        AXUIElementSetAttributeValue(box, kAXValueAttribute as CFString, "" as CFString)
        return post(s.noticePlain)
    }

    /// Zoom's Add Link (in the Format toolbar): fills in the link for the selected text and saves.
    private func addLink(_ url: String, near box: AXUIElement) -> Bool {
        func button(_ name: String) -> AXUIElement? {
            var e: AXUIElement? = box
            for _ in 0..<3 {
                guard let cur = e, let parent = attr(cur, kAXParentAttribute).map({ $0 as! AXUIElement }) else { return nil }
                if let b = kids(parent).first(where: { str($0, kAXRoleAttribute) == "AXButton" && str($0, kAXDescriptionAttribute) == name }) { return b }
                e = parent
            }
            return nil
        }
        var opened = false
        if button("Add Link") == nil, let f = button("Format") { AXUIElementPerformAction(f, kAXPressAction as CFString); opened = true; Thread.sleep(forTimeInterval: 0.3) }
        defer { if opened, let f = button("Format") { AXUIElementPerformAction(f, kAXPressAction as CFString) } }
        guard let add = button("Add Link"), AXUIElementPerformAction(add, kAXPressAction as CFString) == .success else { return false }
        // the link box is a small untitled window: "Text to display", "Link", Save, Cancel
        for _ in 0..<10 {
            Thread.sleep(forTimeInterval: 0.2)
            guard let pid = zoomPID else { return false }
            let app = AXUIElementCreateApplication(pid)
            for w in (attr(app, kAXWindowsAttribute) as? [AXUIElement]) ?? [] where (str(w, kAXTitleAttribute) ?? "").isEmpty {
                let parts = kids(w)
                let fields = parts.filter { str($0, kAXRoleAttribute) == "AXTextField" }
                guard fields.count == 2, let save = parts.first(where: { str($0, kAXDescriptionAttribute) == "Save" }) else { continue }
                AXUIElementSetAttributeValue(fields[1], kAXValueAttribute as CFString, url as CFString)
                guard str(fields[1], kAXValueAttribute) == url else {
                    if let c = parts.first(where: { str($0, kAXDescriptionAttribute) == "Cancel" }) { AXUIElementPerformAction(c, kAXPressAction as CFString) }
                    return false
                }
                AXUIElementPerformAction(save, kAXPressAction as CFString)
                Thread.sleep(forTimeInterval: 0.3)
                return true
            }
        }
        return false
    }

    /// Types `text` into Zoom's chat and sends it. Leaves anything you'd half-typed there as it was if it can't.
    func post(_ text: String) -> Bool {
        guard let box = composeBox(), let pid = zoomPID else { return false }
        let draft = str(box, kAXValueAttribute) ?? ""
        let before = visibleMessages(anySender: true)?.count ?? 0
        AXUIElementSetAttributeValue(box, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        // 1. set the text, then press Return
        AXUIElementSetAttributeValue(box, kAXValueAttribute as CFString, text as CFString)
        if (str(box, kAXValueAttribute) ?? "") == text {
            send(box, pid: pid)
            if appeared(text, before: before) { restore(box, draft); return true }
            // The box emptied, so Zoom took it: count it as sent rather than risk posting twice.
            if (str(box, kAXValueAttribute) ?? "").isEmpty { restore(box, draft); return true }
            return false
        }
        // 2. type it as keystrokes, then Return
        AXUIElementSetAttributeValue(box, kAXValueAttribute as CFString, "" as CFString)
        let units = Array(text.utf16)
        for i in stride(from: 0, to: units.count, by: 16) {
            key(0, pid: pid, unicode: Array(units[i..<min(i + 16, units.count)]))
            Thread.sleep(forTimeInterval: 0.01)
        }
        Thread.sleep(forTimeInterval: 0.2)
        send(box, pid: pid)
        if appeared(text, before: before) { restore(box, draft); return true }
        AXUIElementSetAttributeValue(box, kAXValueAttribute as CFString, draft as CFString)
        return false
    }

    private func restore(_ box: AXUIElement, _ draft: String) {
        guard !draft.isEmpty else { return }
        AXUIElementSetAttributeValue(box, kAXValueAttribute as CFString, draft as CFString)
    }
}
