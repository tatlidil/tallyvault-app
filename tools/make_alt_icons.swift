import AppKit
import CoreGraphics

// Draws the app icons offered under Settings → App Icon (Mint is the main icon).
// Usage: swift tools/make_alt_icons.swift <output-dir>
// Writes <name>-1024.png for each style, plus preview.png (all styles, masked, labeled).

let size: CGFloat = 1024
let cs = CGColorSpace(name: CGColorSpace.sRGB)!

func rgb(_ r: Int, _ g: Int, _ b: Int) -> CGColor {
    CGColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
}

enum Glyph { case plus, minus, times, divide, equals }

func stroke(_ ctx: CGContext, _ glyph: Glyph, at c: CGPoint, arm: CGFloat, width: CGFloat, color: CGColor) {
    ctx.setStrokeColor(color)
    ctx.setFillColor(color)
    ctx.setLineWidth(width)
    ctx.setLineCap(.round)
    switch glyph {
    case .plus:
        ctx.move(to: CGPoint(x: c.x - arm, y: c.y)); ctx.addLine(to: CGPoint(x: c.x + arm, y: c.y))
        ctx.move(to: CGPoint(x: c.x, y: c.y - arm)); ctx.addLine(to: CGPoint(x: c.x, y: c.y + arm))
    case .minus:
        ctx.move(to: CGPoint(x: c.x - arm, y: c.y)); ctx.addLine(to: CGPoint(x: c.x + arm, y: c.y))
    case .times:
        let d = arm * 0.78
        ctx.move(to: CGPoint(x: c.x - d, y: c.y - d)); ctx.addLine(to: CGPoint(x: c.x + d, y: c.y + d))
        ctx.move(to: CGPoint(x: c.x - d, y: c.y + d)); ctx.addLine(to: CGPoint(x: c.x + d, y: c.y - d))
    case .divide:
        ctx.move(to: CGPoint(x: c.x - arm, y: c.y)); ctx.addLine(to: CGPoint(x: c.x + arm, y: c.y))
        let r = width * 0.62
        ctx.strokePath()
        ctx.fillEllipse(in: CGRect(x: c.x - r, y: c.y + arm * 0.62 - r, width: r * 2, height: r * 2))
        ctx.fillEllipse(in: CGRect(x: c.x - r, y: c.y - arm * 0.62 - r, width: r * 2, height: r * 2))
        return
    case .equals:
        let off = arm * 0.44
        ctx.move(to: CGPoint(x: c.x - arm, y: c.y + off)); ctx.addLine(to: CGPoint(x: c.x + arm, y: c.y + off))
        ctx.move(to: CGPoint(x: c.x - arm, y: c.y - off)); ctx.addLine(to: CGPoint(x: c.x + arm, y: c.y - off))
    }
    ctx.strokePath()
}

func background(_ ctx: CGContext, _ top: CGColor, _ bottom: CGColor) {
    let g = CGGradient(colorsSpace: cs, colors: [top, bottom] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: size), end: CGPoint(x: 0, y: 0), options: [])
}

/// 2×2 grid of operator keys (+ − / × =), like the main icon.
func quad(_ ctx: CGContext, shapeRound: Bool, keyFill: CGColor, ink: CGColor, accent: CGColor, accentInk: CGColor,
          key: CGFloat = 300, gap: CGFloat = 56) {
    let origin = (size - key * 2 - gap) / 2
    let cells: [(CGFloat, CGFloat, Glyph)] = [
        (origin, origin + key + gap, .plus), (origin + key + gap, origin + key + gap, .minus),
        (origin, origin, .times), (origin + key + gap, origin, .equals),
    ]
    for (x, y, glyph) in cells {
        let rect = CGRect(x: x, y: y, width: key, height: key)
        let isEquals = glyph == .equals
        if shapeRound {
            ctx.addEllipse(in: rect)
        } else {
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: key * 0.26, cornerHeight: key * 0.26, transform: nil))
        }
        ctx.setFillColor(isEquals ? accent : keyFill)
        ctx.fillPath()
        stroke(ctx, glyph, at: CGPoint(x: rect.midX, y: rect.midY), arm: key * 0.26, width: key * 0.113,
               color: isEquals ? accentInk : ink)
    }
}

/// A small display with "0" and a 4×4 keypad: right column in the accent color.
func keypad(_ ctx: CGContext, keyFill: CGColor, fnFill: CGColor, accent: CGColor, ink: CGColor, displayInk: CGColor) {
    let cols = 4, rows = 4
    let side: CGFloat = 200, gap: CGFloat = 28
    let d = (size - side * 2 - gap * CGFloat(cols - 1)) / CGFloat(cols)
    let bottom: CGFloat = 120
    let glyphs: [Glyph] = [.equals, .plus, .minus, .times]
    for r in 0..<rows {
        for c in 0..<cols {
            let rect = CGRect(x: side + CGFloat(c) * (d + gap), y: bottom + CGFloat(r) * (d + gap), width: d, height: d)
            ctx.addEllipse(in: rect)
            let isOp = c == cols - 1
            ctx.setFillColor(isOp ? accent : (r == rows - 1 ? fnFill : keyFill))
            ctx.fillPath()
            if isOp {
                stroke(ctx, glyphs[r], at: CGPoint(x: rect.midX, y: rect.midY), arm: d * 0.22, width: d * 0.1, color: ink)
            }
        }
    }
    // Display "0", right aligned above the keys.
    let font = NSFont.systemFont(ofSize: 190, weight: .regular)
    let attr = NSAttributedString(string: "0", attributes: [.font: font, .foregroundColor: NSColor(cgColor: displayInk)!])
    let line = CTLineCreateWithAttributedString(attr)
    let width = CTLineGetTypographicBounds(line, nil, nil, nil)
    ctx.textPosition = CGPoint(x: size - side - CGFloat(width) + 6, y: bottom + CGFloat(rows) * (d + gap) + 6)
    CTLineDraw(line, ctx)
}

struct Style { let name: String; let label: String; let draw: (CGContext) -> Void }

let orange = rgb(255, 159, 10), white = rgb(255, 255, 255)
let styles: [Style] = [
    Style(name: "Mint", label: "Mint (default)") { ctx in
        background(ctx, rgb(30, 46, 52), rgb(10, 16, 19))
        quad(ctx, shapeRound: false, keyFill: rgb(48, 60, 66), ink: rgb(236, 244, 242),
             accent: rgb(92, 219, 184), accentInk: rgb(5, 31, 26))
    },
    Style(name: "Graphite", label: "Graphite") { ctx in
        background(ctx, rgb(40, 40, 42), rgb(8, 8, 9))
        quad(ctx, shapeRound: false, keyFill: rgb(80, 80, 84), ink: white, accent: orange, accentInk: white)
    },
    Style(name: "Keypad", label: "Keypad") { ctx in
        background(ctx, rgb(18, 18, 20), rgb(0, 0, 0))
        keypad(ctx, keyFill: rgb(58, 58, 62), fnFill: rgb(150, 150, 156), accent: orange, ink: white, displayInk: white)
    },
    Style(name: "Light", label: "Light") { ctx in
        background(ctx, rgb(250, 250, 252), rgb(224, 225, 231))
        quad(ctx, shapeRound: false, keyFill: white, ink: rgb(40, 40, 46), accent: orange, accentInk: white)
    },
]

func render(_ style: Style) -> CGImage {
    let ctx = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0,
                        space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    style.draw(ctx)
    return ctx.makeImage()!
}

func writePNG(_ image: CGImage, _ path: String) {
    let rep = NSBitmapImageRep(cgImage: image)
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
}

let outDir = CommandLine.arguments[1]
var images: [(Style, CGImage)] = []
for style in styles {
    let image = render(style)
    writePNG(image, "\(outDir)/\(style.name)-1024.png")
    images.append((style, image))
}

// Preview sheet: icons masked like the home screen, with labels, on a wallpaper-ish background.
let cell: CGFloat = 300, pad: CGFloat = 70, labelH: CGFloat = 80
let perRow = 4
let rowsCount = (images.count + perRow - 1) / perRow
let W = pad + CGFloat(perRow) * (cell + pad), H = pad + CGFloat(rowsCount) * (cell + labelH + pad)
let sheet = CGContext(data: nil, width: Int(W), height: Int(H), bitsPerComponent: 8, bytesPerRow: 0,
                      space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
let wall = CGGradient(colorsSpace: cs, colors: [rgb(96, 110, 140), rgb(46, 52, 70)] as CFArray, locations: [0, 1])!
sheet.drawLinearGradient(wall, start: CGPoint(x: 0, y: H), end: CGPoint(x: W, y: 0), options: [])
for (i, (style, image)) in images.enumerated() {
    let col = i % perRow, row = i / perRow
    let x = pad + CGFloat(col) * (cell + pad)
    let y = H - pad - CGFloat(row + 1) * (cell + labelH + pad) + pad + labelH
    let rect = CGRect(x: x, y: y, width: cell, height: cell)
    sheet.saveGState()
    sheet.addPath(CGPath(roundedRect: rect, cornerWidth: cell * 0.2237, cornerHeight: cell * 0.2237, transform: nil))
    sheet.clip()
    sheet.draw(image, in: rect)
    sheet.restoreGState()
    let font = NSFont.systemFont(ofSize: 30, weight: .semibold)
    let text = "\(i + 1). \(style.label)"
    let attr = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.white])
    let line = CTLineCreateWithAttributedString(attr)
    let w = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    sheet.textPosition = CGPoint(x: x + (cell - w) / 2, y: y - 50)
    CTLineDraw(line, sheet)
}
writePNG(sheet.makeImage()!, "\(outDir)/preview.png")
print("wrote", images.count, "icons + preview to", outDir)
