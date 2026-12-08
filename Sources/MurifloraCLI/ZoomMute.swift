import ApplicationServices
import Foundation
import MurifloraKit

/// Whether you're muted in Zoom, read from the meeting toolbar's audio button (id "audio"), which Zoom 7.2.5
/// describes as "Unmute my audio" while you're muted and "Mute my audio" while you aren't. Reading one cached
/// button is a single Accessibility call, so it can be checked several times a second.
///
/// nil means "can't tell" (no Zoom meeting, or a toolbar this doesn't recognise): the mic is kept, so
/// recording a Teams or Google Meet call (or any other sound) works as before.
final class ZoomMute {
    private let reader = ZoomReader()
    private var button: AXUIElement?
    private var lastSearch = 0.0

    /// "Unmute my audio" → muted; "Mute my audio" → not muted; anything else → nil.
    static func parse(_ description: String) -> Bool? {
        let d = description.lowercased().trimmingCharacters(in: .whitespaces)
        if d.hasPrefix("unmute my audio") || d == "unmute" { return true }
        if d.hasPrefix("mute my audio") || d == "mute" { return false }
        return nil
    }

    func isMuted() -> Bool? {
        if let b = button {
            var v: AnyObject?
            if AXUIElementCopyAttributeValue(b, kAXDescriptionAttribute as CFString, &v) == .success,
               let d = v as? String, let m = Self.parse(d) { return m }
            button = nil   // the meeting window closed or the toolbar was rebuilt
        }
        // look again at most every 2 s: a full search walks the meeting window
        guard hostNow() - lastSearch > 2 else { return nil }
        lastSearch = hostNow()
        for w in reader.meetingWindows() {
            var budget = 4000
            if let b = find(in: w, budget: &budget) {
                button = b
                var v: AnyObject?
                if AXUIElementCopyAttributeValue(b, kAXDescriptionAttribute as CFString, &v) == .success,
                   let d = v as? String { return Self.parse(d) }
            }
        }
        return nil
    }

    private func find(in e: AXUIElement, budget: inout Int, depth: Int = 0) -> AXUIElement? {
        budget -= 1
        guard budget > 0, depth < 14 else { return nil }
        var v: AnyObject?
        if AXUIElementCopyAttributeValue(e, kAXIdentifierAttribute as CFString, &v) == .success, v as? String == "audio" {
            var role: AnyObject?
            AXUIElementCopyAttributeValue(e, kAXRoleAttribute as CFString, &role)
            if role as? String == "AXButton" { return e }
        }
        var kids: AnyObject?
        guard AXUIElementCopyAttributeValue(e, kAXChildrenAttribute as CFString, &kids) == .success,
              let list = kids as? [AXUIElement] else { return nil }
        for k in list {
            // a video tile's children are only its own buttons ("Mute" on someone else's tile is not yours)
            var r: AnyObject?
            AXUIElementCopyAttributeValue(k, kAXRoleAttribute as CFString, &r)
            if r as? String == "AXTabGroup" { continue }
            if let hit = find(in: k, budget: &budget, depth: depth + 1) { return hit }
            if budget <= 0 { break }
        }
        return nil
    }
}

/// While you're muted in Zoom, your mic is written as silence, so nothing you say then reaches the transcript
/// (or the audio file). Checks about 6 times a second, so little is lost when you unmute and start talking.
/// Call it before the recorder starts: it looks once before returning.
/// MURIFLORA_TEST_ZOOM_MUTED="from-to,…" (seconds into the recording) stands in for Zoom in the regression tests.
func watchZoomMute(_ recorder: Recorder) -> Thread {
    let env = ProcessInfo.processInfo.environment
    // the regression tests never read the real Zoom: being muted in a meeting must not silence the test speech
    let test = (env["MURIFLORA_TEST_ZOOM_MUTED"] ?? (env["MURIFLORA_REGRESS"] != nil ? "" : nil)).map { spec in
        spec.split(separator: ",").compactMap { part -> ClosedRange<Double>? in
            let n = part.split(separator: "-").compactMap { Double($0) }
            return n.count == 2 && n[0] <= n[1] ? n[0]...n[1] : nil
        }
    }
    let mute = ZoomMute()
    var leftOut = false
    var wanted = Settings.load().micOffWhenZoomMuted, checked = hostNow()
    func check() {
        let muted: Bool
        if let test {
            let s = hostNow() - recorder.sessionStart
            muted = test.contains { $0.contains(s) }
        } else {
            if hostNow() - checked > 2 { wanted = Settings.load().micOffWhenZoomMuted; checked = hostNow() }
            muted = wanted && mute.isMuted() == true
        }
        guard muted != leftOut else { return }
        leftOut = muted
        recorder.setMicLeftOut(muted)
        print(muted ? "◇ mic off: you're muted in Zoom, so your mic is left out" : "◇ mic on: you're unmuted in Zoom")
    }
    // the first look happens before this returns: call it before the mic starts, so nothing said while
    // already muted gets in
    check()
    let t = Thread {
        while !Thread.current.isCancelled {
            Thread.sleep(forTimeInterval: 0.15)
            check()
        }
    }
    t.start()
    return t
}
