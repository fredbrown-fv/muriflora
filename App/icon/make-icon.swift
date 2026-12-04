// Draws Muriflora's app icon, a wallflower in a circle, as a 1024×1024 PNG.
// The flower has four petals in a cross, like a real wallflower (Erysimum cheiri).
// usage: swift make-icon.swift out.png
import AppKit

let size: CGFloat = 1024
let img = NSImage(size: NSSize(width: size, height: size))
img.lockFocus()
let ctx = NSGraphicsContext.current!.cgContext
let rgb = CGColorSpaceCreateDeviceRGB()
func c(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { NSColor(red: r / 255, green: g / 255, blue: b / 255, alpha: a).cgColor }

// macOS icon grid: an 824 pt rounded square centred in 1024
let inset: CGFloat = 100
let rect = CGRect(x: inset, y: inset, width: size - 2 * inset, height: size - 2 * inset)
let shape = CGPath(roundedRect: rect, cornerWidth: 185, cornerHeight: 185, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: NSColor.black.withAlphaComponent(0.28).cgColor)
ctx.addPath(shape); ctx.setFillColor(c(255, 248, 234)); ctx.fillPath()
ctx.restoreGState()
ctx.saveGState()
ctx.addPath(shape); ctx.clip()
let bg = CGGradient(colorsSpace: rgb, colors: [c(255, 249, 237), c(250, 230, 196)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: 0, y: rect.maxY), end: CGPoint(x: 0, y: rect.minY), options: [])
ctx.restoreGState()

// the circle
let center = CGPoint(x: size / 2, y: size / 2)
let ringR: CGFloat = 318
ctx.setFillColor(c(255, 253, 247))
ctx.fillEllipse(in: CGRect(x: center.x - ringR, y: center.y - ringR, width: ringR * 2, height: ringR * 2))
ctx.setStrokeColor(c(142, 43, 79)); ctx.setLineWidth(34)
ctx.strokeEllipse(in: CGRect(x: center.x - ringR, y: center.y - ringR, width: ringR * 2, height: ringR * 2))

// inside the circle: stem, leaves, flower
ctx.saveGState()
ctx.addEllipse(in: CGRect(x: center.x - ringR + 17, y: center.y - ringR + 17, width: (ringR - 17) * 2, height: (ringR - 17) * 2))
ctx.clip()
let fc = CGPoint(x: center.x, y: center.y + 95)   // flower centre (y grows upward here)
let stem = CGMutablePath()
stem.move(to: CGPoint(x: fc.x, y: fc.y - 60))
stem.addCurve(to: CGPoint(x: fc.x + 6, y: center.y - ringR),
              control1: CGPoint(x: fc.x - 14, y: fc.y - 200), control2: CGPoint(x: fc.x + 10, y: center.y - 220))
ctx.addPath(stem); ctx.setStrokeColor(c(79, 138, 60)); ctx.setLineWidth(30); ctx.setLineCap(.round); ctx.strokePath()
func leaf(base: CGPoint, tip: CGPoint, bulge: CGFloat) {
    let p = CGMutablePath()
    let mid = CGPoint(x: (base.x + tip.x) / 2, y: (base.y + tip.y) / 2)
    let dx = tip.x - base.x, dy = tip.y - base.y, len = sqrt(dx * dx + dy * dy)
    let n = CGPoint(x: -dy / len * bulge, y: dx / len * bulge)
    p.move(to: base)
    p.addQuadCurve(to: tip, control: CGPoint(x: mid.x + n.x, y: mid.y + n.y))
    p.addQuadCurve(to: base, control: CGPoint(x: mid.x - n.x, y: mid.y - n.y))
    ctx.addPath(p); ctx.setFillColor(c(98, 160, 70)); ctx.fillPath()
}
leaf(base: CGPoint(x: fc.x - 2, y: center.y - 150), tip: CGPoint(x: fc.x - 165, y: center.y - 50), bulge: 48)
leaf(base: CGPoint(x: fc.x + 2, y: center.y - 90), tip: CGPoint(x: fc.x + 160, y: center.y + 5), bulge: 44)

let petal = CGGradient(colorsSpace: rgb, colors: [c(255, 214, 92), c(245, 154, 50), c(217, 88, 42)] as CFArray, locations: [0, 0.6, 1])!
ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 16, color: c(120, 50, 20, 0.28))
for i in 0..<4 {
    let a = CGFloat(i) * .pi / 2
    let d: CGFloat = 92
    let pc = CGPoint(x: fc.x + cos(a) * d, y: fc.y + sin(a) * d)
    ctx.saveGState()
    ctx.translateBy(x: pc.x, y: pc.y); ctx.rotate(by: a)
    let r = CGRect(x: -95, y: -78, width: 190, height: 156)   // long axis points out from the centre
    ctx.addEllipse(in: r); ctx.clip()
    ctx.drawRadialGradient(petal, startCenter: CGPoint(x: -80, y: 0), startRadius: 0, endCenter: CGPoint(x: -20, y: 0), endRadius: 140, options: [.drawsAfterEndLocation])
    ctx.restoreGState()
}
ctx.setShadow(offset: .zero, blur: 0, color: nil)
ctx.setFillColor(c(122, 47, 31))
ctx.fillEllipse(in: CGRect(x: fc.x - 38, y: fc.y - 38, width: 76, height: 76))
ctx.setFillColor(c(255, 214, 92, 0.9))
for i in 0..<6 {
    let a = CGFloat(i) * .pi / 3
    ctx.fillEllipse(in: CGRect(x: fc.x + cos(a) * 20 - 7, y: fc.y + sin(a) * 20 - 7, width: 14, height: 14))
}
ctx.restoreGState()

img.unlockFocus()
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
