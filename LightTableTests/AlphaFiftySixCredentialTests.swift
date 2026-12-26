//
//  AlphaFiftySixCredentialTests.swift
//  LightTableTests
//
//  Alpha 56: gallery PINs and links kept by the gallery's stable id, copied (never moved)
//  from the old path-keyed entry on first use. Every store here is in memory (a stand-in for the Keychain, and
//  `CredentialStore.shared` is one under tests); nothing is ever deleted.
//

import XCTest

@MainActor
final class AlphaFiftySixCredentialTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default
    private let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/compat", directoryHint: .isDirectory)

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableAlpha56Credentials/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private func store() -> CredentialStore { CredentialStore(keys: KeyStore.memory().store, legacyFile: nil) }

    private func folder(_ name: String) throws -> URL {
        let url = root.appending(path: name, directoryHint: .isDirectory)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func testAPathKeyedItemIsCopiedToTheIdOnFirstUseAndTheOldItemIsLeftAsItWas() throws {
        let store = store()
        let folder = try folder("Finals")
        store.store(master: "1111", profiles: [(id: "anna", pin: "2222", link: "tok")], for: folder)
        let path = folder.standardizedFileURL.path
        let old = try XCTUnwrap(store.held(path))
        XCTAssertNil(store.held(CredentialStore.idKey("g-1")))
        let key = store.key(id: "g-1", folder: folder)
        XCTAssertEqual(key, CredentialStore.idKey("g-1"))
        var owned = old
        owned.owner = Library.pathKey(folder)
        XCTAssertEqual(store.held(key), owned, "copied, with its owner recorded (alpha 56 review)")
        XCTAssertEqual(store.held(path), old, "the old item untouched")
        // A change now goes to the id only.
        store.store(master: "3333", profiles: [(id: "anna", pin: "2222", link: "tok")], forKey: key)
        XCTAssertEqual(store.held(path), old, "still untouched")
        XCTAssertEqual(store.secrets(forKey: key).master?.pin, "3333")
    }

    func testWhenBothExistAndDifferTheIdKeyedItemWins() throws {
        let store = store()
        let folder = try folder("Finals")
        store.store(master: "1111", profiles: [], for: folder)
        store.store(master: "9999", profiles: [], forKey: CredentialStore.idKey("g-2"))
        let key = store.key(id: "g-2", folder: folder)
        XCTAssertEqual(store.secrets(forKey: key).master?.pin, "9999")
        XCTAssertEqual(store.held(folder.standardizedFileURL.path)?.master?.pin, "1111", "the old one kept as it is")
    }

    func testANewGalleryUsesItsIdFromTheStart() throws {
        let library = Library(persist: false, showDemo: false)
        let folder = try folder("New/Finals")
        let gallery = library.add(folder)
        let id = try XCTUnwrap(gallery.galleryID)
        XCTAssertEqual(JSONFile.read(gallery.sidecarURL)?["id"] as? String, id, "written with gallery.json")
        gallery.master.pin = "5555"
        let store = store()
        gallery.save(credentials: store)
        XCTAssertEqual(store.held(CredentialStore.idKey(id))?.master?.pin, "5555")
        XCTAssertNil(store.held(folder.standardizedFileURL.path), "never under its path")
    }

    func testTwoGalleriesNeverShareAKeyEvenWhenOneIsACopyOfTheOthersFolder() throws {
        let library = Library(persist: false, showDemo: false)
        let a = library.add(try folder("A/Finals"))
        let b = library.add(try folder("B/Finals"))
        XCTAssertNotEqual(a.galleryID, b.galleryID)
        let copy = root.appending(path: "A copy/Finals", directoryHint: .isDirectory)
        try fm.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: a.folder, to: copy)
        let c = library.add(copy)
        XCTAssertEqual(c.galleryID, a.galleryID, "a Finder copy has the same id")
        // Alpha 56 review: the owner is recorded in the id entry itself, not taken from the listing order.
        XCTAssertEqual(CredentialStore.shared.held(CredentialStore.idKey(try XCTUnwrap(a.galleryID)))?.owner, Library.pathKey(a.folder))
        let keys = [a, b, c].map { CredentialStore.shared.key(for: $0) }
        XCTAssertEqual(Set(keys).count, 3, "\(keys)")
    }

    /// The migration (docs/DATA-COMPATIBILITY.md): alpha 46's gallery.json, with no id, is left as it is at launch
    /// (no automatic writes) with its PINs still shown from the folder's path; the first user save gives it an id
    /// (every other field kept, one untouched copy beside it) and its PINs are copied to the id. Alpha 56's own file
    /// keeps its id through a rewrite.
    func testAGalleryJSONWithoutAnIdGetsOneAtTheFirstUserSaveAndItsPathKeyedPINsAreCopied() async throws {
        let folder = try folder("Legacy/Finals")
        try fm.copyItem(at: fixtures.appending(path: "alpha46/gallery.json"), to: folder.appending(path: Gallery.sidecarName))
        let bytes = try Data(contentsOf: folder.appending(path: Gallery.sidecarName))
        let before = try XCTUnwrap(JSONFile.read(folder.appending(path: Gallery.sidecarName)))
        CredentialStore.shared.store(master: "8080", profiles: [(id: "p1", pin: "1212", link: "tok-p1")], for: folder)
        let path = folder.standardizedFileURL.path
        let old = try XCTUnwrap(CredentialStore.shared.held(path))

        let library = Library(persist: false, showDemo: false)
        await library.launch(galleries: [folder], photoshoots: [])
        let gallery = try XCTUnwrap(library.galleries.first)
        XCTAssertEqual(try Data(contentsOf: folder.appending(path: Gallery.sidecarName)), bytes, "launch wrote nothing")
        XCTAssertNil(gallery.galleryID)
        XCTAssertEqual(gallery.master.pin, "8080")
        XCTAssertEqual(gallery.profiles.first?.linkToken, "tok-p1")

        // A PIN alone is not in gallery.json, so a real change (the cover) makes the first user save.
        XCTAssertNil(before["cover"])
        gallery.coverKey = "cover-pick.jpg"
        gallery.save()
        var after = try XCTUnwrap(JSONFile.read(folder.appending(path: Gallery.sidecarName)))
        XCTAssertEqual(after["cover"] as? String, "cover-pick.jpg")
        after["cover"] = nil
        let id = try XCTUnwrap(after["id"] as? String)
        XCTAssertEqual(gallery.galleryID, id)
        for key in ["id", "created", "updated"] where before[key] == nil { after[key] = nil }
        after["updated"] = before["updated"]
        XCTAssertTrue((after as NSDictionary).isEqual(to: before), "every other field kept")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".bak") }, [Gallery.firstEditBackupName])
        XCTAssertEqual(gallery.master.pin, "8080")
        XCTAssertEqual(gallery.profiles.first?.linkToken, "tok-p1")
        var owned = old
        owned.owner = Library.pathKey(folder)
        XCTAssertEqual(CredentialStore.shared.held(CredentialStore.idKey(id)), owned, "copied to the id, with its owner")
        XCTAssertEqual(CredentialStore.shared.held(path), old, "the path-keyed entry untouched")

        let fixed = try self.folder("Alpha56/Finals")
        try fm.copyItem(at: fixtures.appending(path: "alpha56/gallery.json"), to: fixed.appending(path: Gallery.sidecarName))
        let g = Gallery(folder: fixed, scan: false)
        g.save()
        XCTAssertEqual(JSONFile.read(fixed.appending(path: Gallery.sidecarName))?["id"] as? String, "0f1e2d3c-4b5a-4968-8778-695a4b3c2d1e")
    }
}
