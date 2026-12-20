import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Generates the 1024 px app icon in the app's palette: black, white, one red.
// A lens seen from the front (engraved rings) and the red dot of a camera body.
let size = 1024
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
let S = CGFloat(size)
let white = CGColor(red: 0.96, green: 0.96, blue: 0.96, alpha: 1)
let red = CGColor(red: 0.90, green: 0.16, blue: 0.13, alpha: 1)

ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
ctx.fill(CGRect(x: 0, y: 0, width: S, height: S))

let c = CGPoint(x: S / 2, y: S / 2 - 20)
func ring(_ r: CGFloat, _ w: CGFloat, _ color: CGColor = white) {
    ctx.setStrokeColor(color)
    ctx.setLineWidth(w)
    ctx.strokeEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
}
ring(330, 26)
ring(262, 6)
ring(170, 6)
// Aperture: six straight blades
ctx.setStrokeColor(white)
ctx.setLineWidth(6)
for i in 0..<6 {
    let a = CGFloat(i) * .pi / 3
    let p1 = CGPoint(x: c.x + 170 * cos(a), y: c.y + 170 * sin(a))
    let p2 = CGPoint(x: c.x + 70 * cos(a + .pi / 2.2), y: c.y + 70 * sin(a + .pi / 2.2))
    ctx.move(to: p1); ctx.addLine(to: p2)
}
ctx.strokePath()
// Engraved distance scale ticks on the outer ring
ctx.setLineWidth(5)
for i in 0..<24 {
    let a = CGFloat(i) * .pi / 12
    let r0: CGFloat = 288, r1: CGFloat = i % 3 == 0 ? 308 : 300
    ctx.move(to: CGPoint(x: c.x + r0 * cos(a), y: c.y + r0 * sin(a)))
    ctx.addLine(to: CGPoint(x: c.x + r1 * cos(a), y: c.y + r1 * sin(a)))
}
ctx.strokePath()
// The red dot
ctx.setFillColor(red)
ctx.fillEllipse(in: CGRect(x: S - 214, y: S - 214, width: 92, height: 92))

let img = ctx.makeImage()!
let out = URL(fileURLWithPath: CommandLine.arguments[1])
let dest = CGImageDestinationCreateWithURL(out as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, img, nil)
CGImageDestinationFinalize(dest)
print("wrote", out.path)
