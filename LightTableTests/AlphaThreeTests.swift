//
//  AlphaThreeTests.swift
//  LightTableTests
//
//  Personas (the move from alpha 2's settings, the registry on disk, per-persona Keychain accounts with a stub in
//  place of the Keychain), a gallery's persona, cover and tags in the sidecar, tag suggestions and Home's filters.
//

import XCTest

final class AlphaThreeTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.testTemporaryDirectory.appending(path: "LightTableTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func writeAlphaTwoSettings(logo: Bool) throws {
        var settings = AppSettingsData()
        settings.businessName = "Example Studio"
        settings.tagline = "Weddings"
        settings.accentHex = "#112233"
        settings.server = WebServer(host: "server.example.com", user: "photos", port: 2222, keyPath: "~/.ssh/id_ed25519",
                                    siteAddress: "gallery.example.com")
        if logo {
            settings.logoFile = "logo.png"
            try Data("png".utf8).write(to: root.appending(path: "logo.png"))
        }
        try JSONEncoder().encode(settings).write(to: root.appending(path: "settings.json"))
    }

    // MARK: Personas

    func testMigrationMakesAFirstPersonaAndLeavesTheOldSettingsAlone() throws {
        try writeAlphaTwoSettings(logo: true)
        let before = try Data(contentsOf: root.appending(path: "settings.json"))
        let keys = KeyStore.memory([APIKeyStore.legacyAccount: "secret-key"])

        let registry = PersonaRegistry(folder: root, keys: keys.store)
        XCTAssertTrue(registry.migratedFromSettings)
        let first = try XCTUnwrap(registry.personas.first)
        XCTAssertEqual(first.id, "example", "the name's first word, as the gallery pipeline's keys are (alpha 7)")
        XCTAssertEqual(first.name, "Example Studio")
        XCTAssertEqual(first.tagline, "Weddings")
        XCTAssertEqual(first.accentHex, "#112233")
        XCTAssertEqual(first.server.host, "server.example.com")
        XCTAssertEqual(first.server.port, 2222)
        XCTAssertFalse(first.isExample)
        XCTAssertEqual(registry.personas.filter(\.isExample).map(\.name), ["Studio", "Portfolio"])

        let logo = try XCTUnwrap(registry.imageURL(.logo, for: first))
        XCTAssertEqual(try Data(contentsOf: logo), Data("png".utf8), "the logo is copied")
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appending(path: "logo.png").path), "and the original stays")
        XCTAssertEqual(try Data(contentsOf: root.appending(path: "settings.json")), before, "settings.json is never changed")
        XCTAssertEqual(keys.contents()[APIKeyStore.account(for: first.id)], "secret-key", "the API key is copied to the persona")
        XCTAssertEqual(keys.contents()[APIKeyStore.legacyAccount], "secret-key", "and the old one is left")

        // A second launch reads the registry and doesn't migrate again.
        registry.update({ var p = first; p.name = "Renamed"; return p }())
        let again = PersonaRegistry(folder: root, keys: keys.store)
        XCTAssertEqual(again.personas.first?.name, "Renamed")
        XCTAssertEqual(again.personas.count, 3)
    }

    func testNoOldSettingsMeansOnlyTheExamples() {
        let registry = PersonaRegistry(folder: root, keys: KeyStore.memory().store)
        XCTAssertFalse(registry.migratedFromSettings)
        XCTAssertEqual(registry.personas.map(\.id), ["studio", "portfolio"])
        XCTAssertTrue(registry.visible(showExamples: false).isEmpty)
    }

    func testRegistryRoundTripAndUniqueIDs() throws {
        let keys = KeyStore.memory()
        let registry = PersonaRegistry(folder: root, keys: keys.store)
        let il = registry.add(name: "IL")
        XCTAssertEqual(il.id, "il", "a pipeline's persona value is just the slug")
        let other = registry.add(name: "Studio")
        XCTAssertEqual(other.id, "studio-2", "never the same id as another persona")
        var edited = il
        edited.server = WebServer(host: "host.example.org", user: "me", port: 22, keyPath: "", siteAddress: "il.example.org")
        edited.coverFile = "cover.jpg"
        registry.update(edited)

        let reopened = PersonaRegistry(folder: root, keys: keys.store)
        XCTAssertEqual(reopened.persona("il"), edited)
        XCTAssertEqual(reopened.personas.map(\.id), ["studio", "portfolio", "il", "studio-2"])

        let json = try String(contentsOf: root.appending(path: "personas.json"), encoding: .utf8)
        XCTAssertFalse(json.contains("secret"), "no secret is ever in the registry")
        XCTAssertEqual(reopened.scope(of: "il"), .persona("il"))
        XCTAssertEqual(reopened.scope(of: "no-such-key"), .unassigned, "a persona the registry doesn't know is unassigned")
        XCTAssertEqual(reopened.scope(of: nil), .unassigned)
    }

    func testPerPersonaKeychainAccountsAndDeleteAndRename() throws {
        XCTAssertEqual(APIKeyStore.account(for: "il"), "web-server-api-key.il")
        XCTAssertNotEqual(APIKeyStore.account(for: "il"), APIKeyStore.account(for: "studio"))

        let keys = KeyStore.memory()
        let registry = PersonaRegistry(folder: root, keys: keys.store)
        let a = registry.add(name: "Alpha"), b = registry.add(name: "Beta")
        _ = registry.setAPIKey("key-a", for: a.id)
        _ = registry.setAPIKey("key-b", for: b.id)
        XCTAssertEqual(try registry.apiKey(for: a.id).get(), "key-a")
        XCTAssertEqual(try registry.apiKey(for: b.id).get(), "key-b")

        let new = try XCTUnwrap(registry.changeID(a.id, to: "Alpha One"))
        XCTAssertEqual(new, "alpha-one")
        XCTAssertEqual(try registry.apiKey(for: new).get(), "key-a", "the key moves with the id")
        XCTAssertNil(keys.contents()[APIKeyStore.account(for: "alpha")])

        registry.delete(b.id)
        XCTAssertNil(registry.persona(b.id))
        XCTAssertNil(keys.contents()[APIKeyStore.account(for: b.id)], "deleting forgets the key")
    }

    func testDeletingAPersonaNeverTouchesItsGalleries() throws {
        let registry = PersonaRegistry(folder: root.appending(path: "support"), keys: KeyStore.memory().store)
        let persona = registry.add(name: "Gone")
        let finals = root.appending(path: "Finals")
        try FileManager.default.createDirectory(at: finals, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["name": "Shoot", "persona": persona.id]).write(to: finals.appending(path: Gallery.sidecarName))
        let before = try Data(contentsOf: finals.appending(path: Gallery.sidecarName))

        registry.delete(persona.id)
        XCTAssertEqual(try Data(contentsOf: finals.appending(path: Gallery.sidecarName)), before)
        XCTAssertEqual(registry.scope(of: Gallery(folder: finals).persona), .unassigned)
    }

    // MARK: Sidecar

    func testPersonaCoverAndTagsRoundTripKeepingUnknownKeys() throws {
        try FileManager.default.createDirectory(at: root.appending(path: "Ceremony"), withIntermediateDirectories: true)
        try Data().write(to: root.appending(path: "Ceremony/IMG_1.jpg"))
        try JSONSerialization.data(withJSONObject: ["name": "Wedding", "project": "pipeline-thing", "tags": ["Wedding", " wedding ", "Portrait"]])
            .write(to: root.appending(path: Gallery.sidecarName))

        let gallery = Gallery(folder: root)
        XCTAssertNil(gallery.persona)
        XCTAssertEqual(gallery.tags, ["Wedding", "Portrait"], "repeats are dropped when read")
        gallery.persona = "studio"
        gallery.tags = Tags.adding("Editorial", to: gallery.tags)
        gallery.coverKey = "Ceremony/IMG_1.jpg"
        gallery.save()

        let out = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: root.appending(path: Gallery.sidecarName))) as? [String: Any])
        XCTAssertEqual(out["persona"] as? String, "studio")
        XCTAssertEqual(out["tags"] as? [String], ["Wedding", "Portrait", "Editorial"])
        XCTAssertEqual(out["cover"] as? String, "Ceremony/IMG_1.jpg")
        XCTAssertEqual(out["project"] as? String, "pipeline-thing", "unknown keys survive")

        let reopened = Gallery(folder: root)
        XCTAssertEqual(reopened.persona, "studio")
        XCTAssertEqual(reopened.tags, ["Wedding", "Portrait", "Editorial"])
        XCTAssertEqual(reopened.cover?.id, "Ceremony/IMG_1.jpg")

        reopened.persona = nil
        reopened.tags = []
        reopened.coverKey = nil
        reopened.save()
        let cleared = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: root.appending(path: Gallery.sidecarName))) as? [String: Any])
        XCTAssertNil(cleared["persona"])
        XCTAssertNil(cleared["tags"])
        XCTAssertNil(cleared["cover"])
    }

    func testAPersonaWrittenByAnotherToolMeanwhileSurvivesASave() throws {
        try JSONSerialization.data(withJSONObject: ["name": "Shoot"]).write(to: root.appending(path: Gallery.sidecarName))
        let gallery = Gallery(folder: root)
        // The gallery pipeline sets the persona while LightTable has the gallery open.
        try JSONSerialization.data(withJSONObject: ["name": "Shoot", "persona": "il"]).write(to: root.appending(path: Gallery.sidecarName))
        gallery.name = "Shoot, renamed"
        gallery.save()
        let out = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: root.appending(path: Gallery.sidecarName))) as? [String: Any])
        XCTAssertEqual(out["persona"] as? String, "il")
        XCTAssertEqual(out["name"] as? String, "Shoot, renamed")
    }

    func testAMissingCoverFallsBackToTheFirstPhotoButIsKept() throws {
        try Data().write(to: root.appending(path: "A.jpg"))
        try JSONSerialization.data(withJSONObject: ["cover": "Gone.jpg"]).write(to: root.appending(path: Gallery.sidecarName))
        let gallery = Gallery(folder: root)
        XCTAssertEqual(gallery.cover?.id, "A.jpg")
        XCTAssertEqual(gallery.coverKey, "Gone.jpg")
    }

    // MARK: Tags and filters

    func testTagNormalisingAndSuggestions() {
        XCTAssertEqual(Tags.normalised("  Fine   art "), "Fine art")
        XCTAssertNil(Tags.normalised(" , "))
        XCTAssertEqual(Tags.adding("wedding", to: ["Wedding"]), ["Wedding"], "same tag in another case is not added twice")
        XCTAssertEqual(Tags.removing("PORTRAIT", from: ["Wedding", "Portrait"]), ["Wedding"])

        let known = Tags.counts([["Wedding", "Portrait"], ["portrait"], ["Fine Art"], ["Street", "Portrait"]])
        XCTAssertEqual(known.first?.tag, "Portrait")
        XCTAssertEqual(known.first?.count, 3)
        XCTAssertEqual(Tags.suggestions(for: "p", known: known, excluding: []), ["Portrait"])
        XCTAssertEqual(Tags.suggestions(for: "art", known: known, excluding: []), ["Fine Art"], "a later word can match")
        XCTAssertEqual(Tags.suggestions(for: "por", known: known, excluding: ["portrait"]), [], "never one already on the gallery")
        XCTAssertEqual(Tags.suggestions(for: "", known: known, excluding: [], limit: 2), ["Portrait", "Fine Art"])
        XCTAssertEqual(Tags.suggestions(for: "é", known: Tags.counts([["Éditorial"]]), excluding: []), ["Éditorial"])
    }

    func testHomeFilterCombinesClientTagsAndSearch() {
        let anna = Client(id: "anna", name: "Anna Ferreira")
        let facts = [
            GalleryFacts(name: "Sintra wedding", client: anna, tags: ["Wedding", "Portrait"]),
            GalleryFacts(name: "Street & Protest", client: Client(name: "The Example Post"), tags: ["Editorial"]),
            GalleryFacts(name: "Coastal", client: nil, tags: ["Portrait", "Travel"]),
        ]
        func names(_ filter: HomeFilter) -> [String] { facts.filter(filter.passes).map(\.name) }

        XCTAssertEqual(names(HomeFilter()).count, 3)
        XCTAssertFalse(HomeFilter().isActive)
        XCTAssertEqual(names(HomeFilter(tags: [Tags.key("portrait")])), ["Sintra wedding", "Coastal"])
        XCTAssertEqual(names(HomeFilter(tags: [Tags.key("Wedding"), Tags.key("Travel")])), ["Sintra wedding", "Coastal"], "any chosen tag")
        XCTAssertEqual(names(HomeFilter(tags: [Tags.key("Portrait"), Tags.key("Travel")], matchAll: true)), ["Coastal"], "or every one")
        XCTAssertEqual(names(HomeFilter(client: .none)), ["Coastal"])
        XCTAssertEqual(names(HomeFilter(client: .client("anna"), tags: [Tags.key("Travel")])), [])
        XCTAssertEqual(names(HomeFilter(search: "example")), ["Street & Protest"], "search reads the client's name")
        XCTAssertEqual(names(HomeFilter(search: "TRAVEL coastal")), ["Coastal"], "every word, any field, any case")
        XCTAssertEqual(names(HomeFilter(search: "ferreira portrait")), ["Sintra wedding"])

        let chips = HomeFilter.chipCounts(facts, filter: HomeFilter(search: "s"))
        XCTAssertEqual(chips.first { $0.tag == "Portrait" }?.count, 2, "counts follow the search and client, not the other chips")
    }
}
