//
//  NeuralPatchStoreTests.swift
//  LightTableTests
//
//  Neural slice 3b: the pipeline's coverage layer, the PNG patch store beside the sidecar, and orphan detection.
//  Fake fillers only, temporary folders only; nothing is deleted.
//

import LightTableKit
import XCTest

/// Paints a fixed colour inside the mask and returns the crop's own bytes outside it, so the seam fix finds no edge
/// step and a flat source has no grain to add: the blended layer is exactly this colour.
final class PaintFiller: InpaintFiller, @unchecked Sendable {
    let id = "paint"
    let version = "1"
    let maxCropEdge = NeuralBrushTuning.maxCropEdge
    let colour: [UInt8] = [200, 30, 90]

    func fill(_ crop: PixelCrop, mask: MaskCrop) async throws -> PixelCrop {
        var out = crop
        for (i, inside) in mask.inside.enumerated() where inside {
            for c in 0..<3 { out.rgb[i * 3 + c] = colour[c] }
        }
        return out
    }
}

// MARK: - Coverage

final class NeuralPatchCoverageTests: XCTestCase {
    let grey = PixelCrop(width: 600, height: 400, red: 100, green: 100, blue: 100)
    let dab = BrushStroke(points: [CGPoint(x: 300, y: 200)], width: 60)

    private func alpha(_ patch: NeuralPatch, _ x: Int, _ y: Int) -> UInt8 { patch.rgba[(y * patch.width + x) * 4 + 3] }

    /// `source` laid under `patch` with the patch's own alpha, compared with the blended pixels `fillStroke` gives:
    /// within `tolerance` wherever the layer's colour fits in a byte. The seam fix can push the fill below 0 or above
    /// 255 (a dark stripe next to a bright surround); compose blends that unclamped value and clamps only the result,
    /// but an 8-bit layer must hold it as 0 or 255, so under partial alpha the rebuilt pixel falls short of the blend,
    /// towards the source. There it must lie between the two.
    private func assertLayerRebuildsTheBlend(_ patch: NeuralPatch, source: PixelCrop, blended: PixelCrop, tolerance: Int,
                                             file: StaticString = #filePath, line: UInt = #line) {
        var worst = 0, exact = 0
        for i in 0..<(patch.width * patch.height) {
            let alpha = patch.rgba[i * 4 + 3], a = Double(alpha) / 255
            for c in 0..<3 {
                let s = Double(source.rgb[i * 3 + c]), l = Double(patch.rgba[i * 4 + c]), b = Double(blended.rgb[i * 3 + c])
                let rebuilt = (s * (1 - a) + l * a).rounded()
                if alpha > 0, alpha < 255, l == 0 || l == 255 {
                    let slack = Double(tolerance)
                    XCTAssertTrue(rebuilt >= min(s, b) - slack && rebuilt <= max(s, b) + slack,
                                  "a clamped layer pixel overshoots the blend (\(i), \(c))", file: file, line: line)
                } else {
                    worst = max(worst, abs(Int(rebuilt - b)))
                    exact += 1
                }
            }
        }
        XCTAssertGreaterThan(exact, 0, file: file, line: line)
        XCTAssertLessThanOrEqual(worst, tolerance, "layer over the source differs from the blend", file: file, line: line)
    }

    func testAlphaIsFullAtTheCentreNoneOutsideAndFallsAcrossTheFeather() async throws {
        let result = try await NeuralBrushPipeline.fillStrokeWithCoverage(image: grey, stroke: dab, filler: PaintFiller())
        let patch = result.patch
        XCTAssertEqual(patch.width, Int(result.rect.width))
        XCTAssertEqual(patch.height, Int(result.rect.height))
        let cx = 300 - Int(result.rect.minX), cy = 200 - Int(result.rect.minY)
        XCTAssertEqual(alpha(patch, cx, cy), 255, "the stroke centre")
        XCTAssertEqual(alpha(patch, 0, 0), 0, "the corner of the rect, outside the round mask")
        XCTAssertEqual(alpha(patch, patch.width - 1, patch.height - 1), 0)
        let row = (cx..<patch.width).map { alpha(patch, $0, cy) }
        for i in 1..<row.count { XCTAssertLessThanOrEqual(row[i], row[i - 1], "monotonic from the centre outwards (\(i))") }
        XCTAssertTrue(row.contains { $0 > 0 && $0 < 255 }, "a smooth feather, not a hard edge")
    }

    func testRGBUnderTheMaskIsTheFillersOutput() async throws {
        let filler = PaintFiller()
        let patch = try await NeuralBrushPipeline.fillStrokeWithCoverage(image: grey, stroke: dab, filler: filler).patch
        var seen = 0
        for i in 0..<(patch.width * patch.height) where patch.rgba[i * 4 + 3] > 0 {
            XCTAssertEqual(Array(patch.rgba[i * 4..<i * 4 + 3]), filler.colour, "pixel \(i)")
            seen += 1
        }
        XCTAssertGreaterThan(seen, 0)
    }

    func testTheLayerRebuildsWhatFillStrokeBlendsAndTheOldResultIsUnchanged() async throws {
        let image = brushNoise(width: 600, height: 400, mean: 110, deviation: 6, seed: 4)
        let old = try await NeuralBrushPipeline.fillStroke(image: image, stroke: dab, filler: FakeFiller(mode: .stripes))
        let new = try await NeuralBrushPipeline.fillStrokeWithCoverage(image: image, stroke: dab, filler: FakeFiller(mode: .stripes))
        XCTAssertEqual(new.rect, old.rect)
        let rect = FillRect(x: Int(old.rect.minX), y: Int(old.rect.minY), width: Int(old.rect.width), height: Int(old.rect.height))
        let source = image.cropped(to: rect)
        for i in 0..<(new.patch.width * new.patch.height) where new.patch.rgba[i * 4 + 3] == 255 {
            XCTAssertEqual(Array(new.patch.rgba[i * 4..<i * 4 + 3]), Array(old.patch.rgb[i * 3..<i * 3 + 3]), "fully covered pixel \(i)")
        }
        assertLayerRebuildsTheBlend(new.patch, source: source, blended: old.patch, tolerance: 1)
    }

    func testOverlappingTilesStackIntoOneLayer() async throws {
        // Small on purpose (crops 400 x 160 under a 400 cap): several overlapping tiles in a few seconds.
        let grey = PixelCrop(width: 600, height: 160, red: 100, green: 100, blue: 100)
        let stroke = BrushStroke(points: [CGPoint(x: 20, y: 80), CGPoint(x: 580, y: 80)], width: 10)
        XCTAssertGreaterThanOrEqual(try NeuralBrushPlanner.plan(stroke, imageWidth: 600, imageHeight: 160, cap: 400).tiles.count, 3)
        let old = try await NeuralBrushPipeline.fillStroke(image: grey, stroke: stroke, filler: FakeFiller(mode: .stripes, maxCropEdge: 400))
        let new = try await NeuralBrushPipeline.fillStrokeWithCoverage(image: grey, stroke: stroke, filler: FakeFiller(mode: .stripes, maxCropEdge: 400))
        XCTAssertEqual(new.rect, old.rect)
        let rect = FillRect(x: Int(old.rect.minX), y: Int(old.rect.minY), width: Int(old.rect.width), height: Int(old.rect.height))
        // Each tile's blend is rounded to bytes before the next tile sees it, hence a little more room than one tile.
        assertLayerRebuildsTheBlend(new.patch, source: grey.cropped(to: rect), blended: old.patch, tolerance: 2)
    }
}

// MARK: - Store

final class NeuralPatchStoreTests: XCTestCase {
    private let fm = FileManager.default
    private var folder: URL!
    private var sidecar: URL { folder.appending(path: "IMG_0001.xmp") }
    private var patches: URL { NeuralPatchStore.folder(for: sidecar) }

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTableNeural3bTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func newID() -> String { UUID().uuidString.lowercased() }

    /// Every channel varies, alpha runs through 0, 1, partial and 255, with colour under the transparent pixels.
    private func gradient(width: Int = 17, height: Int = 9) -> NeuralPatch {
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                rgba[i] = UInt8((x * 15) % 256)
                rgba[i + 1] = UInt8((y * 28) % 256)
                rgba[i + 2] = UInt8(((x + y) * 7 + 3) % 256)
                rgba[i + 3] = UInt8((x * 16 + y * 3) % 256)
            }
        }
        rgba[3] = 0
        rgba[7] = 1
        rgba[11] = 255
        return NeuralPatch(width: width, height: height, rgba: rgba)
    }

    func testTheFolderIsHiddenBesideTheSidecarNamedAfterItsStem() {
        XCTAssertEqual(patches.lastPathComponent, ".IMG_0001.lt-patches")
        XCTAssertEqual(patches.deletingLastPathComponent().standardizedFileURL, folder.standardizedFileURL)
    }

    func testPNGRoundTripKeepsEveryByteIncludingColourUnderTransparency() throws {
        let patch = gradient()
        let data = try XCTUnwrap(NeuralPatchStore.encodePNG(patch))
        XCTAssertEqual(Array(data.prefix(4)), [0x89, 0x50, 0x4E, 0x47], "a PNG")
        XCTAssertEqual(NeuralPatchStore.decodePNG(data), patch)
        var opaque = patch
        for i in stride(from: 3, to: opaque.rgba.count, by: 4) { opaque.rgba[i] = 255 }
        XCTAssertEqual(NeuralPatchStore.decodePNG(try XCTUnwrap(NeuralPatchStore.encodePNG(opaque))), opaque, "fully opaque")
    }

    func testWriteCreatesTheFolderOnlyOnTheFirstPatchAndReadGivesItBack() throws {
        XCTAssertFalse(fm.fileExists(atPath: patches.path), "nothing before the first patch")
        XCTAssertEqual(NeuralPatchStore.files(sidecar: sidecar), [])
        let id = newID()
        try NeuralPatchStore.write(gradient(), id: id, sidecar: sidecar)
        XCTAssertTrue(fm.fileExists(atPath: patches.appending(path: "\(id).png").path))
        XCTAssertEqual(NeuralPatchStore.read(id: id, sidecar: sidecar), gradient())
        let second = newID()
        try NeuralPatchStore.write(gradient(width: 3, height: 2), id: second, sidecar: sidecar)
        XCTAssertEqual(NeuralPatchStore.files(sidecar: sidecar), [id, second].sorted())
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: patches.path).count, 2, "no temporary left after a finished write")
    }

    func testAnIDIsNeverWrittenTwice() throws {
        let id = newID()
        try NeuralPatchStore.write(gradient(), id: id, sidecar: sidecar)
        let before = try Data(contentsOf: patches.appending(path: "\(id).png"))
        XCTAssertThrowsError(try NeuralPatchStore.write(gradient(width: 2, height: 2), id: id, sidecar: sidecar)) {
            XCTAssertEqual($0 as? NeuralPatchStore.StoreError, .alreadyExists(id))
        }
        XCTAssertEqual(try Data(contentsOf: patches.appending(path: "\(id).png")), before, "left untouched")
    }

    func testOnlyLowercaseUUIDsAreAccepted() {
        for bad in ["../escape", "ABCDEF00-0000-0000-0000-000000000000", ""] {
            XCTAssertThrowsError(try NeuralPatchStore.write(gradient(), id: bad, sidecar: sidecar), bad)
        }
        XCTAssertFalse(fm.fileExists(atPath: patches.path))
    }

    func testMissingOrHalfWrittenFilesReadAsNilAndTemporariesAreNotListed() throws {
        XCTAssertNil(NeuralPatchStore.read(id: newID(), sidecar: sidecar), "no folder")
        let whole = newID(), half = newID()
        try NeuralPatchStore.write(gradient(), id: whole, sidecar: sidecar)
        let data = try XCTUnwrap(NeuralPatchStore.encodePNG(gradient()))
        try data.prefix(data.count / 2).write(to: patches.appending(path: "\(half).png"))
        XCTAssertNil(NeuralPatchStore.read(id: half, sidecar: sidecar), "a damaged file is nil, never a throw")
        let interrupted = newID()
        try data.prefix(10).write(to: patches.appending(path: ".\(interrupted)\(NeuralPatchStore.writingMarker)0123abcd"))
        XCTAssertFalse(NeuralPatchStore.files(sidecar: sidecar).contains(interrupted))
        XCTAssertNil(NeuralPatchStore.read(id: interrupted, sidecar: sidecar))
        XCTAssertEqual(NeuralPatchStore.files(sidecar: sidecar), [whole, half].sorted())
    }

    // MARK: Orphans

    private func stroke(_ id: String) -> NeuralStroke {
        NeuralStroke(id: id, points: [[0.1, 0.2]], size: 40, feather: 0.5, model: .init(id: "lama", version: "1", adapter: "coreml"),
                     basis: .init(w: 600, h: 400), rect: [10, 20, 100, 80], settingsHash: "abc", created: "2026-11-28T10:00:00Z")
    }

    func testOrphansAreFilesNeitherSavedNorNamedByAnOpenSession() throws {
        let saved = newID(), redoOnly = newID(), undone = newID(), interrupted = newID()
        for id in [saved, redoOnly, undone] { try NeuralPatchStore.write(gradient(width: 2, height: 2), id: id, sidecar: sidecar) }
        try Data([0x89]).write(to: patches.appending(path: ".\(interrupted)\(NeuralPatchStore.writingMarker)89abcdef"))
        let orphans = NeuralPatchStore.orphans(sidecar: sidecar, saved: [stroke(saved)], inSessions: [redoOnly])
        XCTAssertEqual(orphans, [undone], "the redo snapshot keeps its file; the interrupted temporary is not counted")
        XCTAssertEqual(NeuralPatchStore.files(sidecar: sidecar).count, 3, "read-only: nothing removed")
    }

    func testAMissingOrEmptyFolderHasNoOrphans() throws {
        XCTAssertEqual(NeuralPatchStore.orphans(sidecar: sidecar, saved: [], inSessions: []), [])
        try fm.createDirectory(at: patches, withIntermediateDirectories: true)
        XCTAssertEqual(NeuralPatchStore.orphans(sidecar: sidecar, saved: [stroke(newID())], inSessions: [newID()]), [])
    }
}
