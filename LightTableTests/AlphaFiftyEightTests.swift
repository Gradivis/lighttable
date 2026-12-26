//
//  AlphaFiftyEightTests.swift
//  LightTableTests
//
//  Alpha 58: photoshoot categories. Seeded lists per persona (client and Intrepid
//  Libertine), kept in personas.json only once changed, with sub-groups inside a category; a photoshoot's category in
//  photoshoot.json beside its Type, written alone and never over another tool's shape or a newer file; Home's Category
//  filter and the grouping by sub-group. Fake personas and photoshoots in a temporary folder of the test's own; nothing
//  is ever deleted or moved to the Trash.
//

import XCTest

@MainActor
final class AlphaFiftyEightTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default
    private let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/compat", directoryHint: .isDirectory)

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableAlpha58-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private static let client = ["Wedding", "Engagement", "Family", "Portrait", "Couples", "Maternity", "Headshots", "Event",
                                 "Boudoir", "Small Business", "Collaboration"]
    /// the press gallery's set list, the press gallery's tab labels, in order.
    private static let libertine = ["Wild and Natural", "Fine Art and Form", "Nova Nights", "Myth and Ritual",
                                    "Profiles + Extras"]

    private func folder(_ name: String) throws -> URL {
        let url = root.appending(path: name, directoryHint: .isDirectory)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func registry(_ settings: URL) -> PersonaRegistry { PersonaRegistry(folder: settings, keys: KeyStore.memory().store) }

    private func stored(_ settings: URL, _ id: String) throws -> [String: Any] {
        let file = try XCTUnwrap(JSONFile.read(settings.appending(path: "personas.json")))
        return try XCTUnwrap((file["personas"] as? [[String: Any]])?.first { $0["id"] as? String == id })
    }

    private func names(_ persona: [String: Any]) -> [String]? {
        (persona["categories"] as? [[String: Any]])?.compactMap { $0["name"] as? String }
    }

    // MARK: The seeded lists

    func testClientPersonasAreSeededWithTheElevenCategories() {
        var dinidh = Persona(id: "dinidh", name: "Dinidh O'Brien Photography")
        XCTAssertEqual(PhotoshootCategories.seed(for: dinidh).map(\.name), Self.client)
        XCTAssertEqual(dinidh.categoryList.map(\.name), Self.client, "the seed until the list is changed")
        XCTAssertNil(dinidh.categories)
        dinidh.server.siteAddress = "photography.example.com"
        XCTAssertFalse(PhotoshootCategories.isLibertine(dinidh))
        XCTAssertEqual(PhotoshootCategories.seed(for: Persona(id: "studio", name: "Studio")).map(\.name), Self.client)
    }

    func testIntrepidLibertineIsSeededFromThePressGalleryTabs() {
        XCTAssertEqual(PhotoshootCategories.seed(for: Persona(id: "il", name: "IL")).map(\.name), Self.libertine)
        XCTAssertEqual(PhotoshootCategories.seed(for: Persona(id: "persona-2", name: "Intrepid Libertine")).map(\.name), Self.libertine)
        var bySite = Persona(id: "x", name: "X")
        bySite.server.siteAddress = "intrepidlibertine.com"
        XCTAssertTrue(PhotoshootCategories.isLibertine(bySite))
        XCTAssertTrue(PhotoshootCategories.seed(for: Persona(id: "il", name: "IL")).allSatisfy(\.subgroups.isEmpty), "no sub-groups seeded")
    }

    // MARK: Kept with the persona settings

    func testNothingIsWrittenForTheSeedUntilTheListChangesThenTheSeedAndTheNewOneAre() throws {
        let settings = try folder("Settings")
        let registry = registry(settings)
        let il = registry.add(name: "Intrepid Libertine", id: "il")
        XCTAssertNil(try stored(settings, il.id)["categories"], "the seed is not written")

        XCTAssertEqual(registry.addCategory("  Lantern Light ", to: il.id), .success("Lantern Light"))
        XCTAssertEqual(names(try stored(settings, il.id)), Self.libertine + ["Lantern Light"])
        XCTAssertEqual(registry.persona(il.id)?.categoryList.map(\.name), Self.libertine + ["Lantern Light"])

        XCTAssertEqual(registry.addCategory("nova NIGHTS", to: il.id), .success("Nova Nights"), "an existing one is chosen, not added twice")
        XCTAssertEqual(names(try stored(settings, il.id))?.count, Self.libertine.count + 1)
        if case .success = registry.addCategory("   ", to: il.id) { XCTFail("an empty name is refused") }
        if case .success = registry.addCategory("Two\nlines", to: il.id) { XCTFail("a line break is refused") }
        XCTAssertEqual(names(try stored(settings, il.id))?.count, Self.libertine.count + 1)
    }

    func testASubgroupIsAddedInsideItsCategory() throws {
        let settings = try folder("Settings")
        let registry = registry(settings)
        let il = registry.add(name: "Intrepid Libertine", id: "il")
        XCTAssertEqual(registry.addSubgroup("Nimbus", to: "Nova Nights", of: il.id), .success("Nimbus"))
        XCTAssertEqual(registry.addSubgroup("Bay Red", to: "nova nights", of: il.id), .success("Bay Red"))
        XCTAssertEqual(registry.addSubgroup("bay red", to: "Nova Nights", of: il.id), .success("Bay Red"))
        let neon = try XCTUnwrap((try stored(settings, il.id)["categories"] as? [[String: Any]])?.first { $0["name"] as? String == "Nova Nights" })
        XCTAssertEqual(neon["subgroups"] as? [String], ["Nimbus", "Bay Red"])
        XCTAssertEqual(names(try stored(settings, il.id)), Self.libertine, "no category added by a sub-group")
        if case .success = registry.addSubgroup("Nimbus", to: "No Such Category", of: il.id) { XCTFail("a sub-group needs its category") }
    }

    func testUnknownKeysInAPersonasCategoriesSurviveAChange() throws {
        let settings = try folder("Settings")
        let url = settings.appending(path: "personas.json")
        var file = try XCTUnwrap(JSONFile.read(fixtures.appending(path: "alpha58/personas.json")))
        var personas = try XCTUnwrap(file["personas"] as? [[String: Any]])
        var categories = try XCTUnwrap(personas[0]["categories"] as? [[String: Any]])
        categories[1]["zzTheirs"] = "kept"
        personas[0]["categories"] = categories
        file["personas"] = personas
        try JSONSerialization.data(withJSONObject: file).write(to: url)

        let registry = registry(settings)
        XCTAssertEqual(registry.addCategory("Family", to: "fixture"), .success("Family"))
        let saved = try XCTUnwrap(try stored(settings, "fixture")["categories"] as? [[String: Any]])
        XCTAssertEqual(saved.compactMap { $0["name"] as? String }, ["Wedding", "Nova Nights", "Family"], "the stored list, not the seed, is added to")
        XCTAssertEqual(saved[1]["zzTheirs"] as? String, "kept")
        XCTAssertEqual(saved[1]["subgroups"] as? [String], ["Nimbus", "Bay Red"])
    }

    func testAnEntryWithNoIdKeepsItsUnknownKeysThroughAChange() throws {
        let settings = try folder("Settings")
        var file = try XCTUnwrap(JSONFile.read(fixtures.appending(path: "alpha58/personas.json")))
        var personas = try XCTUnwrap(file["personas"] as? [[String: Any]])
        personas[0]["categories"] = [["name": "Wedding", "colour": "#f00"], ["name": "Nova Nights", "subgroups": ["Nimbus"], "zzTheirs": "kept"]]
        file["personas"] = personas
        try JSONSerialization.data(withJSONObject: file).write(to: settings.appending(path: "personas.json"))

        let registry = registry(settings)
        XCTAssertEqual(registry.addSubgroup("Bay Red", to: "Nova Nights", of: "fixture"), .success("Bay Red"))
        XCTAssertEqual(registry.addCategory("Family", to: "fixture"), .success("Family"))
        let saved = try XCTUnwrap(try stored(settings, "fixture")["categories"] as? [[String: Any]])
        XCTAssertEqual(saved.compactMap { $0["name"] as? String }, ["Wedding", "Nova Nights", "Family"])
        XCTAssertEqual(saved[0]["colour"] as? String, "#f00")
        XCTAssertNil(saved[0]["id"], "no id written where the file had none")
        XCTAssertEqual(saved[1]["zzTheirs"] as? String, "kept")
        XCTAssertEqual(saved[1]["subgroups"] as? [String], ["Nimbus", "Bay Red"])
        XCTAssertEqual(saved[2]["id"] as? String, "family", "a new entry has its id")
    }

    func testGuardCategoriesOfAnotherShapeAreKeptAndAddingIsRefused() throws {
        let settings = try folder("Settings")
        let url = settings.appending(path: "personas.json")
        var file = try XCTUnwrap(JSONFile.read(fixtures.appending(path: "alpha58/personas.json")))
        var personas = try XCTUnwrap(file["personas"] as? [[String: Any]])
        personas[0]["categories"] = "Wedding, Nova Nights"
        file["personas"] = personas
        try JSONSerialization.data(withJSONObject: file).write(to: url)

        let registry = registry(settings)
        let persona = try XCTUnwrap(registry.persona("fixture"), "the persona still loads")
        XCTAssertTrue(persona.categoriesUnreadable)
        if case .success = registry.addCategory("Family", to: "fixture") { XCTFail("refused") }
        if case .success = registry.addSubgroup("Nimbus", to: "Wedding", of: "fixture") { XCTFail("refused") }
        var changed = persona
        changed.tagline = "changed"
        registry.update(changed)
        let saved = try stored(settings, "fixture")
        XCTAssertEqual(saved["tagline"] as? String, "changed")
        XCTAssertEqual(saved["categories"] as? String, "Wedding, Nova Nights", "another tool's value is left as it is")
    }

    func testAddingIsRefusedWhenPersonasJsonCantBeWritten() throws {
        let settings = try folder("Settings")
        let url = settings.appending(path: "personas.json")
        var file = try XCTUnwrap(JSONFile.read(fixtures.appending(path: "alpha58/personas.json")))
        file["version"] = 2
        try JSONSerialization.data(withJSONObject: file).write(to: url)
        let before = try Data(contentsOf: url)
        let registry = registry(settings)
        guard case let .failure(refusal) = registry.addCategory("Family", to: "fixture") else { return XCTFail("refused") }
        XCTAssertTrue(refusal.message.contains("personas.json"), refusal.message)
        XCTAssertEqual(registry.persona("fixture")?.categoryList.map(\.name), ["Wedding", "Nova Nights"], "nothing changed in memory either")
        XCTAssertEqual(try Data(contentsOf: url), before)
    }

    // MARK: A photoshoot's category, in photoshoot.json

    private func photoshootFolder(_ fixture: String, _ change: (inout [String: Any]) -> Void = { _ in }) throws -> URL {
        let shoot = try folder("Shoot-\(UUID().uuidString.prefix(6))")
        var json = try XCTUnwrap(JSONFile.read(fixtures.appending(path: fixture)))
        change(&json)
        try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]).write(to: shoot.appending(path: PhotoshootRecord.fileName))
        return shoot
    }

    func testSettingACategoryWritesOnlyTheCategoryAndKeepsEverythingElse() throws {
        let shoot = try photoshootFolder("alpha51/photoshoot.json") { $0["zzTheirs"] = ["kept": true] }
        let url = shoot.appending(path: PhotoshootRecord.fileName)
        let before = try XCTUnwrap(JSONFile.read(url))

        XCTAssertNil(PhotoshootRecord.setCategory(.init(name: "Nova Nights", subgroup: "Nimbus"), in: shoot))
        var after = try XCTUnwrap(JSONFile.read(url))
        XCTAssertEqual(after["category"] as? [String: String], ["name": "Nova Nights", "subgroup": "Nimbus"])
        after["category"] = nil
        XCTAssertTrue((after as NSDictionary).isEqual(to: before), "every other key as it was, version 1 included")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: shoot.path), [PhotoshootRecord.fileName], "no .bak: same version")
        let record = try XCTUnwrap(PhotoshootRecord.read(url))
        XCTAssertEqual(record.category, .init(name: "Nova Nights", subgroup: "Nimbus"))
        XCTAssertEqual(record.typeLabel, "Portfolio · Nova Nights · Nimbus")

        // Keys under `category` this version doesn't know stay, through a change and through clearing it.
        var json = try XCTUnwrap(JSONFile.read(url))
        json["category"] = ["name": "Nova Nights", "subgroup": "Nimbus", "zzTheirs": "kept"]
        try JSONSerialization.data(withJSONObject: json).write(to: url)
        XCTAssertNil(PhotoshootRecord.setCategory(.init(name: "Nova Nights", subgroup: nil), in: shoot))
        XCTAssertEqual(JSONFile.read(url)?["category"] as? [String: String], ["name": "Nova Nights", "zzTheirs": "kept"])
        XCTAssertNil(PhotoshootRecord.setCategory(nil, in: shoot))
        XCTAssertEqual(JSONFile.read(url)?["category"] as? [String: String], ["zzTheirs": "kept"])
        XCTAssertNil(PhotoshootRecord.read(url)?.category)

        // With nothing else under it, clearing removes the key.
        let plain = try photoshootFolder("alpha51/photoshoot.json") { $0["category"] = ["name": "Wedding"] }
        XCTAssertNil(PhotoshootRecord.setCategory(nil, in: plain))
        XCTAssertNil(JSONFile.read(plain.appending(path: PhotoshootRecord.fileName))?["category"])
    }

    func testACategoryOfAnotherShapeIsNeverReplaced() throws {
        for value: Any in [7, ["Nova Nights"], "Nova Nights"] {
            let shoot = try photoshootFolder("alpha51/photoshoot.json") { $0["category"] = value }
            let url = shoot.appending(path: PhotoshootRecord.fileName)
            let before = try Data(contentsOf: url)
            let record = try XCTUnwrap(PhotoshootRecord.read(url), "\(value): the record still loads")
            XCTAssertTrue(record.categoryOtherShape, "\(value)")
            XCTAssertNotNil(PhotoshootRecord.setCategory(.init(name: "Wedding"), in: shoot), "\(value): refused")
            XCTAssertEqual(try Data(contentsOf: url), before, "\(value): byte for byte as it was")
        }
        let named = try photoshootFolder("alpha51/photoshoot.json") { $0["category"] = "Nova Nights" }
        XCTAssertEqual(PhotoshootRecord.read(named.appending(path: PhotoshootRecord.fileName))?.category?.name, "Nova Nights",
                       "a plain name (another tool's) is shown")
    }

    func testGuardANewerPhotoshootJsonIsNeverGivenACategory() throws {
        let shoot = try folder("Newer")
        let url = shoot.appending(path: PhotoshootRecord.fileName)
        try fm.copyItem(at: fixtures.appending(path: "newer/photoshoot.json"), to: url)
        let before = try Data(contentsOf: url)
        XCTAssertNotNil(PhotoshootRecord.setCategory(.init(name: "Wedding"), in: shoot))
        XCTAssertEqual(try Data(contentsOf: url), before)
    }

    func testOlderRecordsLoadUnchangedAndARewriteKeepsTheCategory() throws {
        let old = try XCTUnwrap(PhotoshootRecord.read(fixtures.appending(path: "alpha46/photoshoot.json")))
        XCTAssertNil(old.category)
        XCTAssertFalse(old.categoryOtherShape)
        XCTAssertEqual(old.typeLabel, old.kind.label, "no category: the Type reads as before")

        let shoot = try photoshootFolder("alpha58/photoshoot.json")
        let url = shoot.appending(path: PhotoshootRecord.fileName)
        let record = try XCTUnwrap(PhotoshootRecord.read(url))
        XCTAssertEqual(record.category, .init(name: "Nova Nights", subgroup: "Nimbus"))
        XCTAssertEqual(record.typeLabel, "Press · Nova Nights · Nimbus")
        try record.write(in: shoot)
        XCTAssertEqual(JSONFile.read(url)?["category"] as? [String: String], ["name": "Nova Nights", "subgroup": "Nimbus"])
    }

    // MARK: Home: the Category filter and the grouping by sub-group

    func testHomeFiltersPhotoshootsByCategoryAndLeavesGalleriesAlone() throws {
        let neon = GalleryFacts(name: "A", client: nil, tags: [], galleries: 1, category: "Nova Nights", subgroup: "Nimbus")
        let wedding = GalleryFacts(name: "B", client: nil, tags: [], galleries: 0, category: "Wedding")
        let none = GalleryFacts(name: "C", client: nil, tags: [], galleries: 0)
        let gallery = GalleryFacts(name: "G", client: nil, tags: [])
        var filter = HomeFilter()
        XCTAssertEqual([neon, wedding, none, gallery].filter(filter.passes).map(\.name), ["A", "B", "C", "G"], "all photoshoots by default")
        filter.category = .named(Tags.key("NOVA nights"))
        XCTAssertTrue(filter.narrows)
        XCTAssertEqual([neon, wedding, none, gallery].filter(filter.passes).map(\.name), ["A", "G"])
        filter.category = .none
        XCTAssertEqual([neon, wedding, none, gallery].filter(filter.passes).map(\.name), ["C", "G"])

        let settings = try folder("Settings")
        let library = Library(persist: false, showDemo: false, personas: registry(settings), places: StoragePlaces(folder: settings))
        var record = PhotoshootRecord(json: ["id": "s1", "name": "Neon test", "kind": "press"])
        record.category = .init(name: "Nova Nights", subgroup: "Bay Red")
        let facts = library.facts(of: Photoshoot(folder: try folder("S1"), record: record))
        XCTAssertEqual(facts.category, "Nova Nights")
        XCTAssertEqual(facts.subgroup, "Bay Red")
        XCTAssertEqual(library.summary(of: Photoshoot(folder: try folder("S2"), record: record)).kind, "Press · Nova Nights · Bay Red")
    }

    func testPhotoshootsAreGroupedBySubgroupInTheCategorysOrder() throws {
        func shoot(_ name: String, _ subgroup: String?) throws -> Photoshoot {
            var record = PhotoshootRecord(json: ["id": name, "name": name])
            record.category = .init(name: "Nova Nights", subgroup: subgroup)
            return Photoshoot(folder: try folder(name), record: record)
        }
        let shoots = [try shoot("a", nil), try shoot("b", "Bay Red"), try shoot("c", "zebra"), try shoot("d", "nimbus"), try shoot("e", "Bay Red")]
        let groups = PhotoshootCategories.grouped(shoots, order: ["Nimbus", "Bay Red", "Empty One"])
        XCTAssertEqual(groups.map(\.title), ["Nimbus", "Bay Red", "zebra", PhotoshootCategories.noSubgroup],
                       "the list's order (matched without case), then others by name, then none; empty groups left out")
        XCTAssertEqual(groups.map { $0.shoots.map(\.record.id) }, [["d"], ["b", "e"], ["c"], ["a"]], "the order shown kept inside each group")
    }
}
