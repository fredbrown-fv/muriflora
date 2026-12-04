// Copied from ~/Documents/code/nudge (NudgeKit/Snooze.swift).
import Foundation

/// App-wide snooze: no sound and no flashing until it ends. Survives app restarts.
///
/// Apps keep tracking what happens while snoozed; when the snooze ends, the normal rules apply, so
/// anything that would already have gone quiet shows as "missed" instead of going off all at once.
@MainActor
public final class Snooze {
    private let key = "snoozedUntil"

    public init() {}

    public var until: Date? {
        guard let t = UserDefaults.standard.object(forKey: key) as? Double else { return nil }
        let date = Date(timeIntervalSince1970: t)
        return date > Date() ? date : nil
    }

    public var isActive: Bool { until != nil }

    public func snooze(for duration: TimeInterval) { set(Date() + duration) }

    public func snoozeUntilTomorrow() {
        let calendar = Calendar.current
        set(calendar.startOfDay(for: calendar.date(byAdding: .day, value: 1, to: Date())!))
    }

    public func resume() { UserDefaults.standard.removeObject(forKey: key) }

    /// Menu bar title while snoozed.
    public var title: [TitlePart] { until == nil ? [] : [.text("Zzz")] }

    /// Tooltip while snoozed, e.g. "Snoozed for 29m".
    public var detail: String {
        guard let until else { return "" }
        return "Snoozed for \(formatDuration(until.timeIntervalSinceNow))"
    }

    private func set(_ date: Date) { UserDefaults.standard.set(date.timeIntervalSince1970, forKey: key) }
}

public extension MenuBuilder {
    /// "Snooze ▸ 10 minutes … Until tomorrow", or "Resume alerts" while snoozed.
    func snooze(_ snooze: Snooze, onChange: @escaping () -> Void) {
        if let until = snooze.until {
            let time = DateFormatter()
            time.dateStyle = Calendar.current.isDateInToday(until) ? .none : .short
            time.timeStyle = .short
            action("Resume alerts (snoozed until \(time.string(from: until)))", symbol: "bell.fill") {
                snooze.resume()
                onChange()
            }
            return
        }
        let sub = MenuBuilder()
        for (label, minutes) in [("10 minutes", 10.0), ("30 minutes", 30), ("1 hour", 60), ("3 hours", 180)] {
            sub.action(label) {
                snooze.snooze(for: minutes * 60)
                onChange()
            }
        }
        sub.action("Until tomorrow") {
            snooze.snoozeUntilTomorrow()
            onChange()
        }
        submenu("Snooze", symbol: "moon.zzz.fill", sub)
    }
}
