//
//  EnginePruneTests.swift
//  LightTableTests
//
//  PERF-D: EmbeddedRenderEngine's `looks` and `applied` (both rebuilt on demand) are pruned to what an open photo
//  uses once they pass a cap; `originals` and `enginePaths` mirror engine photos that stay in the engine, so stay.
//

import XCTest

final class EnginePruneTests: XCTestCase {
    func testAMapUnderTheCapIsKeptWhole() {
        let map = [1: "a", 2: "b", 3: "c"]
        XCTAssertEqual(EmbeddedRenderEngine.pruned(map, keeping: [], cap: 3), map)
    }

    func testAMapOverTheCapKeepsOnlyWhatIsOpen() {
        let map = [1: "a", 2: "b", 3: "c", 4: "d"]
        XCTAssertEqual(EmbeddedRenderEngine.pruned(map, keeping: [2, 4, 9], cap: 3), [2: "b", 4: "d"])
    }

    func testClosingAPhotoPrunesTheTwoRebuildableMapsOnly() throws {
        let source = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "LightTable/Model/EmbeddedRenderEngine.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains("looks = Self.pruned(looks, keeping: Set(open.map(\\.original)), cap: Self.idleCap)"))
        XCTAssertTrue(source.contains("applied = Self.pruned(applied, keeping: Set(open.compactMap { originals[$0.original]?.id }), cap: Self.idleCap)"))
        XCTAssertFalse(source.contains("originals = Self.pruned"))
        XCTAssertFalse(source.contains("enginePaths = Self.pruned"))
    }
}
