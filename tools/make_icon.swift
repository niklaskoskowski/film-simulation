import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Generates the 1024 px app icon: dark lens body with RGB dye clouds.
let size = 1024
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
let S = CGFloat(size)
// Background gradient
let bg = CGGradient(colorsSpace: cs, colors: [CGColor(red: 0.12, green: 0.15, blue: 0.18, alpha: 1),
                                              CGColor(red: 0.04, green: 0.05, blue: 0.065, alpha: 1)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: 0, y: S), end: CGPoint(x: 0, y: 0), options: [])
let c = CGPoint(x: S / 2, y: S / 2)
// Outer ring
ctx.setFillColor(CGColor(red: 0.20, green: 0.24, blue: 0.28, alpha: 1))
ctx.fillEllipse(in: CGRect(x: c.x - 400, y: c.y - 400, width: 800, height: 800))
ctx.setFillColor(CGColor(red: 0.02, green: 0.025, blue: 0.03, alpha: 1))
ctx.fillEllipse(in: CGRect(x: c.x - 350, y: c.y - 350, width: 700, height: 700))
// Tick marks
ctx.setStrokeColor(CGColor(red: 0.6, green: 0.68, blue: 0.75, alpha: 0.8))
for i in 0..<60 {
    let a = CGFloat(i) / 60 * 2 * .pi
    let r0: CGFloat = i % 5 == 0 ? 360 : 375
    ctx.setLineWidth(i % 5 == 0 ? 6 : 3)
    ctx.move(to: CGPoint(x: c.x + cos(a) * r0, y: c.y + sin(a) * r0))
    ctx.addLine(to: CGPoint(x: c.x + cos(a) * 392, y: c.y + sin(a) * 392))
    ctx.strokePath()
}
// Dye clouds (deterministic)
ctx.saveGState()
ctx.addEllipse(in: CGRect(x: c.x - 340, y: c.y - 340, width: 680, height: 680))
ctx.clip()
ctx.setBlendMode(.plusLighter)
var seed: UInt64 = 0x1234_5678
func rnd() -> CGFloat { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return CGFloat(seed >> 33) / CGFloat(1 << 31) }
let colors: [(CGFloat, CGFloat, CGFloat)] = [(1, 0.18, 0.1), (0.2, 1, 0.3), (0.25, 0.45, 1)]
for _ in 0..<520 {
    let k = Int(rnd() * 3)
    let ang = rnd() * 2 * .pi, rad = sqrt(rnd()) * 330
    let p = CGPoint(x: c.x + cos(ang) * rad, y: c.y + sin(ang) * rad)
    // brighter towards upper-left "highlight"
    let light = max(0.15, 1 - hypot(p.x - (c.x - 90), p.y - (c.y + 110)) / 420)
    if rnd() > light { continue }
    let r = 18 + rnd() * 26
    let (cr, cg, cb) = colors[k]
    let g = CGGradient(colorsSpace: cs, colors: [CGColor(red: cr, green: cg, blue: cb, alpha: 0.75),
                                                 CGColor(red: cr, green: cg, blue: cb, alpha: 0)] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(g, startCenter: p, startRadius: 0, endCenter: p, endRadius: r, options: [])
}
ctx.restoreGState()
// Orange halation ring around highlight
ctx.setBlendMode(.plusLighter)
let hp = CGPoint(x: c.x - 90, y: c.y + 110)
let hal = CGGradient(colorsSpace: cs, colors: [CGColor(red: 1, green: 0.95, blue: 0.85, alpha: 0.95),
                                               CGColor(red: 1, green: 0.45, blue: 0.1, alpha: 0.55),
                                               CGColor(red: 0.9, green: 0.2, blue: 0.05, alpha: 0)] as CFArray, locations: [0, 0.25, 1])!
ctx.drawRadialGradient(hal, startCenter: hp, startRadius: 0, endCenter: hp, endRadius: 190, options: [])
let img = ctx.makeImage()!
let out = URL(fileURLWithPath: CommandLine.arguments[1])
let dest = CGImageDestinationCreateWithURL(out as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, img, nil)
CGImageDestinationFinalize(dest)
print("wrote", out.path)
