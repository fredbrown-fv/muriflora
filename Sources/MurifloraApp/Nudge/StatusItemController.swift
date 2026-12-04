// Copied from ~/Documents/code/nudge (NudgeKit/StatusItemController.swift).
import AppKit

/// How loudly the menu bar item is asking for attention.
public enum AlertLevel: Equatable {
    case idle
    /// Slow pulse: something is coming up or just arrived.
    case attention
    /// Fast pulse: you're late; usually paired with a chirp.
    case urgent
    /// Solid red, no pulse, no sound: the alarm gave up, so you were probably away. Click to clear.
    case missed
}

/// A piece of the menu bar title. `.time` renders in a fixed-width font.
public enum TitlePart: Equatable {
    case text(String)
    case time(String)
}

/// Owns the menu bar item: an SF Symbol plus a short title, with a pulsing background while alerting.
///
/// Clicking while alerting calls `onAlertClick` (acknowledge); clicking while idle shows the menu
/// from `menuProvider`, rebuilt each time so it always reflects current state.
@MainActor
public final class StatusItemController: NSObject {
    public var onAlertClick: (() -> Void)?
    public var menuProvider: (() -> NSMenu)?
    public private(set) var level: AlertLevel = .idle
    /// The menu bar is shared and crowded: titles never show more than this many characters.
    /// The full story goes in `detail` (the hover tooltip) and the menu.
    public static let maxTitleLength = 5
    private var title: [TitlePart] = []
    private var detail = ""

    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let tint: NSColor

    public init(symbolName: String, accessibilityLabel: String, tint: NSColor) {
        self.tint = tint
        super.init()
        guard let button = statusItem.button else { return }
        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: accessibilityLabel)
        image?.isTemplate = true
        button.image = image
        button.imagePosition = .imageLeading
        button.wantsLayer = true
        button.layer?.cornerRadius = 5
        button.target = self
        button.action = #selector(clicked)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }

    public func update(title: String, detail: String = "", level: AlertLevel) {
        update(title: title.isEmpty ? [] : [.text(title)], detail: detail, level: level)
    }

    /// Updates the title, tooltip and pulse. Cheap to call on every tick; only real changes touch the UI.
    public func update(title rawParts: [TitlePart], detail newDetail: String = "", level newLevel: AlertLevel) {
        let parts = Self.clipped(rawParts)
        guard let button = statusItem.button, parts != title || newDetail != detail || newLevel != level else { return }
        title = parts
        detail = newDetail
        button.toolTip = newDetail.isEmpty ? nil : newDetail

        // White on solid red when missed, so it reads clearly in both light and dark menu bars.
        let color: NSColor = newLevel == .missed ? .white : .labelColor
        let textFont = NSFont.menuBarFont(ofSize: 0)
        // Monospaced so a ticking countdown doesn't make the rest of the title jiggle.
        let timeFont = NSFont.monospacedSystemFont(ofSize: textFont.pointSize, weight: .medium)
        let rendered = NSMutableAttributedString()
        for (i, part) in parts.enumerated() {
            let (string, font) = switch part {
            case .text(let s): (s, textFont)
            case .time(let s): (s, timeFont)
            }
            rendered.append(NSAttributedString(string: (i == 0 ? " " : "") + string,
                                               attributes: [.font: font, .foregroundColor: color]))
        }
        button.attributedTitle = rendered
        button.contentTintColor = newLevel == .missed ? .white : nil

        guard newLevel != level else { return }
        level = newLevel
        setPulse(newLevel)
    }

    /// Drops characters from the end so the whole title fits in `maxTitleLength`.
    private static func clipped(_ parts: [TitlePart]) -> [TitlePart] {
        var room = maxTitleLength
        return parts.compactMap { part in
            let (string, make): (String, (String) -> TitlePart) = switch part {
            case .text(let s): (s, TitlePart.text)
            case .time(let s): (s, TitlePart.time)
            }
            let kept = String(string.prefix(room))
            room -= kept.count
            return kept.isEmpty ? nil : make(kept)
        }
    }

    private func setPulse(_ level: AlertLevel) {
        guard let layer = statusItem.button?.layer else { return }
        layer.removeAnimation(forKey: "pulse")
        layer.backgroundColor = nil
        let period: CFTimeInterval
        switch level {
        case .idle: return
        case .missed:
            layer.backgroundColor = NSColor.systemRed.cgColor
            return
        case .attention: period = 0.9
        case .urgent: period = 0.35
        }
        let pulse = CABasicAnimation(keyPath: "backgroundColor")
        pulse.fromValue = tint.withAlphaComponent(0.15).cgColor
        pulse.toValue = tint.cgColor
        pulse.duration = period
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(pulse, forKey: "pulse")
    }

    @objc private func clicked() {
        // Right-click (or Control-click) always opens the menu, so you can snooze an alert in progress.
        let event = NSApp.currentEvent
        let wantsMenu = event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true
        if level != .idle, !wantsMenu, let onAlertClick {
            onAlertClick()
            return
        }
        guard let menu = menuProvider?() else { return }
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil   // detach so the next click comes back through clicked()
    }
}
