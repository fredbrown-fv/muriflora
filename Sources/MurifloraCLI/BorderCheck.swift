import AppKit
import ApplicationServices
import ScreenCaptureKit

/// Finds who Zoom highlights as talking by checking the pixels along each video tile's edge for Zoom's green.
/// Accessibility gives each tile's name and exact frame; one small capture of Zoom's meeting window gives the
/// pixels. No OCR, no AI, and nothing is saved: each capture is checked and dropped.
final class BorderCheck {
    struct Tile {
        var name: String
        var frame: CGRect // screen points, top-left origin (as Accessibility reports)
        var muted: Bool
    }
    struct Result {
        var tiles: [(tile: Tile, green: Double)]
        /// The tile with a green edge; otherwise the one big tile when the rest are small (Speaker view, filmstrip)
        var speaker: String?
        var how: String
    }

    // MARK: Accessibility: tiles and the window frame

    private func attr(_ e: AXUIElement, _ n: String) -> AnyObject? {
        var v: AnyObject?
        return AXUIElementCopyAttributeValue(e, n as CFString, &v) == .success ? v : nil
    }
    private func point(_ e: AXUIElement) -> CGPoint? {
        guard let v = attr(e, kAXPositionAttribute) else { return nil }
        var p = CGPoint.zero
        return AXValueGetValue(v as! AXValue, .cgPoint, &p) ? p : nil
    }
    private func size(_ e: AXUIElement) -> CGSize? {
        guard let v = attr(e, kAXSizeAttribute) else { return nil }
        var s = CGSize.zero
        return AXValueGetValue(v as! AXValue, .cgSize, &s) ? s : nil
    }

    func meetingWindowAndTiles() -> (window: CGRect, tiles: [Tile])? {
        let reader = ZoomReader()
        guard let w = reader.meetingWindows().first(where: { (attr($0, kAXTitleAttribute) as? String)?.hasPrefix("Zoom Meeting") == true })
                ?? reader.meetingWindows().first,
              let wp = point(w), let ws = size(w) else { return nil }
        var tiles: [Tile] = []
        var budget = 2500
        func walk(_ e: AXUIElement, _ depth: Int) {
            budget -= 1
            guard budget > 0 else { return }
            if (attr(e, kAXRoleAttribute) as? String) == "AXTabGroup",
               let d = attr(e, kAXDescriptionAttribute) as? String, let t = ZoomReader.parseTile(d),
               let p = point(e), let s = size(e) {
                tiles.append(Tile(name: t.name, frame: CGRect(origin: p, size: s), muted: t.muted))
                return
            }
            guard depth < 14 else { return }
            for k in (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] { walk(k, depth + 1) }
        }
        walk(w, 0)
        return (CGRect(origin: wp, size: ws), tiles)
    }

    // MARK: Pixels

    private var scWindow: SCWindow?

    private func findSCWindow(matching frame: CGRect) async throws -> SCWindow? {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        let zoomWindows = content.windows.filter { $0.owningApplication?.bundleIdentifier == ZoomReader.bundleID }
        // ScreenCaptureKit and Accessibility both use top-left screen points: match the meeting window by frame
        return zoomWindows.min { a, b in
            dist(a.frame, frame) < dist(b.frame, frame)
        }
    }
    private func dist(_ a: CGRect, _ b: CGRect) -> CGFloat {
        abs(a.minX - b.minX) + abs(a.minY - b.minY) + abs(a.width - b.width) + abs(a.height - b.height)
    }

    /// Zoom's active-speaker green: bright, strongly green-dominant.
    static func isZoomGreen(r: Int, g: Int, b: Int) -> Bool {
        g >= 140 && g - r >= 60 && g - b >= 40
    }

    func check() async throws -> Result? {
        guard let (winFrame, tiles) = meetingWindowAndTiles(), !tiles.isEmpty else { return nil }
        if scWindow == nil || dist(scWindow!.frame, winFrame) > 4 { scWindow = try await findSCWindow(matching: winFrame) }
        guard let scWindow else { return nil }

        let filter = SCContentFilter(desktopIndependentWindow: scWindow)
        let cfg = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        cfg.width = Int(winFrame.width * scale)
        cfg.height = Int(winFrame.height * scale)
        cfg.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)

        guard let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return nil }
        let bpr = image.bytesPerRow, bpp = image.bitsPerPixel / 8
        let bgra = image.bitmapInfo.contains(.byteOrder32Little)
        func pixel(_ x: Int, _ y: Int) -> (Int, Int, Int)? {
            guard x >= 0, y >= 0, x < image.width, y < image.height else { return nil }
            let o = y * bpr + x * bpp
            return bgra ? (Int(bytes[o + 2]), Int(bytes[o + 1]), Int(bytes[o])) : (Int(bytes[o]), Int(bytes[o + 1]), Int(bytes[o + 2]))
        }

        var scored: [(Tile, Double)] = []
        for t in tiles {
            // tile frame → pixel rect inside the window image
            let r = CGRect(x: (t.frame.minX - winFrame.minX) * scale, y: (t.frame.minY - winFrame.minY) * scale,
                           width: t.frame.width * scale, height: t.frame.height * scale)
            var hits = 0, total = 0
            // sample a thin ring just inside (and on) the tile's edge: ~40 points per side, 3 depths
            for inset in [CGFloat(1), 3, 5].map({ $0 * scale }) {
                for i in 0..<40 {
                    let f = (CGFloat(i) + 0.5) / 40
                    let pts = [
                        (r.minX + r.width * f, r.minY + inset), (r.minX + r.width * f, r.maxY - inset),
                        (r.minX + inset, r.minY + r.height * f), (r.maxX - inset, r.minY + r.height * f),
                    ]
                    for (x, y) in pts {
                        guard let (pr, pg, pb) = pixel(Int(x), Int(y)) else { continue }
                        total += 1
                        if Self.isZoomGreen(r: pr, g: pg, b: pb) { hits += 1 }
                    }
                }
            }
            scored.append((t, total == 0 ? 0 : Double(hits) / Double(total)))
        }

        // The rule: a green edge wins. Otherwise, one big tile among small ones is the speaker.
        let me = Identity.myName(in: tiles.map(\.name))
        if let best = scored.filter({ $0.1 >= 0.25 }).max(by: { $0.1 < $1.1 }) {
            return Result(tiles: scored, speaker: best.0.name, how: "green edge")
        }
        let areas = tiles.map { $0.frame.width * $0.frame.height }
        if let big = areas.max(), let i = areas.firstIndex(of: big),
           areas.filter({ $0 >= big * 0.6 }).count == 1, tiles[i].name != me, !tiles[i].muted {
            return Result(tiles: scored, speaker: tiles[i].name, how: "big tile")
        }
        return Result(tiles: scored, speaker: nil, how: "none")
    }
}
