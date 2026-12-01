// SPDX-License-Identifier: GPL-2.0-or-later

import AppKit
import Foundation

/// Images from outputs and image cells: what NSImage reads (PNG, JPEG, GIF,
/// SVG), plus `.svgz`, gzip-compressed SVG, which wxMaxima also stores.
enum ImageDecoding {
    static func image(_ data: Data, format: String) -> NSImage? {
        if format.lowercased() == "svgz" { return gunzip(data).flatMap(NSImage.init(data:)) }
        return NSImage(data: data)
    }

    /// `image` shrunk to at most `pixelWidth` pixels wide, for showing it at
    /// that width: the window server scales layer contents with bilinear
    /// filtering, which skips source pixels when it shrinks by more than 2×,
    /// so a 2× plot on a 1× screen came out jagged, its thin lines broken
    /// into dashes. Core Graphics' high-quality filter averages them instead.
    /// Images already small enough, and vector ones (SVG), come back as they
    /// are; results are cached per image and width.
    @MainActor static func downsampled(_ image: NSImage, toPixelWidth pixelWidth: Int) -> NSImage {
        guard pixelWidth > 0,
              let bitmap = image.representations.compactMap({ $0 as? NSBitmapImageRep })
                  .max(by: { $0.pixelsWide < $1.pixelsWide }),
              Double(bitmap.pixelsWide) > Double(pixelWidth) * 1.05,
              let source = bitmap.cgImage else { return image }
        let key = DownsampleKey(image: image, pixelWidth: pixelWidth)
        if let hit = downsampleCache.object(forKey: key) { return hit }
        let height = max(1, Int((Double(source.height) * Double(pixelWidth) / Double(source.width)).rounded()))
        guard let context = CGContext(data: nil, width: pixelWidth, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        context.interpolationQuality = .high
        context.draw(source, in: CGRect(x: 0, y: 0, width: pixelWidth, height: height))
        guard let small = context.makeImage() else { return image }
        let result = NSImage(cgImage: small, size: image.size)
        downsampleCache.setObject(result, forKey: key)
        return result
    }

    @MainActor private static let downsampleCache: NSCache<DownsampleKey, NSImage> = {
        let cache = NSCache<DownsampleKey, NSImage>()
        cache.countLimit = 64
        return cache
    }()

    private final class DownsampleKey: NSObject {
        let image: NSImage
        let pixelWidth: Int
        init(image: NSImage, pixelWidth: Int) { self.image = image; self.pixelWidth = pixelWidth }
        override func isEqual(_ object: Any?) -> Bool {
            guard let other = object as? DownsampleKey else { return false }
            return other.image === image && other.pixelWidth == pixelWidth
        }
        override var hash: Int { ObjectIdentifier(image).hashValue ^ pixelWidth }
    }

    /// The content of a gzip file (RFC 1952): the header, then raw DEFLATE,
    /// which NSData's zlib algorithm reads.
    static func gunzip(_ data: Data) -> Data? {
        let bytes = [UInt8](data)
        guard bytes.count > 18, bytes[0] == 0x1f, bytes[1] == 0x8b, bytes[2] == 8 else { return nil }
        let flags = bytes[3]
        var i = 10
        if flags & 0x04 != 0 {   // FEXTRA
            guard i + 2 <= bytes.count else { return nil }
            i += 2 + Int(bytes[i]) + Int(bytes[i + 1]) << 8
        }
        if flags & 0x08 != 0 { while i < bytes.count, bytes[i] != 0 { i += 1 }; i += 1 }   // FNAME
        if flags & 0x10 != 0 { while i < bytes.count, bytes[i] != 0 { i += 1 }; i += 1 }   // FCOMMENT
        if flags & 0x02 != 0 { i += 2 }   // FHCRC
        guard i < bytes.count - 8 else { return nil }
        let deflated = Data(bytes[i..<(bytes.count - 8)])
        return try? (deflated as NSData).decompressed(using: .zlib) as Data
    }
}
