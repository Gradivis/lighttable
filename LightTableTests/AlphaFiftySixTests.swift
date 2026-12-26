//
//  AlphaFiftySixTests.swift
//  LightTableTests
//
//  Alpha 56: Forget, Re-point and Relocate Originals. Fake photoshoots, cards and galleries
//  in a temporary folder of the test's own; a folder "moved" is moved inside that folder; nothing is ever deleted.
//

import XCTest

@MainActor
final class AlphaFiftySixTests: XCTestCase {
    private var root: URL!
    private var finals: URL!
    private var bench: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableAlpha56/\(UUID().uuidString)", directoryHint: .isDirectory)
        finals = root.appending(path: "iCloud/Photography")
        bench = root.appending(path: "Pictures/RAW Workbench")
        for folder in [finals.appending(path: "Fixture Studio"), finals.appending(path: "Clients"), bench.appending(path: "Fixture Studio"),
                       bench.appending(path: "Clients"), root.appending(path: "Moved")] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
    }

    private func library() -> Library {
        let folder = root.appending(path: "Settings/\(UUID().uuidString)")
        let registry = PersonaRegistry(folder: folder, keys: KeyStore.memory().store)
        var p = registry.add(name: "Fixture Studio", id: "fx-studio")
        p.finalsFolder = FolderRef(finals.appending(path: "Fixture Studio"))
        p.photoDumpFolder = FolderRef(bench.appending(path: "Fixture Studio"))
        registry.update(p)
        let places = StoragePlaces(folder: folder)
        places.finalsClientsFolder = FolderRef(finals.appending(path: "Clients"))
        places.photoDumpClientsFolder = FolderRef(bench.appending(path: "Clients"))
        let library = Library(persist: false, showDemo: false, personas: registry, places: places)
        library.photosLock = PhotosSyncLock(folder: root.appending(path: "fps"))
        return library
    }

    private func photoshoot(_ name: String, in library: Library) throws -> Photoshoot {
        let p = try XCTUnwrap(library.personas.persona("fx-studio"))
        let (record, _) = try library.createPhotoshootWithGallery(PhotoshootPlan.make(name: name, kind: .portfolio, persona: p, client: nil, places: library.places))
        return try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
    }

    private func ingested(_ count: Int, into shoot: Photoshoot) throws -> [String] {
        let card = root.appending(path: "Card-\(UUID().uuidString.prefix(6))")
        let files = try (1...count).map { n -> URL in
            let url = card.appending(path: String(format: "DCIM/100TEST/IMG_%04d.CR2", n))
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data((0..<(20_000 + n)).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ n) }).write(to: url)
            return url
        }
        let copied = Ingest.run(files, from: card, into: shoot).copied.sorted()
        XCTAssertEqual(copied.count, count)
        return copied
    }

    /// Every file under a folder with its bytes, to show nothing in it was written.
    private func contents(_ folder: URL) throws -> [String: Data] {
        var out: [String: Data] = [:]
        let e = fm.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey])
        while let url = e?.nextObject() as? URL {
            if (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true {
                out[String(url.path.dropFirst(folder.path.count))] = try Data(contentsOf: url)
            }
        }
        return out
    }

    private func registration(of shoot: Photoshoot) -> Registration {
        Registration(kind: .photoshoot, path: Library.pathKey(shoot.folder), state: .listed)
    }

    private func moved(_ folder: URL) throws -> URL {
        let to = root.appending(path: "Moved/\(folder.lastPathComponent)", directoryHint: .isDirectory)
        try fm.moveItem(at: folder, to: to)
        return to
    }

    // MARK: 1a. Forget any listed photoshoot, and the way back across a relaunch

    func testForgettingAListedPhotoshootRemovesOnlyItsListingAndAddExistingListsItAgainAfterARelaunch() throws {
        let library = library()
        let shoot = try photoshoot("Rooftops", in: library)
        _ = try ingested(2, into: shoot)
        let before = try contents(shoot.folder)
        let workbench = try contents(URL(fileURLWithPath: shoot.record.photoDumpPath))
        XCTAssertEqual(RegistrationWords.forgetQuestion(registration(of: shoot)),
                       "Remove \u{201C}\(shoot.folder.lastPathComponent)\u{201D}? Nothing on disk is touched: LightTable only stops listing it. You can add it again at any time with Add an Existing Photoshoot.")
        XCTAssertNil(library.forget(registration(of: shoot)))
        XCTAssertNil(library.photoshoot(shoot.id), "no longer listed")
        XCTAssertFalse(library.registrations.contains { $0.kind == .photoshoot && $0.path == Library.pathKey(shoot.folder) })
        library.reloadPhotoshoots()
        XCTAssertNil(library.photoshoot(shoot.id), "not listed again because its gallery still is")
        XCTAssertEqual(try contents(shoot.folder), before, "nothing in the photoshoot's folder changed")
        XCTAssertEqual(try contents(URL(fileURLWithPath: shoot.record.photoDumpPath)), workbench, "nothing in its RAW Workbench folder changed")

        // A relaunch: a library that never forgot it (alpha 55 remembered forgotten folders for the run only).
        let relaunched = self.library()
        let p = try XCTUnwrap(relaunched.personas.persona("fx-studio"))
        let plan = ExistingPhotoshootPlan.make(folder: shoot.folder, name: "Ignored", kind: .client, persona: p, client: nil, originals: nil,
                                               finals: nil, addGallery: false, registeredOffline: relaunched.isRegisteredOffline(shoot.folder),
                                               listed: relaunched.isListedPhotoshoot(shoot.folder))
        XCTAssertNil(plan.problem)
        XCTAssertTrue(plan.relists)
        XCTAssertEqual(plan.writes, [], "nothing will be written")
        let (record, gallery) = try relaunched.addExistingPhotoshoot(plan)
        XCTAssertNil(gallery)
        XCTAssertEqual(record.name, "Rooftops", "the record's own name, not the field's")
        XCTAssertEqual(relaunched.photoshoot(shoot.id)?.record.kind, .portfolio)
        XCTAssertEqual(try contents(shoot.folder), before, "listing it again wrote nothing")

        let again = ExistingPhotoshootPlan.make(folder: shoot.folder, name: "", kind: .portfolio, persona: p, client: nil, originals: nil,
                                                finals: nil, addGallery: false, listed: relaunched.isListedPhotoshoot(shoot.folder))
        XCTAssertEqual(again.problem, "This photoshoot is listed in LightTable already. Nothing will be written.")
    }

    func testForgetIsRefusedWhileAnIngestRunsOnThePhotoshoot() async throws {
        let library = library()
        let shoot = try photoshoot("Busy", in: library)
        let card = root.appending(path: "Card-busy")
        let file = card.appending(path: "DCIM/IMG_0001.CR2")
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 7, count: 4096).write(to: file)
        let gate = HoldGate()
        var seams = IngestSeams()
        seams.sourcePresent = { url in gate.hold(); return FileManager.default.fileExists(atPath: url.path) }
        let job = try XCTUnwrap(library.startIngest([file], from: card, into: shoot, seams: seams))
        XCTAssertTrue(job.running)
        XCTAssertEqual(library.forget(registration(of: shoot)), RegistrationWords.busy(shoot.folder.lastPathComponent))
        XCTAssertNotNil(library.photoshoot(shoot.id), "still listed")
        gate.open()
        while job.running { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNil(library.forget(registration(of: shoot)), "once the ingest is done")
    }

    // MARK: 1c. Re-point a photoshoot whose folder moved

    func testRepointingAMovedPhotoshootChecksItsIdAndChangesOnlyTheListing() async throws {
        let library = library()
        let shoot = try photoshoot("Harbour", in: library)
        _ = try ingested(3, into: shoot)
        let id = shoot.record.id
        let to = try moved(shoot.folder)
        library.reloadPhotoshoots()
        let dead = try XCTUnwrap(library.registrations.first { $0.kind == .photoshoot && $0.path == Library.pathKey(shoot.folder) })
        XCTAssertEqual(dead.state, .dead)
        XCTAssertTrue(library.missingRegistrations.contains(dead), "Home lists it, to forget or re-point")

        // Another photoshoot's folder: refused by its id.
        let other = root.appending(path: "Other", directoryHint: .isDirectory)
        try fm.createDirectory(at: other, withIntermediateDirectories: true)
        try Data(#"{"version": 1, "id": "someone-else", "name": "Other"}"#.utf8).write(to: other.appending(path: PhotoshootRecord.fileName))
        let wrong = await library.repointCheck(dead, to: other)
        XCTAssertEqual(wrong.problem, "The photoshoot.json in that folder has another id, so it is a different photoshoot. Nothing was changed.")
        XCTAssertEqual(library.repoint(wrong), wrong.problem)

        let before = try contents(to)
        let check = await library.repointCheck(dead, to: to)
        XCTAssertNil(check.problem)
        XCTAssertEqual(check.foundID, id)
        XCTAssertEqual(check.originalsFound, 3)
        XCTAssertEqual(check.originalsRecorded, 3)
        XCTAssertTrue(check.lines.contains("Originals: 3 of 3 recorded originals found at \(shoot.record.photoDumpPath), by name and size."), "\(check.lines)")
        XCTAssertNil(library.repoint(check))
        let now = try XCTUnwrap(library.photoshoots.first { $0.record.id == id })
        XCTAssertEqual(Library.pathKey(now.folder), Library.pathKey(to))
        XCTAssertFalse(library.registrations.contains { $0.path == Library.pathKey(shoot.folder) && $0.kind == .photoshoot })
        XCTAssertEqual(try contents(to), before, "nothing in the folder was written")
    }

    func testGuardAnOldRegistrationWithNoKnownIdIsNotRepointed() {
        let r = Registration(kind: .photoshoot, path: "/nowhere/Old", state: .dead)
        let c = Repoint.check(r, expectedID: nil, newFolder: root, listed: [], listedIDs: [])
        XCTAssertFalse(c.canApply)
    }

    // MARK: 1b. Forget a gallery; 1c. re-point it

    func testForgettingAGalleryTouchesNothingAndRepointingAMovedOneKeepsItsPINsAndLinks() async throws {
        let library = library()
        let folder = root.appending(path: "Gallery/Finals", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data([0xFF, 0xD8, 0xFF]).write(to: folder.appending(path: "IMG_0001.jpg"))
        let gallery = library.add(folder)
        let id = try XCTUnwrap(gallery.galleryID)
        gallery.master.pin = "4826"
        gallery.profiles = [Profile(id: "anna", name: "Anna", pin: "1357", linkToken: "tok-anna")]
        gallery.save()
        let r = Registration(kind: .gallery, path: Library.pathKey(folder), state: .listed)

        let to = try moved(folder.deletingLastPathComponent())
        let newFinals = to.appending(path: "Finals", directoryHint: .isDirectory)
        let before = try contents(newFinals)
        let check = await library.repointCheck(r, to: newFinals)
        XCTAssertNil(check.problem, "\(check.lines)")
        XCTAssertEqual(check.foundID, id)
        XCTAssertEqual(check.finals, 1)
        XCTAssertNil(library.repoint(check))
        let now = try XCTUnwrap(library.galleries.first { Library.pathKey($0.folder) == Library.pathKey(newFinals) })
        XCTAssertEqual(now.master.pin, "4826", "the PIN follows the gallery's id")
        XCTAssertEqual(now.profiles.first?.pin, "1357")
        XCTAssertEqual(now.profiles.first?.linkToken, "tok-anna")
        XCTAssertEqual(try contents(newFinals), before, "re-pointing wrote nothing")

        let moved = Registration(kind: .gallery, path: Library.pathKey(newFinals), state: .listed)
        XCTAssertTrue(RegistrationWords.forgetQuestion(moved).contains("an online copy, if it has one, stays as it is"))
        XCTAssertNil(library.forget(moved))
        XCTAssertTrue(library.galleries.isEmpty)
        XCTAssertEqual(try contents(newFinals), before, "forgetting wrote nothing")
    }

    // MARK: 1d. Relocate Originals

    func testRelocateOriginalsCountsNameAndSizeAndWritesOnlyThePathAfterACopy() async throws {
        let library = library()
        let shoot = try photoshoot("Market", in: library)
        let keys = try ingested(3, into: shoot)
        let old = URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true)
        let to = try moved(old)
        let originals = try contents(to)
        let recordURL = shoot.folder.appending(path: PhotoshootRecord.fileName)
        let recordBefore = try XCTUnwrap(JSONFile.read(recordURL))

        let check = await library.relocateCheck(shoot, to: to)
        XCTAssertNil(check.problem)
        XCTAssertEqual(check.found, keys.count)
        XCTAssertEqual(check.recorded, keys.count)
        XCTAssertNil(library.relocateOriginals(check, of: shoot))
        var after = try XCTUnwrap(JSONFile.read(recordURL))
        XCTAssertEqual(after["photoDumpPath"] as? String, Library.pathKey(to))
        after["photoDumpPath"] = recordBefore["photoDumpPath"]
        XCTAssertTrue((after as NSDictionary).isEqual(to: recordBefore), "only photoDumpPath changed")
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: shoot.folder.path).contains { $0.hasPrefix("photoshoot.json.before-relocate-") && $0.hasSuffix(".bak") })
        XCTAssertEqual(try contents(to), originals, "no original was touched")

        // A folder holding none of them is refused.
        let empty = root.appending(path: "Empty", directoryHint: .isDirectory)
        try fm.createDirectory(at: empty, withIntermediateDirectories: true)
        let none = await library.relocateCheck(library.photoshoot(shoot.id) ?? shoot, to: empty)
        XCTAssertEqual(none.problem, "None of this photoshoot's 3 recorded originals are in that folder, so it was not relocated.")
    }

    func testRelocateOriginalsIsRefusedForARelinkedPhotoshoot() throws {
        let library = library()
        let shoot = try photoshoot("Relinked", in: library)
        try JSONFile.write(shoot.folder.appending(path: PhotoshootRecord.fileName), version: 1) { old in
            var out = old
            out["previousOriginals"] = [["path": "/elsewhere", "until": "2026-11-01T00:00:00Z"]]
            return out
        }
        library.reloadPhotoshoots()
        let relinked = try XCTUnwrap(library.photoshoot(shoot.id))
        XCTAssertEqual(RelocateOriginals.refusal(relinked), RelocateOriginals.relinked)
        let check = RelocateOriginals.check(relinked, newFolder: root)
        XCTAssertEqual(check.problem, RelocateOriginals.relinked)
        XCTAssertEqual(library.relocateOriginals(RelocateCheck(oldPath: relinked.record.photoDumpPath, newFolder: root), of: relinked), RelocateOriginals.relinked)
    }

    // MARK: States, and Artemis

    func testGuardAFolderOnADriveThatIsNotMountedIsOfflineAndOneOnThisDiskIsDead() {
        XCTAssertEqual(Registration.missingState("/Volumes/No Such Drive \(UUID().uuidString)/Shoots/A"), .offline)
        XCTAssertEqual(Registration.missingState(root.appending(path: "gone").path), .dead)
    }

    func testListRegistrationsGivesEveryRegistrationWithItsPathAndState() async throws {
        let library = library()
        let shoot = try photoshoot("Listed", in: library)
        let away = try photoshoot("Away", in: library)
        _ = try moved(away.folder)
        library.reloadPhotoshoots()
        let tools = ArtemisTools(library: library, navigator: Navigator(start: .personas), switches: ArtemisSwitches(values: .init()), underSheet: { false })
        let registry = try tools.makeRegistry()
        let tool = try XCTUnwrap(registry.tools["list_registrations"])
        guard case let .ok(content) = try await tool.run([:]) else { return XCTFail("needs confirmation") }
        let text = "\(content)"
        XCTAssertTrue(text.contains(Library.pathKey(shoot.folder)))
        XCTAssertTrue(text.contains("dead_bookmark"))
        XCTAssertTrue(text.contains("listed"))
        XCTAssertTrue(text.contains("gallery"))
    }

    // MARK: Renaming a photoshoot's record (batch R)

    func testRenamingAPhotoshootWritesOnlyTheNameKeepsACopyAndMovesNothing() async throws {
        let library = library()
        let shoot = try photoshoot("Rooftops", in: library)
        let url = shoot.folder.appending(path: PhotoshootRecord.fileName)
        var json = try XCTUnwrap(JSONFile.read(url))
        json["zzTheirs"] = ["kept": true]
        try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]).write(to: url)
        library.reloadPhotoshoots()
        let shoot2 = try XCTUnwrap(library.photoshoot(shoot.id))
        let beforeData = try Data(contentsOf: url)
        let before = try XCTUnwrap(JSONFile.read(url))
        let folderNames = try fm.contentsOfDirectory(atPath: root.path)

        // LT-RENAME-UI: Library.setName is private to the rename; the record's own writer is what it calls.
        XCTAssertNil(PhotoshootRecord.setName("  Sunrise Roofs  ", in: shoot2.folder))
        library.reloadPhotoshoots()
        var after = try XCTUnwrap(JSONFile.read(url))
        XCTAssertEqual(after["name"] as? String, "Sunrise Roofs", "trimmed")
        after["name"] = nil
        XCTAssertEqual(after["aliases"] as? [String], ["Rooftops"], "LT-PHOTOSHOOT-RENAME: the old name kept as an alias")
        after["aliases"] = nil
        var rest = before
        rest["name"] = nil
        XCTAssertTrue((after as NSDictionary).isEqual(to: rest), "every other key as it was, unknown ones included")

        let copies = try fm.contentsOfDirectory(atPath: shoot.folder.path).filter { $0.hasPrefix("photoshoot.json.before-rename-") && $0.hasSuffix(".bak") }
        XCTAssertEqual(copies.count, 1)
        XCTAssertEqual(try Data(contentsOf: shoot.folder.appending(path: copies[0])), beforeData, "the copy holds the old content")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path), folderNames)
        XCTAssertTrue(fm.fileExists(atPath: shoot.folder.path), "the folder keeps its name")

        let renamed = try XCTUnwrap(library.photoshoot(shoot.id))
        XCTAssertEqual(renamed.record.name, "Sunrise Roofs", "Home and the header read the reloaded record")
        XCTAssertEqual(renamed.folder, shoot.folder)
        XCTAssertEqual(renamed.record.photoDumpPath, shoot2.record.photoDumpPath, "the originals path is the folder's, not the name's")
        XCTAssertEqual(renamed.record.backups, shoot2.record.backups)
        XCTAssertEqual(renamed.record.finalsPath, shoot2.record.finalsPath)

        let tools = ArtemisTools(library: library, navigator: Navigator(start: .personas), switches: ArtemisSwitches(values: .init()), underSheet: { false })
        let tool = try XCTUnwrap(try tools.makeRegistry().tools["list_photoshoots"])
        guard case let .ok(content) = try await tool.run([:]) else { return XCTFail("needs confirmation") }
        XCTAssertTrue("\(content)".contains("Sunrise Roofs"))
    }

    func testAKeptGalleryWithNoPersonaIsSaidToListUnderUnassigned() throws {
        let library = library()
        let p = try XCTUnwrap(library.personas.persona("fx-studio"))
        let folder = root.appending(path: "Existing", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        func plan() -> ExistingPhotoshootPlan {
            .make(folder: folder, name: "Existing", kind: .portfolio, persona: p, client: nil, originals: nil, finals: folder, addGallery: true)
        }
        let sidecar = folder.appending(path: Gallery.sidecarName)
        XCTAssertFalse(ExistingPhotoshootPlan.namesNoPersona(sidecar), "no gallery.json yet")
        XCTAssertFalse(plan().keepsGallerySidecar)
        try JSONSerialization.data(withJSONObject: ["title": "X"]).write(to: sidecar)
        XCTAssertTrue(plan().keepsGallerySidecar)
        XCTAssertTrue(ExistingPhotoshootPlan.namesNoPersona(sidecar))
        try JSONSerialization.data(withJSONObject: ["persona": ""]).write(to: sidecar)
        XCTAssertTrue(ExistingPhotoshootPlan.namesNoPersona(sidecar), "an empty persona is none")
        try JSONSerialization.data(withJSONObject: ["persona": "fx-studio"]).write(to: sidecar)
        XCTAssertFalse(ExistingPhotoshootPlan.namesNoPersona(sidecar))
    }

    func testTheSameNameIsASilentNoOpAlsoAfterNFC() throws {
        let library = library()
        let shoot = try photoshoot("Rooftops", in: library)
        let url = shoot.folder.appending(path: PhotoshootRecord.fileName)
        var json = try XCTUnwrap(JSONFile.read(url))
        json["name"] = "Caf\u{E9}"
        try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]).write(to: url)
        let before = try Data(contentsOf: url)
        let listing = try fm.contentsOfDirectory(atPath: shoot.folder.path)
        for same in ["Caf\u{E9}", " Caf\u{E9} ", "Cafe\u{301}"] {
            XCTAssertNil(PhotoshootRecord.setName(same, in: shoot.folder), "\(same): no sentence")
        }
        XCTAssertEqual(try Data(contentsOf: url), before)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: shoot.folder.path).sorted(), listing.sorted(), "no copy made")
    }

    func testARenameIsRefusedOnceTheLightroomHandoffExists() throws {
        let library = library()
        let shoot = try photoshoot("Rooftops", in: library)
        let url = shoot.folder.appending(path: PhotoshootRecord.fileName)
        try Data("version=2\n".utf8).write(to: shoot.folder.appending(path: Lightroom.fileName))
        let before = try Data(contentsOf: url)
        let listing = try fm.contentsOfDirectory(atPath: shoot.folder.path)
        let sentence = try XCTUnwrap(PhotoshootRecord.setName("Sunrise", in: shoot.folder))
        XCTAssertTrue(sentence.contains("Lightroom"), sentence)
        XCTAssertEqual(try Data(contentsOf: url), before)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: shoot.folder.path), listing)
    }

    func testAnEvictedLightroomHandoffAlsoRefusesARename() throws {
        let shoot = try photoshoot("Rooftops", in: library())
        let url = shoot.folder.appending(path: PhotoshootRecord.fileName)
        try Data().write(to: shoot.folder.appending(path: ".\(Lightroom.fileName).icloud"))
        let before = try Data(contentsOf: url)
        XCTAssertNotNil(PhotoshootRecord.setName("Sunrise", in: shoot.folder))
        XCTAssertEqual(try Data(contentsOf: url), before)
    }

    func testAWriteFailingAfterTheCopyLeavesNoCopyAndTheFileAsItWas() throws {
        let library = library()
        let shoot = try photoshoot("Rooftops", in: library)
        let url = shoot.folder.appending(path: PhotoshootRecord.fileName)
        let before = try Data(contentsOf: url)
        let listing = try fm.contentsOfDirectory(atPath: shoot.folder.path)
        struct Boom: Error {}
        var sawCopy = false
        XCTAssertNotNil(PhotoshootRecord.setName("Sunrise", in: shoot.folder, afterCopy: {
            sawCopy = try self.fm.contentsOfDirectory(atPath: shoot.folder.path).contains { $0.hasPrefix("photoshoot.json.before-rename-") && $0.hasSuffix(".bak") }
            throw Boom()
        }))
        XCTAssertTrue(sawCopy, "the copy really was made before the write failed")
        XCTAssertEqual(try Data(contentsOf: url), before)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: shoot.folder.path), listing, "the copy made for this rename is gone again")
    }

    func testADownloadingRecordIsRefusedAndNothingIsMade() throws {
        let folder = root.appending(path: "Evicted", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: folder.appending(path: ".photoshoot.json.icloud"))
        XCTAssertNotNil(PhotoshootRecord.setName("Sunrise", in: folder))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path), [".photoshoot.json.icloud"])
    }

    /// LT-RENAME-UI: Return in the name field no longer writes the record: these refusals are settingsRename's now, and a
    /// name it lets through goes to the rename's confirmation.
    func testLibrarySetNameRefusesTheExampleArchivedAndDuplicateNames() async throws {
        let library = library()
        let shoot = try photoshoot("Rooftops", in: library)
        let other = try photoshoot("Docks", in: library)
        var example = shoot
        example.isDemo = true
        XCTAssertEqual(library.settingsRename(example, typed: "Sunrise"), .refused("Not for the example photoshoot."))
        let saved = RecordStore.current
        defer { RecordStore.current = saved }
        RecordStore.current = try RecordStore(root: root.appending(path: "Records", directoryHint: .isDirectory))

        guard case let .refused(sentence) = library.settingsRename(shoot, typed: " docks ") else { return XCTFail("asked instead") }
        XCTAssertTrue(sentence.contains("Another photoshoot"), sentence)
        XCTAssertNotEqual(library.settingsRename(shoot, typed: "DOCKS"), .confirm("DOCKS"), "case-insensitive")
        try putOnAStandInVault(shoot, library: library, root: root)
        XCTAssertEqual(library.settingsRename(shoot, typed: "rooftops"), .confirm("rooftops"), "its own name, in another case, is fine")
        XCTAssertEqual(library.photoshoot(shoot.id)?.record.name, "Rooftops", "and nothing is written until Start")

        let archiveProblem = await library.archive(other)
        XCTAssertNil(archiveProblem)
        let archived = try XCTUnwrap(library.photoshoot(other.id))
        XCTAssertTrue(library.isArchived(archived))
        guard case let .refused(why) = library.settingsRename(archived, typed: "Quays") else { return XCTFail("asked instead") }
        XCTAssertTrue(why.contains("archived"), why)
        XCTAssertEqual(library.photoshoot(other.id)?.record.name, "Docks")
    }

    func testARefusedRenameWritesNothing() throws {
        let library = library()
        let shoot = try photoshoot("Rooftops", in: library)
        let url = shoot.folder.appending(path: PhotoshootRecord.fileName)
        let before = try Data(contentsOf: url)
        let listing = try fm.contentsOfDirectory(atPath: shoot.folder.path)
        for bad in ["", "   ", "A/B", "A:B", ".hidden"] {
            XCTAssertNotNil(PhotoshootRecord.setName(bad, in: shoot.folder), "\(bad): refused")
        }
        XCTAssertEqual(try Data(contentsOf: url), before)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: shoot.folder.path), listing, "no copy made either")

        let newer = root.appending(path: "Newer", directoryHint: .isDirectory)
        try fm.createDirectory(at: newer, withIntermediateDirectories: true)
        var json = try XCTUnwrap(JSONFile.read(url))
        json["version"] = PhotoshootRecord.currentVersion + 1
        let newerURL = newer.appending(path: PhotoshootRecord.fileName)
        try JSONSerialization.data(withJSONObject: json).write(to: newerURL)
        let newerBefore = try Data(contentsOf: newerURL)
        XCTAssertNotNil(PhotoshootRecord.setName("Fine name", in: newer))
        XCTAssertEqual(try Data(contentsOf: newerURL), newerBefore)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: newer.path), [PhotoshootRecord.fileName])
    }
}

/// Holds the first caller until opened; later callers pass.
final class HoldGate: @unchecked Sendable {
    private let lock = NSLock()
    private let semaphore = DispatchSemaphore(value: 0)
    private var held = false

    func hold() {
        lock.lock()
        let first = !held
        held = true
        lock.unlock()
        if first { semaphore.wait() }
    }

    func open() { semaphore.signal() }
}
