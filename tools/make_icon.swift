import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Generates the 1024 px app icon in the app's palette: black, white, one red.
// A bold aperture: six thick blades around a red opening.
let S: CGFloat = 1024
let c = CGContext(data: nil, width: Int(S), height: Int(S), bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
let black = CGColor(red: 0, green: 0, blue: 0, alpha: 1)
let white = CGColor(red: 0.96, green: 0.96, blue: 0.96, alpha: 1)
let red = CGColor(red: 0.90, green: 0.16, blue: 0.13, alpha: 1)
let mid = CGPoint(x: S / 2, y: S / 2)
let R: CGFloat = 372, r: CGFloat = 150
let corners = (0..<6).map { i -> CGPoint in
    let a = CGFloat(i) * .pi / 3 + .pi / 6
    return CGPoint(x: mid.x + r * cos(a), y: mid.y + r * sin(a))
}
c.setFillColor(black)
c.fill(CGRect(x: 0, y: 0, width: S, height: S))
let disc = CGRect(x: mid.x - R, y: mid.y - R, width: 2 * R, height: 2 * R)
c.addEllipse(in: disc)
c.clip()
c.setFillColor(white)
c.fill(disc)
// Each gap continues one side of the opening, like real overlapping blades.
c.setStrokeColor(black)
c.setLineWidth(38)
for i in 0..<6 {
    let a = corners[i], b = corners[(i + 1) % 6]
    c.move(to: a)
    c.addLine(to: CGPoint(x: a.x + (b.x - a.x) * 4, y: a.y + (b.y - a.y) * 4))
}
c.strokePath()
c.addLines(between: corners)
c.closePath()
c.setFillColor(red)
c.fillPath()

let out = URL(fileURLWithPath: CommandLine.arguments[1])
let dest = CGImageDestinationCreateWithURL(out as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, c.makeImage()!, nil)
CGImageDestinationFinalize(dest)
print("wrote", out.path)
