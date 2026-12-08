import AppKit
import Foundation

/// App preferences that only the app uses (UserDefaults).
@MainActor
final class Prefs {
    static let shared = Prefs()
    enum StartMode: String, CaseIterable { case ask, auto, off }

    private let d = AppDefaults.store
    var startMode: StartMode {
        get { StartMode(rawValue: d.string(forKey: "startMode") ?? "") ?? .ask }
        set { d.set(newValue.rawValue, forKey: "startMode") }
    }
    /// Seconds of silent flashing before the first sound.
    var soundDelay: Double {
        get { d.object(forKey: "soundDelay") as? Double ?? 15 }
        set { d.set(newValue, forKey: "soundDelay") }
    }
    var theme: String {
        get {
            let t = d.string(forKey: "theme") ?? "beach"
            return t == "night" ? "beach" : t   // Night Swim is now Day at the Beach in dark mode
        }
        set { d.set(newValue, forKey: "theme") }
    }
    /// "Not now" on the Connect-to-Claude prompt.
    var claudePromptDismissed: Bool {
        get { d.bool(forKey: "claudePromptDismissed") }
        set { d.set(newValue, forKey: "claudePromptDismissed") }
    }
    var appearance: Appearance {
        get { Appearance(rawValue: d.string(forKey: "appearance") ?? "") ?? .system }
        set { d.set(newValue.rawValue, forKey: "appearance"); Appearance.apply(newValue) }
    }

    /// Settings → Accessibility. Values the page understands; anything unknown is dropped.
    static let a11yDefaults: [String: Any] = [
        "textSize": 1.0,          // 0.8 – 2.0, the whole window scales
        "contrast": "system",     // system | more
        "motion": "system",       // system | reduce
        "spacing": false,         // wider letter, word and line spacing (WCAG text spacing)
        "font": "default",        // default | verdana | mono
        "announceLines": false,   // VoiceOver reads each finished transcript line
        "announceStatus": true,   // VoiceOver hears recording started / paused / stopped
        "captions": false,        // large live words, for following along
        "bigTargets": false,      // larger buttons and rows
        "showTools": false,       // edit / delete buttons always visible on lines
    ]
    var a11y: [String: Any] {
        get {
            var out = Prefs.a11yDefaults
            for (k, v) in (d.dictionary(forKey: "a11y") ?? [:]) where out[k] != nil { out[k] = v }
            return out
        }
        set {
            var keep: [String: Any] = [:]
            for (k, v) in newValue where Prefs.a11yDefaults[k] != nil { keep[k] = v }
            if let t = keep["textSize"] as? Double { keep["textSize"] = min(2.0, max(0.8, (t * 20).rounded() / 20)) }
            d.set(keep, forKey: "a11y")
        }
    }
    var textSize: Double { a11y["textSize"] as? Double ?? 1 }
}

/// Flashes the menu bar (and beeps, on a repeating schedule) when a Zoom meeting is on and nothing is
/// recording. Ways to quiet it: Start recording, "Not this meeting", Snooze, Mute (Settings), or "Never ask".
@MainActor
final class MeetingNudge {
    let profile = AlarmProfile(
        key: "startAlert", title: "Zoom meeting, not recording",
        detail: "Plays when a Zoom meeting is on and Muriflora isn't recording it.",
        tokens: ["meeting": "Weekly standup"],
        defaults: .init(sound: .sonar, volume: 0.6, burstPlays: 2, repeatEvery: 30, silenceAfter: 300,
                        phrase: "Muriflora isn't recording {meeting}"))
    lazy var alarm = Alarm(profile: profile)
    let snooze = Snooze()

    private(set) var meetingSince: Date?
    private(set) var declined = false
    private var endedSince: Date?
    private(set) var problemText: String?

    enum State { case quiet, asking, missed, recording, problem, snoozed }
    private(set) var state: State = .quiet

    func recordingStarted() { alarm.stop(); problemText = nil }
    func recordingStopped() {}
    func problem(_ text: String) { problemText = text }
    func clearProblem() { problemText = nil }

    /// "Not this meeting": silent until this meeting ends.
    func decline() { declined = true; alarm.stop() }

    func tick(inMeeting: Bool, recording: Bool, core: Core) {
        let now = Date()
        if inMeeting {
            endedSince = nil
            if meetingSince == nil {
                meetingSince = now
                declined = false
                if !recording, core.phase != .finishing {
                    switch Prefs.shared.startMode {
                    case .auto: core.start()
                    case .ask, .off: break
                    }
                }
            }
        } else if meetingSince != nil {
            // the meeting ended: stop asking; if the recorder didn't notice by itself, stop it
            endedSince = endedSince ?? now
            if now.timeIntervalSince(endedSince!) > 30 {
                meetingSince = nil
                declined = false
                if recording, core.phase == .recording { core.stop() }
            }
            alarm.stop()
        }

        if problemText != nil { state = .problem; alarm.stop(); return }
        if recording { state = .recording; alarm.stop(); return }
        guard let since = meetingSince, endedSince == nil, Prefs.shared.startMode == .ask, !declined else {
            state = .quiet; alarm.stop(); return
        }
        if snooze.isActive { state = .snoozed; alarm.stop(); return }
        let soundAt = since.addingTimeInterval(Prefs.shared.soundDelay)
        if now < soundAt { state = .asking; return }
        let phase = alarm.ring(since: soundAt, now: now, context: ["meeting": core.meetingTitle ?? "this Zoom meeting"])
        state = phase == .silenced ? .missed : .asking
    }
}

/// Where the app keeps its preferences. Regression tests (MURIFLORA_REGRESS) get their own, emptied at each run,
/// so a test run never changes yours.
enum AppDefaults {
    nonisolated(unsafe) static let store: UserDefaults = {
        guard ProcessInfo.processInfo.environment["MURIFLORA_REGRESS"] != nil else { return .standard }
        let name = "com.muriflora.regress"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }()
}
