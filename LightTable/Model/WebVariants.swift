//
//  WebVariants.swift
//  LightTable
//
//  The 800, 1200 and 2000 px wide WebP copies of a photo that go to the server (ADR 0003 and 0006), the only image
//  files that do: full-size originals stay on Proton Drive. ImageIO reads the original, applies its orientation,
//  scales it and converts it to sRGB with no metadata at all; `cwebp` (Homebrew's webp) only encodes, because ImageIO
//  on macOS 26 reads WebP but cannot write it.
//

import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum WebVariants {
    static let widths = [800, 1200, 2000]
    /// cwebp's -q. 82 keeps skin and gradients clean at about a third of a JPEG's size.
    static let quality = 82

    struct Made: Equatable {
        /// Width over height, as displayed (after orientation).
        var aspect: Double
        /// The widths made, ascending: those no wider than the original, or 800 alone (at the original's own width)
        /// for a photo narrower than that. Never scaled up.
        var widths: [Int]
    }

    struct Failure: Error, LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Where cwebp is, or nil when it isn't installed.
    static var encoder: URL? {
        ["/opt/homebrew/bin/cwebp", "/usr/local/bin/cwebp"].map(URL.init(fileURLWithPath:))
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// The displayed size of the original, after its EXIF orientation.
    static func size(of source: URL) throws -> CGSize {
        guard let image = CGImageSourceCreateWithURL(source as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int else {
            throw Failure(message: "\(source.lastPathComponent) could not be read as an image.")
        }
        let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
        return orientation >= 5 ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
    }

    static func widths(for size: CGSize) -> [Int] {
        let fitting = widths.filter { CGFloat($0) <= size.width }
        return fitting.isEmpty ? [widths[0]] : fitting
    }

    /// Writes `<name>-<w>.webp` for each width into `folder`.
    static func make(from source: URL, name: String, into folder: URL, cwebp: URL) throws -> Made {
        let size = try size(of: source)
        guard let image = CGImageSourceCreateWithURL(source as CFURL, nil) else { throw Failure(message: "\(source.lastPathComponent) could not be read.") }
        let made = Made(aspect: (size.width / size.height * 10_000).rounded() / 10_000, widths: widths(for: size))
        for width in made.widths {
            let target = min(CGFloat(width), size.width)
            let longEdge = max(target, (target * size.height / size.width).rounded())
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                            kCGImageSourceCreateThumbnailWithTransform: true,
                                            kCGImageSourceShouldCacheImmediately: true,
                                            kCGImageSourceThumbnailMaxPixelSize: Int(size.width >= size.height ? target : longEdge)]
            guard let scaled = CGImageSourceCreateThumbnailAtIndex(image, 0, options as CFDictionary), let srgb = sRGB(scaled) else {
                throw Failure(message: "\(source.lastPathComponent) could not be scaled to \(width) px.")
            }
            let png = folder.appending(path: ".\(name)-\(width).png")
            defer { try? FileManager.default.removeItem(at: png) }
            guard let dest = CGImageDestinationCreateWithURL(png as CFURL, UTType.png.identifier as CFString, 1, nil) else {
                throw Failure(message: "Could not write a temporary file in \(folder.path).")
            }
            CGImageDestinationAddImage(dest, srgb, nil)
            guard CGImageDestinationFinalize(dest) else { throw Failure(message: "Could not write a temporary file in \(folder.path).") }
            try encode(png, to: folder.appending(path: "\(name)-\(width).webp"), cwebp: cwebp)
        }
        return made
    }

    /// Redrawn into an 8-bit sRGB bitmap, so every browser shows the same colours and no profile or metadata goes along.
    private static func sRGB(_ image: CGImage) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage()
    }

    private static func encode(_ png: URL, to webp: URL, cwebp: URL) throws {
        let process = Process()
        process.executableURL = cwebp
        process.arguments = ["-quiet", "-q", String(quality), "-m", "5", "-metadata", "none", "-o", webp.path, "--", png.path]
        process.environment = LightCraft.childEnvironment()
        let err = Pipe()
        process.standardError = err
        process.standardOutput = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let detail = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw Failure(message: "cwebp failed (status \(process.terminationStatus))" + (detail.isEmpty ? "." : ": \(detail)"))
        }
    }

    /// SHA-256 of a file, read in pieces so a large original never sits in memory whole.
    static func hash(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
