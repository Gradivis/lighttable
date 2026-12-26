//
//  AlphaSixtySevenTests.swift
//  LightTableTests
//
//  Alpha 67 (docs/adr/0012): after Remove, the optional move of a photoshoot's folders to
//  the Trash. Every drive is a fake one under a unique temporary folder (VolumeProbe), and the Trash is a recorder
//  that moves into a stand-in folder of the test's own; the real Trash is never reached. Nothing is deleted here.
//

import XCTest

/// The stand-in Trash: records each folder and moves it into the test's own folder; `failing` throws instead.
private final class FakeTrash {
    let folder: URL
    var moved: [URL] = []
    var failing: Set<String> = []

    init(_ folder: URL) { self.folder = folder }

    var closure: (URL) throws -> Void {
        { [self] url in
            if failing.contains(url.standardizedFileURL.path) { throw BatchDelete.Refused(errorDescription: "the stand-in refused it") }
            try FileManager.default.moveItem(at: url, to: folder.appending(path: UUID().uuidString + "-" + url.lastPathComponent))
            moved.append(url.standardizedFileURL)
        }
    }
}

@MainActor
final class AlphaSixtySevenTests: XCTestCase {
    private var root: URL!
    private var volumes: URL!
    private var vault: URL!
    private var standIn: URL!
    private let fm = FileManager.default
    private var mounted: [String: VolumeFacts] = [:]

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableAlpha67/\(UUID().uuidString)", directoryHint: .isDirectory)
        volumes = root.appending(path: "Volumes", directoryHint: .isDirectory)
        vault = volumes.appending(path: "Test Vault 256", directoryHint: .isDirectory)
        standIn = root.appending(path: "Stand-in Trash", directoryHint: .isDirectory)
        for folder in [volumes!, standIn!, root.appending(path: "Photography/Fixture Studio"), root.appending(path: "Bench")] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        mounted = [root.appending(path: "boot").path: VolumeFacts(mountPoint: "/", uuid: "BOOT", isLocal: true)]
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

    private var backupSeams: BackupSeams {
        var s = BackupSeams()
        s.copy.discard = { [standIn] url in try? FileManager.default.moveItem(at: url, to: standIn!.appending(path: UUID().uuidString + "-" + url.lastPathComponent)) }
        return s
    }

    private func write(_ text: String, _ url: URL) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func registration(of shoot: Photoshoot) -> Registration {
        Registration(kind: .photoshoot, path: Library.pathKey(shoot.folder), state: .listed)
    }

    /// A photoshoot with two originals ingested (and backed up to the fake Vault when asked), a final, an XMP and a
    /// preview, already removed from the listing.
    private func removedShoot(_ library: Library, name: String = "Rooftops", backedUp: Bool = true) async throws -> Photoshoot {
        if library.places.photographyVault == nil {
            try fm.createDirectory(at: vault.appending(path: "Fixture Studio"), withIntermediateDirectories: true)
            mounted[vault.path] = VolumeFacts(mountPoint: vault.path, uuid: "VAULT-1", isLocal: true)
            library.volumeProbe = probe
            XCTAssertNil(library.places.setPhotographyVault(vault, probe: probe))
        }
        let p = try XCTUnwrap(library.personas.persona("fx-studio"))
        let (record, _) = try library.createPhotoshootWithGallery(PhotoshootPlan.make(name: name, kind: .portfolio, persona: p, client: nil, places: library.places))
        var shoot = try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
        let card = root.appending(path: "Card-\(name)", directoryHint: .isDirectory)
        var files: [URL] = []
        for n in 1...2 {
            let url = card.appending(path: String(format: "DCIM/100TEST/IMG_%04d.CR2", n))
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data((0..<(100_000 + n)).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ n) }).write(to: url)
            files.append(url)
        }
        XCTAssertEqual(Ingest.run(files, from: card, into: shoot).copied.count, 2)
        if backedUp {
            XCTAssertNil(library.startBackup(shoot, seams: backupSeams))
            await library.backupJob(for: shoot)?.finished()
            await library.endedRefresh?.value
        }
        shoot = try XCTUnwrap(library.photoshoot(shoot.id))
        try write("final one", URL(fileURLWithPath: shoot.record.finalsPath).appending(path: "IMG_0001.jpg"))
        try write("<x:xmpmeta/>", URL(fileURLWithPath: shoot.record.photoDumpPath).appending(path: "IMG_0001.xmp"))
        try write("preview", PreviewCache.folder(for: shoot).appending(path: "IMG_0001.jpg"))
        XCTAssertNil(library.forget(registration(of: shoot)))
        XCTAssertNil(library.photoshoot(shoot.id), "removed from the listing first")
        // Its Finals gallery is still listed, so Finals is refused until that is removed too.
        let finals = URL(fileURLWithPath: shoot.record.finalsPath)
        if let gallery = library.galleries.first(where: { Library.pathKey($0.folder) == Library.pathKey(finals) }) {
            let listed = await library.filesPlan(shoot)
            XCTAssertEqual(listed.option(.finals).refusal, PhotoshootFilesWords.galleryListed)
            XCTAssertNil(library.forget(Registration(kind: .gallery, path: Library.pathKey(gallery.folder), state: .listed)))
        }
        return shoot
    }

    private func vaultFolder(_ shoot: Photoshoot) -> URL { vault.appending(path: "Fixture Studio/\(shoot.record.name)", directoryHint: .isDirectory) }
    private func exists(_ url: URL) -> Bool { fm.fileExists(atPath: url.path) }
    private func choice(_ ticked: Set<PhotoshootFiles.Place>, card: Bool = false, name: String = "Rooftops") -> PhotoshootFiles.Choice {
        PhotoshootFiles.Choice(ticked: ticked, cardHasPhotos: card, typedName: name)
    }

    // MARK: Default and each tick

    func testTheDefaultMovesNothing() async throws {
        let library = library()
        let shoot = try await removedShoot(library)
        let trash = FakeTrash(standIn)
        let plan = await library.filesPlan(shoot)
        XCTAssertNil(plan.refusal)
        XCTAssertEqual(PhotoshootFiles.Choice().ticked, [], "nothing is ticked to start with")
        XCTAssertNotNil(PhotoshootFiles.confirmRefusal(plan, PhotoshootFiles.Choice(typedName: "Rooftops")))
        let outcome = await library.trashFiles(shoot, PhotoshootFiles.Choice(typedName: "Rooftops"), trash: trash.closure)
        XCTAssertNotNil(outcome.refused)
        XCTAssertEqual(trash.moved, [])
        for url in [URL(fileURLWithPath: shoot.record.photoDumpPath), URL(fileURLWithPath: shoot.record.finalsPath), vaultFolder(shoot)] {
            XCTAssertTrue(exists(url), url.path)
        }
    }

    func testEachTickMovesOnlyItsOwnFolders() async throws {
        let library = library()
        let shoot = try await removedShoot(library)
        let finals = URL(fileURLWithPath: shoot.record.finalsPath).standardizedFileURL
        let previews = PreviewCache.folder(for: shoot).standardizedFileURL
        let dump = URL(fileURLWithPath: shoot.record.photoDumpPath).standardizedFileURL
        let onVault = vaultFolder(shoot).standardizedFileURL

        let trash = FakeTrash(standIn)
        var outcome = await library.trashFiles(shoot, choice([.finals]), trash: trash.closure)
        XCTAssertNil(outcome.refused, outcome.refused ?? "")
        XCTAssertEqual(Set(trash.moved.map(\.path)), Set([finals.path, previews.path]))
        XCTAssertTrue(exists(dump))
        XCTAssertTrue(exists(vaultFolder(shoot)))
        XCTAssertTrue(exists(shoot.folder.appending(path: PhotoshootRecord.fileName)), "photoshoot.json stays")

        trash.moved = []
        outcome = await library.trashFiles(shoot, choice([.workbench]), trash: trash.closure)
        XCTAssertNil(outcome.refused, outcome.refused ?? "")
        XCTAssertEqual(trash.moved.map(\.path), [dump.path])
        XCTAssertTrue(exists(vaultFolder(shoot)))

        trash.moved = []
        outcome = await library.trashFiles(shoot, choice([.vault]), trash: trash.closure)
        XCTAssertNil(outcome.refused, outcome.refused ?? "")
        XCTAssertEqual(trash.moved.map(\.path), [onVault.path])
        XCTAssertEqual(outcome.failures, [])
    }

    func testSizesAreListedForEachFolder() async throws {
        let library = library()
        let shoot = try await removedShoot(library)
        let plan = await library.filesPlan(shoot)
        for place in PhotoshootFiles.Place.allCases {
            let option = plan.option(place)
            XCTAssertNil(option.refusal, "\(place): \(option.refusal ?? "")")
            XCTAssertFalse(option.items.isEmpty, "\(place)")
            for item in option.items {
                XCTAssertGreaterThan(item.files, 0, item.url.path)
                XCTAssertGreaterThan(item.bytes, 0, item.url.path)
                XCTAssertTrue(PhotoshootFilesWords.line(item).contains(item.url.lastPathComponent))
            }
        }
        XCTAssertEqual(plan.option(.workbench).items.first?.files, 3, "two originals and the XMP")
    }

    // MARK: Safeguards

    func testWorkbenchNeedsAVerifiedVaultCopyOrTheCard() async throws {
        let library = library()
        let shoot = try await removedShoot(library, backedUp: false)
        let plan = await library.filesPlan(shoot)
        XCTAssertFalse(plan.vaultHoldsOriginals)
        XCTAssertNotNil(PhotoshootFiles.confirmRefusal(plan, choice([.workbench])))
        let trash = FakeTrash(standIn)
        let refused = await library.trashFiles(shoot, choice([.workbench]), trash: trash.closure)
        XCTAssertNotNil(refused.refused)
        XCTAssertEqual(trash.moved, [])
        XCTAssertNil(PhotoshootFiles.confirmRefusal(plan, choice([.workbench], card: true)))

        let backed = try await removedShoot(library, name: "Harbour")
        let backedPlan = await library.filesPlan(backed)
        XCTAssertTrue(backedPlan.vaultHoldsOriginals)
        XCTAssertNil(PhotoshootFiles.confirmRefusal(backedPlan, choice([.workbench], name: "Harbour")))
        XCTAssertNotNil(PhotoshootFiles.confirmRefusal(backedPlan, choice([.workbench, .vault], name: "Harbour")),
                        "the Vault copy can't vouch for the originals while it goes too")
        XCTAssertNil(PhotoshootFiles.confirmRefusal(backedPlan, choice([.workbench, .vault], card: true, name: "Harbour")))
    }

    func testARelinkedPhotoshootNeverOffersItsOriginals() async throws {
        let library = library()
        var shoot = try await removedShoot(library)
        shoot.record.previousOriginals = [.init(path: root.appending(path: "Old").path, until: .now)]
        let plan = await library.filesPlan(shoot)
        XCTAssertNotNil(plan.option(.workbench).refusal)
        XCTAssertEqual(plan.option(.workbench).items, [])
        let trash = FakeTrash(standIn)
        let outcome = await library.trashFiles(shoot, choice([.workbench], card: true), trash: trash.closure)
        XCTAssertNotNil(outcome.refused)
        XCTAssertEqual(trash.moved, [])
    }

    func testABusyPhotoshootRefusesEverything() async throws {
        let library = library()
        let shoot = try await removedShoot(library)
        library.vaultProgress[shoot.id] = "copying"
        let plan = await library.filesPlan(shoot)
        XCTAssertNotNil(plan.refusal)
        let trash = FakeTrash(standIn)
        let outcome = await library.trashFiles(shoot, choice([.finals]), trash: trash.closure)
        XCTAssertNotNil(outcome.refused)
        XCTAssertEqual(trash.moved, [])
    }

    func testAPhotoshootStillListedRefusesEverything() async throws {
        let library = library()
        let p = try XCTUnwrap(library.personas.persona("fx-studio"))
        let (record, _) = try library.createPhotoshootWithGallery(PhotoshootPlan.make(name: "Listed", kind: .portfolio, persona: p, client: nil, places: library.places))
        let shoot = try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
        let plan = await library.filesPlan(shoot)
        XCTAssertNotNil(plan.refusal)
        let trash = FakeTrash(standIn)
        _ = await library.trashFiles(shoot, choice([.finals], name: "Listed"), trash: trash.closure)
        XCTAssertEqual(trash.moved, [])
    }

    func testAnUnmountedOrWrongVaultRefusesItsCopy() async throws {
        let library = library()
        let shoot = try await removedShoot(library)
        mounted[vault.path] = VolumeFacts(mountPoint: vault.path, uuid: "SOMEONE-ELSE", isLocal: true)
        library.volumeProbe = probe
        var plan = await library.filesPlan(shoot)
        XCTAssertNotNil(plan.option(.vault).refusal)
        XCTAssertEqual(plan.option(.vault).items, [])
        mounted[vault.path] = nil
        library.volumeProbe = probe
        plan = await library.filesPlan(shoot)
        XCTAssertNotNil(plan.option(.vault).refusal)
        let trash = FakeTrash(standIn)
        let outcome = await library.trashFiles(shoot, choice([.vault]), trash: trash.closure)
        XCTAssertNotNil(outcome.refused)
        XCTAssertEqual(trash.moved, [])
    }

    func testAWrongTypedNameRefuses() async throws {
        let library = library()
        let shoot = try await removedShoot(library)
        let trash = FakeTrash(standIn)
        for typed in ["", "rooftops", "Rooftop", " Rooftops"] {
            let outcome = await library.trashFiles(shoot, choice([.finals], name: typed), trash: trash.closure)
            XCTAssertNotNil(outcome.refused, typed)
        }
        XCTAssertEqual(trash.moved, [])
    }

    func testOneFailureIsReportedAndTheOthersStillMove() async throws {
        let library = library()
        let shoot = try await removedShoot(library)
        let finals = URL(fileURLWithPath: shoot.record.finalsPath).standardizedFileURL
        let expected = Set([PreviewCache.folder(for: shoot).standardizedFileURL.path, vaultFolder(shoot).standardizedFileURL.path])
        let trash = FakeTrash(standIn)
        trash.failing = [finals.path]
        let outcome = await library.trashFiles(shoot, choice([.finals, .vault]), trash: trash.closure)
        XCTAssertNil(outcome.refused)
        XCTAssertEqual(outcome.failures.map(\.path), [finals.path])
        XCTAssertTrue(exists(finals))
        XCTAssertEqual(Set(trash.moved.map(\.path)), expected)
        XCTAssertTrue(PhotoshootFilesWords.summary(outcome).contains("1"), PhotoshootFilesWords.summary(outcome))
    }

    // MARK: Never a card, and the card tick never stands in for anything else

    func testNothingOnACardOrInADCIMFolderIsEverOfferedOrMoved() async throws {
        let library = library()
        let card = volumes.appending(path: "EOS_DIGITAL", directoryHint: .isDirectory)
        try fm.createDirectory(at: card.appending(path: "DCIM/100CANON"), withIntermediateDirectories: true)
        mounted[card.path] = VolumeFacts(mountPoint: card.path, uuid: "CARD-1", isLocal: true)
        library.volumeProbe = probe
        try write("raw", card.appending(path: "DCIM/100CANON/IMG_0001.CR2"))
        try write("final", card.appending(path: "Finals/IMG_0001.jpg"))
        let folder = root.appending(path: "Photography/Fixture Studio/OnCard", directoryHint: .isDirectory)
        let record = PhotoshootRecord(id: "on-card", name: "OnCard", kind: .portfolio, persona: "fx-studio", client: nil, created: .now,
                                      finalsPath: card.appending(path: "Finals").path, photoDumpPath: card.appending(path: "DCIM/100CANON").path,
                                      backups: [], galleries: [])
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try record.write(in: folder)
        let shoot = Photoshoot(folder: folder, record: record)

        let plan = await library.filesPlan(shoot)
        for place in PhotoshootFiles.Place.allCases {
            XCTAssertNotNil(plan.option(place).refusal, "\(place)")
            XCTAssertFalse(plan.option(place).items.contains { $0.url.path.hasPrefix(card.path) }, "\(place)")
        }
        let trash = FakeTrash(standIn)
        let outcome = await library.trashFiles(shoot, choice(Set(PhotoshootFiles.Place.allCases), card: true, name: "OnCard"), trash: trash.closure)
        XCTAssertNotNil(outcome.refused)
        XCTAssertEqual(trash.moved, [])
        XCTAssertTrue(exists(card.appending(path: "DCIM/100CANON/IMG_0001.CR2")))
        XCTAssertTrue(exists(card.appending(path: "Finals/IMG_0001.jpg")))

        // The rule itself, for any folder: a card volume, a DCIM folder on the startup disk, and a folder holding one.
        let guarding = VolumeGuard(name: "card", probe: probe)
        let loose = root.appending(path: "Loose/DCIM/101TEST", directoryHint: .isDirectory)
        let holder = root.appending(path: "Holder", directoryHint: .isDirectory)
        try fm.createDirectory(at: loose, withIntermediateDirectories: true)
        try fm.createDirectory(at: holder.appending(path: "DCIM"), withIntermediateDirectories: true)
        for url in [card.appending(path: "Finals"), card, loose, holder] {
            XCTAssertNotNil(PhotoshootFiles.item(url, protected: [], roots: [root], volumes: guarding).refusal, url.path)
            XCTAssertNotNil(PhotoshootFiles.refusal(url, protected: [], roots: [root], volumes: guarding), url.path)
        }
    }

    func testTheCardTickNeverEnablesFinalsOrSkipsTheName() async throws {
        let library = library()
        let shoot = try await removedShoot(library, backedUp: false)
        let plan = await library.filesPlan(shoot)
        let trash = FakeTrash(standIn)
        for ticked: Set<PhotoshootFiles.Place> in [[], [.finals], [.workbench], [.finals, .workbench]] {
            XCTAssertNotNil(PhotoshootFiles.confirmRefusal(plan, choice(ticked, card: true, name: "")), "\(ticked)")
            let outcome = await library.trashFiles(shoot, choice(ticked, card: true, name: ""), trash: trash.closure)
            XCTAssertNotNil(outcome.refused, "\(ticked)")
        }
        XCTAssertNotNil(PhotoshootFiles.confirmRefusal(plan, choice([], card: true)), "the card tick alone moves nothing")
        XCTAssertEqual(trash.moved, [])

        // Finals refused for its own reason (a listed gallery there) stays refused with the card ticked.
        var refusedFinals = plan
        refusedFinals.options = plan.options.map { var o = $0; if o.place == .finals { o.refusal = "listed" }; return o }
        XCTAssertNotNil(PhotoshootFiles.confirmRefusal(refusedFinals, choice([.finals], card: true)))
        XCTAssertNil(PhotoshootFiles.confirmRefusal(plan, choice([.finals])), "Finals never needed the card tick")
    }

    // MARK: Words

    func testCompleteAddsTheExtraWarningAndTheWordsKeepTheVocabulary() async throws {
        let library = library()
        var shoot = try await removedShoot(library)
        var plan = await library.filesPlan(shoot)
        XCTAssertFalse(PhotoshootFilesWords.warnings(plan).contains(PhotoshootFilesWords.completeWarning))
        shoot.record.completedAt = .now
        plan = await library.filesPlan(shoot)
        let warnings = PhotoshootFilesWords.warnings(plan)
        XCTAssertTrue(warnings.contains(PhotoshootFilesWords.completeWarning))
        XCTAssertTrue(warnings.contains(PhotoshootFilesWords.cardNeverTouched))
        XCTAssertTrue(warnings.contains(PhotoshootFilesWords.onlyCopies))
        let ui = [PhotoshootFilesWords.title, PhotoshootFilesWords.intro("Rooftops"), PhotoshootFilesWords.card, PhotoshootFilesWords.button,
                  PhotoshootFilesWords.typePrompt("Rooftops"), PhotoshootFilesWords.workbenchNeedsCopy, PhotoshootFilesWords.workbenchAndVault,
                  PhotoshootFilesWords.relinked, PhotoshootFilesWords.stillListed, PhotoshootFilesWords.nothingTicked, PhotoshootFilesWords.galleryListed]
            + PhotoshootFiles.Place.allCases.map(PhotoshootFilesWords.label) + warnings
        for line in ui {
            for word in ["project", "shoot ", "session", "import", "catalogue", "delete", "\u{2014}"] {
                XCTAssertFalse(line.lowercased().replacingOccurrences(of: "photoshoot", with: "").contains(word), "\(word) in: \(line)")
            }
        }
    }

    // MARK: Fix round: the Vault vouches only while it is really there; strict places; Finals' drive; empty names

    func testOnlyAReachableVaultCopyVouchesForTheOriginals() async throws {
        let library = library()
        let shoot = try await removedShoot(library)
        var plan = await library.filesPlan(shoot)
        XCTAssertTrue(plan.vaultHoldsOriginals)

        // Another drive in the Vault's place: backups.json alone (stale) never vouches.
        mounted[vault.path] = VolumeFacts(mountPoint: vault.path, uuid: "SOMEONE-ELSE", isLocal: true)
        library.volumeProbe = probe
        plan = await library.filesPlan(shoot)
        XCTAssertFalse(plan.vaultHoldsOriginals)
        XCTAssertNotNil(PhotoshootFiles.confirmRefusal(plan, choice([.workbench])))

        // Unmounted.
        mounted[vault.path] = nil
        library.volumeProbe = probe
        plan = await library.filesPlan(shoot)
        XCTAssertFalse(plan.vaultHoldsOriginals)

        // Second pass: the Vault copy went first, then the originals are asked for.
        mounted[vault.path] = VolumeFacts(mountPoint: vault.path, uuid: "VAULT-1", isLocal: true)
        library.volumeProbe = probe
        let trash = FakeTrash(standIn)
        let first = await library.trashFiles(shoot, choice([.vault]), trash: trash.closure)
        XCTAssertNil(first.refused, first.refused ?? "")
        XCTAssertFalse(exists(vaultFolder(shoot)), "the Vault folder is gone")
        plan = await library.filesPlan(shoot)
        XCTAssertFalse(plan.vaultHoldsOriginals)
        trash.moved = []
        let second = await library.trashFiles(shoot, choice([.workbench]), trash: trash.closure)
        XCTAssertNotNil(second.refused)
        XCTAssertEqual(trash.moved, [])
    }

    /// A removed photoshoot whose record points wherever the test says (never listed).
    private func pointedShoot(_ name: String, finals: URL, dump: URL) throws -> Photoshoot {
        let folder = root.appending(path: "Photography/Fixture Studio/\(name)", directoryHint: .isDirectory)
        let record = PhotoshootRecord(id: name.lowercased(), name: name, kind: .portfolio, persona: "fx-studio", client: nil, created: .now,
                                      finalsPath: finals.path, photoDumpPath: dump.path, backups: [], galleries: [])
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try record.write(in: folder)
        return Photoshoot(folder: folder, record: record)
    }

    func testOnlyFoldersStrictlyInsideTheConfiguredPlacesAreOffered() async throws {
        let library = library()
        let elsewhere = root.appending(path: "Elsewhere", directoryHint: .isDirectory)
        try write("raw", elsewhere.appending(path: "Dump/IMG_0001.CR2"))
        try write("final", elsewhere.appending(path: "Finals/IMG_0001.jpg"))
        try write("raw", root.appending(path: "Bench 2/Dump/IMG_0001.CR2"))
        try write("final", root.appending(path: "Photography/Fixture Studio 2/Finals/IMG_0001.jpg"))
        try fm.createSymbolicLink(at: root.appending(path: "Bench/LinkOut"), withDestinationURL: elsewhere)
        try fm.createSymbolicLink(at: root.appending(path: "Photography/Fixture Studio/LinkOut"), withDestinationURL: elsewhere)
        let cases: [(String, URL, URL)] = [
            ("Outside", elsewhere.appending(path: "Finals"), elsewhere.appending(path: "Dump")),
            ("Sibling", root.appending(path: "Photography/Fixture Studio 2/Finals"), root.appending(path: "Bench 2/Dump")),
            ("Linked", root.appending(path: "Photography/Fixture Studio/LinkOut/Finals"), root.appending(path: "Bench/LinkOut/Dump")),
        ]
        let trash = FakeTrash(standIn)
        for (name, finals, dump) in cases {
            let shoot = try pointedShoot(name, finals: finals, dump: dump)
            let plan = await library.filesPlan(shoot)
            XCTAssertNotNil(plan.option(.workbench).refusal, name)
            XCTAssertNotNil(plan.option(.finals).refusal, name)
            let outcome = await library.trashFiles(shoot, choice([.workbench, .finals], card: true, name: name), trash: trash.closure)
            XCTAssertNotNil(outcome.refused, name)
        }
        XCTAssertEqual(trash.moved, [])
        XCTAssertTrue(exists(elsewhere.appending(path: "Dump/IMG_0001.CR2")))
    }

    func testFinalsOnADriveThatIsNotConnectedIsRefused() async throws {
        let library = library()
        let standInDrive = volumes.appending(path: "Finals Drive", directoryHint: .isDirectory)
        try write("final", standInDrive.appending(path: "Finals/IMG_0001.jpg"))
        try write("raw", root.appending(path: "Bench/Gone/IMG_0001.CR2"))
        let trash = FakeTrash(standIn)
        for (name, finals) in [("Unmounted", volumes.appending(path: "Missing Drive/Finals")), ("StandIn", standInDrive.appending(path: "Finals"))] {
            let shoot = try pointedShoot(name, finals: finals, dump: root.appending(path: "Bench/Gone"))
            let plan = await library.filesPlan(shoot)
            XCTAssertNotNil(plan.option(.finals).refusal, name)
            _ = await library.trashFiles(shoot, choice([.finals], name: name), trash: trash.closure)
        }
        XCTAssertEqual(trash.moved, [])
    }

    func testAnEmptyNameNeverPasses() throws {
        let shoot = try pointedShoot("", finals: root.appending(path: "Nowhere"), dump: root.appending(path: "Nowhere"))
        let plan = PhotoshootFiles.Plan(shoot: shoot)
        XCTAssertNotNil(PhotoshootFiles.confirmRefusal(plan, PhotoshootFiles.Choice(ticked: [.finals], cardHasPhotos: true, typedName: "")))
        XCTAssertEqual(PhotoshootFilesWords.title, "Remove the Files Too?")
    }
}
