import Foundation
import CoreGraphics
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// An image or PDF attached to a chat message, already prepared for the AI.
struct ChatAttachment: Identifiable, Equatable, Sendable {
    enum Kind: Sendable { case image, pdf }

    let id = UUID()
    let kind: Kind
    let name: String
    /// JPEGs sent to the AI: the photo itself, or page images of a scanned PDF.
    let images: [Data]
    /// Text extracted from a PDF.
    let text: String?
    let pageCount: Int?
    /// Small preview for the UI (defaults to the first image).
    var preview: Data? = nil

    var thumbnail: Data? { preview ?? images.first }
}

enum AttachmentError: LocalizedError {
    case unreadable(String)
    case locked(String)

    var errorDescription: String? {
        switch self {
        case .unreadable(let name): "Couldn't read “\(name)”. Images (JPEG, PNG, HEIC…) and PDFs are supported."
        case .locked(let name): "“\(name)” is password-protected."
        }
    }
}

enum AttachmentBuilder {
    /// Long side in pixels. Enough for AI to read text in screenshots, small enough to upload fast.
    static let maxPixel: CGFloat = 1600
    static let maxPDFTextCharacters = 40_000
    static let maxScannedPages = 5

    static func make(data: Data, name: String, type: UTType? = nil) throws -> ChatAttachment {
        let isPDF = type?.conforms(to: .pdf) == true || data.starts(with: Array("%PDF".utf8))
        return isPDF ? try pdf(data, name: name) : try image(data, name: name)
    }

    static func image(_ data: Data, name: String) throws -> ChatAttachment {
        guard let jpeg = downscaledJPEG(data, maxPixel: maxPixel) else { throw AttachmentError.unreadable(name) }
        return ChatAttachment(kind: .image, name: name, images: [jpeg], text: nil, pageCount: nil)
    }

    static func downscaledJPEG(_ data: Data, maxPixel: CGFloat) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, // respect photo rotation
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return jpeg(cg)
    }

    /// Uses the PDF's text when it has some; renders pages to images when it's a scan.
    static func pdf(_ data: Data, name: String) throws -> ChatAttachment {
        guard let doc = PDFDocument(data: data) else { throw AttachmentError.unreadable(name) }
        if doc.isLocked { throw AttachmentError.locked(name) }

        let text = (doc.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var pages: [Data] = []
        if text.count < 200 {
            for i in 0..<min(doc.pageCount, maxScannedPages) {
                if let page = doc.page(at: i), let cg = render(page), let jpeg = jpeg(cg) {
                    pages.append(jpeg)
                }
            }
        } else if let first = doc.page(at: 0), let cg = render(first, maxPixel: 400), let jpeg = jpeg(cg) {
            pages.append(jpeg) // small preview only; the AI gets the text
        }
        if text.isEmpty && pages.isEmpty { throw AttachmentError.unreadable(name) }

        return ChatAttachment(
            kind: .pdf, name: name,
            images: text.count < 200 ? pages : [],
            text: text.isEmpty ? nil : String(text.prefix(maxPDFTextCharacters)),
            pageCount: doc.pageCount,
            preview: pages.first
        )
    }

    static func render(_ page: PDFPage, maxPixel: CGFloat = maxPixel) -> CGImage? {
        let box = page.bounds(for: .mediaBox)
        guard box.width > 0, box.height > 0 else { return nil }
        let scale = maxPixel / max(box.width, box.height)
        let width = Int(box.width * scale), height = Int(box.height * scale)
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -box.minX, y: -box.minY)
        page.draw(with: .mediaBox, to: ctx)
        return ctx.makeImage()
    }

    static func jpeg(_ image: CGImage, quality: Double = 0.8) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }

    private static let decoded = NSCache<NSData, CGImage>()

    /// For showing thumbnails in SwiftUI on any platform. Decoded once, then cached.
    static func cgImage(_ data: Data) -> CGImage? {
        let key = data as NSData
        if let cached = decoded.object(forKey: key) { return cached }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        decoded.setObject(image, forKey: key)
        return image
    }
}
