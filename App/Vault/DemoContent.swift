#if DEBUG
import UIKit
import UniformTypeIdentifiers

/// Store screenshots only: generated landscapes and documents (no real photos).
enum DemoContent {
    static func fill(_ repo: VaultRepository) {
        let palettes: [(UIColor, UIColor, UIColor)] = [
            (.init(red: 0.98, green: 0.62, blue: 0.42, alpha: 1), .init(red: 0.55, green: 0.32, blue: 0.62, alpha: 1), .init(red: 0.17, green: 0.13, blue: 0.27, alpha: 1)),
            (.init(red: 0.52, green: 0.80, blue: 0.95, alpha: 1), .init(red: 0.95, green: 0.97, blue: 1.00, alpha: 1), .init(red: 0.20, green: 0.38, blue: 0.33, alpha: 1)),
            (.init(red: 0.99, green: 0.80, blue: 0.45, alpha: 1), .init(red: 0.97, green: 0.45, blue: 0.35, alpha: 1), .init(red: 0.23, green: 0.16, blue: 0.20, alpha: 1)),
            (.init(red: 0.25, green: 0.30, blue: 0.55, alpha: 1), .init(red: 0.60, green: 0.45, blue: 0.75, alpha: 1), .init(red: 0.08, green: 0.10, blue: 0.20, alpha: 1)),
            (.init(red: 0.60, green: 0.88, blue: 0.80, alpha: 1), .init(red: 0.98, green: 0.92, blue: 0.75, alpha: 1), .init(red: 0.15, green: 0.35, blue: 0.40, alpha: 1)),
            (.init(red: 0.95, green: 0.55, blue: 0.60, alpha: 1), .init(red: 0.99, green: 0.85, blue: 0.70, alpha: 1), .init(red: 0.30, green: 0.18, blue: 0.30, alpha: 1)),
        ]
        func add(_ i: Int, parent: UUID?) {
            let p = palettes[i % palettes.count]
            let image = landscape(top: p.0, bottom: p.1, ground: p.2, seed: i)
            guard let jpeg = image.jpegData(compressionQuality: 0.9) else { return }
            _ = try? repo.importData(jpeg, name: "IMG_\(2040 + i).jpg", type: .jpeg, parent: parent,
                                     thumbnail: Thumbnailer.thumbnail(imageData: jpeg))
        }
        let travel = try? repo.createFolder(name: "Travel", parent: nil)
        let docs = try? repo.createFolder(name: "Documents", parent: nil)
        for i in 0..<4 { add(i + 20, parent: travel?.id) }
        for i in 0..<12 { add(i, parent: nil) }
        _ = try? repo.importData(pdf(), name: "Passport scan.pdf", type: .pdf, parent: docs?.id, thumbnail: nil)
        _ = try? repo.importData(Data("Wi-Fi: …".utf8), name: "Notes.txt", type: .plainText, parent: docs?.id, thumbnail: nil)
    }

    private static func landscape(top: UIColor, bottom: UIColor, ground: UIColor, seed: Int) -> UIImage {
        let size = CGSize(width: 1200, height: 1500)
        return UIGraphicsImageRenderer(size: size).image { ctx in
            let cg = ctx.cgContext
            let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [top.cgColor, bottom.cgColor] as CFArray, locations: [0, 1])!
            cg.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: size.height * 0.75), options: [.drawsAfterEndLocation])
            UIColor.white.withAlphaComponent(0.85).setFill()
            let sx = CGFloat(200 + (seed * 137) % 800), sy = CGFloat(280 + (seed * 53) % 300)
            cg.fillEllipse(in: CGRect(x: sx, y: sy, width: 180, height: 180))
            for layer in 0..<3 {
                let base = size.height * (0.55 + CGFloat(layer) * 0.12)
                let path = UIBezierPath()
                path.move(to: CGPoint(x: 0, y: size.height))
                var x: CGFloat = 0
                var k = seed + layer * 7
                while x <= size.width {
                    let peak = base - CGFloat((k * 97) % 260)
                    path.addLine(to: CGPoint(x: x, y: peak))
                    x += CGFloat(160 + (k * 31) % 140)
                    k += 1
                }
                path.addLine(to: CGPoint(x: size.width, y: size.height))
                path.close()
                ground.withAlphaComponent(0.55 + CGFloat(layer) * 0.2).setFill()
                path.fill()
            }
        }
    }

    private static func pdf() -> Data {
        UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 792)).pdfData { ctx in
            ctx.beginPage()
            ("Sample document" as NSString).draw(at: CGPoint(x: 72, y: 72),
                                                 withAttributes: [.font: UIFont.boldSystemFont(ofSize: 28)])
        }
    }
}
#endif
