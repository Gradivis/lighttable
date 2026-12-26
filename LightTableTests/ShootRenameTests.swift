//
//  ShootRenameTests.swift
//  LightTableTests
//
//  LT-PHOTOSHOOT-RENAME: the rename on a throwaway photoshoot in a temporary folder, with stand-in drives (plain
//  folders), a stand-in Trash and a stand-in Photos ledger. Never real data: no iCloud folder, no Vault, no Photos
//  ledger of the user's is touched.
//

import XCTest

final class ShootRenameTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    private var icloud: URL!
    private var bench: URL!
    private var vault: URL!
    private var settings: URL!
    private var trashFolder: URL!
    private var savedStore: RecordStore?
    private let id = "b8a59b52-test"
    private let bytes: [String: Data] = ["Juniper-a.png": Data("aaaa".utf8), "Juniper-a-bw.png": Data("bw-a".utf8),
                                         "Stock/Juniper-b.png": Data("bbbbbb".utf8), "Other.png": Data("other".utf8),
                                         "Juniper-c.png": Data("cccc".utf8), "Juniper-c.xmp": Data("<x/>".utf8),
                                         "Juniper-d.png": Data("dddd".utf8), "Forest-Cabin-Elba-d.png": Data("taken".utf8)]

    /// Fakes standing in for the Photos sync's ledger and the Trash.
    final class Box: @unchecked Sendable {
        var ledger: [String: [String: Any]] = [:]
        var trashed: [URL] = []
        /// Each map the stand-in sync was given, in order.
        var maps: [[String: String]] = []
        var statuses: [String] = []
    }

    /// The sync's rekey_ledger, as finals_photos_sync.py does it: keys in sorted order, a key ending in "/" a directory
    /// prefix (every path under it moves, none over one there; nothing under it is `missing`).
    static func rekey(_ url: URL, ledger: inout [String: [String: Any]]) -> ShootRename.PhotosRekey? {
        guard let data = try? Data(contentsOf: url), let map = try? JSONSerialization.jsonObject(with: data) as? [String: String] else { return nil }
        var missing: [String] = [], taken: [String] = []
        var moved = 0
        for (old, new) in map.sorted(by: { $0.key < $1.key }) {
            if old.hasSuffix("/") {
                let hits = ledger.keys.filter { $0.hasPrefix(old) }.sorted()
                if hits.isEmpty { missing.append(old) }
                for path in hits {
                    let target = new + path.dropFirst(old.count)
                    if ledger[target] != nil { taken.append(target) } else { ledger[target] = ledger.removeValue(forKey: path); moved += 1 }
                }
            } else if ledger[old] == nil { missing.append(old) } else if ledger[new] != nil { taken.append(new) } else { ledger[new] = ledger.removeValue(forKey: old); moved += 1 }
        }
        var answer: [String: String?] = [:]
        for new in map.values where !new.hasSuffix("/") && ledger[new] != nil { answer[new] = ledger[new]?["pid"] as? String }
        return ShootRename.PhotosRekey(rekeyed: moved, missing: missing, taken: taken, ledger: answer)
    }
    private var box = Box()

    override func setUpWithError() throws {
        savedStore = RecordStore.current
        try prepare()
    }

    /// A fresh fixture in a new temporary folder (also between the runs of one test).
    private func prepare() throws {
        let real = realpath(fm.temporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true).appending(path: "LightTableShootRename/\(UUID().uuidString)", directoryHint: .isDirectory)
        icloud = root.appending(path: "iCloud/Photography/IL/Juniper", directoryHint: .isDirectory)
        bench = root.appending(path: "RAW Workbench/IL/Juniper", directoryHint: .isDirectory)
        vault = root.appending(path: "Vault/IL/Juniper", directoryHint: .isDirectory)
        settings = root.appending(path: "Settings", directoryHint: .isDirectory)
        trashFolder = root.appending(path: "Trash", directoryHint: .isDirectory)
        for folder: URL in [icloud.appending(path: "Finals/Stock"), bench, vault.appending(path: "Originals"), vault.appending(path: "Finals/Stock"), settings, trashFolder,
                       root.appending(path: "fps"), root.appending(path: "Records")] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        RecordStore.current = nil
        box = Box()
        try makeFixture()
    }

    override func tearDownWithError() throws {
        RecordStore.current = savedStore
        try? fm.removeItem(at: root)
    }

    // MARK: Fixture

    private var finals: URL { icloud.appending(path: "Finals", directoryHint: .isDirectory) }

    private func write(_ json: [String: Any], to url: URL) throws {
        try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]).write(to: url)
    }

    private func makeFixture() throws {
        for (name, data) in bytes { try data.write(to: finals.appending(path: name)) }
        for (name, data) in bytes where name.hasSuffix(".png") { try data.write(to: vault.appending(path: "Finals/" + name)) }
        try Data("raw".utf8).write(to: bench.appending(path: "5DM01001.CR2"))
        try Data("raw".utf8).write(to: vault.appending(path: "Originals/5DM01001.CR2"))
        try write(["version": 1, "id": id, "name": "Juniper", "kind": "portfolio", "persona": "il", "finalsPath": finals.path,
                   "photoDumpPath": bench.path, "featured": "Finals/Juniper-a.png", "notes": "",
                   "backups": [["destination": "photography-vault", "name": "Photography Vault", "path": vault.appending(path: "Originals").path,
                                "state": "verified", "folderCreated": true]],
                   "previousOriginals": [["path": "/Volumes/CARD/DCIM", "until": "2026-12-01T10:00:00Z"]],
                   "galleries": [["folder": "Finals", "sidecar": "gallery.json"]]], to: icloud.appending(path: PhotoshootRecord.fileName))
        try write(["version": PhotoshootPicks.version,
                   "stages": ["finals": ["files": ["Juniper-a.png": ["at": "x"], "Stock/Juniper-b.png": ["at": "y"]], "folder": finals.path]],
                   PhotoshootPicks.marksKey: ["finals": ["Juniper-a.png": ["stars": 4], "Juniper-a-bw.png": ["flag": "pick"]]]],
                  to: icloud.appending(path: PhotoshootPicks.fileName))
        try write(["version": ShootAnalysis.version, "photos": ["5DM01001.CR2": ["finals": ["Juniper-a.png": ["description": "Crown"]]],
                                                                "final:Juniper-a-bw.png": ["description": "Mono"]]],
                  to: icloud.appending(path: ShootAnalysis.fileName))
        try write(["version": FinalsRecord.version, "finals": ["Juniper-a.png": ["original": "5DM01001.CR2"]]], to: icloud.appending(path: FinalsRecord.fileName))
        try write(["contract_version": Gallery.contractVersion, "id": "gal-1", "order": ["Juniper-a.png", "Other.png"], "cover": "Juniper-a.png",
                   "photos": ["Juniper-a.png": ["star": true]]], to: finals.appending(path: Gallery.sidecarName))
        try write(["version": BackupIndex.version, "destinations": ["photography-vault": ["path": vault.appending(path: "Originals").path]]],
                  to: icloud.appending(path: BackupIndex.fileName))
        try write(["version": VersionFile.version, "photos": ["5DM01001.CR2": ["paths": [bench.appending(path: "5DM01001.CR2").path], "name": "Main"]]],
                  to: icloud.appending(path: VersionFile.fileName))
        try write(["version": LicenceFile.version, "photos": [
            LicencePhoto.provisionalPrefix + Library.pathKey(finals) + "/Juniper-a.png": ["paths": [Library.pathKey(finals) + "/Juniper-a.png"],
                                                                             "licences": [["grantedOn": ["photoshoot": id, "path": "Finals/Juniper-a.png"]]]]]],
                  to: LicenceFile.url(in: settings))
    }

    private func request(newName: String = "Forest Cabin (Elba)", folderName: String = "Forest Cabin Elba", noFinals: Bool = false) -> ShootRename.Request {
        ShootRename.Request(photoshoot: id, oldName: "Juniper", newName: newName, folderName: folderName, shootFolder: icloud, finals: noFinals ? nil : finals,
                            workbench: bench.path, vault: vault.path, settings: settings)
    }

    private func seams() -> ShootRenameSeams {
        var s = ShootRenameSeams()
        s.settle = { _ in }
        s.photosLock = PhotosSyncLock(folder: root.appending(path: "fps"))
        let box = box, trash = trashFolder!
        s.photosRekey = { url in
            box.maps.append((try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: String] } ?? [:])
            return ShootRenameTests.rekey(url, ledger: &box.ledger)
        }
        s.trash = { url in
            let to = trash.appending(path: UUID().uuidString + "-" + url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: to)
            box.trashed.append(url)
            return to
        }
        return s
    }

    private func newPlan(_ seams: ShootRenameSeams? = nil, _ request: ShootRename.Request? = nil) throws -> ShootRenameRun {
        let plan = ShootRename.plan(request ?? self.request(), seams: seams ?? self.seams())
        XCTAssertNil(plan.refusal)
        let journal = try XCTUnwrap(plan.journal)
        let url = ShootRename.journalURL(in: root.appending(path: "Records/\(id)"))
        try ShootRename.write(journal, to: url)
        return ShootRenameRun(journal: journal, url: url, seams: seams ?? self.seams())
    }

    /// The job's loop, with the Library's two steps answered as cleared.
    @discardableResult
    private func drive(_ run: inout ShootRenameRun) -> ShootRenameRun.Outcome {
        var outcome = run.run()
        while case let .needsLibrary(step) = outcome {
            if step == .f5 {
                // Stands in for Library.renameRepoint (tested on its own below).
            }
            outcome = run.libraryDone(step, problem: nil)
        }
        return outcome
    }

    private func reload(_ run: ShootRenameRun, seams: ShootRenameSeams? = nil) throws -> ShootRenameRun {
        ShootRenameRun(journal: try XCTUnwrap(ShootRename.read(run.url)), url: run.url, seams: seams ?? self.seams())
    }

    /// Every file under the fixture's folders (not the Trash, the stand-in sync's folder or the journal), by path.
    private func tree() throws -> [String: Data] {
        var out: [String: Data] = [:]
        for top in ["iCloud", "RAW Workbench", "Vault", "Settings"] {
            let base = root.appending(path: top)
            guard let walk = fm.enumerator(at: base, includingPropertiesForKeys: [.isRegularFileKey]) else { continue }
            for case let url as URL in walk where (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
                out[top + "/" + url.path.dropFirst(base.path.count + 1)] = try Data(contentsOf: url)
            }
        }
        return out
    }

    private func newShoot() -> URL { root.appending(path: "iCloud/Photography/IL/Forest Cabin Elba", directoryHint: .isDirectory) }
    private func record() throws -> [String: Any] { try XCTUnwrap(JSONFile.read(newShoot().appending(path: PhotoshootRecord.fileName))) }

    private func seedLedger() {
        for name in ["Juniper-a.png", "Juniper-a-bw.png", "Stock/Juniper-b.png"] {
            box.ledger[finals.path + "/" + name] = ["v": [4, 100], "ok": true, "pid": "PID-" + name]
        }
    }

    // MARK: Names and prefixes

    func testThePrefixDropsBracketsAndAnAliasPrefixIsNeverDoubled() {
        XCTAssertEqual(ExportFileName.shootPrefix("Forest Cabin (Elba)"), "Forest-Cabin-Elba-")
        XCTAssertEqual(ExportFileName.shootPrefix("Test  Photoshoot"), "Test-Photoshoot-", "unchanged without brackets")
        XCTAssertEqual(ExportFileName.shootStem("5DM01001", shoot: "Forest Cabin (Elba)"), "Forest-Cabin-Elba-5DM01001")
        XCTAssertEqual(ExportFileName.shootStem("Juniper-5DM01001", shoot: "Forest Cabin (Elba)", aliases: ["Juniper"]), "Juniper-5DM01001")
        XCTAssertEqual(FinalsV1Rename.newName("Juniper-5DM01001.png", shoot: "Forest Cabin (Elba)", aliases: ["Juniper"]), "Juniper-5DM01001_V1.png",
                       "never Forest-Cabin-Elba-Juniper-5DM…")
        XCTAssertEqual(ShootRename.defaultFolderName("Forest Cabin (Elba)"), "Forest Cabin Elba")
        let prefix = ShootRename.Prefix(old: ["Juniper-"], new: "Forest-Cabin-Elba-")
        XCTAssertEqual(ShootRename.renamed("Stock/juniper-b.png", prefix: prefix), "Stock/Forest-Cabin-Elba-b.png")
        XCTAssertNil(ShootRename.renamed("Other.png", prefix: prefix))
        XCTAssertNil(ShootRename.renamed("Forest-Cabin-Elba-d.png", prefix: prefix))
    }

    func testAliasesComeFromSetNameAndSurviveARewriteOfTheRecord() throws {
        XCTAssertNil(PhotoshootRecord.setName("Forest Cabin (Elba)", in: icloud))
        var read = try XCTUnwrap(PhotoshootRecord.read(icloud.appending(path: PhotoshootRecord.fileName)))
        XCTAssertEqual(read.aliases, ["Juniper"])
        XCTAssertEqual(read.names, ["Forest Cabin (Elba)", "Juniper"])
        read.notes = "kept"
        try read.write(in: icloud)
        XCTAssertEqual(PhotoshootRecord.read(icloud.appending(path: PhotoshootRecord.fileName))?.aliases, ["Juniper"], "not in json, so kept")
        XCTAssertNil(PhotoshootRecord.setName("Juniper", in: icloud))
        XCTAssertEqual(PhotoshootRecord.read(icloud.appending(path: PhotoshootRecord.fileName))?.aliases, ["Forest Cabin (Elba)"], "taking an old name back drops it")
    }

    func testTheSearchFindsAnEarlierName() {
        let facts = GalleryFacts(name: "Forest Cabin (Elba)", client: nil, tags: [], aliases: ["Juniper"])
        var filter = HomeFilter()
        filter.search = "juniper"
        XCTAssertTrue(filter.passesSearch(facts))
    }

    // MARK: S1: the plan

    func testThePlanSkipsASidecarAndATakenNameAndChangesNothing() throws {
        let before = try tree()
        let plan = ShootRename.plan(request(), seams: seams())
        let journal = try XCTUnwrap(plan.journal)
        XCTAssertEqual(Set(journal.files.map { $0.from + " > " + $0.to }),
                       ["Juniper-a-bw.png > Forest-Cabin-Elba-a-bw.png", "Juniper-a.png > Forest-Cabin-Elba-a.png", "Stock/Juniper-b.png > Stock/Forest-Cabin-Elba-b.png"])
        XCTAssertEqual(Set(journal.skipped), ["Juniper-c.png: it has a sidecar beside it", "Juniper-d.png: Forest-Cabin-Elba-d.png is taken already"])
        XCTAssertEqual(journal.files.first { $0.from == "Juniper-a-bw.png" }?.sha256Before, ShootRename.sha256(finals.appending(path: "Juniper-a-bw.png")))
        XCTAssertEqual(Set(journal.folders.keys), ["F1", "F3", "F7"])
        XCTAssertEqual(journal.folders["F3"]?.to, newShoot().path)
        XCTAssertEqual(journal.slug, "forest-cabin-elba")
        XCTAssertEqual(try tree(), before, "the dry run writes nothing")
    }

    func testThePlanRefusesWhenAFolderOfTheNewNameIsThereAlready() throws {
        try fm.createDirectory(at: root.appending(path: "Vault/IL/Forest Cabin Elba"), withIntermediateDirectories: true)
        let plan = ShootRename.plan(request(), seams: seams())
        XCTAssertNil(plan.journal)
        XCTAssertEqual(plan.refusal, "\(root.appending(path: "Vault/IL/Forest Cabin Elba").path) is there already, so nothing was renamed.")
    }

    // MARK: The whole run

    func testARenameRunsToTheEndAndEveryRecordFollows() throws {
        seedLedger()
        var run = try newPlan()
        XCTAssertEqual(drive(&run), .finished)
        XCTAssertEqual(run.journal.state, .done)

        XCTAssertFalse(fm.fileExists(atPath: icloud.path))
        XCTAssertFalse(fm.fileExists(atPath: bench.path))
        XCTAssertFalse(fm.fileExists(atPath: vault.path))
        let newFinals = newShoot().appending(path: "Finals")
        for name in ["Forest-Cabin-Elba-a.png", "Forest-Cabin-Elba-a-bw.png", "Stock/Forest-Cabin-Elba-b.png", "Other.png", "Juniper-c.png", "Juniper-d.png"] {
            XCTAssertTrue(fm.fileExists(atPath: newFinals.appending(path: name).path), name)
        }
        XCTAssertEqual(try Data(contentsOf: newFinals.appending(path: "Forest-Cabin-Elba-a.png")), bytes["Juniper-a.png"])
        XCTAssertFalse(fm.fileExists(atPath: newFinals.appending(path: "Juniper-a.png").path))
        XCTAssertTrue(fm.fileExists(atPath: root.appending(path: "Vault/IL/Forest Cabin Elba/Finals/Forest-Cabin-Elba-a.png").path))
        XCTAssertTrue(fm.fileExists(atPath: root.appending(path: "RAW Workbench/IL/Forest Cabin Elba/5DM01001.CR2").path))

        // The records: the five, the featured image, the name and its alias, and the paths.
        let r = try record()
        XCTAssertEqual(r["name"] as? String, "Forest Cabin (Elba)")
        XCTAssertEqual(r["aliases"] as? [String], ["Juniper"])
        XCTAssertEqual(r["slug"] as? String, "forest-cabin-elba")
        XCTAssertEqual(r["featured"] as? String, "Finals/Forest-Cabin-Elba-a.png")
        XCTAssertEqual(r["finalsPath"] as? String, newFinals.path)
        XCTAssertEqual(r["photoDumpPath"] as? String, root.appending(path: "RAW Workbench/IL/Forest Cabin Elba").path)
        XCTAssertEqual((r["backups"] as? [[String: Any]])?.first?["path"] as? String, root.appending(path: "Vault/IL/Forest Cabin Elba/Originals").path,
                       "the next backup goes to the renamed Vault folder")
        XCTAssertEqual((r["previousOriginals"] as? [[String: Any]])?.first?["path"] as? String, "/Volumes/CARD/DCIM", "history is left as it is")
        let picks = try XCTUnwrap(JSONFile.read(newShoot().appending(path: PhotoshootPicks.fileName)))
        let stage = (picks["stages"] as? [String: Any])?["finals"] as? [String: Any]
        XCTAssertEqual((stage?["files"] as? [String: Any])?.keys.sorted(), ["Forest-Cabin-Elba-a.png", "Stock/Forest-Cabin-Elba-b.png"])
        XCTAssertEqual(stage?["folder"] as? String, newFinals.path)
        XCTAssertEqual(((picks[PhotoshootPicks.marksKey] as? [String: Any])?["finals"] as? [String: Any])?.keys.sorted(), ["Forest-Cabin-Elba-a-bw.png", "Forest-Cabin-Elba-a.png"])
        let analysis = try XCTUnwrap(JSONFile.read(newShoot().appending(path: ShootAnalysis.fileName)))["photos"] as? [String: Any]
        XCTAssertNotNil(((analysis?["5DM01001.CR2"] as? [String: Any])?["finals"] as? [String: Any])?["Forest-Cabin-Elba-a.png"])
        XCTAssertNotNil(analysis?["final:Forest-Cabin-Elba-a-bw.png"])
        let finalsRecord = try XCTUnwrap(JSONFile.read(newShoot().appending(path: FinalsRecord.fileName)))
        XCTAssertNotNil((finalsRecord["finals"] as? [String: Any])?["Forest-Cabin-Elba-a.png"])
        let gallery = try XCTUnwrap(JSONFile.read(newFinals.appending(path: Gallery.sidecarName)))
        XCTAssertEqual(gallery["order"] as? [String], ["Forest-Cabin-Elba-a.png", "Other.png"])
        XCTAssertEqual(gallery["cover"] as? String, "Forest-Cabin-Elba-a.png")
        let backups = try XCTUnwrap(JSONFile.read(newShoot().appending(path: BackupIndex.fileName)))
        XCTAssertEqual(((backups["destinations"] as? [String: Any])?["photography-vault"] as? [String: Any])?["path"] as? String,
                       root.appending(path: "Vault/IL/Forest Cabin Elba/Originals").path)
        let versions = try XCTUnwrap(JSONFile.read(newShoot().appending(path: VersionFile.fileName)))
        XCTAssertEqual(((versions["photos"] as? [String: Any])?["5DM01001.CR2"] as? [String: Any])?["paths"] as? [String],
                       [root.appending(path: "RAW Workbench/IL/Forest Cabin Elba/5DM01001.CR2").path, bench.appending(path: "5DM01001.CR2").path],
                       "the new path first, the old one kept")
        let licences = try XCTUnwrap(JSONFile.read(LicenceFile.url(in: settings)))["photos"] as? [String: Any]
        XCTAssertEqual(licences?.keys.sorted(), [LicencePhoto.provisionalPrefix + Library.pathKey(newFinals) + "/Forest-Cabin-Elba-a.png"])

        // The Photos ledger: same pid, new path.
        XCTAssertEqual(box.ledger[newFinals.path + "/Forest-Cabin-Elba-a.png"]?["pid"] as? String, "PID-Juniper-a.png")
        XCTAssertNil(box.ledger[finals.path + "/Juniper-a.png"])

        // S6 and S7: the map beside the photoshoot and on the Vault, then only the held originals to the Trash.
        let map = try XCTUnwrap(run.journal.map)
        XCTAssertTrue(fm.fileExists(atPath: newShoot().appending(path: map).path))
        XCTAssertTrue(fm.fileExists(atPath: root.appending(path: "Vault/IL/Forest Cabin Elba/\(map)").path))
        XCTAssertEqual(ShootRename.formerly(in: newShoot())["Forest-Cabin-Elba-a.png"], "Juniper-a.png")
        XCTAssertEqual(Set(box.trashed.map(\.lastPathComponent)), ["Juniper-a.png", "Juniper-a-bw.png", "Juniper-b.png"])
        XCTAssertTrue(box.trashed.allSatisfy { $0.path.contains(ShootRename.holdPrefix + run.journal.stamp) }, "only the manifest's held files")
        XCTAssertFalse(fm.fileExists(atPath: newShoot().appending(path: ShootRename.holdPrefix + run.journal.stamp).path), "the empty hold folder goes")

        // A second run changes nothing.
        let after = try tree()
        var again = try reload(run)
        XCTAssertEqual(drive(&again), .finished)
        XCTAssertEqual(try tree(), after)
    }

    func testAJournalLeftAtEachStepResumesToTheSameEndAndASecondRunChangesNothing() throws {
        var reference = try newPlan()
        seedLedger()
        drive(&reference)
        let expected = try tree().filter { !$0.key.contains("rename-map-") && !$0.key.hasSuffix(".bak") }
        for step in ShootRename.Step.allCases where step != .finished {
            try fm.removeItem(at: root)
            try prepare()
            seedLedger()
            var crashing = seams()
            crashing.beforeStep = { if $0 == step { throw CocoaError(.userCancelled) } }
            var run = try newPlan(crashing)
            XCTAssertEqual(drive(&run), .stopped("Stopped before \(step.rawValue)."), step.rawValue)
            run.seams.photosLock.release()  // the process died: its lock goes with it
            var resumed = try reload(run)
            XCTAssertEqual(drive(&resumed), .finished, step.rawValue)
            XCTAssertEqual(try tree().filter { !$0.key.contains("rename-map-") && !$0.key.hasSuffix(".bak") }.keys.sorted(), expected.keys.sorted(), step.rawValue)
            let end = try tree()
            var third = try reload(resumed)
            XCTAssertEqual(drive(&third), .finished)
            XCTAssertEqual(try tree(), end, "a run after the end changes nothing (\(step.rawValue))")
        }
    }

    // MARK: Stops and rollbacks

    func testACopyThatDoesNotMatchRollsBackWithTheOriginalsByteIdentical() throws {
        let before = try tree()
        var bad = seams()
        bad.hash = { url in url.lastPathComponent.hasPrefix("Forest-Cabin-Elba-a.") ? "not-it" : ShootRename.sha256(url) }
        var run = try newPlan(bad)
        guard case .rolledBack = drive(&run) else { return XCTFail("rolled back") }
        XCTAssertEqual(run.journal.state, .rolledBack)
        let now = try tree()
        for (path, data) in before { XCTAssertEqual(now[path], data, path) }
        XCTAssertTrue(now.keys.filter { before[$0] == nil }.allSatisfy { $0.hasSuffix(".bak") }, "only this rename's own .bak copies are new")
        XCTAssertFalse(fm.fileExists(atPath: finals.appending(path: "Forest-Cabin-Elba-a-bw.png").path), "its own copies went to the Trash")
    }

    func testBothFoldersThereStopsAndMergesNothing() throws {
        var crashing = seams()
        crashing.beforeStep = { if $0 == .f3 { throw CocoaError(.userCancelled) } }
        var run = try newPlan(crashing)
        drive(&run)
        run.seams.photosLock.release()
        try fm.createDirectory(at: newShoot(), withIntermediateDirectories: true)
        try Data("someone else's".utf8).write(to: newShoot().appending(path: "note.txt"))
        let before = try tree()
        var resumed = try reload(run)
        XCTAssertEqual(drive(&resumed), .stopped(ShootRenameWords.bothThere(icloud.path, newShoot().path)))
        XCTAssertEqual(resumed.journal.state, .stopped)
        XCTAssertEqual(try tree(), before)
    }

    func testRollingBackAfterF7RestoresTheOriginalTree() throws {
        seedLedger()
        let before = try tree()
        var crashing = seams()
        crashing.beforeStep = { if $0 == .vault { throw CocoaError(.userCancelled) } }
        var run = try newPlan(crashing)
        drive(&run)
        run.seams.photosLock.release()
        var back = try reload(run)
        var outcome = back.rollBack()
        while case let .needsLibrary(step) = outcome { outcome = back.libraryDone(step, problem: nil) }
        XCTAssertEqual(back.journal.state, .rolledBack)
        let now = try tree()
        for (path, data) in before { XCTAssertEqual(now[path], data, path) }
        XCTAssertTrue(now.keys.filter { before[$0] == nil }.allSatisfy { $0.hasSuffix(".bak") })
        XCTAssertEqual(box.ledger[finals.path + "/Juniper-a.png"]?["pid"] as? String, "PID-Juniper-a.png", "the Photos ledger is back too")
    }

    func testRollingBackAfterS7BringsTheOriginalsBackFromTheTrash() throws {
        seedLedger()
        let before = try tree()
        var run = try newPlan()
        XCTAssertEqual(drive(&run), .finished)
        XCTAssertEqual(box.trashed.count, 3)
        var back = try reload(run)
        back.journal.state = .rollingBack
        var outcome = back.rollBack()
        while case let .needsLibrary(step) = outcome { outcome = back.libraryDone(step, problem: nil) }
        XCTAssertEqual(back.journal.state, .rolledBack)
        let now = try tree()
        for (path, data) in before { XCTAssertEqual(now[path], data, path) }
        XCTAssertTrue(now.keys.filter { before[$0] == nil }.allSatisfy { $0.hasSuffix(".bak") || $0.contains("rename-map-") },
                      "only .bak copies and the written maps are new")
    }

    // MARK: S7's gate

    func testTheTrashGateKeepsTheOriginalsOnOneMismatchAReappearedFolderOrARunningJob() throws {
        seedLedger()
        var crashing = seams()
        crashing.beforeStep = { if $0 == .trash { throw CocoaError(.userCancelled) } }
        var run = try newPlan(crashing)
        drive(&run)
        XCTAssertNil(run.trashGate())

        run.othersRunning = "A backup of this photoshoot is running."
        XCTAssertEqual(run.trashGate(), "A backup of this photoshoot is running. The originals set aside are kept.")
        run.othersRunning = nil

        let held = run.journal.holdFolder.appending(path: "Juniper-a.png")
        let saved = try Data(contentsOf: held)
        try Data("changed".utf8).write(to: held)
        XCTAssertEqual(run.trashGate(), "Juniper-a.png no longer matches its renamed copies. The originals set aside are kept.")
        try saved.write(to: held)

        try fm.createDirectory(at: icloud, withIntermediateDirectories: true)
        XCTAssertEqual(run.trashGate(), "\(icloud.path) is there again. The originals set aside are kept.")
        try fm.removeItem(at: icloud)

        let map = newShoot().appending(path: try XCTUnwrap(run.journal.map))
        let mapData = try Data(contentsOf: map)
        try fm.moveItem(at: map, to: root.appending(path: "aside.json"))
        XCTAssertEqual(run.trashGate(), "The rename map isn't beside the photoshoot. The originals set aside are kept.")
        try mapData.write(to: map)

        // Kept: the run ends, nothing goes to the Trash, and the report says why.
        run.othersRunning = "Sync Finals to Photos Now is running."
        XCTAssertEqual(run.libraryDone(.trash, problem: nil), .finished)
        XCTAssertTrue(box.trashed.isEmpty)
        XCTAssertTrue(run.journal.notes.contains("Sync Finals to Photos Now is running. The originals set aside are kept."))
    }

    func testARenameWaitsWhileThePhotosSyncHoldsItsLock() throws {
        let other = PhotosSyncLock(folder: root.appending(path: "fps"))
        XCTAssertTrue(other.take())
        defer { other.release() }
        XCTAssertTrue(PhotosSyncLock(folder: root.appending(path: "fps")).busy())
        let before = try tree()
        var run = try newPlan()
        XCTAssertEqual(drive(&run), .stopped(ShootRenameWords.syncRunning))
        XCTAssertEqual(try tree(), before, "nothing copied while the sync holds the lock")
    }

    // MARK: Record paths and finals-meta

    func testRecordPathRewritesReplaceEveryOldPrefixAndLeaveRelativeKeys() {
        let moves = [(from: "/A/Juniper", to: "/A/Forest Cabin Elba")]
        let json: [String: Any] = ["folder": "/A/Juniper", "inside": "/A/Juniper/Finals/x.png", "near": "/A/Juniper2/x.png", "relative": "Juniper/x.png",
                                   "Juniper-a.png": ["paths": ["/A/Juniper/x.png", "/B/y.png"]], "/A/Juniper/k": 1]
        let out = ShootRename.rewritten(json, moves) as? [String: Any]
        XCTAssertEqual(out?["folder"] as? String, "/A/Forest Cabin Elba")
        XCTAssertEqual(out?["inside"] as? String, "/A/Forest Cabin Elba/Finals/x.png")
        XCTAssertEqual(out?["near"] as? String, "/A/Juniper2/x.png", "a longer name is another folder")
        XCTAssertEqual(out?["relative"] as? String, "Juniper/x.png")
        XCTAssertNotNil(out?["Juniper-a.png"], "a relative key is left as it is")
        XCTAssertNotNil(out?["/A/Forest Cabin Elba/k"])
        let prepended = ShootRename.rewritten(["/A/Juniper/x.png", "/B/y.png"], moves, prependPaths: true) as? [String]
        XCTAssertEqual(prepended, ["/A/Forest Cabin Elba/x.png", "/A/Juniper/x.png", "/B/y.png"])
        let checkout = ShootRename.rewritePhotoshoot(["finalsPath": "/A/Juniper/Finals", "previousOriginals": [["path": "/A/Juniper/old"]]], moves)
        XCTAssertEqual(checkout["finalsPath"] as? String, "/A/Forest Cabin Elba/Finals")
        XCTAssertEqual((checkout["previousOriginals"] as? [[String: Any]])?.first?["path"] as? String, "/A/Juniper/old")
    }

    func testFinalsMetaCarriesAliasesSlugAndFormerly() {
        let document = FinalMeta.document(photoshoot: "Forest Cabin (Elba)", finals: [], words: [:], raws: [:], stars: [:], generated: .now,
                                          aliases: ["Juniper"], slug: "forest-cabin-elba", formerly: ["Forest-Cabin-Elba-a.png": "Juniper-a.png"])
        XCTAssertEqual(document["aliases"] as? [String], ["Juniper"])
        XCTAssertEqual(document["slug"] as? String, "forest-cabin-elba")
        XCTAssertEqual(document["version"] as? Int, 1, "still version 1")
        let plain = FinalMeta.document(photoshoot: "X", finals: [], words: [:], raws: [:], stars: [:], generated: .now)
        XCTAssertEqual(plain["aliases"] as? [String], [])
        XCTAssertTrue(plain["slug"] is NSNull)
    }

    // MARK: LT-RENAME-UI part A: a folder-only move rekeys the Photos ledger

    func testAFolderOnlyMoveSendsTheFolderAsAPrefixBothWays() throws {
        let journal = try XCTUnwrap(ShootRename.plan(request(noFinals: true), seams: seams()).journal)
        XCTAssertTrue(journal.files.isEmpty)
        XCTAssertTrue(ShootRename.photosMap(journal).isEmpty, "no file renamed")
        let forward = ShootRename.photosFolderMap(journal)
        XCTAssertEqual(forward[icloud.path + "/"], newShoot().path + "/")
        XCTAssertEqual(forward[Library.pathKey(icloud) + "/"], Library.pathKey(newShoot()) + "/", "and as Library.pathKey spells it")
        XCTAssertTrue(forward.allSatisfy { $0.key.hasSuffix("/") && $0.value.hasSuffix("/") }, "directory prefixes only")
        let back = ShootRename.photosFolderMap(journal, reverse: true)
        XCTAssertEqual(back[newShoot().path + "/"], icloud.path + "/")
        XCTAssertEqual(back.count, forward.count)
        XCTAssertEqual(journal.records[ShootRename.RecordKey.photosLedger.rawValue], "pending", "the ledger step runs for a folder move")
    }

    /// Nova Nights - Randoms: finals without the old prefix, every one in the ledger by its absolute path.
    func testAFolderMoveWithNoRenamedFinalsMovesEveryLedgerEntry() throws {
        let names = ["Juniper-a.png", "Juniper-a-bw.png", "Stock/Juniper-b.png", "Other.png", "Juniper-c.png", "Juniper-d.png", "Forest-Cabin-Elba-d.png"]
        for name in names { box.ledger[finals.path + "/" + name] = ["v": [4, 100], "ok": true, "pid": "PID-" + name] }
        let randoms = ShootRename.Request(photoshoot: id, oldName: "Randoms", newName: "Nova Nights - Randoms", folderName: "Forest Cabin Elba",
                                          shootFolder: icloud, finals: finals, workbench: bench.path, vault: vault.path, settings: settings)
        var run = try newPlan(nil, randoms)
        XCTAssertTrue(run.journal.files.isEmpty, "no final carries the prefix Randoms-")
        XCTAssertEqual(drive(&run), .finished)
        let newFinals = newShoot().appending(path: "Finals")
        for name in names {
            XCTAssertEqual(box.ledger[newFinals.path + "/" + name]?["pid"] as? String, "PID-" + name, name)
            XCTAssertNil(box.ledger[finals.path + "/" + name], name)
        }
        XCTAssertEqual(box.ledger.count, names.count, "moved, never copied")
        XCTAssertEqual(box.maps.count, 1, "the folder's pass only: no file was renamed")
        XCTAssertEqual(run.journal.records[ShootRename.RecordKey.photosLedger.rawValue], "done")
    }

    func testAFolderPrefixThatMatchesNothingIsNotedNotRefused() throws {
        var run = try newPlan(nil, request(noFinals: true))
        XCTAssertEqual(drive(&run), .finished, "an empty ledger is not a failure")
        XCTAssertTrue(run.journal.notes.contains("The Photos sync had nothing recorded in the old folder, so there was nothing of it to follow."), "\(run.journal.notes)")
    }

    func testThePhotosLedgerAnswerForAFolderPrefix() throws {
        let file = root.appending(path: "map.json")
        let map = PhotosLedger.folderMap(from: "/A/Old", to: "/A/New")
        XCTAssertEqual(map, ["/A/Old/": "/A/New/"], "one spelling when Library.pathKey agrees")
        func ledger(_ answer: ShootRename.PhotosRekey?) -> PhotosLedger { PhotosLedger(rekey: { _ in answer }) }
        XCTAssertEqual(ledger(.init(rekeyed: 29, missing: [], taken: [], ledger: [:])).run(map, file: file), .moved(.init(count: 29)), "29 moved by the prefix")
        XCTAssertEqual(ledger(.init(rekeyed: 0, missing: ["/A/Old/"], taken: [], ledger: [:])).run(map, file: file),
                       .moved(.init(count: 0, folderEmpty: true)), "nothing under it: accepted, said")
        let both = PhotosLedger.folderMap(from: "/private/var/x/Old", to: "/private/var/x/New")
        XCTAssertEqual(both, ["/private/var/x/Old/": "/private/var/x/New/", "/var/x/Old/": "/var/x/New/"])
        XCTAssertEqual(ledger(.init(rekeyed: 3, missing: ["/var/x/Old/"], taken: [], ledger: [:])).run(both, file: file), .moved(.init(count: 3)),
                       "one spelling matched: the folder was not empty")
        XCTAssertEqual(ledger(.init(rekeyed: 1, missing: [], taken: ["/A/New/x.jpg"], ledger: [:])).run(map, file: file), .failed(.taken(["/A/New/x.jpg"])))
        XCTAssertEqual(ledger(.init(rekeyed: 0, missing: [], taken: [], ledger: [:])).run(["/A/Old/x.jpg": "/A/Old/y.jpg"], file: file), .failed(.unconfirmed(1)),
                       "an exact path still needs its Photos id back")
        XCTAssertEqual(ledger(nil).run(map, file: file), .failed(.notRun))
        XCTAssertEqual(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: String], map, "the file the sync reads")
        XCTAssertEqual(ledger(nil).run([:], file: root.appending(path: "none.json")), .moved(.init()), "an empty map runs nothing")
        XCTAssertFalse(fm.fileExists(atPath: root.appending(path: "none.json").path))
    }

    /// The sync's own rekey (finals_photos_sync.py, read only here) on a fixture ledger in this test's temporary folder
    /// (FPS_STATE_DIR), never the real one: the renamed files' pass, then the folder's. LT_PHOTOS_SYNC_SCRIPT names the script.
    func testTheRealSyncRekeysAFixtureLedgerForRenamedFinalsAndTheFolder() throws {
        let path = ProcessInfo.processInfo.environment["LT_PHOTOS_SYNC_SCRIPT"] ?? ""
        let script = URL(fileURLWithPath: path)
        try XCTSkipUnless(!path.isEmpty && fm.fileExists(atPath: path), "set LT_PHOTOS_SYNC_SCRIPT to the sync's finals_photos_sync.py")
        let state = root.appending(path: "fps-state", directoryHint: .isDirectory)
        try fm.createDirectory(at: state, withIntermediateDirectories: true)
        let names = ["Juniper-a.png", "Juniper-a-bw.png", "Stock/Juniper-b.png", "Other.png"]
        var fixture: [String: Any] = [:]
        for name in names { fixture[finals.path + "/" + name] = ["v": [4, 100], "ok": true, "pid": "PID-" + name] }
        try JSONSerialization.data(withJSONObject: fixture).write(to: state.appending(path: "ledger.json"))
        var real = seams()
        real.photosRekey = { url in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            process.arguments = ["-I", script.path, "--rekey", url.path, "--caller-holds-lock"]
            process.environment = ["FPS_STATE_DIR": state.path, "FPS_LOG_DIR": state.path, "HOME": state.path]
            let out = Pipe()
            process.standardOutput = out
            guard (try? process.run()) != nil else { return nil }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0, let line = String(decoding: data, as: UTF8.self).split(separator: "\n").last,
                  let json = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { return nil }
            return ShootRename.parsePhotosRekey(json)
        }
        var run = try newPlan(real)
        XCTAssertEqual(drive(&run), .finished)
        let after = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: state.appending(path: "ledger.json"))) as? [String: [String: Any]])
        let newFinals = newShoot().appending(path: "Finals").path
        XCTAssertEqual(Set(after.keys), Set(["Forest-Cabin-Elba-a.png", "Forest-Cabin-Elba-a-bw.png", "Stock/Forest-Cabin-Elba-b.png", "Other.png"].map { newFinals + "/" + $0 }))
        XCTAssertEqual(after[newFinals + "/Forest-Cabin-Elba-a.png"]?["pid"] as? String, "PID-Juniper-a.png", "pid kept")
        XCTAssertEqual(after[newFinals + "/Other.png"]?["pid"] as? String, "PID-Other.png", "an unrenamed final follows the folder")
    }

    // MARK: Finals recorded as the photoshoot's own folder (older photoshoots such as Nova Nights - Part One)

    func testFinalsRecordedAsThePhotoshootFolderRenameOnlyLooseFinalsAndItsFinalsSubfolder() throws {
        for folder in ["Collages", "Stock"] { try fm.createDirectory(at: icloud.appending(path: folder), withIntermediateDirectories: true) }
        try Data("xxxx".utf8).write(to: icloud.appending(path: "Juniper-x.png"))
        try Data("col".utf8).write(to: icloud.appending(path: "Collages/Juniper-col.png"))
        try Data("stock".utf8).write(to: icloud.appending(path: "Stock/Juniper-s.png"))
        try Data("xxxx".utf8).write(to: vault.appending(path: "Finals/Juniper-x.png"))
        var record = try XCTUnwrap(JSONFile.read(icloud.appending(path: PhotoshootRecord.fileName)))
        record["finalsPath"] = icloud.path
        try write(record, to: icloud.appending(path: PhotoshootRecord.fileName))
        var r = request(folderName: "Juniper")
        r.finals = icloud

        var run = try newPlan(nil, r)
        XCTAssertEqual(run.journal.files.map(\.from), ["Finals/Juniper-a-bw.png", "Finals/Juniper-a.png", "Juniper-x.png"],
                       "loose finals and the Finals subfolder only: never Collages, Stock beside them, or deeper")
        XCTAssertEqual(run.journal.vaultFinals, vault.appending(path: "Finals").path, "where the Vault copy keeps them, not a folder named after the photoshoot")
        XCTAssertEqual(drive(&run), .finished)

        XCTAssertTrue(fm.fileExists(atPath: icloud.appending(path: "Collages/Juniper-col.png").path))
        XCTAssertTrue(fm.fileExists(atPath: icloud.appending(path: "Stock/Juniper-s.png").path))
        XCTAssertTrue(fm.fileExists(atPath: finals.appending(path: "Stock/Juniper-b.png").path))
        XCTAssertTrue(fm.fileExists(atPath: icloud.appending(path: "Forest-Cabin-Elba-x.png").path))
        XCTAssertTrue(fm.fileExists(atPath: finals.appending(path: "Forest-Cabin-Elba-a.png").path))
        XCTAssertTrue(fm.fileExists(atPath: vault.appending(path: "Finals/Forest-Cabin-Elba-x.png").path), "the Vault's loose final is renamed too")
        XCTAssertFalse(fm.fileExists(atPath: vault.appending(path: "Juniper/Forest-Cabin-Elba-x.png").path))
    }

    func testANormalFinalsFolderGoesToTheVaultsFinalsWhateverItIsCalled() {
        XCTAssertEqual(VaultCopy.vaultFinalsName(URL(fileURLWithPath: "/x/Juniper/Finals")), "Finals")
        XCTAssertEqual(VaultCopy.vaultFinalsName(URL(fileURLWithPath: "/x/Juniper")), "Finals")
        XCTAssertEqual(VaultCopy.vaultFinalsName(URL(fileURLWithPath: "/x/Juniper/V2 Finals")), "V2 Finals")
    }

    // MARK: LT-RENAME-UI part B: no Finals, name only, refusals kept

    func testAPhotoshootWithNoFinalsStillRenamesItsNameRecordsAndFolders() throws {
        var run = try newPlan(nil, request(noFinals: true))
        XCTAssertEqual(Set(run.journal.folders.keys), ["F1", "F3", "F7"], "folder moves only")
        XCTAssertTrue(run.journal.files.isEmpty)
        XCTAssertNil(run.journal.vaultFinals)
        XCTAssertTrue(run.journal.notes.contains("This photoshoot has no Finals folder, so no finals were renamed."))
        XCTAssertEqual(drive(&run), .finished)
        XCTAssertFalse(fm.fileExists(atPath: icloud.path))
        XCTAssertTrue(fm.fileExists(atPath: root.appending(path: "RAW Workbench/IL/Forest Cabin Elba/5DM01001.CR2").path))
        XCTAssertTrue(fm.fileExists(atPath: root.appending(path: "Vault/IL/Forest Cabin Elba/Originals/5DM01001.CR2").path))
        XCTAssertTrue(fm.fileExists(atPath: newShoot().appending(path: "Finals/Juniper-a.png").path), "no final renamed")
        let r = try record()
        XCTAssertEqual(r["name"] as? String, "Forest Cabin (Elba)")
        XCTAssertEqual(r["aliases"] as? [String], ["Juniper"])
        XCTAssertTrue(box.trashed.isEmpty)
        XCTAssertNotNil(run.journal.map)
    }

    func testANameOnlyChangeMovesNoFolderAndRenamesTheFinalsInPlace() throws {
        seedLedger()
        var run = try newPlan(nil, request(folderName: "Juniper"))
        XCTAssertTrue(run.journal.folders.isEmpty, "the folder name stays")
        XCTAssertEqual(run.journal.files.count, 3)
        XCTAssertEqual(drive(&run), .finished)
        for folder in [icloud!, bench!, vault!] { XCTAssertTrue(fm.fileExists(atPath: folder.path), folder.path) }
        XCTAssertFalse(fm.fileExists(atPath: newShoot().path))
        XCTAssertTrue(fm.fileExists(atPath: finals.appending(path: "Forest-Cabin-Elba-a.png").path))
        XCTAssertTrue(fm.fileExists(atPath: vault.appending(path: "Finals/Forest-Cabin-Elba-a.png").path), "the Vault's finals too")
        let r = try XCTUnwrap(JSONFile.read(icloud.appending(path: PhotoshootRecord.fileName)))
        XCTAssertEqual(r["name"] as? String, "Forest Cabin (Elba)")
        XCTAssertEqual(r["finalsPath"] as? String, finals.path)
        XCTAssertEqual(box.ledger[finals.path + "/Forest-Cabin-Elba-a.png"]?["pid"] as? String, "PID-Juniper-a.png")
        XCTAssertEqual(box.maps.count, 1, "the files' pass only")
        XCTAssertEqual(box.trashed.count, 3, "checked against the Vault and trashed as before")
    }

    func testANameOnlyChangeWithNothingToFollowSkipsThePhotosStepAndItsLock() throws {
        var run = try newPlan(nil, request(folderName: "Juniper", noFinals: true))
        XCTAssertEqual(run.journal.records[ShootRename.RecordKey.photosLedger.rawValue], "skipped")
        XCTAssertTrue(run.journal.folders.isEmpty)
        let sync = PhotosSyncLock(folder: root.appending(path: "fps"))
        XCTAssertTrue(sync.take())
        defer { sync.release() }
        XCTAssertEqual(drive(&run), .finished, "the sync holding its lock doesn't matter: nothing needs it")
        XCTAssertTrue(box.maps.isEmpty)
        XCTAssertEqual(JSONFile.read(icloud.appending(path: PhotoshootRecord.fileName))?["name"] as? String, "Forest Cabin (Elba)")
    }

    func testTheSameNameAndFolderIsRefusedAndACaseOnlyFolderKeepsItsName() throws {
        XCTAssertEqual(ShootRename.plan(request(newName: "Juniper", folderName: "Juniper"), seams: seams()).refusal,
                       "The photoshoot is called Juniper and its folder Juniper already, so nothing would change.")
        let journal = try XCTUnwrap(ShootRename.plan(request(folderName: "juniper"), seams: seams()).journal)
        XCTAssertTrue(journal.folders.isEmpty)
        XCTAssertEqual(journal.folderName, "Juniper")
        XCTAssertTrue(journal.notes.contains("The folder name differs only in case, so the folder keeps the name Juniper."))
    }

    func testThePlanStillRefusesLightroomAndFilesInICloud() throws {
        var dataless = seams()
        dataless.dataless = { _ in true }
        XCTAssertTrue(ShootRename.plan(request(), seams: dataless).refusal?.contains("is still in iCloud") == true)
        try Data("{}".utf8).write(to: icloud.appending(path: Lightroom.fileName))
        XCTAssertEqual(ShootRename.plan(request(folderName: "Juniper"), seams: seams()).refusal, PhotoshootRecord.sentToLightroomRefusal)
    }

    // MARK: LT-RENAME-UI: progress by step

    func testTheProgressNamesEachStepWithItsCounts() throws {
        XCTAssertEqual(ShootRenameWords.progress(.copy, done: 126, of: 126), "Copying finals 126 of 126")
        XCTAssertEqual(ShootRenameWords.checkingHashes(3, of: 126), "Checking hashes 3 of 126")
        XCTAssertEqual(ShootRenameWords.progress(.records), "Updating records")
        XCTAssertEqual(ShootRenameWords.progress(.f1), "Renaming the RAW Workbench folder")
        XCTAssertEqual(ShootRenameWords.progress(.f3), "Renaming the iCloud folder")
        XCTAssertEqual(ShootRenameWords.progress(.f6), "Updating the Photos record")
        XCTAssertEqual(ShootRenameWords.progress(.f7), "Renaming the Vault folder")
        XCTAssertEqual(ShootRenameWords.settling(minutesLeft: 7), "Waiting for iCloud to settle (7 min left)")
        XCTAssertEqual(ShootRenameWords.progress(.trash, done: 40, of: 126), "Moving the old finals to the Trash 40 of 126")
        XCTAssertEqual(ShootRenameWords.progress(.finished), "Done")

        seedLedger()
        var timed = seams()
        timed.settle = { left in left(7) }
        var run = try newPlan(timed)
        let box = box
        run.status = { box.statuses.append($0) }
        XCTAssertEqual(drive(&run), .finished)
        for expected in ["Copying finals 1 of 3", "Checking hashes 3 of 3", "Updating records", "Renaming the RAW Workbench folder", "Renaming the iCloud folder",
                         "Updating the Photos record", "Renaming the Vault folder", "Waiting for iCloud to settle (7 min left)",
                         "Moving the old finals to the Trash 3 of 3", "Done"] {
            XCTAssertTrue(box.statuses.contains(expected), "\(expected) in \(box.statuses)")
        }
        XCTAssertEqual(box.statuses.last, "Done")
        var shown = run.journal
        shown.state = .running
        XCTAssertEqual(ShootRenameWords.line(shown, running: true, status: "Copying finals 126 of 126"),
                       "Renaming the photoshoot \u{201C}Juniper\u{201D} to \u{201C}Forest Cabin (Elba)\u{201D}: Copying finals 126 of 126")
    }

    // MARK: LT-RENAME-UI: the prefix's hyphens

    func testHyphenRunsCollapseInThePrefixAndTheOldSpellingIsStillRecognised() {
        XCTAssertEqual(ExportFileName.shootPrefix("Nova Nights - Part One"), "Nova-Nights-Part-One-")
        XCTAssertEqual(ExportFileName.shootPrefixes("Nova Nights - Part One"), ["Nova-Nights---Part-One-", "Nova-Nights-Part-One-"])
        XCTAssertEqual(ExportFileName.shootPrefix("Forest Cabin (Elba)"), "Forest-Cabin-Elba-", "unchanged")
        XCTAssertEqual(ExportFileName.shootPrefixes("Forest Cabin (Elba)"), ["Forest-Cabin-Elba-"])
        XCTAssertEqual(ExportFileName.shootPrefix(" - "), "", "hyphens alone are no prefix")
        XCTAssertTrue(ExportFileName.hasShootPrefix("Nova-Nights---Part-One-5DM3", shoot: "Nova Nights - Part One"), "the spelling recorded before")
        XCTAssertTrue(ExportFileName.hasShootPrefix("nova-nights-part-one-5DM3", shoot: "Nova Nights - Part One"))
        XCTAssertEqual(ExportFileName.shootStem("Nova-Nights---Part-One-5DM3", shoot: "Nova Nights - Part One"), "Nova-Nights---Part-One-5DM3", "never doubled")
        XCTAssertEqual(ExportFileName.shootStem("5DM3", shoot: "Nova Nights - Part One"), "Nova-Nights-Part-One-5DM3")
        XCTAssertEqual(ExportFileName.prefix(typed: "Nova Nights - Part One", stem: "5DM3", shoot: "Nova Nights - Part One"), "Nova Nights - Part One",
                       "the name typed as the prefix is not put twice")
        let prefix = ShootRename.Prefix(old: ExportFileName.shootPrefixes("Nova Nights - Part One"), new: "Nova-Nights-First-Light-")
        XCTAssertEqual(ShootRename.renamed("Nova-Nights---Part-One-x.jpg", prefix: prefix), "Nova-Nights-First-Light-x.jpg")
        XCTAssertEqual(ShootRename.renamed("Nova-Nights-Part-One-x.jpg", prefix: prefix), "Nova-Nights-First-Light-x.jpg")
    }
}
