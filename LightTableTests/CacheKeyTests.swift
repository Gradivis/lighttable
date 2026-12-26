//
//  CacheKeyTests.swift
//  LightTableTests
//
//  Alpha 70: a preview's cache name comes from PreviewKey (the original's stamp, its sidecar's stamp and the engine
//  version), so an edit or a new engine makes a new preview; a preview under the old name (original's stamp only) is
//  still found, and the manifest stays version 1. Fake files in a unique temporary folder; nothing is deleted.
//

import XCTest

final class CacheKeyTests: XCTestCase {
    private var folder: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTableCacheKeyTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func file(_ name: String, _ text: String) throws -> URL {
        let url = folder.appending(path: name)
        try Data(text.utf8).write(to: url)
        return url
    }

    func testTheKeyChangesWithTheSidecarsStampAndTheEngineVersion() throws {
        let raw = try file("IMG_0001.CR3", "raw")
        let xmp = try file("IMG_0001.xmp", "<x/>")
        let original = try XCTUnwrap(Cleanup.stamp(raw))
        let sidecar = try XCTUnwrap(Cleanup.stamp(xmp))
        let key = PreviewKey.digest(original: original, sidecar: sidecar)
        XCTAssertEqual(key.count, 12)
        XCTAssertEqual(PreviewKey.engineVersion, "0.23.0+4ddea79.lens1.tone1.gam1.base1.hl1.base2.det1.tone2.cp2")
        XCTAssertEqual(key, PreviewKey.digest(original: original, sidecar: sidecar, engine: "0.23.0+4ddea79.lens1.tone1.gam1.base1.hl1.base2.det1.tone2.cp2"))
        XCTAssertNotEqual(key, PreviewKey.digest(original: original, sidecar: sidecar, engine: "0.22.0+6b3b7ea.lens1.tone1.gam1.base1.hl1.base2.det1.tone2.cp2"), "upstream v0.23.0 (UP23), a new preview")
        XCTAssertNotEqual(key, PreviewKey.digest(original: original, sidecar: sidecar, engine: "0.22.0+6b3b7ea.lens1.tone1.gam1.base1.hl1.base2.det1.tone2"), "the second-generation camera look, process V1004 (CP2), a new preview")
        XCTAssertNotEqual(key, PreviewKey.digest(original: original, sidecar: sidecar, engine: "0.22.0+6b3b7ea.lens1.tone1.gam1.base1.hl1.base2.det1"), "Highlights that follow the scene's bright end, process V1003 (TONE2), a new preview")
        XCTAssertNotEqual(key, PreviewKey.digest(original: original, sidecar: sidecar, engine: "0.22.0+6b3b7ea.lens1.tone1.gam1.base1.hl1.base2"), "crisper raw sharpening, process V1001 (DET1), a new preview")
        XCTAssertNotEqual(key, PreviewKey.digest(original: original, sidecar: sidecar, engine: "0.22.0+6b3b7ea.lens1.tone1.gam1.base1.hl1"), "the base refit lens-on (BASE2), a new preview")
        XCTAssertNotEqual(key, PreviewKey.digest(original: original, sidecar: sidecar, engine: "0.22.0+6b3b7ea.lens1.tone1.gam1.base1"), "the highlight shoulder (HL1), a new preview")
        XCTAssertNotEqual(key, PreviewKey.digest(original: original, sidecar: sidecar, engine: "0.22.0+6b3b7ea.lens1.tone1.gam1"), "the Adobe-like base (BASE1), a new preview")
        XCTAssertNotEqual(key, PreviewKey.digest(original: original, sidecar: sidecar, engine: "0.22.0+6b3b7ea.lens1.tone1"), "LED reds keep their chroma (GAM1), a new preview")
        XCTAssertNotEqual(key, PreviewKey.digest(original: original, sidecar: sidecar, engine: "0.22.0+6b3b7ea.lens1"), "Highlights and Whites (TONE1), a new preview")
        XCTAssertNotEqual(key, PreviewKey.digest(original: original, sidecar: sidecar, engine: "0.22.0+6b3b7ea"), "lens corrections (LENS1), a new preview")
        XCTAssertNotEqual(key, PreviewKey.digest(original: original, sidecar: sidecar, engine: "0.22.0"), "a new engine, a new preview")
        XCTAssertNotEqual(key, PreviewKey.digest(original: original, sidecar: nil), "no sidecar is not the same as this one")
        var edited = sidecar
        edited.mtime += 0.000_001
        XCTAssertNotEqual(key, PreviewKey.digest(original: original, sidecar: edited), "nanosecond mtime: an edit a moment later still counts")
        edited = sidecar
        edited.size += 1
        XCTAssertNotEqual(key, PreviewKey.digest(original: original, sidecar: edited))
        XCTAssertEqual(PreviewKey.digest(original: raw, sidecar: xmp), key, "from the files, the same")
        XCTAssertNotEqual(PreviewKey.digest(original: raw, sidecar: xmp), PreviewCache.digest(try XCTUnwrap(PreviewCache.stamp(raw))), "not the old name")
    }

    func testAPreviewUnderTheOldNameIsStillFoundAndTheNewNameComesFirst() throws {
        let raw = try file("IMG_0002.CR3", "raw")
        let stamp = try XCTUnwrap(PreviewCache.stamp(raw))
        let digest = try XCTUnwrap(PreviewKey.digest(original: raw, sidecar: nil))
        let side = PreviewCache.sideFolder(.originals, in: folder)
        try fm.createDirectory(at: side, withIntermediateDirectories: true)
        XCTAssertNil(PreviewCache.existing(.originals, "IMG_0002.CR3", stamp: stamp, digest: digest, in: folder))
        let old = side.appending(path: PreviewCache.name("IMG_0002.CR3", stamp: stamp))
        try Data("old".utf8).write(to: old)
        XCTAssertEqual(PreviewCache.existing(.originals, "IMG_0002.CR3", stamp: stamp, digest: digest, in: folder), old, "the old name as fallback")
        let new = side.appending(path: PreviewCache.name("IMG_0002.CR3", digest: digest))
        XCTAssertNotEqual(new, old)
        try Data("new".utf8).write(to: new)
        XCTAssertEqual(PreviewCache.existing(.originals, "IMG_0002.CR3", stamp: stamp, digest: digest, in: folder), new)
    }

    /// P0-FIX: the grid's previews are plain ImageIO decodes, so an engine bump (BASE1 remade 593 of them at launch) never
    /// renames them: their name is frozen at alpha 174's, and every name they had before is still found as it is.
    func testAnEngineBumpKeepsThePlainDecodePreviewNames() throws {
        let raw = try file("IMG_0003.CR3", "raw")
        let stamp = try XCTUnwrap(Cleanup.stamp(raw))
        let fileStamp = try XCTUnwrap(PreviewCache.stamp(raw))
        let frozen = "0.22.0+6b3b7ea.lens1.tone1.gam1.base1"
        XCTAssertEqual(PreviewKey.plainDecodeEngine, frozen, "never moved with engineVersion")
        let name = PreviewKey.digest(original: stamp, sidecar: nil, engine: frozen)
        XCTAssertEqual(PreviewCache.digest(.originals, of: raw), name, "alpha 174's name, so its previews stay valid with no rebuild")
        XCTAssertEqual(PreviewCache.digest(.finals, of: raw), name)
        // A bump moves engineVersion on; an engine-drawn (developed) preview gets a new name, a plain decode keeps its own.
        let bumped = PreviewKey.engineVersion + ".next"
        XCTAssertNotEqual(PreviewKey.digest(original: stamp, sidecar: nil, engine: bumped), PreviewKey.digest(original: stamp, sidecar: nil))
        XCTAssertEqual(PreviewCache.digest(.originals, of: raw), name, "the plain decode's name does not follow the engine")
        let side = PreviewCache.sideFolder(.originals, in: folder)
        try fm.createDirectory(at: side, withIntermediateDirectories: true)
        for (i, engine) in PreviewKey.plainDecodeOlderEngines.enumerated() {
            let key = "IMG_\(i).CR3"
            let old = side.appending(path: PreviewCache.name(key, digest: PreviewKey.digest(original: stamp, sidecar: nil, engine: engine)))
            try Data("old".utf8).write(to: old)
            XCTAssertEqual(PreviewCache.existing(.originals, key, stamp: fileStamp, digest: name, older: PreviewCache.olderDigests(.originals, of: raw), in: folder),
                           old, "named under \(engine): found")
        }
    }

    func testTheManifestIsNotBumped() {
        XCTAssertEqual(PreviewManifest.version, 1)
    }
}
