import Foundation
import AVFoundation
import ImageIO
import PDFKit
import UIKit
import UniformTypeIdentifiers

/// Makes thumbnails inside the app process. (The system QuickLook thumbnail
/// service keeps its own cache, which could hold a readable copy outside
/// the vault, so it is not used.)
enum Thumbnailer {
    static let maxPixel: CGFloat = 360

    static func thumbnail(for url: URL) async -> Data? {
        let type = UTType(filenameExtension: url.pathExtension.lowercased())
        switch ItemKind.from(type) {
        case .image: return imageThumbnail(CGImageSourceCreateWithURL(url as CFURL, nil))
        case .video: return await videoThumbnail(url)
        case .pdf: return pdfThumbnail(url)
        default: return nil
        }
    }

    static func thumbnail(imageData: Data) -> Data? {
        imageThumbnail(CGImageSourceCreateWithData(imageData as CFData, nil))
    }

    private static func imageThumbnail(_ source: CGImageSource?) -> Data? {
        guard let source else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image).jpegData(compressionQuality: 0.75)
    }

    private static func videoThumbnail(_ url: URL) async -> Data? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixel, height: maxPixel)
        guard let (image, _) = try? await generator.image(at: CMTime(seconds: 0.5, preferredTimescale: 600)) else {
            return nil
        }
        return UIImage(cgImage: image).jpegData(compressionQuality: 0.75)
    }

    private static func pdfThumbnail(_ url: URL) -> Data? {
        guard let page = PDFDocument(url: url)?.page(at: 0) else { return nil }
        return page.thumbnail(of: CGSize(width: maxPixel, height: maxPixel), for: .mediaBox).jpegData(compressionQuality: 0.75)
    }
}
