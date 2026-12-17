import AppKit
import CoreGraphics

// Draws the 1024 px app icon: four calculator keys (+ − × =), "=" in mint.
let size = 1024
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                    space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
func rgb(_ r: Int, _ g: Int, _ b: Int) -> CGColor {
    CGColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
}
let gradient = CGGradient(colorsSpace: cs, colors: [rgb(30, 46, 52), rgb(10, 16, 19)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: CGFloat(size)), end: CGPoint(x: 0, y: 0), options: [])

let key: CGFloat = 300, gap: CGFloat = 56
let origin = (CGFloat(size) - key * 2 - gap) / 2
let mint = rgb(92, 219, 184), ink = rgb(5, 31, 26), keyFill = rgb(48, 60, 66)
// Quadrants: top-left +, top-right −, bottom-left ×, bottom-right =
let cells: [(CGFloat, CGFloat, String)] = [
    (origin, origin + key + gap, "+"), (origin + key + gap, origin + key + gap, "−"),
    (origin, origin, "×"), (origin + key + gap, origin, "="),
]
for (x, y, symbol) in cells {
    let rect = CGRect(x: x, y: y, width: key, height: key)
    let isEquals = symbol == "="
    ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 78, cornerHeight: 78, transform: nil))
    ctx.setFillColor(isEquals ? mint : keyFill)
    ctx.fillPath()
    ctx.setStrokeColor(isEquals ? ink : rgb(236, 244, 242))
    ctx.setLineWidth(34)
    ctx.setLineCap(.round)
    let c = CGPoint(x: rect.midX, y: rect.midY), arm: CGFloat = 78
    switch symbol {
    case "+":
        ctx.move(to: CGPoint(x: c.x - arm, y: c.y)); ctx.addLine(to: CGPoint(x: c.x + arm, y: c.y))
        ctx.move(to: CGPoint(x: c.x, y: c.y - arm)); ctx.addLine(to: CGPoint(x: c.x, y: c.y + arm))
    case "−":
        ctx.move(to: CGPoint(x: c.x - arm, y: c.y)); ctx.addLine(to: CGPoint(x: c.x + arm, y: c.y))
    case "×":
        let d = arm * 0.78
        ctx.move(to: CGPoint(x: c.x - d, y: c.y - d)); ctx.addLine(to: CGPoint(x: c.x + d, y: c.y + d))
        ctx.move(to: CGPoint(x: c.x - d, y: c.y + d)); ctx.addLine(to: CGPoint(x: c.x + d, y: c.y - d))
    default:
        ctx.move(to: CGPoint(x: c.x - arm, y: c.y + 34)); ctx.addLine(to: CGPoint(x: c.x + arm, y: c.y + 34))
        ctx.move(to: CGPoint(x: c.x - arm, y: c.y - 34)); ctx.addLine(to: CGPoint(x: c.x + arm, y: c.y - 34))
    }
    ctx.strokePath()
}
let image = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: image)
let out = CommandLine.arguments[1]
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote", out)
