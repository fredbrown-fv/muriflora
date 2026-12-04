// Copied from ~/Documents/code/nudge (NudgeKit/MenuBuilder.swift).
import AppKit
import ServiceManagement

/// Small helpers so each app's menu reads as a list of intentions rather than NSMenuItem plumbing.
@MainActor
public final class MenuBuilder {
    public let menu = NSMenu()

    public init() { menu.autoenablesItems = false }

    /// A greyed-out informational line.
    @discardableResult
    public func label(_ title: String, symbol: String? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        menu.addItem(item)
        return item
    }

    /// A clickable item that runs `handler`.
    @discardableResult
    public func action(_ title: String, symbol: String? = nil, key: String = "",
                       checked: Bool = false, _ handler: @escaping () -> Void) -> NSMenuItem {
        let item = ClosureMenuItem(title: title, key: key, handler: handler)
        item.state = checked ? .on : .off
        if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        menu.addItem(item)
        return item
    }

    /// A submenu whose choices are radio-style options.
    public func choice<T: Equatable>(_ title: String, symbol: String? = nil, options: [(String, T)],
                                     selected: T, _ onSelect: @escaping (T) -> Void) {
        let sub = MenuBuilder()
        for (label, value) in options {
            sub.action(label, checked: value == selected) { onSelect(value) }
        }
        submenu(title, symbol: symbol, sub)
    }

    public func submenu(_ title: String, symbol: String? = nil, _ sub: MenuBuilder) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        item.submenu = sub.menu
        menu.addItem(item)
    }

    public func separator() { menu.addItem(.separator()) }

}

private final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, key: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: key)
        target = self
    }

    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func fire() { handler() }
}

/// Short human durations for menus and titles: "45s", "12m", "1h 05m".
public func formatDuration(_ seconds: TimeInterval) -> String {
    let s = max(0, Int(seconds.rounded(.up)))
    if s < 60 { return "\(s)s" }
    let m = s / 60
    if m < 60 { return "\(m)m" }
    return String(format: "%dh %02dm", m / 60, m % 60)
}

/// Microwave-style countdown: "0:45", "4:00", "1:02:30".
/// The tightest form, for menu bar titles: "45s", "12m", "1h05", "11h59".
public func formatCompactDuration(_ seconds: TimeInterval) -> String {
    let s = max(0, Int(seconds.rounded(.up)))
    if s < 60 { return "\(s)s" }
    let m = s / 60
    if m < 60 { return "\(m)m" }
    return String(format: "%dh%02d", m / 60, m % 60)
}

public func formatCountdown(_ seconds: TimeInterval) -> String {
    let s = max(0, Int(seconds.rounded(.up)))
    if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) }
    return String(format: "%d:%02d", s / 60, s % 60)
}

public func truncate(_ s: String, _ n: Int) -> String {
    s.count > n ? String(s.prefix(n - 1)) + "…" : s
}
