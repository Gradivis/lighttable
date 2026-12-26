//
//  VaultReportTests.swift
//  LightTableTests
//
//  BATCH6: the Vault page's report, read only. Every drive is a fake one under a unique temporary folder, described by
//  a fake VolumeProbe (as AlphaSixtyThreeVaultTests); nothing real is touched and nothing is deleted here.
//

import XCTest

@MainActor
final class VaultReportTests: XCTestCase {
    private var root: URL!
    private var volumes: URL!
    private var vault: URL!
    private var trash: URL!
    private let fm = FileManager.default
    private var mounted: [String: VolumeFacts] = [:]

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableVaultReport/\(UUID().uuidString)", directoryHint: .isDirectory)
        volumes = root.appending(path: "Volumes", directoryHint: .isDirectory)
        vault = volumes.appending(path: "Test Vault 512", directoryHint: .isDirectory)
        trash = root.appending(path: "Stand-in Trash", directoryHint: .isDirectory)
        for folder in [volumes!, trash!, root.appending(path: "Photography/Fixture Studio"), root.appending(path: "Bench")] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        mounted = [root.appending(path: "boot").path: VolumeFacts(mountPoint: "/", uuid: "BOOT", isLocal: true)]
        Ingest.chunk = 1 << 20
    }

    override func tearDownWithError() throws {
        Ingest.chunk = 4 << 20
    }

    private var probe: VolumeProbe {
        let facts = mounted
        return VolumeProbe(volumesRoot: volumes, bootRoot: root.appending(path: "boot"), facts: { facts[$0.path] })
    }

    private func plugIn() throws {
        try fm.createDirectory(at: vault.appending(path: "Fixture Studio"), withIntermediateDirectories: true)
        mounted[vault.path] = VolumeFacts(mountPoint: vault.path, uuid: "VAULT-1", isLocal: true)
    }

    private func unplug(_ library: Library) {
        mounted[vault.path] = nil
        library.volumeProbe = probe
    }

    private func library() -> Library {
        let registry = PersonaRegistry(folder: root.appending(path: "Settings/Registry-\(UUID().uuidString)"), keys: KeyStore.memory().store)
        var p = registry.add(name: "Fixture Studio", id: "fx-studio")
        p.finalsFolder = FolderRef(root.appending(path: "Photography/Fixture Studio"))
        p.photoDumpFolder = FolderRef(root.appending(path: "Bench"))
        registry.update(p)
        let library = Library(persist: false, showDemo: false, personas: registry,
                              places: StoragePlaces(folder: root.appending(path: "Settings/\(UUID().uuidString)")))
        library.volumeProbe = probe
        return library
    }

    private func shoot(in library: Library) throws -> Photoshoot {
        let p = try XCTUnwrap(library.personas.persona("fx-studio"))
        let (record, _) = try library.createPhotoshootWithGallery(PhotoshootPlan.make(name: "Rooftops", kind: .portfolio, persona: p, client: nil, places: library.places))
        let shoot = try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
        let card = root.appending(path: "Card", directoryHint: .isDirectory)
        var files: [URL] = []
        for n in 1...2 {
            let url = card.appending(path: String(format: "DCIM/100TEST/IMG_%04d.CR2", n))
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data((0..<(200_000 + n)).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ n) }).write(to: url)
            files.append(url)
        }
        XCTAssertEqual(Ingest.run(files, from: card, into: shoot).copied.count, 2)
        return library.photoshoot(shoot.id) ?? shoot
    }

    private var seams: BackupSeams {
        var s = BackupSeams()
        s.copy.discard = { [trash] url in try? FileManager.default.moveItem(at: url, to: trash!.appending(path: UUID().uuidString + "-" + url.lastPathComponent)) }
        return s
    }

    /// Every file and folder under the fixture's root, with its size and modification time.
    private func snapshot() -> [String: String] {
        var out: [String: String] = [:]
        guard let walk = fm.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]) else { return out }
        for case let url as URL in walk {
            let v = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            out[url.path] = "\(v?.fileSize ?? -1)|\(v?.contentModificationDate?.timeIntervalSince1970 ?? 0)"
        }
        return out
    }

    private func backedUp() async throws -> (Library, Photoshoot) {
        try plugIn()
        let library = library()
        XCTAssertNil(library.places.setPhotographyVault(vault, probe: probe))
        let shoot = try shoot(in: library)
        XCTAssertNil(library.startBackup(shoot, seams: seams))
        await library.backupJob(for: shoot)?.finished()
        return (library, library.photoshoot(shoot.id) ?? shoot)
    }

    // MARK: Read from the records

    func testNothingBackedUpWhileTheVaultIsAwayIsSaidAndNothingIsMadeOrWritten() throws {
        let library = library()
        XCTAssertNil(library.places.setPhotographyVault(vault, probe: probe))
        let shoot = try shoot(in: library)
        let before = snapshot()

        let input = library.vaultReportInput(shoot)
        XCTAssertFalse(input.vaultOnline)
        let report = VaultReport.read(input)

        XCTAssertEqual(report.originals, 2)
        XCTAssertEqual(report.copies, [])
        XCTAssertEqual(report.overall, .notBackedUp)
        XCTAssertEqual(report.statusLine, "Originals not backed up")
        XCTAssertEqual(report.sync, .offline)
        XCTAssertEqual(report.originalsLines.first, "No: no full copy of the 2 files")
        XCTAssertEqual(snapshot(), before, "nothing made, changed or written anywhere")
        XCTAssertFalse(fm.fileExists(atPath: vault.path), "nothing made under /Volumes")
    }

    func testABackupToTheVaultIsOneCopyThereAndAnUnsentSidecarIsOutOfDate() async throws {
        let (library, shoot) = try await backedUp()
        var report = VaultReport.read(library.vaultReportInput(shoot))
        let copy = try XCTUnwrap(report.vaultCopy)
        XCTAssertEqual(copy.name, PhotographyVault.name)
        XCTAssertEqual(copy.verified, 2)
        XCTAssertEqual(copy.total, 2)
        XCTAssertEqual(report.fullCopies, 1)
        XCTAssertNotNil(copy.last, "when a file last reached it, from backups.json")
        XCTAssertTrue(copy.path.hasSuffix("Fixture Studio/Rooftops/Originals"))
        XCTAssertEqual(report.sync, .compared(sidecars: [], finals: [], catalog: []))
        XCTAssertEqual(report.overall, .inSync)
        XCTAssertNil(report.sentAt)

        // An edit's sidecar beside an original in the RAW Workbench, never sent to the Vault.
        let workbench = URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true)
        let original = try XCTUnwrap(OriginalsIndex.read(in: shoot.folder).keys.sorted().first)
        let xmp = workbench.appending(path: (original as NSString).deletingPathExtension + ".xmp")
        try Data("<x:xmpmeta/>".utf8).write(to: xmp)
        let before = snapshot()
        report = VaultReport.read(library.vaultReportInput(shoot))
        XCTAssertEqual(report.sync, .compared(sidecars: ["Originals/" + (original as NSString).deletingPathExtension + ".xmp"], finals: [], catalog: []))
        XCTAssertEqual(report.overall, .outOfDate)
        XCTAssertEqual(report.statusLine, "1 file out of date")
        XCTAssertEqual(report.outOfDate.count, 1)
        XCTAssertEqual(snapshot(), before, "the comparison writes nothing, here or on the Vault")
    }

    func testWithTheVaultEjectedTheLastRecordsShowAndTheVaultIsNotRead() async throws {
        let (library, shoot) = try await backedUp()
        unplug(library)
        let input = library.vaultReportInput(shoot)
        XCTAssertFalse(input.vaultOnline)
        let report = VaultReport.read(input)
        XCTAssertEqual(report.fullCopies, 1, "the copy is still recorded")
        XCTAssertEqual(report.sync, .offline)
        XCTAssertEqual(report.overall, .unchecked)
        XCTAssertEqual(report.statusLine, "Backed up; Vault offline, so the sync was not checked")
        XCTAssertEqual(report.syncLines, ["Not checked: the Photography Vault is offline", "Last known: finals never sent"])
    }

    func testFinalsNotSentAndSentAreReadFromTheRecord() async throws {
        let (library, shoot) = try await backedUp()
        let finals = URL(fileURLWithPath: shoot.record.finalsPath, isDirectory: true)
        try fm.createDirectory(at: finals, withIntermediateDirectories: true)
        try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: finals.appending(path: "Rooftops-1.jpg"))
        unplug(library)
        var report = VaultReport.read(library.vaultReportInput(shoot))
        XCTAssertEqual(report.finals, 1)
        XCTAssertEqual(report.overall, .finalsNotSent)
        XCTAssertEqual(report.finalsLines, ["No: 1 file in Finals not sent"])

        let sent = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertNil(PhotoshootRecord.setComplete(sent, catalogPending: true, in: shoot.folder))
        library.reloadPhotoshoots()
        report = VaultReport.read(library.vaultReportInput(library.photoshoot(shoot.id) ?? shoot))
        XCTAssertEqual(report.sentAt, sent)
        XCTAssertTrue(report.catalogPending)
        XCTAssertEqual(report.finalsLines.first, "Yes: first sent and marked Complete " + VaultPageWords.date(sent))
        XCTAssertEqual(report.overall, .unchecked, "sent, and the Vault is away")
    }

    // MARK: The pure parts

    func testTheVaultCopysChangedFilesAreSortedByKind() {
        XCTAssertEqual(VaultReport.classified(["Finals/a.jpg", "Originals/IMG_1.xmp", LightroomCatalogue.folderName + "/Lightroom/x.lrcat", "V1 Finals/b.jpg"]),
                       .compared(sidecars: ["Originals/IMG_1.xmp"], finals: ["Finals/a.jpg", "V1 Finals/b.jpg"],
                                 catalog: [LightroomCatalogue.folderName + "/Lightroom/x.lrcat"]))
    }

    /// 207-B: a photoshoot of 1000 originals whose Lightroom catalog (3000 preview and data files) is not on the Vault, with
    /// a final both stale and different there, reads as 1000 sidecars + 1 catalog + 1 stale final, never 4000+.
    func testAThousandOriginalsAreNotCountedMoreThanOncePerThing() {
        let sidecars = (1...1000).map { "Originals/IMG_\($0).NEF.xmp" }
        let catalog = (1...3000).map { LightroomCatalogue.folderName + "/Lightroom/Previews.lrdata/\($0).lrprev" }
        var report = VaultReport()
        report.originals = 1000
        report.copies = [.init(name: "V", path: "", verified: 1000, total: 1000, failed: 0, last: nil, isVault: true, isAlternate: false)]
        report.sentAt = Date()
        report.staleFinals = ["IMG_7.jpg"]
        report.sync = VaultReport.classified(sidecars + catalog + ["Finals/IMG_7.jpg", "Finals/IMG_8.jpg", "V2 Finals/IMG_7.jpg"])
        XCTAssertEqual(report.vaultChanged.count, 1000 + 1 + 1, "sidecars, the one other changed final, and the catalog once")
        XCTAssertEqual(report.outOfDate.count, 1000 + 1 + 1 + 1, "plus the stale final once")
        XCTAssertEqual(report.vaultChanged.filter { $0.contains("IMG_7.jpg") }, [], "the stale final is the stale list's")
        XCTAssertTrue(report.vaultChanged.contains(VaultPageWords.catalogUnit(files: 3000)))
        XCTAssertEqual(report.statusLine, "\(1_003.formatted()) files out of date")
    }

    func testTheOverviewCardsReadOnlineOfflineSizeAndSpaceLeft() {
        let fake: (URL) -> (total: Int64?, free: Int64?) = { _ in (2_000_000_000_000, 500_000_000_000) }
        let online = VaultCards.read(vault: URL(fileURLWithPath: "/Volumes/Test"), online: true, capacity: fake)
        XCTAssertEqual(online.cards.map(\.title), ["Vault", "Total size", "Space left"])
        XCTAssertEqual(online.cards.map(\.value), ["Online", IngestJob.bytes(2_000_000_000_000), IngestJob.bytes(500_000_000_000)])
        XCTAssertFalse(online.cards[0].warn)
        var asked = false
        let offline = VaultCards.read(vault: URL(fileURLWithPath: "/Volumes/Test"), online: false) { _ in asked = true; return (1, 1) }
        XCTAssertFalse(asked, "an offline Vault's volume is never asked")
        XCTAssertEqual(offline.cards.map(\.value), ["Offline", "Not known", "Not known"])
        XCTAssertTrue(offline.cards[0].warn)
        XCTAssertEqual(VaultCards.read(vault: nil, online: true, capacity: fake).cards.map(\.value), ["Not set up", "Not known", "Not known"])
    }

    func testAnUnchangedCatalogAddsNothing() {
        var report = VaultReport()
        report.sync = .compared(sidecars: [], finals: [], catalog: [])
        XCTAssertEqual(report.outOfDate, [])
        XCTAssertEqual(VaultReport.finalsKey("V1 Finals/x.jpg"), "x.jpg")
        XCTAssertEqual(VaultReport.finalsKey("Collages/x.jpg"), "Collages/x.jpg")
    }

    func testTheOverviewPutsWhatNeedsAttentionFirst() {
        var notBacked = VaultReport(); notBacked.originals = 3
        var partly = VaultReport(); partly.originals = 3
        partly.copies = [.init(name: "V", path: "", verified: 1, total: 3, failed: 0, last: nil, isVault: true, isAlternate: false)]
        var good = VaultReport(); good.originals = 3
        good.copies = [.init(name: "V", path: "", verified: 3, total: 3, failed: 0, last: nil, isVault: true, isAlternate: false)]
        good.sync = .compared(sidecars: [], finals: [], catalog: [])
        var stale = good; stale.staleFinals = ["a.jpg"]
        XCTAssertEqual([notBacked, partly, stale, good].map(\.overall), [.notBackedUp, .partlyBackedUp, .outOfDate, .inSync])
        XCTAssertEqual(partly.statusLine, "Originals partly backed up: 1 of 3")
        let rows: [(String, VaultReport?)] = [("Good", good), ("Waiting", nil), ("Stale", stale), ("None", notBacked), ("Partly", partly)]
        XCTAssertEqual(VaultReport.sorted(rows) { $0 }.map(\.0), ["None", "Partly", "Stale", "Good", "Waiting"])
    }

    func testTheWordsKeepTheHouseRules() {
        var r = VaultReport(); r.originals = 2
        r.copies = [.init(name: "V", path: "/x/Originals", verified: 2, total: 2, failed: 1, last: .now, isVault: true, isAlternate: false)]
        r.sync = .offline
        let text = ([r.statusLine] + r.originalsLines + r.finalsLines + r.syncLines + [VaultPageWords.overviewHelp, VaultPageWords.stageHelp,
                    VaultPageWords.readOnly, VaultPageWords.vaultOffline, VaultPageWords.noVault]).joined(separator: "\n")
        XCTAssertFalse(text.lowercased().replacingOccurrences(of: "photoshoot", with: "").contains("shoot"))
        XCTAssertNil(text.range(of: "\\bimport\\b", options: [.regularExpression, .caseInsensitive]))
        XCTAssertFalse(text.contains("\u{2014}"))
    }
}
