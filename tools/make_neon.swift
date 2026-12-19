import CoreImage
import Foundation

// Synthetic linear HDR night scene: dark street, neon signs, lamps. Writes OpenEXR.
let W: CGFloat = 3000, H: CGFloat = 2000
let lin = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CIColor { CIColor(red: r, green: g, blue: b, colorSpace: lin)! }
func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ c: CIColor) -> CIImage {
    CIImage(color: c).cropped(to: CGRect(x: x, y: y, width: w, height: h))
}
var img = CIFilter(name: "CILinearGradient", parameters: [
    "inputPoint0": CIVector(x: 0, y: 0), "inputPoint1": CIVector(x: 0, y: H),
    "inputColor0": color(0.010, 0.012, 0.016), "inputColor1": color(0.03, 0.035, 0.06)])!.outputImage!
    .cropped(to: CGRect(x: 0, y: 0, width: W, height: H))
// Buildings
for i in 0..<9 {
    let x = CGFloat(i) * 340 + 20, h = CGFloat(500 + (i * 137) % 900)
    img = rect(x, 0, 300, h, color(0.02 + 0.01 * CGFloat(i % 3), 0.022, 0.03)).composited(over: img)
    // windows
    for wy in stride(from: 80, to: h - 60, by: 90) {
        for wx in stride(from: x + 30, to: x + 270, by: 70) where Int(wx + wy) % 3 != 0 {
            img = rect(wx, wy, 34, 46, color(0.35, 0.22, 0.08)).composited(over: img)
        }
    }
}
// Neon signs (bright, saturated)
img = rect(400, 1250, 700, 60, color(30, 2.0, 6.0)).composited(over: img)      // pink-red
img = rect(400, 1150, 60, 160, color(30, 2.0, 6.0)).composited(over: img)
img = rect(1500, 1400, 650, 50, color(1.0, 6.0, 30)).composited(over: img)     // blue
img = rect(1600, 900, 40, 420, color(2.0, 30, 8.0)).composited(over: img)       // green vertical
img = rect(2300, 700, 500, 45, color(35, 14, 1.0)).composited(over: img)       // orange
// Street lamps (point sources)
for x: CGFloat in [250, 1200, 2050, 2800] {
    img = CIImage(color: color(80, 55, 25)).cropped(to: CGRect(x: x, y: 420, width: 26, height: 26)).composited(over: img)
}
// Wet street reflections
img = rect(0, 0, W, 300, color(0.05, 0.03, 0.04)).composited(over: img)
img = rect(400, 120, 700, 20, color(4, 0.3, 1)).composited(over: img)
img = rect(1500, 80, 650, 18, color(0.2, 1, 5)).composited(over: img)
// Person silhouette with skin-tone face lit by sign
img = rect(1250, 300, 120, 420, color(0.015, 0.012, 0.012)).composited(over: img)
img = rect(1272, 720, 76, 96, color(0.32, 0.16, 0.12)).composited(over: img)
let out = URL(fileURLWithPath: CommandLine.arguments[1])
try! CIContext().writeOpenEXRRepresentation(of: img, to: out, options: [:])
print("ok")
