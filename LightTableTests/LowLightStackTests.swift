//
//  LowLightStackTests.swift
//  LightTableTests
//
//  LL-a and LL-b: the stack's name, order and answers, and `lt_stack` across the C boundary on three public
//  raw.pixls.us samples from one camera (LT_STACK_SAMPLES, a folder; skipped when they are not there). Never the user's
//  photos.
//

import XCTest

final class LowLightStackTests: XCTestCase {
    private let names = ["canon-r6m2-img_0346-raw-normal-full.cr3", "canon-r6m2-img_0351-raw-dual-full.cr3",
                         "canon-r6m2-img_0361-craw-normal-full.cr3"]

    private func samples() throws -> [URL] {
        let folder = ProcessInfo.processInfo.environment["LT_STACK_SAMPLES"].map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: TestSamples.folder + "/lt-camcheck/samples")
        let files = names.map { folder.appending(path: $0) }
        guard files.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) else { throw XCTSkip("no stack samples") }
        return files
    }

    private func copies(_ files: [URL]) throws -> [URL] {
        let folder = FileManager.default.temporaryDirectory.appending(path: "stack-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try files.enumerated().map { index, file in
            let copy = folder.appending(path: "IMG_\(index + 1).\(file.pathExtension)")
            try FileManager.default.copyItem(at: file, to: copy)
            return copy
        }
    }

    func testTheStackIsNamedAfterTheFirstSourceBesideIt() {
        let sources = [URL(fileURLWithPath: "/shoot/Originals/IMG_10.CR2"), URL(fileURLWithPath: "/shoot/Originals/IMG_9.CR2")]
        let ordered = LowLightStack.ordered(sources)
        XCTAssertEqual(ordered.map(\.lastPathComponent), ["IMG_9.CR2", "IMG_10.CR2"])
        XCTAssertEqual(LowLightStack.target(for: ordered, mode: .lighten)?.path, "/shoot/Originals/IMG_9-Lighten.dng")
        XCTAssertEqual(LowLightStack.target(for: ordered, mode: .average)?.path, "/shoot/Originals/IMG_9-Average.dng")
        XCTAssertNil(LowLightStack.target(for: [], mode: .lighten))
    }

    func testTheEnginesAnswersAreRead() {
        XCTAssertEqual(LowLightStack.answer(#"{"ok":false,"kind":"cancelled","error":"x"}"#), .failure(.cancelled))
        XCTAssertEqual(LowLightStack.answer(#"{"ok":false,"kind":"refused","error":"B is a different size."}"#),
                       .failure(.refused("B is a different size.")))
        XCTAssertEqual(LowLightStack.answer(#"{"ok":true,"result":{"path":"/a/b.dng","width":4,"height":3,"frames":2,"ms":9}}"#),
                       .success(.init(file: URL(fileURLWithPath: "/a/b.dng"), width: 4, height: 3, frames: 2, milliseconds: 9)))
    }

    func testOnePhotoIsRefusedBeforeTheEngineIsAsked() {
        XCTAssertEqual(LowLightStack.run([URL(fileURLWithPath: "/a.CR2")], mode: .lighten), .failure(.refused(StackWords.needsTwo)))
    }

    func testThreeRawsStackAcrossTheBoundaryWithProgressAndNeverReplaceAFile() throws {
        let sources = try copies(samples())
        var seen: [Int] = []
        let made = try LowLightStack.run(sources, mode: .lighten) { done, total in
            XCTAssertEqual(total, 3)
            seen.append(done)
            return true
        }.get()
        XCTAssertEqual(seen, [1, 2, 3])
        XCTAssertEqual(made.file.lastPathComponent, "IMG_1-Lighten.dng")
        XCTAssertEqual(made.frames, 3)
        XCTAssertGreaterThan(made.width, 0)
        let first = try Data(contentsOf: made.file)

        let again = try LowLightStack.run(sources, mode: .lighten).get()
        XCTAssertEqual(again.file.lastPathComponent, "IMG_1-Lighten-2.dng")
        XCTAssertEqual(try Data(contentsOf: made.file), first)
        for source in sources { XCTAssertTrue(FileManager.default.fileExists(atPath: source.path)) }

        let cancelled = LowLightStack.run(sources, mode: .average) { done, _ in done < 1 }
        XCTAssertEqual(cancelled, .failure(.cancelled))
        XCTAssertFalse(FileManager.default.fileExists(atPath: sources[0].deletingLastPathComponent().appending(path: "IMG_1-Average.dng").path))
    }
    // MARK: LL-c

    @MainActor
    func testAStackGetsItsRecordAndAnOriginalsRowAndItsRecordGoesWithItToTheTrash() async throws {
        let shoot = FileManager.default.temporaryDirectory.appending(path: "stack-shoot-\(UUID().uuidString)")
        let originals = shoot.appending(path: "Originals/2026-12-11")
        try FileManager.default.createDirectory(at: originals, withIntermediateDirectories: true)
        let sources = ["IMG_2.CR2", "IMG_1.CR2"].map { originals.appending(path: $0) }
        for source in sources { try Data("raw".utf8).write(to: source) }
        let run = StackRun()
        let colourAsked = LockedBox<URL?>(nil)
        let made = await run.start(sources, mode: .lighten,
                                   index: .init(shootFolder: shoot, photoshoot: "shoot-1", workingCopy: shoot.appending(path: "Originals")),
                                   colour: { raw, target in colourAsked.set(raw); try Data("dng".utf8).write(to: target) },
                                   stacker: { files, mode, colour, progress in
                                       XCTAssertEqual(files.map(\.lastPathComponent), ["IMG_1.CR2", "IMG_2.CR2"])
                                       XCTAssertNotNil(colour)
                                       _ = progress(1, 2); _ = progress(2, 2)
                                       let out = LowLightStack.target(for: files, mode: mode)!
                                       try? Data("stack".utf8).write(to: out)
                                       return .success(.init(file: out, width: 1, height: 1, frames: 2, milliseconds: 1))
                                   },
                                   now: { Date(timeIntervalSince1970: 1_800_000_000) })
        XCTAssertEqual(made?.lastPathComponent, "IMG_1-Lighten.dng")
        XCTAssertEqual(colourAsked.get()?.lastPathComponent, "IMG_1.CR2", "the first source's colour")
        XCTAssertEqual(run.state?.finished, true)
        XCTAssertNil(run.state?.note)

        let record = try XCTUnwrap(JSONFile.read(originals.appending(path: "IMG_1-Lighten.stack.json")))
        XCTAssertEqual(record["mode"] as? String, "lighten")
        XCTAssertEqual(record["sources"] as? [String], ["IMG_1.CR2", "IMG_2.CR2"])
        XCTAssertEqual(record["frames"] as? Int, 2)
        XCTAssertNotNil(record["made"] as? String)

        let row = try XCTUnwrap(OriginalsIndex.read(in: shoot)["2026-12-11/IMG_1-Lighten.dng"])
        XCTAssertEqual(row.sha256, try Ingest.hash(made!))
        XCTAssertEqual(row.size, 5)

        let listing = try FileManager.default.contentsOfDirectory(atPath: originals.path)
        XCTAssertEqual(Companions.derivedNames(of: "IMG_1-Lighten.dng", in: listing), ["IMG_1-Lighten.stack.json"])
        XCTAssertEqual(Companions.derivedNames(of: "IMG_1.CR2", in: listing), [])
        XCTAssertFalse(FolderScan.photos(in: originals).map(\.name).contains("IMG_1-Lighten.stack.json"))
    }

    @MainActor
    func testAStackThatFailsSaysWhyAndWritesNothing() async throws {
        let run = StackRun()
        let made = await run.start([URL(fileURLWithPath: "/x/A.CR2"), URL(fileURLWithPath: "/x/B.CR2")], mode: .lighten, index: nil,
                                   colour: { _, target in try Data().write(to: target) },
                                   stacker: { _, _, _, _ in .failure(.refused("B.CR2 is a different size from the first photo, so they can't be stacked.")) })
        XCTAssertNil(made)
        XCTAssertEqual(run.state?.problem, "B.CR2 is a different size from the first photo, so they can't be stacked.")
        let one = await run.start([URL(fileURLWithPath: "/x/A.CR2")], mode: .lighten, index: nil)
        XCTAssertNil(one)
        XCTAssertEqual(run.state?.problem, StackWords.needsTwo)
    }
}

/// A value a test's @Sendable closure sets and the test reads.
final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ value: T) { self.value = value }
    func set(_ new: T) { lock.withLock { value = new } }
    func get() -> T { lock.withLock { value } }
}
