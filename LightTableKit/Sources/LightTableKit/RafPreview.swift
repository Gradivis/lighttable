import Foundation
import ImageIO

/// Alpha 68: the JPEG a Fujifilm RAF carries, for when ImageIO cannot read the RAF itself (and, RAF1, the fast preview
/// on iPhone). Only the header and the JPEG's bytes are read; anything that does not add up (wrong magic, an offset or
/// length outside the file, no JPEG start marker) is nil, never a guess.
public enum RafPreview {
    // Big-endian offset and length of the embedded JPEG; checked against a real X-T2 RAF in AlphaSixtyEightTests.
    public static let headerSize = 92, offsetAt = 84, lengthAt = 88

    public static let maxLength: UInt64 = 64 * 1024 * 1024

    /// The embedded JPEG, or only its first `head` bytes (enough for its EXIF) when given.
    public static func jpeg(_ url: URL, head: Int? = nil) -> Data? {
        // Checked before opening, so a FIFO or device named .raf never blocks; a link is never followed.
        var info = stat()
        guard url.pathExtension.lowercased() == "raf", lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: headerSize), header.count == headerSize,
              header.starts(with: Data("FUJIFILMCCD-RAW".utf8)),
              let size = try? handle.seekToEnd() else { return nil }
        let offset = UInt64(word(header, at: offsetAt)), length = UInt64(word(header, at: lengthAt))
        let wanted = min(length, UInt64(max(head ?? Int.max, 2)))
        guard offset >= UInt64(headerSize), length > 2, length <= maxLength, offset + length <= size,
              (try? handle.seek(toOffset: offset)) != nil,
              let jpeg = try? handle.read(upToCount: Int(wanted)), jpeg.count == Int(wanted),
              jpeg.starts(with: [0xFF, 0xD8]) else { return nil }
        return jpeg
    }

    /// The embedded JPEG scaled to `maxPixelSize` on its long edge, turned upright.
    public static func image(_ url: URL, maxPixelSize: Int) -> CGImage? {
        guard let data = jpeg(url), let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: maxPixelSize]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func word(_ data: Data, at index: Int) -> UInt32 {
        data[index..<index + 4].reduce(0) { $0 << 8 | UInt32($1) }
    }
}
