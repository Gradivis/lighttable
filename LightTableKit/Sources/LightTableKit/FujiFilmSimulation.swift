import Foundation

/// RAF1: the film simulation a Fujifilm camera recorded, from the maker note in the EXIF of the JPEG a RAF carries.
/// ImageIO does not report it, so the maker note is read here with the same tags and names as craft-metadata
/// (crates/metadata/src/fuji.rs, `decode`): FilmMode 0x1401, and the B&W/Acros filter in Saturation 0x1003.
public enum FujiFilmSimulation {
    /// The EXIF of an X-T2's embedded JPEG ends well inside its first 64 KB.
    static let headBytes = 64 * 1024

    /// "Pro Neg. Std", "Classic Chrome, …", "Acros Red Filter"; nil for anything that is not a RAF with a Fujifilm maker note.
    public static func name(_ url: URL) -> String? {
        RafPreview.jpeg(url, head: headBytes).flatMap(name(inJPEG:))
    }

    public static func name(inJPEG jpeg: Data) -> String? {
        guard let note = makerNote(jpeg) else { return nil }
        let film = note[0x1401].map(filmMode)
        let filter = note[0x1003].flatMap(bwFilter)
        switch (film, filter) {
        case let (film?, filter?): return "\(film), \(filter)"
        case let (film?, nil): return film
        case let (nil, filter?): return filter
        default: return nil
        }
    }

    public static func filmMode(_ value: UInt16) -> String {
        let names: [UInt16: String] = [
            0x000: "F0/Standard (Provia)", 0x100: "F1/Studio Portrait", 0x110: "F1a/Studio Portrait Enhanced Saturation",
            0x120: "F1b/Studio Portrait Smooth Skin Tone (Astia)", 0x130: "F1c/Studio Portrait Increased Sharpness",
            0x200: "Velvia/Vivid", 0x300: "F3/Studio Portrait Ex", 0x400: "F4/Velvia", 0x500: "Pro Neg. Std",
            0x501: "Pro Neg. Hi", 0x600: "Classic Chrome", 0x700: "Eterna", 0x800: "Classic Negative",
            0x900: "Bleach Bypass", 0xa00: "Nostalgic Neg", 0xb00: "Reala ACE",
        ]
        return names[value] ?? "Unknown (\(value))"
    }

    public static func bwFilter(_ value: UInt16) -> String? {
        [0x300: "B&W", 0x301: "B&W Red Filter", 0x302: "B&W Yellow Filter", 0x303: "B&W Green Filter", 0x310: "B&W Sepia",
         0x500: "Acros", 0x501: "Acros Red Filter", 0x502: "Acros Yellow Filter", 0x503: "Acros Green Filter"][value]
    }

    /// The first SHORT value of each tag in the Fujifilm maker note's IFD; nil when any step is missing or out of bounds.
    static func makerNote(_ jpeg: Data) -> [UInt16: UInt16]? {
        exif(jpeg)?.note.compactMapValues(\.first)
    }

    /// FP1: the JPEG's EXIF as far as LightTable reads it: the maker note's inline SHORT values by tag (one or two each,
    /// so FocusPixel's x and y), the orientation, and the size the EXIF says the JPEG is.
    struct Exif {
        var note: [UInt16: [UInt16]]
        var orientation: UInt16?
        var width: UInt32?
        var height: UInt32?
    }

    static func exif(_ jpeg: Data) -> Exif? {
        let bytes = [UInt8](jpeg)
        guard let tiff = exifStart(bytes) else { return nil }
        var reader = TIFFReader(bytes: bytes, base: tiff, little: bytes[safe: tiff] == 0x49)
        guard let ifd0 = reader.u32(4), let exifIFD = reader.entry(0x8769, inIFDAt: Int(ifd0)).flatMap({ reader.u32($0 + 8) }),
              let noteEntry = reader.entry(0x927C, inIFDAt: Int(exifIFD)), let noteOffset = reader.u32(noteEntry + 8) else { return nil }
        let orientation = reader.number(0x0112, inIFDAt: Int(ifd0)).map { UInt16(truncatingIfNeeded: $0) }
        let (width, height) = (reader.number(0xA002, inIFDAt: Int(exifIFD)), reader.number(0xA003, inIFDAt: Int(exifIFD)))
        let note = tiff + Int(noteOffset)
        guard note + 12 <= bytes.count, Array(bytes[note..<note + 8]) == Array("FUJIFILM".utf8) else { return nil }
        // The maker note is always little endian, with offsets from its own start.
        reader = TIFFReader(bytes: bytes, base: note, little: true)
        guard let ifd = reader.u32(8), let count = reader.u16(Int(ifd)) else { return nil }
        var values: [UInt16: [UInt16]] = [:]
        for index in 0..<Int(count) {
            let entry = Int(ifd) + 2 + index * 12
            guard let tag = reader.u16(entry), let type = reader.u16(entry + 2), let number = reader.u32(entry + 4) else { return nil }
            guard type == 3, number >= 1, let first = reader.u16(entry + 8) else { continue }
            values[tag] = number >= 2 ? [first, reader.u16(entry + 10) ?? 0] : [first]
        }
        return Exif(note: values, orientation: orientation, width: width, height: height)
    }

    /// Where the TIFF header of the JPEG's APP1 Exif segment starts.
    private static func exifStart(_ bytes: [UInt8]) -> Int? {
        guard bytes.starts(with: [0xFF, 0xD8]) else { return nil }
        var at = 2
        while at + 4 <= bytes.count, bytes[at] == 0xFF {
            let marker = bytes[at + 1], length = Int(bytes[at + 2]) << 8 | Int(bytes[at + 3])
            if marker == 0xDA || length < 2 { return nil }
            if marker == 0xE1, at + 10 <= bytes.count, Array(bytes[at + 4..<at + 10]) == Array("Exif\0\0".utf8) { return at + 10 }
            at += 2 + length
        }
        return nil
    }
}

private extension Array where Element == UInt8 {
    subscript(safe index: Int) -> UInt8? { indices.contains(index) ? self[index] : nil }
}
