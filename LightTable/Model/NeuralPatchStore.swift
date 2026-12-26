//
//  NeuralPatchStore.swift
//  LightTable
//
//  Neural brush, slice 3b: each Neural stroke's patch is a PNG in one hidden folder beside the photo's sidecar,
//  `.<stem>.lt-patches/<strokeID>.png`, RGBA 8-bit sRGB, not premultiplied, alpha = the feathered coverage.
//  Nothing here ever deletes or replaces a file: a stroke id is never reused, a write to a taken name fails, and an
//  interrupted write leaves only a temporary file that `files` skips. Orphans are computed, never journalled.
//

import CoreGraphics
import Foundation
import ImageIO
import LightTableKit
import UniformTypeIdentifiers

enum NeuralPatchStore {
    enum StoreError: Error, Equatable {
        case alreadyExists(String)
        case badID(String)
        case cannotEncode
        case cannotWrite
    }

    static let folderSuffix = ".lt-patches"
    /// Temporary names are `.<id>.png.writing-<8 hex>`; they never end in `.png`, so `files` never lists them.
    static let writingMarker = ".png.writing-"

    /// `.<stem>.lt-patches` beside `sidecar`, where stem is the sidecar's name without `.xmp`.
    static func folder(for sidecar: URL) -> URL {
        let stem = sidecar.deletingPathExtension().lastPathComponent
        return sidecar.deletingLastPathComponent().appendingPathComponent(".\(stem)\(folderSuffix)", isDirectory: true)
    }

    static func url(id: String, sidecar: URL) -> URL {
        folder(for: sidecar).appendingPathComponent("\(id).png")
    }

    /// Writes `patch` as `<id>.png`, creating the folder on the first patch. Throws `alreadyExists` and leaves the
    /// file alone when the name is taken.
    static func write(_ patch: NeuralPatch, id: String, sidecar: URL) throws {
        // Ids are lowercase UUIDs; anything else could name a path outside the folder.
        guard UUID(uuidString: id) != nil, id == id.lowercased() else { throw StoreError.badID(id) }
        let target = url(id: id, sidecar: sidecar)
        guard !FileManager.default.fileExists(atPath: target.path) else { throw StoreError.alreadyExists(id) }
        guard let data = encodePNG(patch) else { throw StoreError.cannotEncode }
        try FileManager.default.createDirectory(at: folder(for: sidecar), withIntermediateDirectories: true)
        let tag = UUID().uuidString.lowercased().prefix(8)
        let temporary = folder(for: sidecar).appendingPathComponent(".\(id)\(writingMarker)\(tag)")
        do { try data.write(to: temporary, options: .withoutOverwriting) } catch { throw StoreError.cannotWrite }
        guard renamex_np(temporary.path, target.path, UInt32(RENAME_EXCL)) == 0 else {
            // The temporary stays where it is (nothing is deleted); `files` never lists it.
            if errno == EEXIST { throw StoreError.alreadyExists(id) }
            throw StoreError.cannotWrite
        }
    }

    /// The patch stored for `id`, or nil when it is missing or cannot be read whole.
    static func read(id: String, sidecar: URL) -> NeuralPatch? {
        guard let data = try? Data(contentsOf: url(id: id, sidecar: sidecar)) else { return nil }
        return decodePNG(data)
    }

    /// Stroke ids of the finished `<id>.png` files in the folder, sorted; none when the folder is missing.
    static func files(sidecar: URL) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder(for: sidecar).path)) ?? []
        return names.filter { $0.hasSuffix(".png") && !$0.hasPrefix(".") }.map { String($0.dropLast(4)) }.sorted()
    }

    /// Finished files that neither the saved strokes nor any open session's undo/redo snapshots (`referenced`) name.
    /// Read-only: it never deletes.
    static func orphans(sidecar: URL, saved: [NeuralStroke], inSessions referenced: Set<String>) -> [String] {
        let kept = Set(saved.map(\.id)).union(referenced)
        return files(sidecar: sidecar).filter { !kept.contains($0) }
    }

    // MARK: - PNG

    private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let straightRGBA = CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue)

    static func encodePNG(_ patch: NeuralPatch) -> Data? {
        guard patch.width > 0, patch.height > 0,
              let provider = CGDataProvider(data: Data(patch.rgba) as CFData),
              let image = CGImage(width: patch.width, height: patch.height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: patch.width * 4, space: sRGB, bitmapInfo: straightRGBA,
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { return nil }
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return out as Data
    }

    /// Decodes to straight (not premultiplied) RGBA. Drawing into a bitmap context would premultiply and lose the
    /// colour under partly transparent pixels, so the decoded bytes are read directly when they are already 8-bit
    /// RGBA with alpha last, the layout `encodePNG` writes.
    static func decodePNG(_ data: Data) -> NeuralPatch? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetStatus(source) == .statusComplete,
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary),
              image.bitsPerComponent == 8,
              image.byteOrderInfo == .orderDefault || image.byteOrderInfo == .order32Big,
              let bytes = image.dataProvider?.data as Data?
        else { return nil }
        // A fully opaque patch may come back without its alpha channel; anything premultiplied is refused.
        let hasAlpha: Bool
        switch (image.bitsPerPixel, image.alphaInfo) {
        case (32, .last): hasAlpha = true
        case (32, .noneSkipLast), (24, .none): hasAlpha = false
        default: return nil
        }
        let w = image.width, h = image.height, rowBytes = image.bytesPerRow, step = image.bitsPerPixel / 8
        guard bytes.count >= rowBytes * h else { return nil }
        var rgba = [UInt8](repeating: 255, count: w * h * 4)
        bytes.withUnsafeBytes { raw in
            for row in 0..<h {
                for col in 0..<w {
                    let from = row * rowBytes + col * step, to = (row * w + col) * 4
                    for c in 0..<(hasAlpha ? 4 : 3) { rgba[to + c] = raw[from + c] }
                }
            }
        }
        return NeuralPatch(width: w, height: h, rgba: rgba)
    }
}
