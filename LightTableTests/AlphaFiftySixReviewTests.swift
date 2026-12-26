//
//  AlphaFiftySixReviewTests.swift
//  LightTableTests
//
//  Alpha 56 review fixes ("Review fixes"). Fake galleries and photoshoots in a temporary
//  folder of the test's own; credentials only in memory (`CredentialStore.shared` is in memory under tests, and the
//  rest use a store of their own); a folder "moved" is moved inside the test's folder; nothing is ever deleted.
//

import XCTest

@MainActor
final class AlphaFiftySixReviewTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default
    private let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/compat", directoryHint: .isDirectory)

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableAlpha56Review/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private func folder(_ name: String) throws -> URL {
        let url = root.appending(path: name, directoryHint: .isDirectory)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A Finder copy of `folder`, as `name`.
    private func copy(_ folder: URL, as name: String) throws -> URL {
        let to = root.appending(path: name, directoryHint: .isDirectory)
        try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: folder, to: to)
        return to
    }

    private func sidecar(_ json: String, in folder: URL) throws {
        try Data(json.utf8).write(to: folder.appending(path: Gallery.sidecarName))
    }

    private func gallery(_ folder: URL, in library: Library) throws -> Gallery {
        try XCTUnwrap(library.galleries.first { Library.pathKey($0.folder) == Library.pathKey(folder) })
    }

    // MARK: 1. One owner per id, whatever the listing order

    func testACopyNeverReadsOrWritesTheOriginalsPINsAcrossAForgetAndReimport() throws {
        let library = Library(persist: false, showDemo: false)
        let original = try folder("A/Finals")
        let a = library.add(original)
        a.master.pin = "4826"
        a.profiles = [Profile(id: "anna", name: "Anna", pin: "1357", linkToken: "tok-anna")]
        a.save()
        let id = try XCTUnwrap(a.galleryID)
        let copied = try copy(original, as: "A copy/Finals")
        let c = library.add(copied)
        XCTAssertEqual(c.master.pin, "", "a copy starts with none of the original's PINs")
        XCTAssertNil(library.forget(Registration(kind: .gallery, path: Library.pathKey(original), state: .listed)))
        XCTAssertEqual(Gallery(folder: copied, scan: false).master.pin, "", "nor after the original is forgotten")
        c.master.pin = "9999"
        c.save()
        XCTAssertEqual(CredentialStore.shared.held(CredentialStore.idKey(id))?.master?.pin, "4826", "the copy never wrote the original's entry")
        let back = library.add(original)
        XCTAssertEqual(back.master.pin, "4826", "the original's current PINs survive a Forget and re-import")
        XCTAssertEqual(back.profiles.first?.pin, "1357")
        XCTAssertEqual(back.profiles.first?.linkToken, "tok-anna")
    }

    func testWhichFolderOwnsAnIdDoesNotDependOnTheListingOrder() async throws {
        let id = UUID().uuidString.lowercased()
        let original = try folder("Legacy/Finals")
        try sidecar(#"{"contract_version": 1, "id": "\#(id)", "name": "Legacy"}"#, in: original)
        CredentialStore.shared.store(master: "8080", profiles: [], for: original)
        let copied = try copy(original, as: "Legacy copy/Finals")

        let library = Library(persist: false, showDemo: false)
        await library.launch(galleries: [copied, original], photoshoots: [])
        XCTAssertEqual(try gallery(copied, in: library).master.pin, "", "the copy, listed first")
        XCTAssertEqual(try gallery(original, in: library).master.pin, "8080")
        XCTAssertEqual(CredentialStore.shared.held(CredentialStore.idKey(id))?.owner, Library.pathKey(original))
        let c = try gallery(copied, in: library)
        c.master.pin = "7777"
        c.save()

        let relaunched = Library(persist: false, showDemo: false)
        await relaunched.launch(galleries: [original], photoshoots: [])
        XCTAssertEqual(relaunched.galleries.first?.master.pin, "8080", "the original never sees the copy's PIN")
    }

    func testACopyWhoseOwnerCanNotBeCheckedSavesNoPINsAndSaysWhy() throws {
        let store = CredentialStore(keys: KeyStore.memory().store, legacyFile: nil)
        store.ownerCheck = { _, _ in .ambiguous }
        let id = UUID().uuidString.lowercased()
        store.store(master: "1111", profiles: [], forKey: CredentialStore.idKey(id), owner: "/Volumes/Not Connected/A/Finals")
        let folder = try folder("C/Finals")
        try sidecar(#"{"contract_version": 1, "id": "\#(id)", "name": "C"}"#, in: folder)
        let c = Gallery(folder: folder, scan: false)
        c.master.pin = "2222"
        c.save(credentials: store)
        XCTAssertEqual(c.saveProblem, CredentialStore.ambiguousOwner)
        XCTAssertEqual(store.held(CredentialStore.idKey(id))?.master?.pin, "1111", "the owner's entry untouched")
        XCTAssertNil(store.held(folder.standardizedFileURL.path), "nothing written for the copy either")
    }

    // MARK: 2. An id changed underneath (another Mac)

    func testANewIdForTheSameFolderStillFindsThePINsKeptUnderItsEarlierId() throws {
        let store = CredentialStore(keys: KeyStore.memory().store, legacyFile: nil)
        let folder = try folder("Two ids/Finals")
        store.store(master: "1111", profiles: [], for: folder)
        let first = store.key(id: "first-id", folder: folder)
        store.store(master: "2222", profiles: [], forKey: first)
        let second = store.key(id: "second-id", folder: folder)
        XCTAssertEqual(store.secrets(forKey: second).master?.pin, "2222", "the PIN edited under the earlier id")
        XCTAssertEqual(store.held(first)?.master?.pin, "2222", "the earlier entry kept")
        XCTAssertEqual(store.held(folder.standardizedFileURL.path)?.master?.pin, "1111", "the path entry kept")
    }

    // MARK: 3 and 4. Launch writes nothing into a versionless gallery.json, or over another tool's id

    func testLaunchLeavesAVersionlessGalleryJSONByteForByteAndMakesNoBak() async throws {
        let folder = try folder("Versionless/Finals")
        try fm.copyItem(at: fixtures.appending(path: "noversion/gallery.json"), to: folder.appending(path: Gallery.sidecarName))
        let before = try Data(contentsOf: folder.appending(path: Gallery.sidecarName))
        let library = Library(persist: false, showDemo: false)
        await library.launch(galleries: [folder], photoshoots: [])
        XCTAssertEqual(try Data(contentsOf: folder.appending(path: Gallery.sidecarName)), before)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path), [Gallery.sidecarName], "no .bak")
        XCTAssertNil(library.galleries.first?.galleryID)
    }

    func testAnIdKeyOfAnotherKindIsNeverReplaced() async throws {
        let number = try folder("Number/Finals"), empty = try folder("Empty/Finals")
        try sidecar(#"{"contract_version": 1, "id": 42, "name": "Number"}"#, in: number)
        try sidecar(#"{"contract_version": 1, "id": "", "name": "Empty"}"#, in: empty)
        let bytes = try [number, empty].map { try Data(contentsOf: $0.appending(path: Gallery.sidecarName)) }
        let library = Library(persist: false, showDemo: false)
        await library.launch(galleries: [number, empty], photoshoots: [])
        XCTAssertEqual(try [number, empty].map { try Data(contentsOf: $0.appending(path: Gallery.sidecarName)) }, bytes, "launch wrote nothing")
        for g in library.galleries { g.save() }
        XCTAssertEqual(JSONFile.read(number.appending(path: Gallery.sidecarName))?["id"] as? Int, 42)
        XCTAssertEqual(JSONFile.read(empty.appending(path: Gallery.sidecarName))?["id"] as? String, "")
    }

    // MARK: 6. One spelling for forgotten folders

    func testAForgottenFolderIsKnownWhateverSpellingItsPathTakes() throws {
        let library = Library(persist: false, showDemo: false)
        let shoot = try folder("Shoot")
        try Data(#"{"version": 1, "id": "spelt", "name": "Spelt"}"#.utf8).write(to: shoot.appending(path: PhotoshootRecord.fileName))
        XCTAssertTrue(shoot.path.hasPrefix("/private/var/"), "the test's folder is spelt with /private")
        let plan = ExistingPhotoshootPlan.make(folder: shoot, name: "", kind: .portfolio, persona: library.personas.add(name: "Spelt", id: "spelt"), client: nil,
                                               originals: nil, finals: nil, addGallery: false)
        _ = try library.addExistingPhotoshoot(plan)
        XCTAssertNil(library.forget(Registration(kind: .photoshoot, path: Library.pathKey(shoot), state: .listed)))
        XCTAssertTrue(library.isForgotten(shoot))
        try fm.moveItem(at: shoot, to: root.appending(path: "Shoot moved"))
        XCTAssertTrue(library.isForgotten(shoot), "still known once the folder is gone, when /private is no longer resolved")
    }

    // MARK: 7. Re-point a copy; the old folder still there; a folder changed since the check

    func testACopyCanBeRepointedAndAFolderChangedSinceTheCheckIsNot() async throws {
        let library = Library(persist: false, showDemo: false)
        let original = try folder("Orig/Finals")
        let a = library.add(original)
        a.master.pin = "4826"
        a.save()
        let copied = try copy(original, as: "Copy/Finals")
        _ = library.add(copied)
        let movedCopy = root.appending(path: "Copy moved", directoryHint: .isDirectory)
        try fm.moveItem(at: copied.deletingLastPathComponent(), to: movedCopy)
        let newCopy = movedCopy.appending(path: "Finals", directoryHint: .isDirectory)
        let check = await library.repointCheck(Registration(kind: .gallery, path: Library.pathKey(copied), state: .dead), to: newCopy)
        XCTAssertNil(check.problem, "a copy can be re-pointed")
        XCTAssertTrue(check.sharesID)
        XCTAssertFalse(check.oldStillThere)
        XCTAssertNil(library.repoint(check))
        XCTAssertEqual(try gallery(newCopy, in: library).master.pin, "", "still the copy, with none of the original's PINs")

        // The original re-pointed to a copy of itself while it is still there: said, and its PINs follow.
        let second = try copy(original, as: "Second/Finals")
        let r = Registration(kind: .gallery, path: Library.pathKey(original), state: .listed)
        let toSecond = await library.repointCheck(r, to: second)
        XCTAssertTrue(toSecond.oldStillThere)
        XCTAssertTrue(toSecond.lines.contains { $0.hasPrefix("The folder it is listed at now is still there") }, "\(toSecond.lines)")
        XCTAssertNil(library.repoint(toSecond))
        XCTAssertEqual(try gallery(second, in: library).master.pin, "4826")

        // A folder whose gallery.json changed after the check is not listed.
        let third = try copy(second, as: "Third/Finals")
        let toThird = await library.repointCheck(Registration(kind: .gallery, path: Library.pathKey(second), state: .listed), to: third)
        XCTAssertNil(toThird.problem)
        try sidecar(#"{"contract_version": 1, "id": "someone-else", "name": "Changed"}"#, in: third)
        XCTAssertEqual(library.repoint(toThird), RepointCheck.changedSinceCheck)
        XCTAssertNoThrow(try gallery(second, in: library))
    }
}
