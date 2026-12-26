//
//  PersonaKeyTests.swift
//  LightTableTests
//
//  The first persona's short key (`dinidh`, not `dinidh-o-brien-photography`), and the move from the long one,
//  against a throwaway registry folder and keys in memory.
//

import XCTest

@MainActor
final class PersonaKeyTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.testTemporaryDirectory.appending(path: "LightTablePersonaKeyTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data(#"{"businessName":"Dinidh O'Brien Photography"}"#.utf8).write(to: root.appending(path: "settings.json"))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testAFirstRunGivesTheShortKey() {
        let registry = PersonaRegistry(folder: root, keys: KeyStore.memory().store)
        XCTAssertEqual(registry.personas.first?.id, "dinidh")
        XCTAssertNil(registry.renamedOnLoad)
    }

    func testAnOldLongKeyBecomesShortKeepingItsImagesKeyAndGalleries() throws {
        let long = "dinidh-o-brien-photography"
        let registryFile = #"{"version":1,"migratedFromSettings":true,"personas":[{"id":"\#(long)","name":"Dinidh O'Brien Photography","logoFile":"logo-1.png"}]}"#
        try Data(registryFile.utf8).write(to: root.appending(path: "personas.json"))
        let images = root.appending(path: "Personas/\(long)")
        try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
        try Data("png".utf8).write(to: images.appending(path: "logo-1.png"))
        let (keys, contents) = KeyStore.memory([APIKeyStore.account(for: long): "api-key"])

        let registry = PersonaRegistry(folder: root, keys: keys)
        XCTAssertEqual(registry.personas.map(\.id), ["dinidh"])
        XCTAssertEqual(registry.renamedOnLoad?.old, long)
        XCTAssertEqual(contents()[APIKeyStore.account(for: "dinidh")], "api-key")
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appending(path: "Personas/dinidh/logo-1.png").path))
        XCTAssertEqual(registry.scope(of: long), .persona("dinidh"), "a gallery still naming the long key stays with it")

        let finals = root.appending(path: "Finals")
        try FileManager.default.createDirectory(at: finals, withIntermediateDirectories: true)
        try Data(#"{"persona":"\#(long)"}"#.utf8).write(to: finals.appending(path: "gallery.json"))
        let library = Library(persist: false, showDemo: false, personas: registry)
        let gallery = library.add(finals)
        // No automatic writes: the old key is followed in memory and left in gallery.json.
        XCTAssertEqual(gallery.persona, long, "kept as on disk")
        XCTAssertEqual(library.scope(of: gallery), .persona("dinidh"), "and listed under the short key")
        XCTAssertEqual(library.shownPersona(of: gallery), "dinidh")
        XCTAssertEqual(try Data(contentsOf: finals.appending(path: "gallery.json")), Data(#"{"persona":"\#(long)"}"#.utf8), "not rewritten when opened")

        let reopened = PersonaRegistry(folder: root, keys: keys)
        XCTAssertEqual(reopened.personas.map(\.id), ["dinidh"])
        XCTAssertNil(reopened.renamedOnLoad, "done once")
        XCTAssertEqual(reopened.resolve(long), "dinidh")
    }

    func testAShortKeyAlreadyTakenIsLeftAlone() throws {
        let file = #"{"migratedFromSettings":true,"personas":[{"id":"dinidh-o-brien-photography","name":"A"},{"id":"dinidh","name":"B"}]}"#
        try Data(file.utf8).write(to: root.appending(path: "personas.json"))
        let registry = PersonaRegistry(folder: root, keys: KeyStore.memory().store)
        XCTAssertEqual(registry.personas.map(\.id), ["dinidh-o-brien-photography", "dinidh"])
    }

    // MARK: Aliases (alpha 8)

    private func renamed() throws -> PersonaRegistry {
        let long = "dinidh-o-brien-photography"
        let file = #"{"migratedFromSettings":true,"personas":[{"id":"\#(long)","name":"Dinidh"}]}"#
        try Data(file.utf8).write(to: root.appending(path: "personas.json"))
        let registry = PersonaRegistry(folder: root, keys: KeyStore.memory().store)
        XCTAssertEqual(registry.aliases, [long: "dinidh"])
        return registry
    }

    func testAliasKeysAreTakenAndFollowEveryRename() throws {
        let registry = try renamed()
        let long = "dinidh-o-brien-photography"
        XCTAssertEqual(registry.add(name: "Other", id: long).id, "\(long)-2", "a new persona never takes an alias")

        XCTAssertEqual(registry.changeID("dinidh", to: "dob"), "dob")
        XCTAssertEqual(registry.aliases[long], "dob", "repointed")
        XCTAssertEqual(registry.aliases["dinidh"], "dob")
        XCTAssertEqual(registry.resolve(long), "dob")

        XCTAssertEqual(registry.changeID("\(long)-2", to: "dinidh"), "dinidh-2", "nor does a rename take another's alias")

        XCTAssertEqual(registry.changeID("dob", to: long), long, "a persona may take back its own old key")
        XCTAssertNil(registry.aliases[long], "which is then no longer an alias")
        XCTAssertEqual(registry.aliases["dob"], long)
        XCTAssertEqual(registry.aliases["dinidh"], long)

        let reopened = PersonaRegistry(folder: root, keys: KeyStore.memory().store)
        XCTAssertEqual(reopened.aliases, registry.aliases, "kept in personas.json")
    }

    func testAGalleryIsNeverPointedAtAKeyNoPersonaHas() throws {
        let registry = try renamed()
        registry.delete("dinidh")
        XCTAssertEqual(registry.aliases, [:], "a deleted persona's aliases go with it")
        let finals = root.appending(path: "Finals")
        try FileManager.default.createDirectory(at: finals, withIntermediateDirectories: true)
        try Data(#"{"persona":"dinidh-o-brien-photography"}"#.utf8).write(to: finals.appending(path: "gallery.json"))
        let gallery = Library(persist: false, showDemo: false, personas: registry).add(finals)
        XCTAssertEqual(gallery.persona, "dinidh-o-brien-photography", "left as it was, unassigned")
    }

    func testAKeyIsNotChangedWhenItsImagesCannotMove() throws {
        let registry = PersonaRegistry(folder: root, keys: KeyStore.memory().store)
        let a = registry.add(name: "Alpha")
        try registry.setImage(.logo, from: try {
            let png = root.appending(path: "logo.png")
            try Data("png".utf8).write(to: png)
            return png
        }(), for: a.id)
        try FileManager.default.createDirectory(at: root.appending(path: "Personas"), withIntermediateDirectories: true)
        try Data("in the way".utf8).write(to: root.appending(path: "Personas/beta"))
        XCTAssertNil(registry.changeID(a.id, to: "beta"))
        XCTAssertNotNil(registry.persona(a.id), "the key is unchanged")
        XCTAssertNil(registry.aliases[a.id])
        XCTAssertEqual(registry.imageURL(.logo, for: registry.persona(a.id)!).map { FileManager.default.fileExists(atPath: $0.path) }, true, "its logo is where it was")
    }
}
