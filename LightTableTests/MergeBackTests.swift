//
//  MergeBackTests.swift
//  LightTableTests
//
//  Slice 2b (data safety): with the RAW Workbench back, the temporary copy is merged into it by the ordinary ingest; the
//  copy is only ever read, and a same-named file with other bytes is never copied. Fake drives under a unique temporary
//  folder (TemporaryWorkingFolderTests' set-up); nothing is deleted.
//

import XCTest

@MainActor
final class MergeBackTests: XCTestCase {
    private var root: URL!
    private var volumes: URL!
    private var bench: URL!
    private let fm = FileManager.default
    private var mounted: [String: VolumeFacts] = [:]

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableMergeBack/\(UUID().uuidString)", directoryHint: .isDirectory)
        volumes = root.appending(path: "Volumes", directoryHint: .isDirectory)
        bench = volumes.appending(path: "RAW Workbench", directoryHint: .isDirectory)
        for folder in [bench!, root.appending(path: "Photography/Fixture Studio")] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        mounted = [root.appending(path: "boot").path: VolumeFacts(mountPoint: "/", uuid: "BOOT", isLocal: true),
                   bench.path: VolumeFacts(mountPoint: bench.path, uuid: "BENCH-1", isLocal: true)]
        Ingest.chunk = 1 << 20
    }

    override func tearDownWithError() throws {
        Ingest.chunk = 4 << 20
        // Nothing is removed here.
    }

    private var probe: VolumeProbe {
        let facts = mounted
        return VolumeProbe(volumesRoot: volumes, bootRoot: root.appending(path: "boot"), facts: { facts[$0.path] })
    }

    private func unplug(_ library: Library) {
        mounted[bench.path] = nil
        library.volumeProbe = probe
    }

    private func plugIn(_ library: Library) {
        mounted[bench.path] = VolumeFacts(mountPoint: bench.path, uuid: "BENCH-1", isLocal: true)
        library.volumeProbe = probe
    }

    private func library() -> Library {
        let registry = PersonaRegistry(folder: root.appending(path: "Settings/Registry-\(UUID().uuidString)"), keys: KeyStore.memory().store)
        var p = registry.add(name: "Fixture Studio", id: "fx-studio")
        p.finalsFolder = FolderRef(root.appending(path: "Photography/Fixture Studio"))
        p.photoDumpFolder = FolderRef(bench)
        registry.update(p)
        let library = Library(persist: false, showDemo: false, personas: registry,
                              places: StoragePlaces(folder: root.appending(path: "Settings/\(UUID().uuidString)")))
        library.volumeProbe = probe
        return library
    }

    private func shoot(in library: Library) throws -> Photoshoot {
        let p = try XCTUnwrap(library.personas.persona("fx-studio"))
        let (record, _) = try library.createPhotoshootWithGallery(PhotoshootPlan.make(name: "Rooftops", kind: .portfolio, persona: p, client: nil, places: library.places))
        return try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
    }

    /// IMG_0001.CR2 and IMG_0002.CR2 (or only `numbers`); another `salt` gives the same names other bytes.
    private func card(_ name: String, numbers: [Int] = [1, 2], salt: Int = 0) throws -> (URL, [URL]) {
        let card = root.appending(path: "Card-\(name)", directoryHint: .isDirectory)
        var files: [URL] = []
        for n in numbers {
            let url = card.appending(path: String(format: "DCIM/100TEST/IMG_%04d.CR2", n))
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data((0..<(50_000 + n)).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ n &+ salt) }).write(to: url)
            files.append(url)
        }
        return (card, files)
    }

    /// Every regular file under `url`, by its path there, with its bytes.
    private func snapshot(_ url: URL) throws -> [String: Data] {
        var out: [String: Data] = [:]
        for path in fm.subpaths(atPath: url.path) ?? [] {
            var isFolder: ObjCBool = false
            let file = url.appending(path: path)
            if fm.fileExists(atPath: file.path, isDirectory: &isFolder), !isFolder.boolValue { out[path] = try Data(contentsOf: file) }
        }
        return out
    }

    /// A photoshoot with two photos in its temporary copy, made while the Workbench was away; the Workbench is back.
    private func withCopy() async throws -> (Library, Photoshoot, URL) {
        let library = library()
        let shoot = try self.shoot(in: library)
        let (card, files) = try self.card("A")
        unplug(library)
        let temp = root.appending(path: "Temp", directoryHint: .isDirectory)
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        XCTAssertNil(library.chooseTemporaryWorkingFolder(shoot, folder: temp))
        let job = try XCTUnwrap(library.startIngest(files, from: card, into: shoot), library.ingestRefusal ?? "refused")
        await job.finished()
        XCTAssertEqual(job.result?.copied.count, 2)
        XCTAssertEqual(MergeBackState.of(connected: !library.workbenchAway(shoot), demo: false, relinked: false,
                                         hasCopy: library.hasTemporaryCopy(for: shoot), merging: false, plan: nil), .hidden,
                       "nothing offered while the Workbench is away")
        XCTAssertEqual(library.mergeBackRefusal(shoot), MergeBackWords.away)
        plugIn(library)
        return (library, shoot, temp.appending(path: shoot.folder.lastPathComponent, directoryHint: .isDirectory))
    }

    private func plan(_ library: Library, _ shoot: Photoshoot) throws -> MergeBackPlan {
        try XCTUnwrap(MergeBackPlan.read(try XCTUnwrap(library.mergeBackSource(for: shoot))))
    }

    private func state(_ library: Library, _ shoot: Photoshoot) throws -> MergeBackState {
        MergeBackState.of(connected: !library.workbenchAway(shoot), demo: shoot.isDemo, relinked: shoot.record.originalsRelinked,
                          hasCopy: library.hasTemporaryCopy(for: shoot), merging: library.ingestJob(for: shoot)?.running == true,
                          plan: try plan(library, shoot))
    }

    func testHiddenWithoutACopyForTheExampleAndWhileAway() throws {
        let library = library()
        let shoot = try self.shoot(in: library)
        XCTAssertFalse(library.hasTemporaryCopy(for: shoot))
        XCTAssertNil(library.mergeBackSource(for: shoot), "no temporary folder chosen")
        XCTAssertEqual(library.mergeBackRefusal(shoot), MergeBackWords.noCopy)
        let pending = MergeBackPlan(pending: ["2026-11-28/IMG_0001.CR2"])
        XCTAssertEqual(MergeBackState.of(connected: true, demo: false, relinked: false, hasCopy: false, merging: false, plan: pending), .hidden)
        XCTAssertEqual(MergeBackState.of(connected: true, demo: true, relinked: false, hasCopy: true, merging: false, plan: pending), .hidden)
        XCTAssertEqual(MergeBackState.of(connected: false, demo: false, relinked: false, hasCopy: true, merging: false, plan: pending), .hidden)
        XCTAssertEqual(MergeBackState.of(connected: true, demo: false, relinked: true, hasCopy: true, merging: false, plan: pending), .hidden)
        XCTAssertEqual(MergeBackState.of(connected: true, demo: false, relinked: false, hasCopy: true, merging: false, plan: nil), .hidden,
                       "an index that can't be read is not taken as merged")
        XCTAssertEqual(MergeBackState.of(connected: true, demo: false, relinked: false, hasCopy: true, merging: false, plan: pending), .offerMerge(1))
        XCTAssertEqual(MergeBackState.of(connected: true, demo: false, relinked: false, hasCopy: true, merging: true, plan: pending), .merging)
        XCTAssertEqual(MergeBackState.of(connected: true, demo: false, relinked: false, hasCopy: true, merging: false, plan: MergeBackPlan()), .hidden,
                       "an empty plan is never called merged")
    }

    func testMergeCopiesIntoTheWorkbenchAndLeavesTheCopyAsItWas() async throws {
        let (library, shoot, copy) = try await withCopy()
        XCTAssertEqual(library.workingShoot(for: shoot).id, shoot.id, "with the Workbench back, the copy is not the working copy")
        XCTAssertEqual(library.workingFolder(for: shoot).path, URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true).path)
        let before = try snapshot(copy)
        XCTAssertFalse(before.isEmpty)
        let first = try plan(library, shoot)
        XCTAssertEqual(first.pending.count, 2)
        XCTAssertEqual(try state(library, shoot), .offerMerge(2))
        XCTAssertNil(library.mergeBackRefusal(shoot))

        XCTAssertNil(library.startMergeBack(shoot, plan: first))
        let job = try XCTUnwrap(library.ingestJob(for: shoot))
        XCTAssertEqual(job.shoot.id, shoot.id, "into the photoshoot itself, never the copy")
        await job.finished()
        XCTAssertEqual(job.result?.copied.count, 2)
        XCTAssertEqual(job.result?.conflicts.count ?? 0, 0)

        let workbench = URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true)
        let copied = try XCTUnwrap(OriginalsIndex.readChecked(in: copy))
        let recorded = try XCTUnwrap(OriginalsIndex.readChecked(in: shoot.folder))
        for (path, row) in copied {
            XCTAssertEqual(try Data(contentsOf: workbench.appending(path: path)), try Data(contentsOf: copy.appending(path: "Originals/\(path)")), path)
            XCTAssertEqual(recorded[path]?.sha256, row.sha256, "recorded in the photoshoot's originals.json: \(path)")
        }
        XCTAssertEqual(try snapshot(copy), before, "the temporary copy is still there, byte for byte, nothing added or removed")
        XCTAssertEqual(try plan(library, shoot).merged.count, 2)
        XCTAssertEqual(try state(library, shoot), .merged)
        XCTAssertTrue(library.hasTemporaryCopy(for: shoot), "never emptied")

        XCTAssertEqual(library.startMergeBack(shoot, plan: try plan(library, shoot)), MergeBackWords.nothing)
        XCTAssertNil(library.startMergeBack(shoot, plan: first), "an old plan still goes through the ingest's own checks")
        let again = try XCTUnwrap(library.ingestJob(for: shoot))
        await again.finished()
        XCTAssertEqual(again.result?.copied.count ?? 0, 0, "a second run copies nothing")
        XCTAssertEqual(try snapshot(copy), before)
    }

    func testASameNamedFileWithOtherBytesIsAClashNeverCopiedAndStaysListed() async throws {
        let (library, shoot, copy) = try await withCopy()
        let (other, files) = try card("B", numbers: [1], salt: 7)
        let theirs = try XCTUnwrap(library.startIngest(files, from: other, into: shoot), library.ingestRefusal ?? "refused")
        await theirs.finished()
        XCTAssertEqual(theirs.result?.copied.count, 1)
        let workbench = URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true)
        let benchBefore = try snapshot(workbench)
        let before = try snapshot(copy)

        let plan = try plan(library, shoot)
        XCTAssertEqual(plan.clashes, ["IMG_0001.CR2"])
        XCTAssertEqual(plan.pending.count, 1)
        XCTAssertEqual(try state(library, shoot), .offerMerge(1))
        XCTAssertNil(library.startMergeBack(shoot, plan: plan))
        let job = try XCTUnwrap(library.ingestJob(for: shoot))
        await job.finished()
        XCTAssertEqual(job.result?.copied.count, 1)

        let after = try snapshot(workbench)
        for (path, data) in benchBefore where !path.hasSuffix(".json") {
            XCTAssertEqual(after[path], data, "never overwritten: \(path)")
        }
        XCTAssertFalse(after.keys.contains { $0.hasSuffix("IMG_0001-2.CR2") }, "not copied beside it under a suffix either")
        XCTAssertEqual(try snapshot(copy), before, "the temporary copy is untouched")
        XCTAssertEqual(try self.plan(library, shoot).merged.count, 1, "a clash is never counted merged")
        XCTAssertEqual(try state(library, shoot), .clashes(["IMG_0001.CR2"]), "still listed after the job, from the data")
        XCTAssertTrue(MergeBackWords.clashes(["IMG_0001.CR2"]).contains("IMG_0001.CR2"))
    }

    func testRefusedWhileAnotherIngestRuns() async throws {
        let (library, shoot, copy) = try await withCopy()
        let before = try snapshot(copy)
        let plan = try plan(library, shoot)
        let (other, files) = try card("C", numbers: [3])
        let running = try XCTUnwrap(library.startIngest(files, from: other, into: shoot), library.ingestRefusal ?? "refused")
        XCTAssertTrue(running.running)
        XCTAssertEqual(library.mergeBackRefusal(shoot), MergeBackWords.busy)
        XCTAssertEqual(library.startMergeBack(shoot, plan: plan), MergeBackWords.busy)
        await running.finished()
        XCTAssertEqual(try snapshot(copy), before)
    }

    func testTheClashListShowsFiveAndCountsTheRest() {
        let names = (1...7).map { String(format: "IMG_%04d.CR2", $0) }
        let line = MergeBackWords.clashes(names)
        XCTAssertTrue(line.contains("IMG_0005.CR2"))
        XCTAssertFalse(line.contains("IMG_0006.CR2"))
        XCTAssertTrue(line.hasSuffix("and 2 more."))
    }

    func testAPlanJudgesByNameAndChecksum() {
        let day = Date(timeIntervalSince1970: 0)
        func row(_ path: String, _ sha: String, removed: Date? = nil) -> OriginalEntry {
            OriginalEntry(path: path, size: 10, modified: day, sha256: sha, ingested: day, source: "T", removed: removed)
        }
        let copy = ["d/A.CR2": row("d/A.CR2", "a"), "d/B.CR2": row("d/B.CR2", "b"), "d/C.CR2": row("d/C.CR2", "c"),
                    "d/D.CR2": row("d/D.CR2", "d"), "../E.CR2": row("../E.CR2", "e")]
        let bench = ["d/A-2.CR2": row("d/A-2.CR2", "a"), "d/B.CR2": row("d/B.CR2", "other"), "x/D.CR2": row("x/D.CR2", "d", removed: day)]
        let plan = MergeBackPlan.of(copy: copy, workbench: bench) { bench[$0] == nil ? nil : 10 }
        XCTAssertEqual(plan.merged, ["d/A.CR2", "d/D.CR2"], "a suffixed copy with the same bytes, and one deleted there on purpose")
        XCTAssertEqual(plan.clashes.sorted(), ["B.CR2", "E.CR2"], "other bytes under the name, and a path leaving its folder")
        XCTAssertEqual(plan.pending, ["d/C.CR2"])
    }
}
