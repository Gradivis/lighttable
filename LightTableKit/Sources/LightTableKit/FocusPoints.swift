import CoreGraphics
import Foundation

/// FP1: where the camera focused, from the raw file's maker note, for the loupe's Focus Points.
/// Canon CR2: AFInfo2 (maker-note tag 0x0026), a flat int16 array whose areas are centres from the image centre, +Y up
/// (ExifTool Canon.pm). Fujifilm RAF: FocusPixel (0x1023), one x,y from the top left of the embedded JPEG, its size from
/// that JPEG's EXIF. Both directions were checked against the sharp subject in real photos (the DECISIONS doc).
/// Nothing here writes; anything that does not add up is nil or no areas, never a guess.
public struct FocusPoints: Equatable, Sendable {
    public enum Mark: Equatable, Sendable {
        /// The camera reports this area in focus.
        case inFocus
        /// Chosen (by the photographer or the area mode) but not reported in focus.
        case selected
        /// Live View's one focus area: where it was, not whether it was sharp.
        case liveView
    }

    public struct Area: Equatable, Sendable {
        /// In the file's stored (unrotated) frame, normalised to 0...1, y down.
        public var rect: CGRect
        public var mark: Mark

        public init(rect: CGRect, mark: Mark) {
            self.rect = rect
            self.mark = mark
        }
    }

    /// Empty when the camera focused by hand (or recorded no point): the loupe says "No focus data".
    public var areas: [Area]
    /// The size of the frame the areas were measured in (stored, unrotated), for its shape when the edit straightens.
    public var frame: CGSize
    /// The camera's orientation (EXIF's), turning the stored frame upright.
    public var orientation: EditGeometry.Orientation

    public init(areas: [Area], frame: CGSize, orientation: EditGeometry.Orientation = .normal) {
        self.areas = areas
        self.frame = frame
        self.orientation = orientation
    }

    public var isLiveView: Bool { areas.contains { $0.mark == .liveView } }

    /// The camera-upright photo's size in the frame's units (EditGeometry's `source`).
    public var upright: CGSize { orientation.swapsAxes ? CGSize(width: frame.height, height: frame.width) : frame }

    // MARK: Reading a file

    /// The focus points of a CR2 or RAF; nil for any other file, or one whose maker note can't be read.
    public static func read(_ url: URL) -> FocusPoints? {
        switch url.pathExtension.lowercased() {
        case "cr2": return head(url).flatMap(canon(cr2:))
        case "raf": return RafPreview.jpeg(url, head: FujiFilmSimulation.headBytes).flatMap(FujiFilmSimulation.exif).flatMap { fuji($0) }
        default: return nil
        }
    }

    /// A 5D Mark III's maker note ends inside its first 100 KB; 1 MB leaves room for other bodies.
    static let cr2HeadBytes = 1024 * 1024

    private static func head(_ url: URL) -> [UInt8]? {
        // As RafPreview: checked before opening, so a FIFO or device never blocks; a link is never followed.
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: cr2HeadBytes)).map { [UInt8]($0) }
    }

    // MARK: Canon

    /// A CR2 (a TIFF): IFD0 → Exif IFD → MakerNote → 0x0026. Canon's maker-note offsets count from the TIFF header.
    public static func canon(cr2 bytes: [UInt8]) -> FocusPoints? {
        guard let reader = TIFFReader(tiff: bytes), let ifd0 = reader.u32(4).map(Int.init),
              let exif = reader.number(0x8769, inIFDAt: ifd0).map(Int.init),
              let note = reader.entry(0x927C, inIFDAt: exif).flatMap({ reader.u32($0 + 8) }).map(Int.init),
              let words = reader.shorts(0x0026, inIFDAt: note) else { return nil }
        let orientation = reader.number(0x0112, inIFDAt: ifd0).flatMap { EditGeometry.Orientation(exif: Int($0)) } ?? .normal
        return canon(afInfo2: words, orientation: orientation)
    }

    /// AFAreaModes ExifTool's Canon.pm notes as Live View: Face + Tracking, Flexizone Multi (49 point), Flexizone Single.
    static let canonLiveViewModes: Set<Int> = [6, 11, 13]

    /// AFInfo2's words: size, area mode, NumAFPoints (n), ValidAFPoints, Canon width and height, AF width and height, then
    /// n widths, n heights, n x and n y (signed), then the in-focus and selected bitmasks, (n + 15) / 16 words each.
    public static func canon(afInfo2 words: [UInt16], orientation: EditGeometry.Orientation = .normal) -> FocusPoints? {
        guard words.count >= 8 else { return nil }
        let (mode, count, valid) = (Int(words[1]), Int(words[2]), Int(words[3]))
        let (width, height) = (CGFloat(words[6]), CGFloat(words[7]))
        let maskWords = (count + 15) / 16
        guard count > 0, valid <= count, width > 0, height > 0, words.count >= 8 + 4 * count + 2 * maskWords else { return nil }
        let frame = CGSize(width: width, height: height)
        func signed(_ block: Int, _ index: Int) -> CGFloat { CGFloat(Int16(bitPattern: words[8 + block * count + index])) }
        func bit(_ mask: Int, _ index: Int) -> Bool { words[8 + 4 * count + mask * maskWords + index / 16] & (1 << (index % 16)) != 0 }
        func rect(_ index: Int) -> CGRect? {
            let (w, h) = (signed(0, index), signed(1, index))
            guard w > 0, h > 0 else { return nil }
            let centre = CGPoint(x: width / 2 + signed(2, index), y: height / 2 - signed(3, index))
            return CGRect(x: (centre.x - w / 2) / width, y: (centre.y - h / 2) / height, width: w / width, height: h / height)
        }
        // Mode 0 is manual focus: whatever the arrays hold, nothing was focused on.
        guard mode != 0 else { return FocusPoints(areas: [], frame: frame, orientation: orientation) }
        // Live View fills only the first entries (one 576 x 768 area on the 5D Mark III, no bits set; one 552 x 450 area
        // in Flexizone Single on the 6D Mark II, its bit set). Fewer valid points alone is not enough: the 5D Mark IV's
        // viewfinder writes 63 entries with 61 valid, and its bits say which point focused.
        if valid < count, Self.canonLiveViewModes.contains(mode) || (0..<count).allSatisfy({ !bit(0, $0) && !bit(1, $0) }) {
            let areas = (0..<valid).compactMap { rect($0).map { Area(rect: $0, mark: .liveView) } }
            return FocusPoints(areas: areas, frame: frame, orientation: orientation)
        }
        let areas: [Area] = (0..<count).compactMap { index in
            let mark: Mark? = bit(0, index) ? .inFocus : bit(1, index) ? .selected : nil
            return mark.flatMap { mark in rect(index).map { Area(rect: $0, mark: mark) } }
        }
        return FocusPoints(areas: areas, frame: frame, orientation: orientation)
    }

    // MARK: Fujifilm

    /// One AF frame is about the spacing of the X-T2's focus grid (134 px of the 1920 px embedded JPEG).
    static let fujiBoxFraction: CGFloat = 134 / 1920

    static func fuji(_ exif: FujiFilmSimulation.Exif) -> FocusPoints? {
        guard let width = exif.width, let height = exif.height, width > 0, height > 0 else { return nil }
        let orientation = exif.orientation.flatMap { EditGeometry.Orientation(exif: Int($0)) } ?? .normal
        return fuji(focusPixel: exif.note[0x1023], focusMode: exif.note[0x1021]?.first, focusWarning: exif.note[0x1301]?.first,
                    frame: CGSize(width: CGFloat(width), height: CGFloat(height)), orientation: orientation)
    }

    /// FocusMode 1 is manual; FocusWarning 1 is "Out of focus", drawn as selected rather than in focus.
    public static func fuji(focusPixel: [UInt16]?, focusMode: UInt16?, focusWarning: UInt16?, frame: CGSize,
                            orientation: EditGeometry.Orientation = .normal) -> FocusPoints? {
        guard frame.width > 0, frame.height > 0 else { return nil }
        guard focusMode != 1, let pixel = focusPixel, pixel.count == 2 else {
            return FocusPoints(areas: [], frame: frame, orientation: orientation)
        }
        let side = frame.width * fujiBoxFraction
        let rect = CGRect(x: (CGFloat(pixel[0]) - side / 2) / frame.width, y: (CGFloat(pixel[1]) - side / 2) / frame.height,
                          width: side / frame.width, height: side / frame.height)
        return FocusPoints(areas: [Area(rect: rect, mark: focusWarning == 1 ? .selected : .inFocus)], frame: frame, orientation: orientation)
    }

    // MARK: On screen

    /// An area's four corners (clockwise from its stored top left) on a picture drawn at `size`: turned upright by the
    /// camera's orientation, then through the edit's orientation, straighten, crop and flips when `document` (the photo's
    /// LightCraft settings) is given. With no document the picture is the camera-upright photo, uncropped.
    public func corners(of area: Area, document: String?, in size: CGSize) -> [CGPoint] {
        let stored = [CGPoint(x: area.rect.minX, y: area.rect.minY), CGPoint(x: area.rect.maxX, y: area.rect.minY),
                      CGPoint(x: area.rect.maxX, y: area.rect.maxY), CGPoint(x: area.rect.minX, y: area.rect.maxY)]
        let source = stored.map { orientation.map(CGPoint(x: $0.x * frame.width, y: $0.y * frame.height), in: frame) }
        let geometry = document.flatMap { EditGeometry(settings: $0, source: upright) } ?? EditGeometry(source: upright)
        return source.map { geometry.output(fromSource: $0, size: size) }
    }
}

public extension EditGeometry.Orientation {
    /// EXIF's Orientation tag (1 to 8); nil for anything else.
    init?(exif value: Int) {
        let all: [EditGeometry.Orientation] = [.normal, .flipH, .rotate180, .flipV, .transpose, .rotate90, .transverse, .rotate270]
        guard (1...8).contains(value) else { return nil }
        self = all[value - 1]
    }
}
