// Creates the app icon (1024 px) with Core Graphics: rising piano keys as a path.
// Colors from "Ivory & Petrol" (docs/DESIGN.md): petrol #1F6E78 → dark petrol, ivory keys #FFFDF7, ebony
// keys, brass goal. The sizes of AppIcon.appiconset are made with `sips -z`.
// Usage: swift tools/icon/make-icon.swift <output.png>
import AppKit
import CoreGraphics

let size: CGFloat = 1024
let cs = CGColorSpace(name: CGColorSpace.displayP3)!
let ctx = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0,
                    space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
func c(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(colorSpace: cs, components: [r/255, g/255, b/255, a])! }

// macOS icon grid: body 824 px, radius ~185 px, centered.
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let squircle = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: c(0, 0, 0, 0.35))
ctx.addPath(squircle); ctx.setFillColor(c(16, 62, 68)); ctx.fillPath()
ctx.restoreGState()
ctx.saveGState()
ctx.addPath(squircle); ctx.clip()
let bg = CGGradient(colorsSpace: cs, colors: [c(31, 110, 120), c(19, 72, 80), c(11, 44, 50)] as CFArray, locations: [0, 0.55, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: 180, y: 924), end: CGPoint(x: 860, y: 110), options: [])
// Soft light at the top left.
let glow = CGGradient(colorsSpace: cs, colors: [c(255, 255, 255, 0.18), c(255, 255, 255, 0)] as CFArray, locations: [0, 1])!
ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 300, y: 860), startRadius: 0, endCenter: CGPoint(x: 300, y: 860), endRadius: 520, options: [])

// Five white keys as rising steps.
let keyW: CGFloat = 112, gap: CGFloat = 14, baseY: CGFloat = 215
let heights: [CGFloat] = [220, 295, 370, 445, 520]
let startX = body.midX - (5 * keyW + 4 * gap) / 2
var tops: [CGRect] = []
for (i, h) in heights.enumerated() {
    let r = CGRect(x: startX + CGFloat(i) * (keyW + gap), y: baseY, width: keyW, height: h)
    tops.append(r)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 18, color: c(0, 0, 0, 0.35))
    let p = CGPath(roundedRect: r, cornerWidth: 22, cornerHeight: 22, transform: nil)
    ctx.addPath(p); ctx.setFillColor(c(255, 253, 247)); ctx.fillPath()
    ctx.restoreGState()
    // slight gradient on the key
    ctx.saveGState()
    ctx.addPath(CGPath(roundedRect: r, cornerWidth: 22, cornerHeight: 22, transform: nil)); ctx.clip()
    let kg = CGGradient(colorsSpace: cs, colors: [c(255, 253, 247, 0), c(216, 208, 194, 0.55)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(kg, start: CGPoint(x: r.midX, y: r.maxY), end: CGPoint(x: r.midX, y: r.minY), options: [])
    ctx.restoreGState()
}
// Black keys between 1–2, 2–3, 4–5 (like C D E | F G).
for i in [0, 1, 3] {
    let a = tops[i], b = tops[i + 1]
    let w: CGFloat = 70, h = min(a.height, b.height) * 0.52
    let r = CGRect(x: a.maxX + gap / 2 - w / 2, y: min(a.maxY, b.maxY) - h, width: w, height: h)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 12, color: c(0, 0, 0, 0.45))
    ctx.addPath(CGPath(roundedRect: r, cornerWidth: 14, cornerHeight: 14, transform: nil))
    ctx.setFillColor(c(30, 28, 25)); ctx.fillPath()
    ctx.restoreGState()
}
// Goal (warm dot) above the highest key – the path leads there.
let last = tops[4]
let dot = CGRect(x: last.midX - 40, y: last.maxY + 48, width: 80, height: 80)
ctx.saveGState()
ctx.setShadow(offset: .zero, blur: 30, color: c(217, 178, 106, 0.8))
ctx.setFillColor(c(217, 178, 106)); ctx.fillEllipse(in: dot)
ctx.restoreGState()
// Dotted trail over the steps.
ctx.setStrokeColor(c(226, 196, 132, 0.85)); ctx.setLineWidth(10); ctx.setLineCap(.round)
ctx.setLineDash(phase: 0, lengths: [0.1, 34])
ctx.move(to: CGPoint(x: tops[0].midX, y: tops[0].maxY + 40))
for r in tops.dropFirst() { ctx.addLine(to: CGPoint(x: r.midX, y: r.maxY + 40)) }
ctx.strokePath()
ctx.restoreGState()

let img = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: img)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
