import AppKit
import ApplicationServices
// usage: setview "Speaker" | "Gallery" | "Dynamic gallery" | "Multi-speaker"
func a(_ e: AXUIElement, _ n: String) -> AnyObject? { var v: AnyObject?; return AXUIElementCopyAttributeValue(e, n as CFString, &v) == .success ? v : nil }
func s(_ e: AXUIElement, _ n: String) -> String? { a(e, n) as? String }
func kids(_ e: AXUIElement) -> [AXUIElement] { (a(e, "AXChildren") as? [AXUIElement]) ?? [] }
func find(_ e: AXUIElement, _ d: Int = 0, _ hit: (AXUIElement) -> Bool) -> AXUIElement? {
  if hit(e) { return e }; guard d < 16 else { return nil }
  for k in kids(e) { if let f = find(k, d + 1, hit) { return f } }; return nil }
func key(_ pid: pid_t, _ code: CGKeyCode) { for down in [true, false] { CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)!.postToPid(pid) } }
let want = CommandLine.arguments[1]
let app = NSRunningApplication.runningApplications(withBundleIdentifier: "us.zoom.xos").first!
let pid = app.processIdentifier, ax = AXUIElementCreateApplication(pid)
func windows() -> [AXUIElement] { (a(ax, "AXWindows") as? [AXUIElement]) ?? [] }
let meeting = windows().first { s($0, "AXTitle") == "Zoom Meeting" }!
let btn = find(meeting) { s($0, "AXRole") == "AXButton" && (s($0, "AXDescription") ?? "").hasPrefix("View options") }!
AXUIElementPerformAction(btn, "AXPress" as CFString)
Thread.sleep(forTimeInterval: 0.8)
guard let menu = windows().first(where: { s($0, "AXTitle") == "Menu window" }),
      let table = find(menu, 0, { s($0, "AXRole") == "AXTable" }) else { print("no menu"); exit(1) }
let rows = kids(table).filter { s($0, "AXRole") == "AXRow" }
guard let row = rows.first(where: { r in find(r) { [s($0, "AXTitle"), s($0, "AXDescription"), s($0, "AXValue")].contains(want) } != nil }) else { print("no item \(want)"); key(pid, 53); exit(1) }
// select the row, then press Return, as a keyboard user would
let sel = AXUIElementSetAttributeValue(table, "AXSelectedRows" as CFString, [row] as CFArray)
let sel2 = AXUIElementSetAttributeValue(row, "AXSelected" as CFString, kCFBooleanTrue)
Thread.sleep(forTimeInterval: 0.3)
key(pid, 36)
Thread.sleep(forTimeInterval: 1.2)
let now = s(btn, "AXDescription") ?? "?"
print("select=\(sel.rawValue)/\(sel2.rawValue) view now: \(now)")
if windows().contains(where: { s($0, "AXTitle") == "Menu window" }) { key(pid, 53) }
