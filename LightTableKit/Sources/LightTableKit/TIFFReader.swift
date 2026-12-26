import Foundation

/// Bounds-checked reads of a TIFF structure (an EXIF block, a CR2, a maker note), offsets from `base`. Every read past
/// the bytes is nil, never a crash. Shared by FujiFilmSimulation and FocusPoints.
struct TIFFReader {
    let bytes: [UInt8]
    let base: Int
    let little: Bool

    /// A TIFF header ("II*\0" or "MM\0*") at `base`; nil for anything else.
    init?(tiff bytes: [UInt8], at base: Int = 0) {
        guard base >= 0, base + 8 <= bytes.count else { return nil }
        let order = Array(bytes[base..<base + 2])
        guard order == [0x49, 0x49] || order == [0x4D, 0x4D] else { return nil }
        self.init(bytes: bytes, base: base, little: order == [0x49, 0x49])
    }

    init(bytes: [UInt8], base: Int, little: Bool) {
        self.bytes = bytes
        self.base = base
        self.little = little
    }

    func u16(_ offset: Int) -> UInt16? {
        let at = base + offset
        guard offset >= 0, at + 2 <= bytes.count else { return nil }
        let (a, b) = (UInt16(bytes[at]), UInt16(bytes[at + 1]))
        return little ? b << 8 | a : a << 8 | b
    }

    func u32(_ offset: Int) -> UInt32? {
        guard let first = u16(offset), let second = u16(offset + 2) else { return nil }
        return little ? UInt32(second) << 16 | UInt32(first) : UInt32(first) << 16 | UInt32(second)
    }

    /// The offset of `tag`'s 12-byte entry in the IFD at `ifd`.
    func entry(_ tag: UInt16, inIFDAt ifd: Int) -> Int? {
        guard let count = u16(ifd) else { return nil }
        return (0..<Int(count)).lazy.map { ifd + 2 + $0 * 12 }.first { u16($0) == tag }
    }

    /// A SHORT or LONG entry's single value (the first, when there are more).
    func number(_ tag: UInt16, inIFDAt ifd: Int) -> UInt32? {
        guard let entry = entry(tag, inIFDAt: ifd), let type = u16(entry + 2) else { return nil }
        switch type {
        case 3: return u16(entry + 8).map(UInt32.init)
        case 4: return u32(entry + 8)
        default: return nil
        }
    }

    /// A SHORT array entry's values, inline (four bytes or fewer) or at its offset; nil when they run past the bytes.
    func shorts(_ tag: UInt16, inIFDAt ifd: Int) -> [UInt16]? {
        guard let entry = entry(tag, inIFDAt: ifd), u16(entry + 2) == 3, let count = u32(entry + 4), count <= 0x10000 else { return nil }
        let start: Int
        if count <= 2 { start = entry + 8 } else if let offset = u32(entry + 8) { start = Int(offset) } else { return nil }
        var values: [UInt16] = []
        values.reserveCapacity(Int(count))
        for index in 0..<Int(count) {
            guard let value = u16(start + index * 2) else { return nil }
            values.append(value)
        }
        return values
    }
}
