//
//  FocusPointsTests.swift
//  LightTableKitTests
//
//  FP1: the Canon AFInfo2 and Fujifilm FocusPixel readers on small bytes built here (no photo
//  of the user's is committed), with the values of two of his 5D Mark III frames, checked by hand and by eye.
//

import CoreGraphics
import XCTest
@testable import LightTableKit

final class FocusPointsTests: XCTestCase {
    // A 5D Mark III's 61 points, as its AFInfo2 lists them (5DM04713.CR2 and 5DM04108.CR2 alike).
    private static let xs: [Int16] = [288, 0, -288, 1520, 1232, 944, 639, 288, 0, -1520, -1232, -944, -639, -288, 1520, 1232, 944, 639,
                                      288, 0, -1520, -1232, -944, -639, -288, 1520, 1232, 944, 639, 288, 0, -1520, -1232, -944, -639, -288,
                                      1520, 1232, 944, 639, 288, 0, -1520, -1232, -944, -639, -288, 1520, 1232, 944, 639, 288, 0, -1520,
                                      -1232, -944, -639, -288, 288, 0, -288]
    private static let ys: [Int16] = [-648, -648, -648] + Array(repeating: -433, count: 11) + Array(repeating: -215, count: 11)
        + Array(repeating: 0, count: 11) + Array(repeating: 215, count: 11) + Array(repeating: 433, count: 11) + [648, 648, 648]

    private static func mask(_ points: [Int]) -> [UInt16] {
        var words = [UInt16](repeating: 0, count: 4)
        for point in points { words[point / 16] |= 1 << (point % 16) }
        return words
    }

    /// AFInfo2 as the camera writes it (265 words: the record, then five words this reader leaves alone).
    private static func afInfo2(mode: UInt16 = 10, valid: UInt16 = 61, widths: [Int16] = Array(repeating: 190, count: 61),
                                heights: [Int16] = Array(repeating: 188, count: 61), xs: [Int16] = xs, ys: [Int16] = ys,
                                inFocus: [Int], selected: [Int]) -> [UInt16] {
        let signed = (widths + heights + xs + ys).map { UInt16(bitPattern: $0) }
        return [530, mode, 61, valid, 5760, 3840, 5760, 3840] + signed + mask(inFocus) + mask(selected) + [0, 0, 0, 0, 0]
    }

    /// 5DM04713.CR2: AF Point Expansion (8 point), 34 in focus, the block around 35 selected, held level.
    private static let neon = afInfo2(inFocus: [34], selected: [19, 23, 24, 30, 34, 35, 41, 45, 46])

    private func pixels(_ area: FocusPoints.Area, _ frame: CGSize) -> CGRect {
        CGRect(x: area.rect.minX * frame.width, y: area.rect.minY * frame.height, width: area.rect.width * frame.width,
               height: area.rect.height * frame.height)
    }

    private func centre(_ corners: [CGPoint]) -> CGPoint {
        CGPoint(x: corners.map(\.x).reduce(0, +) / 4, y: corners.map(\.y).reduce(0, +) / 4)
    }

    // MARK: Canon

    func testTheInFocusPointIsWhereTheSharpSubjectWas() throws {
        let points = try XCTUnwrap(FocusPoints.canon(afInfo2: Self.neon))
        XCTAssertEqual(points.frame, CGSize(width: 5760, height: 3840))
        XCTAssertEqual(points.areas.filter { $0.mark == .inFocus }.count, 1)
        XCTAssertEqual(points.areas.filter { $0.mark == .selected }.count, 8, "34 is selected too, but drawn once, as in focus")
        let focused = try XCTUnwrap(points.areas.first { $0.mark == .inFocus })
        // Point 34 is (-639, 0) from the centre: left of it (checked on the photo: the sharp shoulder, not the soft beard).
        let box = pixels(focused, points.frame)
        XCTAssertEqual(box.minX, 2146, accuracy: 1e-6)
        XCTAssertEqual(box.maxX, 2336, accuracy: 1e-6)
        XCTAssertEqual(box.minY, 1826, accuracy: 1e-6)
        XCTAssertEqual(box.maxY, 2014, accuracy: 1e-6)
        XCTAssertFalse(points.isLiveView)
    }

    func testTheBitmasksAreZeroBasedSixteenPointsAWord() throws {
        let points = try XCTUnwrap(FocusPoints.canon(afInfo2: Self.afInfo2(inFocus: [0, 15, 16, 30, 60], selected: [1, 59])))
        let frame = points.frame
        func index(of area: FocusPoints.Area) -> Int? {
            let box = pixels(area, frame)
            return (0..<61).first { abs(box.midX - (2880 + CGFloat(Self.xs[$0]))) < 1e-6 && abs(box.midY - (1920 - CGFloat(Self.ys[$0]))) < 1e-6 }
        }
        XCTAssertEqual(points.areas.filter { $0.mark == .inFocus }.compactMap(index), [0, 15, 16, 30, 60])
        XCTAssertEqual(points.areas.filter { $0.mark == .selected }.compactMap(index), [1, 59])
    }

    func testPositiveYIsUpAndTheCameraTurnIsApplied() throws {
        // 5DM04108.CR2 (Rotate 90 CW): point 18 at (288, -215) is (3168, 2135) stored, (1705, 3168) upright.
        let points = try XCTUnwrap(FocusPoints.canon(afInfo2: Self.afInfo2(inFocus: [], selected: [18]), orientation: .rotate90))
        let area = try XCTUnwrap(points.areas.first)
        XCTAssertEqual(area.mark, .selected)
        XCTAssertEqual(pixels(area, points.frame).midX, 3168, accuracy: 1e-6)
        XCTAssertEqual(pixels(area, points.frame).midY, 2135, accuracy: 1e-6)
        XCTAssertEqual(points.upright, CGSize(width: 3840, height: 5760))
        let upright = centre(points.corners(of: area, document: nil, in: points.upright))
        XCTAssertEqual(upright.x, 1705, accuracy: 1e-6)
        XCTAssertEqual(upright.y, 3168, accuracy: 1e-6)
        // Drawn smaller, it scales; the box turns with the photo (taller than wide, as 190 x 188 turned).
        let half = points.corners(of: area, document: nil, in: CGSize(width: 1920, height: 2880))
        XCTAssertEqual(centre(half).x, 852.5, accuracy: 1e-6)
        XCTAssertEqual(abs(half[2].x - half[0].x), 94, accuracy: 1e-6)
        XCTAssertEqual(abs(half[2].y - half[0].y), 95, accuracy: 1e-6)
    }

    func testTheEditsCropAndOrientationMoveTheBoxes() throws {
        let points = try XCTUnwrap(FocusPoints.canon(afInfo2: Self.neon))
        let focused = try XCTUnwrap(points.areas.first { $0.mark == .inFocus })
        // The middle half kept: x 1440...4320 of 5760, drawn at 1440 x 1920. Point 34's centre (2241, 1920) is at
        // (2241 - 1440) / 2 = 400.5 across and halfway down.
        let crop = #"{"crop":{"geometry":{"rect":{"x0":0.25,"y0":0,"x1":0.75,"y1":1}}}}"#
        let cropped = centre(points.corners(of: focused, document: crop, in: CGSize(width: 1440, height: 1920)))
        XCTAssertEqual(cropped.x, 400.5, accuracy: 1e-6)
        XCTAssertEqual(cropped.y, 960, accuracy: 1e-6)
        // A quarter turn by the user on top of the camera's: (x, y) of 5760 x 3840 goes to (3840 - y, x).
        let turned = centre(points.corners(of: focused, document: #"{"orientation":"Rotate90"}"#, in: CGSize(width: 3840, height: 5760)))
        XCTAssertEqual(turned.x, 1920, accuracy: 1e-6)
        XCTAssertEqual(turned.y, 2241, accuracy: 1e-6)
        // Settings that can't be read leave the photo as the camera framed it.
        XCTAssertEqual(centre(points.corners(of: focused, document: "not json", in: points.upright)).x, 2241, accuracy: 1e-6)
    }

    func testLiveViewIsOneCentreAreaMarkedAsSuch() throws {
        var widths = [Int16](repeating: 0, count: 61), heights = widths
        (widths[0], heights[0]) = (576, 768)
        let words = Self.afInfo2(mode: 2, valid: 1, widths: widths, heights: heights, xs: Array(repeating: 0, count: 61),
                                 ys: Array(repeating: 0, count: 61), inFocus: [], selected: [])
        let points = try XCTUnwrap(FocusPoints.canon(afInfo2: words))
        XCTAssertTrue(points.isLiveView)
        XCTAssertEqual(points.areas.count, 1)
        XCTAssertEqual(pixels(points.areas[0], points.frame), CGRect(x: 2592, y: 1536, width: 576, height: 768))
    }

    // CAM-AF1: AFInfo2 from two public-domain raw.pixls.us samples, copied from ExifTool's reading of them.
    private static let mark4Xs: [Int16] = [-336, -746, -1101, -1437, -1772, 336, 0, -336, -1437, -1772, 1772, 1437, 1101, 746, 336, 0,
                                           1437, 1101, 746, 336, 0, -336, -746, -1101, 336, 0, -336, -746, -1101, -1437, -1772, 1772,
                                           -746, -1101, -1437, -1772, 1772, 1437, 1101, 746, -1772, 1772, 1437, 1101, 746, 336, 0, -336,
                                           1101, 746, 336, 0, -336, -746, -1101, -1437, 336, 0, -336, 1772, 1437, 0, 0]
    private static let mark4Ys: [Int16] = [547, 625, 625, 625, 625, 821, 821, 821, 308, 308, 625, 625, 625, 625, 547, 547, 308, 308, 308,
                                           274, 274, 274, 308, 308, 0, 0, 0, 0, 0, 0, 0, 308, -308, -308, -308, -308, 0, 0, 0, 0, -625,
                                           -308, -308, -308, -308, -274, -274, -274, -625, -625, -547, -547, -547, -625, -625, -625, -821,
                                           -821, -821, -625, -625, 0, 0]

    /// A 63-entry record (the 5D Mark IV's and 6D Mark II's size), two mask words of four each.
    private static func afInfo2Of63(mode: UInt16, valid: UInt16, frame: (UInt16, UInt16), widths: [Int16], heights: [Int16],
                                    xs: [Int16], ys: [Int16], inFocus: [Int], selected: [Int]) -> [UInt16] {
        let signed = (widths + heights + xs + ys).map { UInt16(bitPattern: $0) }
        return [546, mode, 63, valid, frame.0, frame.1, frame.0, frame.1] + signed + mask(inFocus) + mask(selected)
    }

    func testA5DMarkIVViewfinderShotIsItsOnePointNotLiveView() throws {
        // B13A0734.CR2: Single-point AF, 63 entries, 61 valid (the last two zero), point 25 (the centre) in focus.
        let sizes = Array(repeating: Int16(218), count: 61) + [0, 0]
        let words = Self.afInfo2Of63(mode: 2, valid: 61, frame: (6720, 4480), widths: sizes, heights: sizes, xs: Self.mark4Xs,
                                     ys: Self.mark4Ys, inFocus: [25], selected: [25])
        let points = try XCTUnwrap(FocusPoints.canon(afInfo2: words))
        XCTAssertFalse(points.isLiveView)
        XCTAssertEqual(points.areas.map(\.mark), [.inFocus])
        let box = pixels(points.areas[0], points.frame)
        XCTAssertEqual(box.midX, 3360, accuracy: 1e-6)
        XCTAssertEqual(box.midY, 2240, accuracy: 1e-6)
        XCTAssertEqual(box.width, 218, accuracy: 1e-6)
    }

    func testA6DMarkIILiveViewShotStaysLiveViewThoughItsBitIsSet() throws {
        // 6DII-RAW.CR2: Flexizone Single, one 552 x 450 area 832 above the centre, point 0 in focus and selected.
        let zero = [Int16](repeating: 0, count: 62)
        let words = Self.afInfo2Of63(mode: 13, valid: 1, frame: (6240, 4160), widths: [552] + zero, heights: [450] + zero,
                                     xs: [0] + zero, ys: [832] + zero, inFocus: [0], selected: [0])
        let points = try XCTUnwrap(FocusPoints.canon(afInfo2: words))
        XCTAssertTrue(points.isLiveView)
        XCTAssertEqual(points.areas.count, 1)
        XCTAssertEqual(pixels(points.areas[0], points.frame), CGRect(x: 2844, y: 1023, width: 552, height: 450))
    }

    func testTheRealCanonSamplesWhenPresent() throws {
        let folder = (ProcessInfo.processInfo.environment["LT_SAMPLES"] ?? NSHomeDirectory() + "/LightTable-samples") + "/lt-camcheck/samples/"
        try XCTSkipUnless(FileManager.default.fileExists(atPath: folder + "B13A0734.CR2"), "no samples at \(folder)")
        for name in ["B13A0734.CR2", "B13A0729.CR2"] {
            let points = try XCTUnwrap(FocusPoints.read(URL(fileURLWithPath: folder + name)), name)
            XCTAssertFalse(points.isLiveView, name)
            XCTAssertEqual(points.areas.map(\.mark), [.inFocus], name)
            XCTAssertEqual(pixels(points.areas[0], points.frame).midX, 3360, accuracy: 1e-6, name)
        }
        let sixD = try XCTUnwrap(FocusPoints.read(URL(fileURLWithPath: folder + "6DII-RAW.CR2")))
        XCTAssertTrue(sixD.isLiveView)
        XCTAssertEqual(sixD.areas.count, 1)
    }

    func testManualFocusHasNoAreas() throws {
        XCTAssertEqual(try XCTUnwrap(FocusPoints.canon(afInfo2: Self.afInfo2(mode: 0, inFocus: [30], selected: [30]))).areas, [])
        XCTAssertEqual(try XCTUnwrap(FocusPoints.canon(afInfo2: Self.afInfo2(inFocus: [], selected: []))).areas, [])
    }

    func testARecordThatDoesNotAddUpIsNil() {
        XCTAssertNil(FocusPoints.canon(afInfo2: []))
        XCTAssertNil(FocusPoints.canon(afInfo2: Array(Self.neon.prefix(200))), "cut short")
        var noSize = Self.neon
        noSize[6] = 0
        XCTAssertNil(FocusPoints.canon(afInfo2: noSize))
        var tooMany = Self.neon
        tooMany[3] = 62
        XCTAssertNil(FocusPoints.canon(afInfo2: tooMany))
    }

    // MARK: Canon, through a CR2's TIFF structure

    /// A little-endian TIFF: IFD0 (orientation, Exif pointer), the Exif IFD (MakerNote), the Canon maker-note IFD (0x0026).
    private static func cr2(orientation: UInt16, words: [UInt16], noteTag: UInt16 = 0x0026) -> [UInt8] {
        var bytes: [UInt8] = []
        func u16(_ v: UInt16) { bytes += [UInt8(v & 0xFF), UInt8(v >> 8)] }
        func u32(_ v: UInt32) { u16(UInt16(v & 0xFFFF)); u16(UInt16(v >> 16)) }
        func entry(_ tag: UInt16, _ type: UInt16, _ count: UInt32, _ value: UInt32) { u16(tag); u16(type); u32(count); u32(value) }
        bytes += [0x49, 0x49, 0x2A, 0x00]
        u32(8)
        u16(2); entry(0x0112, 3, 1, UInt32(orientation)); entry(0x8769, 4, 1, 38); u32(0)
        u16(1); entry(0x927C, 7, 18 + UInt32(words.count * 2), 56); u32(0)
        u16(1); entry(noteTag, 3, UInt32(words.count), 74); u32(0)
        words.forEach(u16)
        return bytes
    }

    func testACR2IsReadThroughItsMakerNote() throws {
        let points = try XCTUnwrap(FocusPoints.canon(cr2: Self.cr2(orientation: 6, words: Self.neon)))
        XCTAssertEqual(points.orientation, .rotate90)
        XCTAssertEqual(points, FocusPoints.canon(afInfo2: Self.neon, orientation: .rotate90))
        XCTAssertNil(FocusPoints.canon(cr2: Self.cr2(orientation: 1, words: Self.neon, noteTag: 0x0025)), "no AFInfo2")
        XCTAssertNil(FocusPoints.canon(cr2: Array(Self.cr2(orientation: 1, words: Self.neon).prefix(300))), "cut short")
        XCTAssertNil(FocusPoints.canon(cr2: Array("not a tiff at all".utf8)))
    }

    func testOnlyCR2AndRAFAreRead() throws {
        let folder = FileManager.default.testTemporaryDirectory.appending(path: "lt-fp1-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let bytes = Data(Self.cr2(orientation: 1, words: Self.neon))
        try bytes.write(to: folder.appending(path: "a.CR2"))
        try bytes.write(to: folder.appending(path: "a.tif"))
        XCTAssertEqual(FocusPoints.read(folder.appending(path: "a.CR2"))?.areas.count, 9)
        XCTAssertNil(FocusPoints.read(folder.appending(path: "a.tif")))
        XCTAssertNil(FocusPoints.read(folder.appending(path: "missing.cr2")))
    }

    // MARK: Fujifilm

    func testAFujiFocusPixelIsFromTheTopLeftOfTheEmbeddedJPEG() throws {
        // DSCF0112.RAF (Rotate 90 CW): FocusPixel 425 775 sits on the face; 505 (counted from the bottom) is bare wall.
        let frame = CGSize(width: 1920, height: 1280)
        let points = try XCTUnwrap(FocusPoints.fuji(focusPixel: [425, 775], focusMode: 0, focusWarning: 0, frame: frame, orientation: .rotate90))
        let area = try XCTUnwrap(points.areas.first)
        XCTAssertEqual(area.mark, .inFocus)
        XCTAssertEqual(pixels(area, frame).midX, 425, accuracy: 1e-6)
        XCTAssertEqual(pixels(area, frame).midY, 775, accuracy: 1e-6)
        XCTAssertEqual(pixels(area, frame).width, 134, accuracy: 1e-6)
        let upright = centre(points.corners(of: area, document: nil, in: points.upright))
        XCTAssertEqual(upright.x, 505, accuracy: 1e-6)
        XCTAssertEqual(upright.y, 425, accuracy: 1e-6)
    }

    func testFujiManualFocusAndAWarning() throws {
        let frame = CGSize(width: 1920, height: 1280)
        XCTAssertEqual(FocusPoints.fuji(focusPixel: [291, 641], focusMode: 1, focusWarning: 0, frame: frame)?.areas, [])
        XCTAssertEqual(FocusPoints.fuji(focusPixel: nil, focusMode: 0, focusWarning: 0, frame: frame)?.areas, [])
        XCTAssertEqual(FocusPoints.fuji(focusPixel: [961, 641], focusMode: 0, focusWarning: 1, frame: frame)?.areas.first?.mark, .selected)
        XCTAssertNil(FocusPoints.fuji(focusPixel: [1, 1], focusMode: 0, focusWarning: 0, frame: .zero))
    }

    /// A JPEG's APP1 Exif: IFD0 (orientation, Exif pointer), the Exif IFD (size, MakerNote), and a Fujifilm maker note.
    private static func fujiJPEG(orientation: UInt16, note: [(tag: UInt16, values: [UInt16])]) -> Data {
        var tiff: [UInt8] = []
        func u16(_ v: UInt16) { tiff += [UInt8(v & 0xFF), UInt8(v >> 8)] }
        func u32(_ v: UInt32) { u16(UInt16(v & 0xFFFF)); u16(UInt16(v >> 16)) }
        func entry(_ tag: UInt16, _ type: UInt16, _ count: UInt32, _ value: UInt32) { u16(tag); u16(type); u32(count); u32(value) }
        tiff += [0x49, 0x49, 0x2A, 0x00]
        u32(8)
        u16(2); entry(0x0112, 3, 1, UInt32(orientation)); entry(0x8769, 4, 1, 38); u32(0)
        u16(3); entry(0xA002, 3, 1, 1920); entry(0xA003, 4, 1, 1280); entry(0x927C, 7, 64, 80); u32(0)
        tiff += Array("FUJIFILM".utf8)
        u32(12)
        u16(UInt16(note.count))
        for item in note {
            let value = UInt32(item.values[0]) | (item.values.count > 1 ? UInt32(item.values[1]) << 16 : 0)
            entry(item.tag, 3, UInt32(item.values.count), value)
        }
        u32(0)
        let segment = Array("Exif\0\0".utf8) + tiff
        let length = UInt16(segment.count + 2)
        return Data([0xFF, 0xD8, 0xFF, 0xE1, UInt8(length >> 8), UInt8(length & 0xFF)] + segment + [0xFF, 0xD9])
    }

    func testTheFujiMakerNoteGivesFocusPixelAndStillTheFilmSimulation() throws {
        let jpeg = Self.fujiJPEG(orientation: 6, note: [(0x1021, [0]), (0x1023, [425, 775]), (0x1301, [0]), (0x1401, [0x500])])
        let exif = try XCTUnwrap(FujiFilmSimulation.exif(jpeg))
        XCTAssertEqual(exif.note[0x1023], [425, 775])
        XCTAssertEqual(exif.orientation, 6)
        XCTAssertEqual(exif.width, 1920)
        XCTAssertEqual(exif.height, 1280)
        let points = try XCTUnwrap(FocusPoints.fuji(exif))
        XCTAssertEqual(points.frame, CGSize(width: 1920, height: 1280))
        XCTAssertEqual(points.orientation, .rotate90)
        XCTAssertEqual(points.areas.map(\.mark), [.inFocus])
        XCTAssertEqual(FujiFilmSimulation.name(inJPEG: jpeg), "Pro Neg. Std")
    }

    func testExifOrientationNames() {
        XCTAssertEqual((1...8).compactMap(EditGeometry.Orientation.init(exif:)),
                       [.normal, .flipH, .rotate180, .flipV, .transpose, .rotate90, .transverse, .rotate270])
        XCTAssertNil(EditGeometry.Orientation(exif: 0))
        XCTAssertNil(EditGeometry.Orientation(exif: 9))
    }
}
