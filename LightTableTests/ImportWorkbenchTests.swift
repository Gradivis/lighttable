//
//  ImportWorkbenchTests.swift
//  LightTableTests
//
//  IMPORT-WB and MIGRATE-WB: an Originals folder that is not on the RAW Workbench is copied in (verified ingest), never
//  read or written in place, and the folder it came from is never touched. Fake folders and bytes under a unique
//  temporary folder, fake volume kinds; no real drive, share or photo. Nothing is deleted.
//

import LightTableKit
import os
import XCTest

@MainActor
final class ImportWorkbenchTests: XCTestCase {
    private var root: URL!
    private var values: ArtemisSwitches.Values!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableImportWB/\(UUID().uuidString)", directoryHint: .isDirectory)
        for folder in ["Photography/Fixture Studio", "Bench", "Share/Mamiya/Originals"] {
            try fm.createDirectory(at: root.appending(path: folder), withIntermediateDirectories: true)
        }
        values = ArtemisSwitches.Values()
    }

    // MARK: Set-up

    private var bench: URL { root.appending(path: "Bench", directoryHint: .isDirectory) }
    private var share: URL { root.appending(path: "Share/Mamiya/Originals", directoryHint: .isDirectory) }

    private func library() throws -> Library {
        let registry = PersonaRegistry(folder: root.appending(path: "Settings/Registry-\(UUID().uuidString)"), keys: KeyStore.memory().store)
        var p = registry.add(name: "Fixture Studio", id: "fx-studio")
        p.finalsFolder = FolderRef(root.appending(path: "Photography/Fixture Studio"))
        p.photoDumpFolder = FolderRef(bench)
        registry.update(p)
        let library = Library(persist: false, showDemo: false, personas: registry,
                              places: StoragePlaces(folder: root.appending(path: "Settings/\(UUID().uuidString)")))
        library.artemisWorkbenchPlace = { _ in nil }
        return library
    }

    private func message(_ error: Error) -> String { (error as? ToolError)?.message ?? error.localizedDescription }

    private func persona(_ library: Library) throws -> Persona { try XCTUnwrap(library.personas.persona("fx-studio")) }

    /// Film scans with no capture date and an XMP beside the first, as on the share.
    @discardableResult
    private func scans(in folder: URL, count: Int = 3) throws -> [URL] {
        var out: [URL] = []
        for n in 1...count {
            let url = folder.appending(path: n == 3 ? "Roll 2/img\(String(format: "%03d", n)).tif" : "img\(String(format: "%03d", n)).tif")
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data((0..<(30_000 + n)).map { UInt8(truncatingIfNeeded: $0 &* 17 &+ n) }).write(to: url)
            out.append(url)
        }
        try Data("<x:xmpmeta/>".utf8).write(to: folder.appending(path: "img001.xmp"))
        return out
    }

    /// Every file and folder under `folder`: its bytes, size, modification time and extended attributes.
    private func snapshot(_ folder: URL) throws -> [String: String] {
        var out: [String: String] = [:]
        let walk = try XCTUnwrap(fm.enumerator(at: folder, includingPropertiesForKeys: nil))
        for case let url as URL in walk {
            let a = try fm.attributesOfItem(atPath: url.path)
            let mtime = (a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            let names = listxattr(url.path, nil, 0, XATTR_NOFOLLOW)
            let bytes = (a[.type] as? FileAttributeType) == .typeRegular ? (try Data(contentsOf: url)).base64EncodedString() : "folder"
            out[Ingest.relative(url, in: folder)] = "\(a[.size] ?? 0) \(mtime) \(a[.posixPermissions] ?? 0) \(names) \(bytes.prefix(64)) \(bytes.count)"
        }
        let top = try fm.attributesOfItem(atPath: folder.path)
        out["."] = "\((top[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
        return out
    }

    private func existingPlan(_ library: Library, folder: URL, originals: URL?, name: String = "Family, Friends, Events") throws -> ExistingPhotoshootPlan {
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let plan = ExistingPhotoshootPlan.make(folder: folder, name: name, kind: .portfolio, persona: try persona(library), client: nil,
                                               originals: originals, finals: nil, addGallery: false)
        return library.withOriginalsCopy(plan)
    }

    // MARK: The classifier

    func testEachKindOfPlaceIsClassified() {
        let roots = [bench]
        func kind(cloud: Bool = false, network: Bool = false, removable: Bool = false, _ url: URL) -> OriginalsSource.Kind {
            OriginalsSource.kind(url, workbenchRoots: roots, probe: .init(isCloud: { _ in cloud }, isNetwork: { _ in network }, isRemovable: { _ in removable }))
        }
        XCTAssertEqual(kind(bench.appending(path: "Shoot A")), .workbench)
        XCTAssertEqual(kind(share), .local)
        XCTAssertEqual(kind(network: true, share), .network)
        XCTAssertEqual(kind(removable: true, share), .removable)
        XCTAssertEqual(kind(cloud: true, share), .cloud)
        // A share or a cloud folder never counts as the Workbench, even when a root names it.
        XCTAssertEqual(kind(network: true, bench.appending(path: "Shoot A")), .network)
        XCTAssertEqual(kind(removable: true, bench.appending(path: "Shoot A")), .workbench, "the Workbench drive itself is never refused")
    }

    func testALocalFolderIsNotANetworkOne() {
        XCTAssertFalse(OriginalsSource.isNetwork(root))
        XCTAssertTrue(OriginalsSource.networkFileSystems.isSuperset(of: ["smbfs", "afpfs", "nfs", "webdav"]))
    }

    // MARK: Add an Existing Photoshoot

    func testOriginalsOffTheWorkbenchAreCopiedInAndTheSourceIsNeverTouched() async throws {
        let library = try library()
        let mamiya = share.deletingLastPathComponent().path
        library.originalsProbe = .init(isCloud: { _ in false }, isNetwork: { $0.path.hasPrefix(mamiya) }, isRemovable: { _ in false })
        let files = try scans(in: share)
        let before = try snapshot(share.deletingLastPathComponent())
        let folder = root.appending(path: "Shoots/Weddings", directoryHint: .isDirectory)
        let plan = try existingPlan(library, folder: folder, originals: share)
        XCTAssertNil(plan.problem)
        XCTAssertTrue(plan.copiesOriginals)
        let destination = bench.appending(path: "Family, Friends, Events", directoryHint: .isDirectory)
        XCTAssertEqual(plan.copyInto?.standardizedFileURL, destination.standardizedFileURL)
        XCTAssertTrue(plan.copyLine?.contains(share.path) == true, plan.copyLine ?? "")
        XCTAssertTrue(plan.copyLine?.contains("is not changed") == true, plan.copyLine ?? "")
        XCTAssertFalse(fm.fileExists(atPath: destination.path), "the plan makes nothing")

        let (record, planned) = try await library.addExistingCopyingOriginals(plan)
        XCTAssertEqual(planned, files.count)
        let shoot = try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
        XCTAssertEqual(shoot.record.photoDumpPath, destination.standardizedFileURL.path, "recorded on the Workbench, never the share")
        let job = try XCTUnwrap(library.ingestJob(for: shoot))
        await job.finished()
        XCTAssertEqual(job.result?.copied.count, files.count)
        XCTAssertEqual(job.result?.failed.isEmpty, true)
        let index = OriginalsIndex.read(in: shoot.folder)
        XCTAssertEqual(index.count, files.count)
        XCTAssertTrue(index.values.allSatisfy { $0.sha256.count == 64 && fm.fileExists(atPath: destination.appending(path: $0.path).path) })
        XCTAssertEqual(try snapshot(share.deletingLastPathComponent()), before, "the source: no write, move, delete, sidecar or xattr")
    }

    func testALocalFolderOffTheWorkbenchIsCopiedToo() async throws {
        let library = try library()
        let folder = root.appending(path: "Shoots/Harbour", directoryHint: .isDirectory)
        let originals = folder.appending(path: "Originals", directoryHint: .isDirectory)
        try scans(in: originals, count: 2)
        let before = try snapshot(originals)
        let plan = try existingPlan(library, folder: folder, originals: originals, name: "Harbour")
        XCTAssertTrue(plan.copiesOriginals, "one rule: anything not on the Workbench is copied")
        let (record, _) = try await library.addExistingCopyingOriginals(plan)
        let shoot = try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
        await library.ingestJob(for: shoot)?.finished()
        XCTAssertEqual(library.ingestJob(for: shoot)?.result?.copied.count, 2)
        XCTAssertEqual(try snapshot(originals), before)
    }

    func testOriginalsAlreadyOnTheWorkbenchStayInPlace() async throws {
        let library = try library()
        let originals = bench.appending(path: "Old Shoot", directoryHint: .isDirectory)
        try scans(in: originals, count: 1)
        let plan = try existingPlan(library, folder: root.appending(path: "Shoots/Old Shoot"), originals: originals, name: "Old Shoot")
        XCTAssertFalse(plan.copiesOriginals)
        XCTAssertNil(plan.copyLine)
        let (record, planned) = try await library.addExistingCopyingOriginals(plan)
        XCTAssertNil(planned)
        XCTAssertEqual(record.photoDumpPath, originals.path)
        XCTAssertNil(library.photoshoots.first { $0.record.id == record.id }.flatMap(library.ingestJob(for:)))
    }

    func testWorkbenchNotAttachedWritesNothing() async throws {
        let library = try library()
        var p = try persona(library)
        var missing = FolderRef(root.appending(path: "Volumes/RAW Workbench/Fixture Studio"))
        missing.bookmark = nil
        p.photoDumpFolder = missing
        library.personas.update(p)
        try scans(in: share, count: 1)
        let folder = root.appending(path: "Shoots/Away", directoryHint: .isDirectory)
        let plan = try existingPlan(library, folder: folder, originals: share, name: "Away")
        let problem = try XCTUnwrap(plan.problem)
        XCTAssertTrue(problem.contains("Attach it"), problem)
        XCTAssertTrue(problem.contains("Nothing will be written"), problem)
        XCTAssertEqual(plan.writes, [])
        do { _ = try await library.addExistingCopyingOriginals(plan); XCTFail("added") } catch {}
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path), [], "no photoshoot.json, nothing")
        XCTAssertFalse(fm.fileExists(atPath: root.appending(path: "Volumes").path))
    }

    func testAPlanMadeBeforeTheCheckIsCheckedAgainOnAdd() async throws {
        let library = try library()
        try scans(in: share, count: 1)
        let folder = root.appending(path: "Shoots/Raw Plan", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        // As the sheet's plan before the kind was read: no copy worked out yet.
        let plan = ExistingPhotoshootPlan.make(folder: folder, name: "Raw Plan", kind: .portfolio, persona: try persona(library), client: nil,
                                               originals: share, finals: nil, addGallery: false)
        let (record, planned) = try await library.addExistingCopyingOriginals(plan)
        XCTAssertEqual(planned, 1)
        XCTAssertNotEqual(record.photoDumpPath, share.path)
        XCTAssertFalse(library.photoshoots.contains { $0.record.photoDumpPath == share.path })
        if let shoot = library.photoshoots.first(where: { $0.record.id == record.id }) { await library.ingestJob(for: shoot)?.finished() }
    }

    // MARK: The copy entry point (OPEN1 will call it with one file)

    func testOneFileCanBeCopiedIn() async throws {
        let library = try library()
        let files = try scans(in: share)
        let p = try persona(library)
        let (record, _) = try library.createPhotoshootWithGallery(PhotoshootPlan.make(name: "Randoms", kind: .portfolio, persona: p, client: nil, places: library.places))
        let shoot = try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
        let planned = try await library.copyIntoWorkbench(shoot, from: share, files: [files[1]])
        XCTAssertEqual(planned, 1)
        await library.ingestJob(for: shoot)?.finished()
        XCTAssertEqual(library.ingestJob(for: shoot)?.result?.copied.count, 1)
        XCTAssertEqual(OriginalsIndex.read(in: shoot.folder).values.map(\.name), ["img002.tif"])
    }

    // MARK: Relocate Originals

    func testRelocateRefusesANetworkRemovableOrCloudFolder() throws {
        let library = try library()
        let p = try persona(library)
        let (record, _) = try library.createPhotoshootWithGallery(PhotoshootPlan.make(name: "Moved", kind: .portfolio, persona: p, client: nil, places: library.places))
        let shoot = try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
        try scans(in: share, count: 1)
        for kind in [OriginalsSource.Kind.network, .removable, .cloud] {
            let check = RelocateOriginals.check(shoot, newFolder: share, kind: { _ in kind })
            XCTAssertFalse(check.canApply, "\(kind)")
            XCTAssertTrue(check.problem?.contains("Relink") == true, check.problem ?? "")
            XCTAssertNotNil(RelocateOriginals.apply(check, to: shoot))
        }
        XCTAssertNotEqual(RelocateOriginals.check(shoot, newFolder: share, kind: { _ in .local }).problem?.contains("Relink"), true)
        XCTAssertEqual(library.photoshoot(shoot.id)?.record.photoDumpPath, record.photoDumpPath)
    }

    // MARK: Copy Originals to RAW Workbench (MIGRATE-WB)

    /// A photoshoot read in place from the share, as Add an Existing Photoshoot made them before IMPORT-WB, with one pick.
    private func inPlaceShoot(_ library: Library) throws -> (Photoshoot, Data) {
        try scans(in: share)
        let folder = root.appending(path: "Shoots/In Place", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var plan = ExistingPhotoshootPlan.make(folder: folder, name: "Family, Friends, Events", kind: .portfolio, persona: try persona(library),
                                               client: nil, originals: share, finals: nil, addGallery: false)
        plan.copiesOriginals = false
        let record = try library.addExistingPhotoshoot(plan).0
        let picks = Data(#"{"version":1,"edits":{"img002.tif":{"preset":"Example Film"}}}"#.utf8)
        try picks.write(to: RecordStore.url("picks.json", in: folder))
        let shoot = try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
        XCTAssertEqual(shoot.record.photoDumpPath, share.path)
        return (shoot, picks)
    }

    func testDryRunListsWhatItWouldDoAndWritesNothing() async throws {
        let library = try library()
        let (shoot, _) = try inPlaceShoot(library)
        let shootBefore = try snapshot(shoot.folder), shareBefore = try snapshot(share), benchBefore = try snapshot(bench)
        let plan = try await library.migrateOriginalsToWorkbench(shoot, dryRun: true)
        XCTAssertEqual(plan.originals, 3)
        XCTAssertEqual(plan.sidecars, 1)
        XCTAssertEqual(plan.destination.standardizedFileURL.path, bench.appending(path: "Family, Friends, Events").standardizedFileURL.path)
        XCTAssertGreaterThan(plan.bytes, 90_000)
        XCTAssertTrue(plan.lines.contains { $0.contains("Family, Friends, Events") }, plan.lines.joined(separator: "\n"))
        XCTAssertTrue(plan.lines.contains { $0.contains("picks") }, plan.lines.joined(separator: "\n"))
        XCTAssertFalse(plan.done)
        XCTAssertEqual(try snapshot(shoot.folder), shootBefore)
        XCTAssertEqual(try snapshot(share), shareBefore)
        XCTAssertEqual(try snapshot(bench), benchBefore)
    }

    func testCopyKeepsPathsAndSidecarsSetsThePathLastAndCanBeUndone() async throws {
        let library = try library()
        let (shoot, picks) = try inPlaceShoot(library)
        let shareBefore = try snapshot(share)
        let plan = try await library.migrateOriginalsToWorkbench(shoot, dryRun: false)
        XCTAssertTrue(plan.done)
        let destination = bench.appending(path: "Family, Friends, Events", directoryHint: .isDirectory)
        let after = try XCTUnwrap(library.photoshoot(shoot.id))
        XCTAssertEqual(after.record.photoDumpPath, destination.standardizedFileURL.path)
        for rel in ["img001.tif", "img002.tif", "Roll 2/img003.tif", "img001.xmp"] {
            XCTAssertEqual(fm.contents(atPath: destination.appending(path: rel).path), fm.contents(atPath: share.appending(path: rel).path), rel)
        }
        XCTAssertTrue(fm.isWritableFile(atPath: destination.appending(path: "img001.xmp").path), "a sidecar keeps its own permissions")
        XCTAssertEqual(try Data(contentsOf: RecordStore.url("picks.json", in: shoot.folder)), picks, "picks keys kept, never rewritten")
        let index = OriginalsIndex.read(in: shoot.folder)
        XCTAssertEqual(Set(index.keys), ["img001.tif", "img002.tif", "Roll 2/img003.tif"])
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: shoot.folder.path).contains { $0.hasPrefix("photoshoot.json.before-migrate-originals-") })
        XCTAssertEqual(try snapshot(share), shareBefore)

        XCTAssertNil(library.undoMigrateOriginals(after))
        XCTAssertEqual(library.photoshoot(shoot.id)?.record.photoDumpPath, share.path)
        XCTAssertTrue(fm.fileExists(atPath: destination.appending(path: "img001.tif").path), "the copy stays; nothing deleted")
    }

    func testUndoIsRefusedWhenTheRecordChangedSince() async throws {
        let library = try library()
        let (shoot, _) = try inPlaceShoot(library)
        _ = try await library.migrateOriginalsToWorkbench(shoot, dryRun: false)
        try JSONFile.write(RecordStore.url(PhotoshootRecord.fileName, in: shoot.folder), version: PhotoshootRecord.currentVersion) { old in
            var out = old
            out["name"] = "Renamed Since"
            return out
        }
        library.reloadPhotoshoots()
        let current = try XCTUnwrap(library.photoshoot(shoot.id))
        XCTAssertNotNil(library.undoMigrateOriginals(current))
        XCTAssertNotEqual(library.photoshoot(shoot.id)?.record.photoDumpPath, share.path)
    }

    func testABadCopyLeavesTheRecordUntouched() async throws {
        let library = try library()
        let (shoot, _) = try inPlaceShoot(library)
        let record = RecordStore.url(PhotoshootRecord.fileName, in: shoot.folder)
        let before = try Data(contentsOf: record)
        let shareBefore = try snapshot(share)
        let flip: (URL) -> Void = { partial in
            guard partial.lastPathComponent.contains("img002"), let h = FileHandle(forUpdatingAtPath: partial.path) else { return }
            h.seek(toFileOffset: 10)
            let b = h.readData(ofLength: 1)
            h.seek(toFileOffset: 10)
            h.write(Data([b[0] ^ 0xFF]))
            try? h.close()
        }
        do {
            _ = try await library.migrateOriginalsToWorkbench(shoot, dryRun: false, afterWrite: flip)
            XCTFail("a bad copy was accepted")
        } catch {
            XCTAssertTrue(message(error).contains("img002"), message(error))
        }
        XCTAssertEqual(try Data(contentsOf: record), before)
        XCTAssertFalse(fm.fileExists(atPath: RecordStore.url(OriginalsIndex.fileName, in: shoot.folder).path))
        XCTAssertEqual(library.photoshoot(shoot.id)?.record.photoDumpPath, share.path)
        XCTAssertEqual(try snapshot(share), shareBefore)
    }

    func testRefusedWhenAlreadyOnTheWorkbench() async throws {
        let library = try library()
        let p = try persona(library)
        let (record, _) = try library.createPhotoshootWithGallery(PhotoshootPlan.make(name: "Fine", kind: .portfolio, persona: p, client: nil, places: library.places))
        let shoot = try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
        do { _ = try await library.migrateOriginalsToWorkbench(shoot, dryRun: true); XCTFail("planned") } catch {
            XCTAssertTrue(message(error).contains("already"), message(error))
        }
    }

    func testEverythingElseOnThePhotoshootIsRefusedWhileItsOriginalsAreCopied() async throws {
        let library = try library()
        let (shoot, _) = try inPlaceShoot(library)
        let card = root.appending(path: "Card", directoryHint: .isDirectory)
        let cardFiles = try scans(in: card, count: 1)
        let shareBefore = try snapshot(share)
        let busy = RegistrationWords.busy(library.summary(of: shoot).name)
        let reached = expectation(description: "the copy is under way")
        let gate = DispatchSemaphore(value: 0)
        let first = OSAllocatedUnfairLock(initialState: true)
        let hold: (URL) -> Void = { _ in
            guard first.withLock({ was in defer { was = false }; return was }) else { return }
            reached.fulfill()
            gate.wait()
        }
        let copy = Task { try await library.migrateOriginalsToWorkbench(shoot, dryRun: false, afterWrite: hold) }
        await fulfillment(of: [reached], timeout: 60)

        XCTAssertTrue(library.photoshootBusy(shoot.folder))
        for dryRun in [false, true] {
            do { _ = try await library.migrateOriginalsToWorkbench(shoot, dryRun: dryRun); XCTFail("a second copy started") } catch {
                XCTAssertEqual(message(error), busy)
            }
        }
        XCTAssertNil(library.startIngest(cardFiles, from: card, into: shoot))
        XCTAssertEqual(library.ingestRefusal, busy)
        do { _ = try await library.artemisIngest(shoot, from: card); XCTFail("ingested") } catch {}
        XCTAssertEqual(library.relink(shoot, with: RelinkReport(folder: card)), RelinkWords.busy)
        XCTAssertEqual(library.relocateOriginals(RelocateOriginals.check(shoot, newFolder: card, kind: { _ in .local }), of: shoot), busy)
        let refusedCleanup = await library.startCleanup(shoot)
        XCTAssertEqual(refusedCleanup, CleanupWords.busy)
        let item = BatchDelete.Item(shoot: shoot.id, key: "img001.tif", original: share.appending(path: "img001.tif"), sidecars: [], warnings: [], refusal: nil)
        let (kept, refused) = library.withoutCleanup([BatchDelete.Group(shoot: shoot, items: [item], missing: [])])
        XCTAssertTrue(kept.isEmpty)
        XCTAssertEqual(refused.count, 1)
        XCTAssertNotNil(library.undoMigrateOriginals(shoot))
        // Edits and XMP writes on its originals: refused, never written meanwhile.
        let xmp = share.appending(path: "img001.xmp")
        XCTAssertThrowsError(try SidecarWriter.update(sidecar: xmp, expected: PathStamp.of(xmp)) { _ in }) {
            XCTAssertEqual($0 as? SidecarWriter.Refusal, .cannotWrite)
        }
        XCTAssertTrue(SidecarWriter.isFrozen(share.appending(path: "img002.xmp")))
        XCTAssertThrowsError(try SidecarWriter.create(sidecar: share.appending(path: "img002.xmp")) { _ in }) {
            XCTAssertEqual($0 as? SidecarWriter.Refusal, .cannotWrite)
        }
        XCTAssertTrue(SidecarWriter.isFrozen(share.appending(path: "Roll 2/img003.tif")))
        XCTAssertFalse(SidecarWriter.isFrozen(card.appending(path: "img001.tif")))

        gate.signal()
        let done = try await copy.value
        XCTAssertTrue(done.done)
        XCTAssertFalse(library.photoshootBusy(shoot.folder))
        XCTAssertFalse(SidecarWriter.isFrozen(xmp), "thawed once the copy ends")
        XCTAssertNil(library.ingestJob(for: shoot))
        XCTAssertEqual(try snapshot(share), shareBefore)
    }

    func testRefusedWhenTheSourceIsOrHoldsThePhotoshootsOwnFolder() async throws {
        let library = try library()
        let same = root.appending(path: "Same", directoryHint: .isDirectory), holder = root.appending(path: "Holder", directoryHint: .isDirectory)
        for (source, folder) in [(same, same), (holder, holder.appending(path: "Shoot Folder", directoryHint: .isDirectory))] {
            try scans(in: source)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            var plan = ExistingPhotoshootPlan.make(folder: folder, name: "Overlap \(source.lastPathComponent)", kind: .portfolio, persona: try persona(library),
                                                   client: nil, originals: source, finals: nil, addGallery: false)
            plan.copiesOriginals = false
            let record = try library.addExistingPhotoshoot(plan).0
            let shoot = try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
            let sourceBefore = try snapshot(source)
            for dryRun in [true, false] {
                do { _ = try await library.migrateOriginalsToWorkbench(shoot, dryRun: dryRun); XCTFail("planned") } catch {
                    XCTAssertTrue(message(error).contains("own folder"), message(error))
                }
            }
            XCTAssertEqual(try snapshot(source), sourceBefore)
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: bench.path), [], "nothing made on the Workbench")
        }
    }

    func testADestinationInsideTheSourceIsRefused() async throws {
        let library = try library()
        let (shoot, _) = try inPlaceShoot(library)
        var p = try persona(library)
        let inside = share.appending(path: "Bench", directoryHint: .isDirectory)
        try fm.createDirectory(at: inside, withIntermediateDirectories: true)
        p.photoDumpFolder = FolderRef(inside)
        library.personas.update(p)
        do { _ = try await library.migrateOriginalsToWorkbench(shoot, dryRun: false); XCTFail("copied into its own source") } catch {
            XCTAssertTrue(message(error).contains("RAW Workbench folder") && message(error).contains("Nothing was copied"), message(error))
        }
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: inside.path), [])
        XCTAssertEqual(library.photoshoot(shoot.id)?.record.photoDumpPath, share.path)
    }

    func testUndoIgnoresTheVersionStamp() async throws {
        let library = try library()
        let (shoot, _) = try inPlaceShoot(library)
        _ = try await library.migrateOriginalsToWorkbench(shoot, dryRun: false)
        // The copy kept from before was written by an older build, with no version stamp.
        let bak = try XCTUnwrap(Library.lastMigrationBackup(in: shoot.folder))
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: bak)) as? [String: Any])
        old["version"] = nil
        try JSONSerialization.data(withJSONObject: old).write(to: bak)
        XCTAssertNil(library.undoMigrateOriginals(try XCTUnwrap(library.photoshoot(shoot.id))))
        XCTAssertEqual(library.photoshoot(shoot.id)?.record.photoDumpPath, share.path)
    }

    func testTheNewestBackupIsFoundByItsStampAndCount() throws {
        let folder = root.appending(path: "Backups", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let prefix = "photoshoot.json.before-migrate-originals-"
        for name in ["20261210-235959.bak", "20261211-101010.bak", "20261211-101010-2.bak", "20261211-101010-10.bak", "20261211-101010-3.bak"] {
            try Data("{}".utf8).write(to: folder.appending(path: prefix + name))
        }
        XCTAssertEqual(Library.lastMigrationBackup(in: folder)?.lastPathComponent, prefix + "20261211-101010-10.bak")
    }

    func testDoItIsRefusedWhenTheWorkbenchChangedSinceTheQuestion() async throws {
        let library = try library()
        let (shoot, _) = try inPlaceShoot(library)
        guard case .needsConfirmation = try await run(try registry(library), "migrate_originals",
                                                      ["photoshoot": .string(ArtemisTools.id(of: shoot)), "dry_run": false]) else {
            return XCTFail("copied without asking")
        }
        var p = try persona(library)
        let other = root.appending(path: "Other Bench", directoryHint: .isDirectory)
        try fm.createDirectory(at: other, withIntermediateDirectories: true)
        p.photoDumpFolder = FolderRef(other)
        library.personas.update(p)
        let problem = await library.confirmArtemisRequest()
        XCTAssertEqual(problem, MigrateWords.destinationChanged)
        XCTAssertEqual(library.photoshoot(shoot.id)?.record.photoDumpPath, share.path)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: other.path), [])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: bench.path), [])
    }

    func testAnInterruptedAddExistingCopyRecordsTheWorkbenchAndCanBeResumed() async throws {
        let library = try library()
        let files = try scans(in: share)
        let before = try snapshot(share.deletingLastPathComponent())
        library.artemisIngestSeams.beforeWrite = { if $0.lastPathComponent.contains("img002") { throw POSIXError(.ENOSPC) } }
        let folder = root.appending(path: "Shoots/Interrupted", directoryHint: .isDirectory)
        let (record, planned) = try await library.addExistingCopyingOriginals(try existingPlan(library, folder: folder, originals: share, name: "Interrupted"))
        XCTAssertEqual(planned, files.count)
        let shoot = try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
        let destination = bench.appending(path: "Interrupted", directoryHint: .isDirectory)
        XCTAssertEqual(shoot.record.photoDumpPath, destination.standardizedFileURL.path, "recorded before the copy, so a stop leaves it on the Workbench")
        await library.ingestJob(for: shoot)?.finished()
        let run = try XCTUnwrap(IngestJournal.resumable(in: shoot.folder))
        XCTAssertEqual(run.status, .noSpace)
        XCTAssertEqual(run.source, share.standardizedFileURL.path)
        XCTAssertLessThan(run.verified, files.count)
        XCTAssertEqual(try snapshot(share.deletingLastPathComponent()), before)

        library.artemisIngestSeams.beforeWrite = nil
        let current = try XCTUnwrap(library.photoshoot(shoot.id))
        _ = try await library.copyIntoWorkbench(current, from: share)
        await library.ingestJob(for: current)?.finished()
        XCTAssertEqual(OriginalsIndex.read(in: shoot.folder).count, files.count)
        XCTAssertNil(IngestJournal.resumable(in: shoot.folder))
        XCTAssertEqual(try snapshot(share.deletingLastPathComponent()), before, "the source: only read, stopped or not")
    }

    // MARK: Artemis

    private func registry(_ library: Library) throws -> ToolRegistry {
        try ArtemisTools(library: library, navigator: Navigator(start: .personas), switches: ArtemisSwitches(values: values)).makeRegistry()
    }

    private func run(_ registry: ToolRegistry, _ name: String, _ a: [String: JSON]) async throws -> ToolResult { try await registry.tools[name]!.run(a) }

    func testMigrateOriginalsIsADryRunByDefaultAndAsksBeforeCopying() async throws {
        let library = try library()
        let (shoot, _) = try inPlaceShoot(library)
        let registry = try registry(library)
        XCTAssertTrue(ArtemisTools.ingestToolNames.contains("migrate_originals"))
        XCTAssertEqual(registry.tools["migrate_originals"]?.mayNeedConfirmation, true)
        let shootBefore = try snapshot(shoot.folder)
        guard case let .ok(out) = try await run(registry, "migrate_originals", ["photoshoot": .string(ArtemisTools.id(of: shoot))]) else {
            return XCTFail("asked for a dry run")
        }
        XCTAssertEqual(out["dry_run"], true)
        XCTAssertEqual(out["originals"], 3)
        XCTAssertEqual(try snapshot(shoot.folder), shootBefore)
        guard case .needsConfirmation = try await run(registry, "migrate_originals", ["photoshoot": .string(ArtemisTools.id(of: shoot)), "dry_run": false]) else {
            return XCTFail("copied without asking")
        }
        XCTAssertEqual(library.photoshoot(shoot.id)?.record.photoDumpPath, share.path)
        let problem = await library.confirmArtemisRequest()
        XCTAssertNil(problem)
        XCTAssertEqual(library.photoshoot(shoot.id)?.record.photoDumpPath, bench.appending(path: "Family, Friends, Events").standardizedFileURL.path)
    }

    func testCreatePhotoshootWithASourceCopiesItIn() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = try library()
        try scans(in: share, count: 2)
        let before = try snapshot(share)
        guard case let .ok(out) = try await run(try registry(library), "create_photoshoot",
                                                 ["persona": "fx-studio", "name": "Film Roll", "kind": "portfolio", "source_path": .string(share.path)]) else {
            return XCTFail("asked")
        }
        XCTAssertEqual(out["files_planned"], 2)
        let shoot = try XCTUnwrap(library.photoshoots.first { $0.record.name == "Film Roll" })
        await library.ingestJob(for: shoot)?.finished()
        XCTAssertEqual(library.ingestJob(for: shoot)?.result?.copied.count, 2)
        XCTAssertEqual(try snapshot(share), before)
    }

    func testARefusedSourcePathLeavesNoPhotoshoot() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = try library()
        let empty = root.appending(path: "Empty Card", directoryHint: .isDirectory)
        try fm.createDirectory(at: empty, withIntermediateDirectories: true)
        let finals = root.appending(path: "Photography/Fixture Studio", directoryHint: .isDirectory)
        let (finalsBefore, benchBefore) = (try snapshot(finals), try snapshot(bench))
        do {
            _ = try await run(try registry(library), "create_photoshoot",
                              ["persona": "fx-studio", "name": "Nothing Here", "kind": "portfolio", "source_path": .string(empty.path)])
            XCTFail("made")
        } catch {
            XCTAssertTrue(message(error).contains("no photos"), message(error))
        }
        // A source holding the photoshoot's own folder, asked straight at Do It.
        do {
            _ = try await library.artemisCreateCopying(ArtemisRequest.NewPhotoshoot(persona: "fx-studio", name: "Holder", kind: .portfolio, client: nil,
                                                                                      workbench: nil, source: root.appending(path: "Photography")))
            XCTFail("made")
        } catch {
            XCTAssertTrue(message(error).contains("own folder"), message(error))
        }
        XCTAssertFalse(library.photoshoots.contains { ["Nothing Here", "Holder"].contains($0.record.name) })
        XCTAssertEqual(try snapshot(finals), finalsBefore)
        XCTAssertEqual(try snapshot(bench), benchBefore)
    }

    /// MULTI nits: create_photoshoot with a source records its own copy by id for its row to wait on.
    func testCreateWithASourceRecordsItsCopy() async throws {
        let library = try library()
        try scans(in: share, count: 2)
        guard case .needsConfirmation = try await run(try registry(library), "create_photoshoot",
                                                      ["persona": "fx-studio", "name": "Film Roll", "kind": "portfolio", "source_path": .string(share.path)]) else {
            return XCTFail("switch off: it asks")
        }
        let request = try XCTUnwrap(library.takeArtemisRequest())
        let problem = await library.perform(request)
        XCTAssertNil(problem)
        let shoot = try XCTUnwrap(library.photoshoots.first { $0.record.name == "Film Roll" })
        XCTAssertEqual(library.artemisCopiesStarted[request.id], [shoot.id])
        await library.ingestJob(for: shoot)?.finished()
    }

    /// [create X with a source, ingest into B that fails]: the create row ends with its own copy and is done, B's
    /// failure is B's alone, and no record of copies is left behind.
    func testACreateRowIsNotFailedByAnotherRowsIngest() async throws {
        let library = try library()
        try scans(in: share, count: 2)
        guard case let .needsConfirmation(pending) = try await run(try registry(library), "create_photoshoot",
                                                                   ["persona": "fx-studio", "name": "Film Roll", "kind": "portfolio", "source_path": .string(share.path)]) else {
            return XCTFail("switch off: it asks")
        }
        let elsewhere = root.appending(path: "Photography/Fixture Studio/Unlisted", directoryHint: .isDirectory)
        XCTAssertNil(library.ask(ArtemisRequest(id: "ib", summary: "ib", action: .ingest(shoot: elsewhere, source: share))))
        let problems = await library.approveArtemisRequests([pending.id, "ib"])
        XCTAssertEqual(problems.count, 1)
        XCTAssertEqual(library.artemisRunner?.row(pending.id)?.state, .done)
        XCTAssertEqual(library.artemisRunner?.row("ib")?.state, .failed)
        let shoot = try XCTUnwrap(library.photoshoots.first { $0.record.name == "Film Roll" })
        XCTAssertEqual(library.ingestJob(for: shoot)?.result?.copied.count, 2, "the row ended with its copy")
        XCTAssertTrue(library.artemisCopiesStarted.isEmpty)
    }
}
