//
//  NoOverwriteTests.swift
//  LightTableTests
//
//  The LightCraft CLI finals path never replaces a file. Each test seeds a final that
//  is already there and checks its bytes afterwards. Fake renders only; fixtures are left in a temporary folder (these
//  tests delete nothing).
//

import XCTest

private final class NumberedRenders: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    /// Writes "render N" to the `-o` file.
    var runner: LightCraft.Runner {
        { [self] _, arguments in
            let n = lock.withLock { count += 1; return count }
            if let at = arguments.firstIndex(of: "-o") { try? Data("render \(n)".utf8).write(to: URL(fileURLWithPath: arguments[at + 1])) }
            return ConnectionTest.Output(status: 0)
        }
    }
}

@MainActor
final class NoOverwriteTests: XCTestCase {
    private let fm = FileManager.default
    private let settings = LightCraftSettings()

    private func photoshoot() throws -> (dump: URL, finals: URL, place: FinalsExport.Place) {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        let root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableNoOverwrite-\(UUID().uuidString)", directoryHint: .isDirectory)
        let shoot = root.appending(path: "Finals/Night market"), dump = root.appending(path: "Photo Dump/Night market")
        let finals = shoot.appending(path: "Finals")
        for folder in [dump, finals] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        return (dump, finals, FinalsExport.Place(shootFolder: shoot, workingCopy: dump, photoshoot: "ps-no-overwrite"))
    }

    private func write(_ url: URL, _ text: String, modified: TimeInterval? = nil) throws {
        try Data(text.utf8).write(to: url)
        if let modified { try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: modified)], ofItemAtPath: url.path) }
    }

    private func text(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }

    func testExportOntoAFinalOfTheSameNameLeavesItAndLandsAsMinusTwo() async throws {
        let (dump, finals, place) = try photoshoot()
        let original = dump.appending(path: "IMG_1.JPG")
        try write(original, "v1")
        let existing = finals.appending(path: "IMG_1.jpg")
        try write(existing, "retouched by hand")

        let export = FinalsExport()
        await export.run([original], finals: finals, settings: settings, runner: NumberedRenders().runner, exists: { _ in true }, record: place)

        XCTAssertEqual(try text(existing), "retouched by hand")
        XCTAssertEqual(try text(finals.appending(path: "IMG_1-2.jpg")), "render 1")
        XCTAssertEqual(export.notes, ["IMG_1.JPG was exported as IMG_1-2.jpg: IMG_1.jpg was taken"])
        XCTAssertTrue(export.failures.isEmpty)
        XCTAssertNil(FinalsRecord.read(in: place.shootFolder).records["IMG_1.jpg"], "the hand-made final is not recorded as LightTable's")
    }

    func testUpdateFinalsRefusesAFinalWithNoRecordedStamp() async throws {
        let (dump, finals, place) = try photoshoot()
        let original = dump.appending(path: "IMG_1.JPG")
        try write(original, "v1")
        let existing = finals.appending(path: "IMG_1.jpg")
        try write(existing, "the old final")

        let update = FinalsExport()
        await update.run([original], finals: finals, settings: settings, runner: NumberedRenders().runner, exists: { _ in true },
                         record: place, expected: [:], replacing: true)

        XCTAssertEqual(try text(existing), "the old final")
        XCTAssertEqual(update.failures, [.init(name: "IMG_1.JPG",
                                               reason: "finals.json has no record of IMG_1.jpg as LightTable made it, so it was not replaced")])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: finals.path), ["IMG_1.jpg"], "nothing else was written")
    }

    func testUpdateFinalsKeepsTheOldFinalAsABakNeverOverAnEarlierBak() async throws {
        let (dump, finals, place) = try photoshoot()
        let original = dump.appending(path: "IMG_1.JPG")
        try write(original, "v1", modified: 1_000)
        let renders = NumberedRenders()
        await FinalsExport().run([original], finals: finals, settings: settings, runner: renders.runner, exists: { _ in true }, record: place)
        let target = finals.appending(path: "IMG_1.jpg")
        XCTAssertEqual(try text(target), "render 1")
        let earlierBak = finals.appending(path: "IMG_1.jpg.bak")
        try write(earlierBak, "an earlier bak")
        try write(original, "v2 edited", modified: 2_000)

        let update = FinalsExport()
        await update.update(finals: finals, place: place, only: nil, settings: settings, runner: renders.runner, exists: { _ in true })

        XCTAssertEqual(update.summary, "Exported 1")
        XCTAssertEqual(try text(target), "render 2")
        XCTAssertEqual(try text(finals.appending(path: "IMG_1.jpg.bak2")), "render 1")
        XCTAssertEqual(try text(earlierBak), "an earlier bak")
    }

    /// An Update finals of IMG_1.jpg, whose bytes are "the old final", straight through `exportOne`. `rename` and
    /// `link` stand in for the real calls; each default runs the real one.
    private func update(rename: (String, String, UInt32) -> Int32 = { renamex_np($0, $1, $2) },
                        link: (String, String) -> Int32 = { Darwin.link($0, $1) },
                        before: (URL) throws -> Void = { _ in })
        async throws -> (result: LightCraft.Exported, written: URL?, finals: URL, target: URL) {
        let (dump, finals, _) = try photoshoot()
        let original = dump.appending(path: "IMG_1.JPG")
        try write(original, "v1")
        let target = finals.appending(path: "IMG_1.jpg")
        try write(target, "the old final")
        try before(finals)
        let stamp = try XCTUnwrap(FileStamp.of(target))
        let (result, written) = await LightCraft.exportOne(original, to: target, cli: "/fake/lightcraft-cli", runner: NumberedRenders().runner,
                                                           expect: stamp, rename: rename, link: link)
        return (result, written, finals, target)
    }

    /// The bytes at `path`, or nil when nothing readable is there.
    nonisolated private static func bytes(_ path: String) -> String? {
        (try? Data(contentsOf: URL(fileURLWithPath: path))).map { String(decoding: $0, as: UTF8.self) }
    }

    func testUpdateKeepsTheOldBytesInTheBakAndPutsTheNewOnesInPlace() async throws {
        let (result, written, finals, target) = try await update(rename: { from, to, flags in
            // The central claim: just before the swap, the final still has its name and the .bak holds the same bytes.
            XCTAssertEqual(flags, UInt32(RENAME_SWAP))
            XCTAssertEqual(Self.bytes(to), "the old final")
            XCTAssertEqual(Self.bytes(to + ".bak"), "the old final")
            XCTAssertTrue(LightCraft.sameFile(URL(fileURLWithPath: to), URL(fileURLWithPath: to + ".bak")), "the .bak is a hard link, not a copy")
            return renamex_np(from, to, flags)
        })
        XCTAssertEqual(result, .done)
        XCTAssertEqual(written, target)
        XCTAssertEqual(try text(target), "render 1")
        XCTAssertEqual(try text(finals.appending(path: "IMG_1.jpg.bak")), "the old final")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: finals.path).sorted(), ["IMG_1.jpg", "IMG_1.jpg.bak"],
                       "the swapped-out hidden name was the .bak's own file, so only that name went")
    }

    func testUpdateWhoseSwapFailsLeavesTheFinalAsItWasAndNoSecondName() async throws {
        let (result, written, finals, target) = try await update(rename: { _, to, _ in
            XCTAssertEqual(Self.bytes(to + ".bak"), "the old final", "the .bak was made before the swap was tried")
            errno = EIO
            return -1
        })
        XCTAssertEqual(result, .failed("IMG_1.jpg couldn't be written (Input/output error); the old final is as it was"))
        XCTAssertNil(written)
        XCTAssertEqual(try text(target), "the old final", "the final's name is never empty")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: finals.path).sorted(), ["IMG_1.jpg"],
                       "the .bak was only a second name for the live final, so it went; the render's hidden file went too")
    }

    func testUpdateWhoseSwapFailsAfterTheFinalWasSavedOverKeepsTheBak() async throws {
        let (result, written, finals, target) = try await update(rename: { _, to, _ in
            // An app saves over the final (a new file at its name) during the attempt, and then the swap fails.
            _ = try? Data("saved by another app".utf8).write(to: URL(fileURLWithPath: to), options: .atomic)
            errno = EIO
            return -1
        })
        XCTAssertEqual(result, .failed("IMG_1.jpg couldn't be written (Input/output error); the old final is kept as IMG_1.jpg.bak"))
        XCTAssertNil(written)
        XCTAssertEqual(try text(target), "saved by another app")
        XCTAssertEqual(try text(finals.appending(path: "IMG_1.jpg.bak")), "the old final", "the .bak is the old final's last name, so it is kept")
    }

    func testUpdateWhenNoBakCanBeMadeLeavesTheFinalUntouched() async throws {
        let (result, written, _, target) = try await update(before: { finals in
            for n in 1...999 {
                try FileManager.default.createDirectory(at: finals.appending(path: n == 1 ? "IMG_1.jpg.bak" : "IMG_1.jpg.bak\(n)"),
                                                        withIntermediateDirectories: false)
            }
        })
        XCTAssertEqual(result, .failed("IMG_1.jpg was not replaced: too many .bak copies already"))
        XCTAssertNil(written)
        XCTAssertEqual(try text(target), "the old final")
    }

    func testUpdateWhenTheFinalIsSavedOverBeforeTheLinkLeavesItAndNoSecondName() async throws {
        let (result, written, finals, target) = try await update(rename: { _, _, _ in
            XCTFail("nothing is moved once the final changed")
            return -1
        }, link: { from, to in
            // A save landing between the stamp check and the link.
            _ = try? Data("saved after the check".utf8).write(to: URL(fileURLWithPath: from), options: .atomic)
            return Darwin.link(from, to)
        })
        XCTAssertEqual(result, .left("IMG_1.jpg changed while updating, left as it is"))
        XCTAssertNil(written)
        XCTAssertEqual(try text(target), "saved after the check")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: finals.path).sorted(), ["IMG_1.jpg"])
    }

    func testUpdateWhoseFinalWentBeforeTheSwapStillPlacesTheRenderAndKeepsTheBak() async throws {
        let (result, written, finals, target) = try await update(rename: { from, to, flags in
            if flags == UInt32(RENAME_SWAP) {
                // Moved away, not deleted (tests delete nothing): the name is now free, so the swap finds nothing.
                XCTAssertEqual(renamex_np(to, to + "-moved-away", UInt32(RENAME_EXCL)), 0)
            }
            return renamex_np(from, to, flags)
        })
        XCTAssertEqual(result, .done)
        XCTAssertEqual(written, target)
        XCTAssertEqual(try text(target), "render 1")
        XCTAssertEqual(try text(finals.appending(path: "IMG_1.jpg.bak")), "the old final")
    }

    func testUpdateWhoseFinalWasSavedOverBeforeTheSwapKeepsThatVersionVisible() async throws {
        let (result, written, finals, target) = try await update(rename: { from, to, flags in
            // An app saving over the final: a new file at its name (atomic write, so a new inode).
            // A failed write shows below: IMG_1.jpg.bak2 would then not hold these bytes.
            _ = try? Data("saved by another app".utf8).write(to: URL(fileURLWithPath: to), options: .atomic)
            return renamex_np(from, to, flags)
        })
        XCTAssertEqual(result, .noted(["IMG_1.jpg changed during the update; that version is kept as IMG_1.jpg.bak2"]))
        XCTAssertEqual(written, target)
        XCTAssertEqual(try text(target), "render 1")
        XCTAssertEqual(try text(finals.appending(path: "IMG_1.jpg.bak")), "the old final")
        XCTAssertEqual(try text(finals.appending(path: "IMG_1.jpg.bak2")), "saved by another app")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: finals.path).sorted(), ["IMG_1.jpg", "IMG_1.jpg.bak", "IMG_1.jpg.bak2"],
                       "nothing is left hidden")
    }

    func testUpdateOnADiskWithoutHardLinksIsRefusedAndTheFinalUntouched() async throws {
        let (result, written, finals, target) = try await update(rename: { _, _, _ in
            XCTFail("nothing is moved when the .bak can't be made")
            return -1
        }, link: { _, _ in
            errno = ENOTSUP
            return -1
        })
        XCTAssertEqual(result, .failed("IMG_1.jpg was not replaced: the old final couldn't be kept as .bak (Operation not supported)"))
        XCTAssertNil(written)
        XCTAssertEqual(try text(target), "the old final")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: finals.path).sorted(), ["IMG_1.jpg"])
    }

    func testAFileDroppedInAtTheFinalsNameDuringTheRenderIsNotRecordedAsLightTables() async throws {
        let (dump, finals, place) = try photoshoot()
        let original = dump.appending(path: "IMG_1.JPG")
        try write(original, "v1")
        let target = finals.appending(path: "IMG_1.jpg")
        let runner: LightCraft.Runner = { _, arguments in
            try? Data("dropped in".utf8).write(to: target)
            if let at = arguments.firstIndex(of: "-o") { try? Data("render".utf8).write(to: URL(fileURLWithPath: arguments[at + 1])) }
            return ConnectionTest.Output(status: 0)
        }

        let (result, entry) = await FinalsExport.exportAndStamp(original, to: target, exporter: CLIFinalExporter(cli: "/fake/lightcraft-cli", runner: runner),
                                                               workingCopy: place.workingCopy, expect: nil)

        XCTAssertEqual(result, .noted(["IMG_1.JPG was exported as IMG_1-2.jpg: IMG_1.jpg was taken"]))
        XCTAssertNil(entry, "the dropped-in file is not stamped as the final LightTable made")
        XCTAssertEqual(try text(target), "dropped in")
        XCTAssertEqual(try text(finals.appending(path: "IMG_1-2.jpg")), "render")
    }
}
