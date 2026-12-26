//
//  ArtemisAboutToolTests.swift
//  LightTableTests
//
//  MCP slice 3 (lt-mcp3): set_photoshoot_about, behind the same switch as create_photoshoot. A record only edit of the
//  About card (category, sub-group) through the window's own calls. LT-RENAME-UI: a new name is refused (rename_photoshoot). Fake folders under a unique temporary folder,
//  an in-memory switch and persona store, no Keychain. Nothing is deleted.
//

import XCTest

@MainActor
final class ArtemisAboutToolTests: XCTestCase {
    private var root: URL!
    private var values: ArtemisSwitches.Values!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableArtemisAbout/\(UUID().uuidString)", directoryHint: .isDirectory)
        for folder in [root.appending(path: "Photography/Fixture Studio"), root.appending(path: "Photography/Libertine"), root.appending(path: "Bench")] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        values = ArtemisSwitches.Values()
    }

    // MARK: Set-up

    private func library() -> Library {
        let registry = PersonaRegistry(folder: root.appending(path: "Settings/Registry-\(UUID().uuidString)"), keys: KeyStore.memory().store)
        for (id, name, finals) in [("fx-studio", "Fixture Studio", "Fixture Studio"), ("il", "Intrepid Libertine", "Libertine")] {
            var p = registry.add(name: name, id: id)
            p.finalsFolder = FolderRef(root.appending(path: "Photography/\(finals)"))
            p.photoDumpFolder = FolderRef(root.appending(path: "Bench"))
            registry.update(p)
        }
        return Library(persist: false, showDemo: false, personas: registry,
                       places: StoragePlaces(folder: root.appending(path: "Settings/\(UUID().uuidString)")))
    }

    @discardableResult
    private func make(_ library: Library, _ name: String, persona: String = "fx-studio") throws -> Photoshoot {
        let p = try XCTUnwrap(library.personas.persona(persona))
        let (record, _) = try library.createPhotoshootWithGallery(PhotoshootPlan.make(name: name, kind: .portfolio, persona: p, client: nil, places: library.places))
        return try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
    }

    private func registry(_ library: Library) throws -> ToolRegistry {
        try ArtemisTools(library: library, navigator: Navigator(start: .personas), switches: ArtemisSwitches(values: values)).makeRegistry()
    }

    private func args(_ shoot: Photoshoot, _ more: [String: JSON]) -> [String: JSON] {
        var a = more
        a["photoshoot"] = .string(ArtemisTools.id(of: shoot))
        return a
    }

    private func ok(_ registry: ToolRegistry, _ a: [String: JSON]) async throws -> [String: JSON] {
        guard case let .ok(out) = try await registry.tools["set_photoshoot_about"]!.run(a) else { throw ToolError("asked instead of running") }
        return try XCTUnwrap(out.objectValue)
    }

    private func asks(_ registry: ToolRegistry, _ a: [String: JSON]) async throws -> PendingItem? {
        guard case let .needsConfirmation(pending) = try await registry.tools["set_photoshoot_about"]!.run(a) else { return nil }
        return pending
    }

    private func refused(_ registry: ToolRegistry, _ a: [String: JSON]) async -> String? {
        do { _ = try await registry.tools["set_photoshoot_about"]!.run(a); return nil } catch let error as ToolError { return error.message } catch { return "\(error)" }
    }

    /// Every file and folder under the fake Mac's photography and RAW Workbench folders with its bytes.
    private func disk() throws -> [String: Data] {
        var out: [String: Data] = [:]
        for top in ["Photography", "Bench"] {
            for case let path as String in fm.enumerator(atPath: root.appending(path: top).path) ?? NSEnumerator() {
                let url = root.appending(path: top).appending(path: path)
                var dir: ObjCBool = false
                if fm.fileExists(atPath: url.path, isDirectory: &dir), !dir.boolValue { out["\(top)/\(path)"] = try Data(contentsOf: url) } else { out["\(top)/\(path)"] = Data() }
            }
        }
        return out
    }

    /// What differs between two snapshots: files added, changed or gone, by path.
    private func differences(_ before: [String: Data], _ after: [String: Data]) -> (added: Set<String>, changed: Set<String>, gone: Set<String>) {
        (Set(after.keys).subtracting(before.keys), Set(before.keys).intersection(after.keys).filter { before[$0] != after[$0] }, Set(before.keys).subtracting(after.keys))
    }

    private func current(_ library: Library, _ shoot: Photoshoot) throws -> Photoshoot { try XCTUnwrap(library.photoshoot(shoot.id)) }

    // MARK: The switch

    func testTheToolIsCataloguedAsAWriteThatMayAsk() throws {
        let tools = try registry(library()).tools
        XCTAssertEqual(tools["set_photoshoot_about"]?.mayNeedConfirmation, true)
        XCTAssertTrue(ArtemisTools.ingestToolNames.contains("set_photoshoot_about"))
    }

    func testSwitchOffAsksAndChangesNothingThenDoItChangesIt() async throws {
        let library = library()
        let shoot = try make(library, "Gate Test")
        let registry = try registry(library)
        let before = try disk()
        let pending = try await asks(registry, args(shoot, ["category": "Wedding", "sub_group": "Church"]))
        let summary = try XCTUnwrap(pending?.summary)
        XCTAssertTrue(summary.contains("Category: \u{201C}none\u{201D} to \u{201C}Wedding\u{201D}"), summary)
        XCTAssertTrue(summary.contains("Sub-group: \u{201C}none\u{201D} to \u{201C}Church\u{201D}"), summary)
        XCTAssertEqual(library.artemisRequest?.id, pending?.id)
        XCTAssertEqual(try disk(), before, "nothing written while it waits")
        XCTAssertNil(try current(library, shoot).record.category)

        let problem = await library.confirmArtemisRequest()
        XCTAssertNil(problem)
        XCTAssertEqual(try current(library, shoot).record.category, .init(name: "Wedding", subgroup: "Church"))
        XCTAssertNotEqual(try disk(), before, "positive control: the same comparison sees Do It's change")
    }

    func testSwitchOnRunsWithoutAsking() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        let shoot = try make(library, "Gate Test")
        let out = try await ok(try registry(library), args(shoot, ["category": "Wedding"]))
        XCTAssertNil(library.artemisRequest, "nothing asked")
        XCTAssertEqual(out["category"], "Wedding")
        XCTAssertEqual(out["changed"], ["category"])
        XCTAssertEqual(out["record_only"], true)
        XCTAssertEqual(try current(library, shoot).record.category, .init(name: "Wedding"))
    }

    func testAskingWhileAnotherRequestWaitsQueuesIt() async throws {
        let library = library()
        let one = try make(library, "One")
        let two = try make(library, "Two")
        let registry = try registry(library)
        _ = try await asks(registry, args(one, ["category": "Wedding"]))
        let second = try await asks(registry, args(two, ["category": "Family"]))
        XCTAssertTrue(second?.summary.contains(ArtemisRequest.queued(1)) == true, second?.summary ?? "ran")
        XCTAssertEqual(library.artemisQueue.count, 1, "ASK-UX-b: queued behind the first, not refused")
    }

    func testAQueuedChangeIsWorkedOutAgainWhenShown() async throws {
        let library = library()
        let one = try make(library, "One")
        let registry = try registry(library)
        _ = try await asks(registry, args(one, ["category": "Wedding"]))
        _ = try await asks(registry, args(one, ["category": "Family"]))
        let first = await library.confirmArtemisRequest()
        XCTAssertNil(first, "the first change")
        await library.refreshArtemisRequest(try XCTUnwrap(library.artemisRequest?.id))
        XCTAssertTrue(library.artemisRequest?.summary.contains("Category: \u{201C}Wedding\u{201D} to \u{201C}Family\u{201D}") == true,
                      library.artemisRequest?.summary ?? "dropped")
        let second = await library.confirmArtemisRequest()
        XCTAssertNil(second, "the second, asked before the first was done, is done as shown")
        XCTAssertEqual(try current(library, one).record.category, .init(name: "Family"))
    }

    /// MULTI-b review fix: two changes of one photoshoot ticked together; the second is worked out again after the first
    /// is done, so neither is refused as changed.
    func testTwoChangesOfOnePhotoshootTickedTogetherBothSucceed() async throws {
        let library = library()
        let one = try make(library, "One")
        let registry = try registry(library)
        let askedFirst = try await asks(registry, args(one, ["category": "Wedding"]))
        let askedSecond = try await asks(registry, args(one, ["category": "Family"]))
        let first = try XCTUnwrap(askedFirst)
        let second = try XCTUnwrap(askedSecond)
        // The refresh started when the first was shown, held so the batch runs under it.
        let early = try XCTUnwrap(library.artemisRefresh)
        let problems = await library.approveArtemisRequests([first.id, second.id])
        XCTAssertEqual(problems, [])
        XCTAssertEqual(library.artemisOutcomes[first.id]?.state, .done)
        XCTAssertEqual(library.artemisOutcomes[second.id]?.state, .done)
        XCTAssertEqual(try current(library, one).record.category, .init(name: "Family"))
        XCTAssertTrue(library.artemisWaiting.isEmpty)
        // That refresh, however late it ends, records nothing over either outcome.
        await early.value
        XCTAssertEqual(library.artemisOutcomes[first.id]?.state, .done)
        XCTAssertEqual(library.artemisOutcomes[second.id]?.state, .done)
    }

    /// MULTI-b delta review: a change and then one back again, ticked together: the second is worked out after the
    /// first is done, so it is not dropped as "already reads as asked"; both are done and the category is back.
    func testAChangeAndBackTickedTogetherBothSucceed() async throws {
        let library = library()
        let one = try make(library, "One")
        let registry = try registry(library)
        let asked = try await asks(registry, args(one, ["category": "Wedding"]))
        let first = try XCTUnwrap(asked)
        let back = ArtemisRequest.AboutChange(category: .init(old: "Wedding", new: nil))
        XCTAssertNil(library.ask(ArtemisRequest(id: "back", ask: library.artemisAboutQuestion(one, back), action: .setPhotoshootAbout(shoot: one.id, back))))
        let problems = await library.approveArtemisRequests([first.id, "back"])
        XCTAssertEqual(problems, [])
        XCTAssertEqual(library.artemisOutcomes[first.id]?.state, .done)
        XCTAssertEqual(library.artemisOutcomes["back"]?.state, .done)
        XCTAssertNil(try current(library, one).record.category)
    }

    /// Review fix: a refresh older than the latest writes nothing, so it never drops or rewrites a newer plan.
    func testAnOlderRefreshNeverOverwritesANewerPlan() async throws {
        let library = library()
        let one = try make(library, "One")
        // Worked out now it would change nothing and be dropped; a stale generation leaves it waiting.
        let same = ArtemisRequest.AboutChange(category: .init(old: nil, new: nil))
        let request = ArtemisRequest(id: "same", ask: library.artemisAboutQuestion(one, same), action: .setPhotoshootAbout(shoot: one.id, same))
        library.artemisRequest = request
        library.artemisRefreshGeneration = 2
        await library.refreshArtemisRequest(request.id, generation: 1)
        XCTAssertEqual(library.artemisRequest?.id, request.id, "the stale refresh dropped nothing")
        XCTAssertNil(library.artemisOutcomes[request.id])
        await library.refreshArtemisRequest(request.id, generation: 2)
        XCTAssertNil(library.artemisRequest, "the current one does")
        XCTAssertEqual(library.artemisOutcomes[request.id]?.state, .dropped)
    }

    // MARK: Only the keys given

    func testEachKeyAloneLeavesTheOthers() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        let shoot = try make(library, "Gate Test")
        let registry = try registry(library)
        _ = try await ok(registry, args(shoot, ["category": "Nova Nights", "sub_group": "Bay Red"]))
        XCTAssertEqual(try current(library, shoot).record.category, .init(name: "Nova Nights", subgroup: "Bay Red"))

        _ = try await ok(registry, args(shoot, ["name": "Gate Test"]))
        var now = try current(library, shoot)
        XCTAssertEqual(now.record.category, .init(name: "Nova Nights", subgroup: "Bay Red"), "the name given unchanged leaves category and sub-group")

        _ = try await ok(registry, args(shoot, ["sub_group": "Randoms"]))
        now = try current(library, shoot)
        XCTAssertEqual(now.record.name, "Gate Test", "sub_group alone leaves the name")
        XCTAssertEqual(now.record.category, .init(name: "Nova Nights", subgroup: "Randoms"))

        _ = try await ok(registry, args(shoot, ["category": "nova nights"]))
        now = try current(library, shoot)
        XCTAssertEqual(now.record.category, .init(name: "Nova Nights", subgroup: "Randoms"), "the same category spelt otherwise keeps its sub-group")
    }

    func testAnOtherKeyInTheRecordIsKept() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        let shoot = try make(library, "Gate Test")
        let url = shoot.folder.appending(path: PhotoshootRecord.fileName)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        json["somethingElse"] = "kept"
        try JSONSerialization.data(withJSONObject: json).write(to: url)
        library.reloadPhotoshoots()
        _ = try await ok(try registry(library), args(shoot, ["category": "Wedding"]))
        let after = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        XCTAssertEqual(after["somethingElse"] as? String, "kept")
        XCTAssertEqual(after["id"] as? String, shoot.record.id)
        XCTAssertEqual(after["name"] as? String, "Gate Test")
    }

    func testClearingFollowsTheWindow() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        let shoot = try make(library, "Gate Test")
        let registry = try registry(library)
        _ = try await ok(registry, args(shoot, ["category": "Wedding", "sub_group": "Church"]))

        // Sub-group cleared with null: the category stays, as No Sub-group does.
        _ = try await ok(registry, args(shoot, ["sub_group": .null]))
        XCTAssertEqual(try current(library, shoot).record.category, .init(name: "Wedding"))

        // And with an empty string.
        _ = try await ok(registry, args(shoot, ["sub_group": "Church"]))
        XCTAssertEqual(try current(library, shoot).record.category?.subgroup, "Church", "positive control: it was set again")
        _ = try await ok(registry, args(shoot, ["sub_group": "  "]))
        XCTAssertEqual(try current(library, shoot).record.category, .init(name: "Wedding"))

        // Category cleared: the window's No Category removes both, so the sub-group has to be named in the same call.
        _ = try await ok(registry, args(shoot, ["sub_group": "Church"]))
        let refusal = await refused(registry, args(shoot, ["category": .null]))
        XCTAssertTrue(refusal?.contains("say sub_group too") == true, refusal ?? "ran")
        XCTAssertEqual(try current(library, shoot).record.category, .init(name: "Wedding", subgroup: "Church"), "refused: unchanged")
        _ = try await ok(registry, args(shoot, ["category": "", "sub_group": .null]))
        XCTAssertNil(try current(library, shoot).record.category)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: shoot.folder.appending(path: PhotoshootRecord.fileName))) as? [String: Any])
        XCTAssertNil(json["category"], "the key is gone from photoshoot.json, as the window leaves it")
    }

    func testNothingToChangeIsSaidAndNeverAsked() async throws {
        let library = library()
        let shoot = try make(library, "Gate Test")
        let registry = try registry(library)
        let before = try disk()
        let out = try await ok(registry, args(shoot, ["name": "Gate Test", "sub_group": .null]))
        XCTAssertEqual(out["changed"], [])
        XCTAssertNil(library.artemisRequest)
        XCTAssertEqual(try disk(), before)
    }

    func testAChangedCategoryNeedsItsSubGroupSaid() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        let shoot = try make(library, "Gate Test")
        let registry = try registry(library)
        _ = try await ok(registry, args(shoot, ["category": "Wedding", "sub_group": "Church"]))
        let before = try disk()
        let refusal = await refused(registry, args(shoot, ["category": "Family"]))
        XCTAssertTrue(refusal?.contains("Church") == true, refusal ?? "ran")
        XCTAssertEqual(try disk(), before)
        let alone = await refused(registry, args(try make(library, "Plain"), ["sub_group": "Church"]))
        XCTAssertTrue(alone?.contains("needs a category") == true, alone ?? "ran")
        _ = try await ok(registry, args(shoot, ["category": "Family", "sub_group": "Cousins"]))
        XCTAssertEqual(try current(library, shoot).record.category, .init(name: "Family", subgroup: "Cousins"), "positive control: saying both works")
    }

    // MARK: Record only

    func testNoFolderOrFileIsRenamedMovedMadeOrDeletedBeyondTheRecord() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        let shoot = try make(library, "Gate Test")
        // A card of originals in the Workbench folder and a Final, which must stay exactly where they are.
        let raw = URL(fileURLWithPath: shoot.record.photoDumpPath)
        try Data([1, 2, 3]).write(to: raw.appending(path: "IMG_0001.CR2"))
        let finals = shoot.folder.appending(path: "Finals")
        try fm.createDirectory(at: finals, withIntermediateDirectories: true)
        try Data([4, 5]).write(to: finals.appending(path: "final.jpg"))
        let before = try disk()
        let record = "Photography/Fixture Studio/Gate Test/" + PhotoshootRecord.fileName

        _ = try await ok(try registry(library), args(shoot, ["category": "Nova Nights", "sub_group": "Gate Test"]))
        let after = try disk()
        let diff = differences(before, after)
        XCTAssertTrue(diff.gone.isEmpty, "nothing is gone: \(diff.gone)")
        XCTAssertEqual(diff.changed, [record], "only the record's bytes changed")
        XCTAssertTrue(diff.added.isEmpty, "nothing added: \(diff.added)")
        XCTAssertEqual(try current(library, shoot).folder.lastPathComponent, "Gate Test", "the folder keeps its name")
        XCTAssertEqual(try current(library, shoot).record.name, "Gate Test")
        XCTAssertTrue(fm.fileExists(atPath: raw.appending(path: "IMG_0001.CR2").path))
        XCTAssertTrue(fm.fileExists(atPath: finals.appending(path: "final.jpg").path))
        // Positive control: the comparison does see a moved file.
        try fm.moveItem(at: finals.appending(path: "final.jpg"), to: finals.appending(path: "moved.jpg"))
        XCTAssertFalse(differences(after, try disk()).gone.isEmpty)
    }

    func testACategoryOnlyChangeWritesNothingButTheRecord() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        let shoot = try make(library, "Gate Test")
        let before = try disk()
        _ = try await ok(try registry(library), args(shoot, ["category": "Wedding"]))
        let diff = differences(before, try disk())
        XCTAssertEqual(diff.changed, ["Photography/Fixture Studio/Gate Test/" + PhotoshootRecord.fileName])
        XCTAssertTrue(diff.added.isEmpty && diff.gone.isEmpty, "no copy, no new file: \(diff.added) \(diff.gone)")
    }

    // MARK: Refusals

    func testRefusalsChangeNothing() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        let shoot = try make(library, "Gate Test")
        let other = try make(library, "Bay Red")
        let registry = try registry(library)
        let before = try disk()

        let unknown = await refused(registry, ["photoshoot": "nope", "name": "X"])
        XCTAssertTrue(unknown?.contains("No photoshoot") == true, unknown ?? "ran")
        let duplicate = await refused(registry, args(shoot, ["name": "  bay red "]))
        XCTAssertEqual(duplicate, Library.aboutNameRefusal, "LT-RENAME-UI: any new name")
        for bad in ["", "   ", "a/b", "a:b", ".hidden"] {
            let refusal = await refused(registry, args(shoot, ["name": .string(bad)]))
            XCTAssertNotNil(refusal, "name \"\(bad)\"")
        }
        let nullName = await refused(registry, args(shoot, ["name": .null]))
        XCTAssertTrue(nullName?.contains("can't be cleared") == true, nullName ?? "ran")
        let long = await refused(registry, args(shoot, ["category": .string(String(repeating: "x", count: 61))]))
        XCTAssertTrue(long?.contains("60 characters") == true, long ?? "ran")
        let control = await refused(registry, args(shoot, ["category": "line\nbreak"]))
        XCTAssertNotNil(control)
        let notText = await refused(registry, args(shoot, ["category": .number(5)]))
        XCTAssertNotNil(notText)
        let extra = await refused(registry, args(shoot, ["folder": "/tmp"]))
        XCTAssertNotNil(extra)
        XCTAssertEqual(try disk(), before)
        XCTAssertNil(library.artemisRequest)

        // Positive control: the same checks pass on a good call.
        _ = try await ok(registry, args(shoot, ["category": "Wedding"]))
        XCTAssertEqual(try current(library, shoot).record.category, .init(name: "Wedding"))
        XCTAssertEqual(try current(library, other).record.name, "Bay Red")
    }

    func testAPhotoshootSentToLightroomCannotBeRenamedButCanBeCategorised() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        let shoot = try make(library, "Gate Test")
        try Data("{}".utf8).write(to: shoot.folder.appending(path: Lightroom.fileName))
        let registry = try registry(library)
        let before = try disk()
        let refusal = await refused(registry, args(shoot, ["name": "Gate Two"]))
        XCTAssertEqual(refusal, Library.aboutNameRefusal)
        XCTAssertEqual(try disk(), before)
        _ = try await ok(registry, args(shoot, ["category": "Wedding"]))
        XCTAssertEqual(try current(library, shoot).record.category, .init(name: "Wedding"), "the window leaves the category open")
        XCTAssertEqual(try current(library, shoot).record.name, "Gate Test")
    }

    func testAnArchivedPhotoshootCannotBeRenamed() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        let shoot = try make(library, "Gate Test")
        let archived = await library.archive(shoot)
        try XCTSkipIf(archived != nil, "could not archive in this fixture: \(archived ?? "")")
        let registry = try registry(library)
        let refusal = await refused(registry, args(shoot, ["name": "Gate Two"]))
        XCTAssertNotNil(refusal, "an archived photoshoot's name is not changed")
        XCTAssertNotEqual(library.photoshoot(shoot.id)?.record.name, "Gate Two")
    }

    func testACategoryWrittenByAnotherToolIsLeftAlone() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        let shoot = try make(library, "Gate Test")
        let url = shoot.folder.appending(path: PhotoshootRecord.fileName)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        json["category"] = "Plain Text Category"
        try JSONSerialization.data(withJSONObject: json).write(to: url)
        library.reloadPhotoshoots()
        XCTAssertTrue(try current(library, shoot).record.categoryOtherShape, "fixture")
        let registry = try registry(library)
        let before = try disk()
        let refusal = await refused(registry, args(shoot, ["category": "Wedding"]))
        XCTAssertTrue(refusal?.contains("another shape") == true, refusal ?? "ran")
        XCTAssertEqual(try disk(), before)
        let out = try await ok(registry, args(shoot, ["name": "Gate Test"]))
        XCTAssertEqual(out["changed"], [], "positive control: the call itself still answers")
    }

    // MARK: Do It checks again

    /// LT-RENAME-UI: a new name is refused whole, asked or not, alone or with a category: nothing is written.
    func testANewNameIsRefusedForRenamePhotoshoot() async throws {
        let library = library()
        let shoot = try make(library, "Gate Test")
        let registry = try registry(library)
        let before = try disk()
        let alone = await refused(registry, args(shoot, ["name": "Gate Two"]))
        XCTAssertEqual(alone, Library.aboutNameRefusal)
        XCTAssertTrue(alone?.contains("rename_photoshoot") == true)
        let withCategory = await refused(registry, args(shoot, ["name": "Gate Two", "category": "Wedding"]))
        XCTAssertEqual(withCategory, Library.aboutNameRefusal)
        XCTAssertNil(library.artemisRequest, "nothing asked")
        values.set[ArtemisSwitches.ingestKey] = true
        let atOnce = await refused(registry, args(shoot, ["name": "Gate Two"]))
        XCTAssertEqual(atOnce, Library.aboutNameRefusal, "with the switch on too")
        XCTAssertEqual(try disk(), before)
        XCTAssertEqual(try current(library, shoot).record.name, "Gate Test")
        XCTAssertNil(try current(library, shoot).record.category)
    }

    func testDoItRefusesWhenTheCategoryChangedSinceTheQuestion() async throws {
        let library = library()
        let shoot = try make(library, "Gate Test")
        let registry = try registry(library)
        _ = try await asks(registry, args(shoot, ["category": "Wedding"]))
        XCTAssertNil(library.setCategory(.init(name: "Family"), of: shoot))
        let problem = await library.confirmArtemisRequest()
        XCTAssertTrue(problem?.contains("has changed since the assistant asked") == true, problem ?? "done")
        XCTAssertEqual(try current(library, shoot).record.category, .init(name: "Family"))
    }

    /// LT-RENAME-UI: a name change asked before this build (still waiting) is refused at Do It and writes nothing.
    func testDoItRefusesANameChangeAskedBeforeNamesWentToTheRename() async throws {
        let library = library()
        let shoot = try make(library, "Gate Test")
        let old = ArtemisRequest.AboutChange(name: .init(old: "Gate Test", new: "Gate Two"))
        XCTAssertNil(library.ask(ArtemisRequest(id: "old", ask: library.artemisAboutQuestion(shoot, old), action: .setPhotoshootAbout(shoot: shoot.id, old))))
        let before = try disk()
        let problem = await library.confirmArtemisRequest()
        XCTAssertEqual(problem, Library.aboutNameRefusal)
        XCTAssertEqual(try disk(), before)
        XCTAssertEqual(try current(library, shoot).record.name, "Gate Test")
    }

    func testDoItAfterAnUnrelatedChangeStillWorks() async throws {
        let library = library()
        let shoot = try make(library, "Gate Test")
        let registry = try registry(library)
        _ = try await asks(registry, args(shoot, ["category": "Wedding"]))
        XCTAssertNil(PhotoshootRecord.setShootDay("2026-12-01", in: shoot.folder), "a key the assistant did not name")
        library.reloadPhotoshoots()
        let problem = await library.confirmArtemisRequest()
        XCTAssertNil(problem, "positive control for the refusals above: the same Do It goes through when nothing it named changed")
        XCTAssertEqual(try current(library, shoot).record.category, .init(name: "Wedding"))
        XCTAssertEqual(try current(library, shoot).record.name, "Gate Test", "the unnamed keys were never touched")
    }

    func testDoItAfterTheQuestionExpiredDoesNothing() async throws {
        let library = library()
        let shoot = try make(library, "Gate Test")
        _ = try await asks(try registry(library), args(shoot, ["category": "Wedding"]))
        let problem = await library.confirmArtemisRequest(now: Date().addingTimeInterval(ArtemisRequest.lifetime + 5))
        XCTAssertEqual(problem, ArtemisRequest.expiredNote)
        XCTAssertNil(try current(library, shoot).record.category)
    }

    // MARK: Review fix round (B1, N1 to N3)

    func testASubGroupOnlyQuestionNamesTheCategoryAndDoItRefusesWhenItMoved() async throws {
        let library = library()
        let shoot = try make(library, "Gate Test")
        XCTAssertNil(library.setCategory(.init(name: "Wedding"), of: shoot))
        let registry = try registry(library)
        let pending = try await asks(registry, args(shoot, ["sub_group": "Series 1"]))
        XCTAssertTrue(pending?.summary.contains("in \u{201C}Wedding\u{201D}") == true, pending?.summary ?? "ran")
        // Before Do It, the user moves it to another category in the window.
        XCTAssertNil(library.setCategory(.init(name: "Family"), of: try current(library, shoot)))
        let listBefore = try XCTUnwrap(library.personas.persona("fx-studio")).categoryList
        let problem = await library.confirmArtemisRequest()
        XCTAssertTrue(problem?.contains("has changed since the assistant asked") == true, problem ?? "done")
        XCTAssertEqual(try current(library, shoot).record.category, .init(name: "Family"), "never Family / Series 1")
        XCTAssertEqual(try XCTUnwrap(library.personas.persona("fx-studio")).categoryList, listBefore, "personas.json untouched")
    }

    func testASubGroupOnlyDoItStillWorksWhenTheCategoryIsTheSame() async throws {
        let library = library()
        let shoot = try make(library, "Gate Test")
        XCTAssertNil(library.setCategory(.init(name: "Wedding"), of: shoot))
        _ = try await asks(try registry(library), args(shoot, ["sub_group": "Series 1"]))
        let problem = await library.confirmArtemisRequest()
        XCTAssertNil(problem, "positive control")
        XCTAssertEqual(try current(library, shoot).record.category, .init(name: "Wedding", subgroup: "Series 1"))
    }

    func testASubGroupNotInThePersonasListForAnUnlistedOwnCategoryIsRefusedAsTheWindowDoes() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        let shoot = try make(library, "Gate Test")
        XCTAssertNil(library.setCategory(.init(name: "Legacy"), of: shoot))
        let listBefore = try XCTUnwrap(library.personas.persona("fx-studio")).categoryList
        let refusal = await refused(try registry(library), args(shoot, ["sub_group": "Series 1"]))
        XCTAssertTrue(refusal?.contains("isn't in this persona's categories") == true, refusal ?? "ran")
        XCTAssertEqual(try XCTUnwrap(library.personas.persona("fx-studio")).categoryList, listBefore, "Legacy was not added to personas.json")
        XCTAssertEqual(try current(library, shoot).record.category, .init(name: "Legacy"))
        // Clearing is still fine, as in the window.
        _ = try await ok(try registry(library), args(shoot, ["category": .null]))
        XCTAssertNil(try current(library, shoot).record.category)
    }

    func testThePersonasListIsWrittenOnlyWhenSomethingIsNew() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        let shoot = try make(library, "Gate Test")
        let registry = try registry(library)
        func list() throws -> [PersonaCategory] { try XCTUnwrap(library.personas.persona("fx-studio")).categoryList }
        let seed = try list()
        _ = try await ok(registry, args(shoot, ["category": "Wedding"]))
        XCTAssertEqual(try list(), seed, "a listed category adds nothing")
        _ = try await ok(registry, args(shoot, ["sub_group": "Series 1"]))
        XCTAssertNotEqual(try list(), seed, "positive control: a new sub-group is added")
        XCTAssertEqual(try list().first { $0.name == "Wedding" }?.subgroups, ["Series 1"])
    }

    func testAPausedPersonaListOnlyRefusesWhatNeedsIt() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        let shoot = try make(library, "Gate Test")
        let registry = try registry(library)
        _ = try await ok(registry, args(shoot, ["category": "Wedding", "sub_group": "Series 1"]))
        library.personas.pause(waitingFor: root.appending(path: "iCloud/Settings"), iCloudRoot: root.appending(path: "iCloud"))
        // Needs a new entry in the list: refused before anything is asked or written.
        values.set[ArtemisSwitches.ingestKey] = false
        let before = try disk()
        let refusal = await refused(registry, args(shoot, ["sub_group": "Series 2"]))
        XCTAssertEqual(refusal?.contains(SettingsLocation.paused), true, refusal ?? "asked")
        XCTAssertNil(library.artemisRequest, "refused when asking, not after the user approved")
        XCTAssertEqual(try disk(), before)
        // Needs nothing from the list: allowed, as in the window.
        values.set[ArtemisSwitches.ingestKey] = true
        _ = try await ok(registry, args(shoot, ["sub_group": .null]))
        XCTAssertEqual(try current(library, shoot).record.category, .init(name: "Wedding"))
        _ = try await ok(registry, args(shoot, ["category": "Wedding", "sub_group": "Series 1"]))
        XCTAssertEqual(try current(library, shoot).record.category?.subgroup, "Series 1", "a sub-group already in the list")
    }

    func testAFailureAfterTheCategorySaysWhatDidChange() async throws {
        let library = library()
        let shoot = try make(library, "Gate Test")
        let change = try library.artemisAboutChange(shoot, .init(category: .set("Brand New"), subGroup: .set("Series 1")))
        let listBefore = try XCTUnwrap(library.personas.persona("fx-studio")).categoryList
        struct Stop: Error {}
        var thrown: String?
        do { try library.artemisSetAbout(shoot, change) { step in if step == "category" { throw Stop() } } } catch let error as ToolError { thrown = error.message }
        XCTAssertTrue(thrown?.contains("The category and sub-group were recorded.") == true, thrown ?? "no error")
        XCTAssertTrue(thrown?.contains("persona's list was not changed") == true, thrown ?? "no error")
        XCTAssertEqual(try current(library, shoot).record.category, .init(name: "Brand New", subgroup: "Series 1"))
        XCTAssertEqual(try XCTUnwrap(library.personas.persona("fx-studio")).categoryList, listBefore, "the list is written last, so it is untouched")
        // Positive control: without the failure the same change goes through whole.
        let again = try make(library, "Gate Three")
        let whole = try library.artemisAboutChange(again, .init(category: .set("Brand New"), subGroup: .set("Series 1")))
        try library.artemisSetAbout(again, whole)
        XCTAssertEqual(try current(library, again).record.category, .init(name: "Brand New", subgroup: "Series 1"))
    }

    // MARK: Review fix round (B2, N5, N6)

    private func subGroups(_ library: Library, _ category: String) throws -> [String]? {
        try XCTUnwrap(library.personas.persona("fx-studio")).categoryList.first { $0.name == category }?.subgroups
    }

    func testMovingToAnotherCategoryKeepingTheSubGroupNameWorksWithTheSwitchOn() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        let shoot = try make(library, "Gate Test")
        let registry = try registry(library)
        _ = try await ok(registry, args(shoot, ["category": "Wedding", "sub_group": "Church"]))
        XCTAssertEqual(try subGroups(library, "Family"), [], "Family starts without Church")
        let out = try await ok(registry, args(shoot, ["category": "Family", "sub_group": "Church"]))
        XCTAssertEqual(out["changed"], ["category", "sub_group"])
        XCTAssertEqual(try current(library, shoot).record.category, .init(name: "Family", subgroup: "Church"))
        XCTAssertEqual(try subGroups(library, "Family"), ["Church"], "the new category's list gains it")
        XCTAssertEqual(try subGroups(library, "Wedding"), ["Church"], "the old one keeps its own")
    }

    func testMovingToAnotherCategoryKeepingTheSubGroupNameAsksAndDoItWorksWithTheSwitchOff() async throws {
        let library = library()
        let shoot = try make(library, "Gate Test")
        XCTAssertNil(library.setCategory(.init(name: "Wedding", subgroup: "Church"), of: shoot))
        let pending = try await asks(try registry(library), args(shoot, ["category": "Family", "sub_group": "Church"]))
        let summary = try XCTUnwrap(pending?.summary)
        XCTAssertTrue(summary.contains("Category: \u{201C}Wedding\u{201D} to \u{201C}Family\u{201D}"), summary)
        XCTAssertTrue(summary.contains("Sub-group: stays \u{201C}Church\u{201D}"), summary)
        XCTAssertTrue(summary.contains("Adds: the sub-group \u{201C}Church\u{201D}"), summary)
        let problem = await library.confirmArtemisRequest()
        XCTAssertNil(problem)
        XCTAssertEqual(try current(library, shoot).record.category, .init(name: "Family", subgroup: "Church"))
        XCTAssertEqual(try subGroups(library, "Family"), ["Church"])
    }

    func testDoItRefusesWhenThePersonasListLostAnEntrySinceTheQuestion() async throws {
        let library = library()
        let shoot = try make(library, "Gate Test")
        let pending = try await asks(try registry(library), args(shoot, ["category": "Wedding"]))
        XCTAssertFalse(pending?.summary.contains("Adds: ") == true, pending?.summary ?? "ran")
        // Before Do It, the user deletes Wedding from the persona's list.
        var persona = try XCTUnwrap(library.personas.persona("fx-studio"))
        persona.categories = persona.categoryList.filter { $0.name != "Wedding" }
        library.personas.update(persona)
        let listBefore = try XCTUnwrap(library.personas.persona("fx-studio")).categoryList
        let problem = await library.confirmArtemisRequest()
        XCTAssertTrue(problem?.contains("has changed since the assistant asked") == true, problem ?? "done")
        XCTAssertEqual(try XCTUnwrap(library.personas.persona("fx-studio")).categoryList, listBefore, "Wedding was not added back unannounced")
        XCTAssertNil(try current(library, shoot).record.category)
    }

    func testAFailureAfterAddingTheCategorySaysItWasAdded() throws {
        let library = library()
        let shoot = try make(library, "Gate Test")
        let change = try library.artemisAboutChange(shoot, .init(category: .set("Brand New"), subGroup: .set("Series 1")))
        XCTAssertEqual(change.addCategory, "Brand New")
        XCTAssertEqual(change.addSubGroup, "Series 1")
        struct Stop: Error {}
        var thrown: String?
        do { try library.artemisSetAbout(shoot, change) { step in if step == "list category" { throw Stop() } } } catch let error as ToolError { thrown = error.message }
        XCTAssertTrue(thrown?.contains("\u{201C}Brand New\u{201D} was added to the persona's categories") == true, thrown ?? "no error")
        XCTAssertTrue(thrown?.contains("sub-group was not added") == true, thrown ?? "no error")
        XCTAssertEqual(try subGroups(library, "Brand New"), [], "the category is in the list, the sub-group is not")
    }

    func testTheQuestionSaysWhatElseIsWritten() async throws {
        let library = library()
        let shoot = try make(library, "Gate Test")
        let registry = try registry(library)
        let new = try await asks(registry, args(shoot, ["category": "Brand New", "sub_group": "Series 1"]))
        let text = try XCTUnwrap(new?.summary)
        XCTAssertTrue(text.contains("Adds: \u{201C}Brand New\u{201D}"), text)
        XCTAssertTrue(text.contains("Series 1"), text)
        XCTAssertTrue(text.contains("Fixture Studio"), text)
        XCTAssertNotNil(library.takeArtemisRequest(), "taken, so the next question can be asked")
        let plain = try await asks(registry, args(shoot, ["category": "Wedding"]))
        XCTAssertFalse(plain?.summary.contains("Adds: ") == true, plain?.summary ?? "ran")
        XCTAssertFalse(plain?.summary.contains("copy of the old record") == true, plain?.summary ?? "ran")
    }

    // MARK: The Nova Nights case

    func testNovaNightsCase() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        let registry = try registry(library)
        let gate = try make(library, "Gate Test", persona: "il")
        let others = try ["Bay Red", "Randoms", "04", "Red Lamp Detail"].map { try make(library, $0, persona: "il") }
        XCTAssertTrue(try XCTUnwrap(library.personas.persona("il")).categoryList.contains { $0.name == "Nova Nights" }, "the libertine seed has it")
        let before = try disk()

        let out = try await ok(registry, args(gate, ["category": "Nova Nights", "sub_group": "Gate Test"]))
        XCTAssertEqual(out["changed"], ["category", "sub_group"])
        for shoot in others {
            _ = try await ok(registry, args(shoot, ["category": "Nova Nights", "sub_group": .string(shoot.record.name)]))
        }

        let now = try current(library, gate)
        XCTAssertEqual(now.record.name, "Gate Test", "LT-RENAME-UI: renaming is rename_photoshoot's")
        XCTAssertEqual(now.record.category, .init(name: "Nova Nights", subgroup: "Gate Test"))
        XCTAssertEqual(now.folder.lastPathComponent, "Gate Test", "the folder is untouched")
        for shoot in others { XCTAssertEqual(try current(library, shoot).record.category, .init(name: "Nova Nights", subgroup: shoot.record.name)) }

        let list = try XCTUnwrap(library.personas.persona("il")).categoryList
        XCTAssertEqual(list.filter { $0.name == "Nova Nights" }.count, 1, "not added twice")
        XCTAssertEqual(list.first { $0.name == "Nova Nights" }?.subgroups, ["Gate Test", "Bay Red", "Randoms", "04", "Red Lamp Detail"])
        XCTAssertEqual(Set(differences(before, try disk()).changed.map { ($0 as NSString).lastPathComponent }), [PhotoshootRecord.fileName])

        // Positive control: the window's own grouping puts them under those sub-groups.
        let grouped = PhotoshootCategories.grouped([now] + others.map { try! current(library, $0) }, order: list.first { $0.name == "Nova Nights" }?.subgroups ?? [])
        XCTAssertEqual(grouped.map(\.title), ["Gate Test", "Bay Red", "Randoms", "04", "Red Lamp Detail"])
    }

    // MARK: ASK-UX-e: several About cards as one request

    private func items(_ list: [(Photoshoot, [String: JSON])]) -> JSON {
        .array(list.map { shoot, more in .object(args(shoot, more)) })
    }

    func testItemsAreOneQuestionAndOneDoIt() async throws {
        let library = library()
        let one = try make(library, "Gate One"), two = try make(library, "Gate Two"), three = try make(library, "Gate Three")
        let registry = try registry(library)
        let before = try disk()
        let a: [String: JSON] = ["category": "Brand New", "items": items([(one, ["name": "Gate Uno"]), (two, [:]), (three, [:])])]
        let pending = try await asks(registry, a)
        let summary = try XCTUnwrap(pending?.summary)
        let question = try XCTUnwrap(library.artemisRequest?.ask)
        XCTAssertEqual(question.title, "Change 2 photoshoots' About cards?")
        XCTAssertEqual(question.facts.map(\.label), ["Category", "Adds"], "what both share, once")
        XCTAssertEqual(question.facts.first?.value, "\u{201C}none\u{201D} to \u{201C}Brand New\u{201D}")
        XCTAssertEqual(question.sections.first?.heading, "Photoshoots (2)")
        XCTAssertEqual(question.sections.first?.lines, ["Gate Two", "Gate Three"])
        XCTAssertTrue(summary.contains("Left out (1):\n- Gate One: " + Library.aboutNameRefusal), "LT-RENAME-UI: a new name is left out: \(summary)")
        XCTAssertEqual(try disk(), before, "nothing written before Do It")

        do { let problem = await library.confirmArtemisRequest(); XCTAssertNil(problem, problem ?? "") }
        XCTAssertEqual(try current(library, one).record.name, "Gate One")
        XCTAssertNil(try current(library, one).record.category)
        XCTAssertEqual(try current(library, two).record.category, .init(name: "Brand New"))
        XCTAssertEqual(try current(library, three).record.category, .init(name: "Brand New"))
        XCTAssertEqual(library.personas.persona("fx-studio")?.categoryList.filter { $0.name == "Brand New" }.count, 1, "added to the list once")

        // Asked again: nothing to change, answered at once, item by item.
        let again = try await ok(registry, a)
        XCTAssertEqual(again["written"], false)
        let rows = again["photoshoots"]?.arrayValue ?? []
        XCTAssertEqual(rows.count, 3)
        XCTAssertNotNil(rows[0]["refused"]?.stringValue)
        XCTAssertEqual(rows[1]["changed"], [])
        XCTAssertEqual(rows[2]["changed"], [])
    }

    func testItemsRunAtOnceWithTheSwitchOn() async throws {
        values.set[ArtemisSwitches.ingestKey] = true
        let library = library()
        let one = try make(library, "Gate One"), two = try make(library, "Gate Two")
        let registry = try registry(library)
        let out = try await ok(registry, ["items": items([(one, ["category": "Wedding", "sub_group": "Church"]), (two, ["category": "Family"])])])
        XCTAssertEqual(out["written"], true)
        XCTAssertEqual(out["photoshoots"]?.arrayValue?.map { $0["changed"] ?? .null } ?? [], [["category", "sub_group"], ["category"]])
        XCTAssertEqual(try current(library, one).record.category, .init(name: "Wedding", subgroup: "Church"))
        XCTAssertEqual(try current(library, two).record.category, .init(name: "Family"))
        XCTAssertNil(library.artemisRequest)
    }

    func testAQueuedBatchIsWorkedOutAgainWhenShown() async throws {
        let library = library()
        let one = try make(library, "Gate One"), two = try make(library, "Gate Two")
        let registry = try registry(library)
        _ = try await asks(registry, args(one, ["category": "Brand New"]))
        let pending = try await asks(registry, ["category": "Brand New", "items": items([(one, [:]), (two, [:])])])
        XCTAssertEqual(library.artemisQueue.map(\.id), [pending?.id].compactMap { $0 })
        do { let problem = await library.confirmArtemisRequest(); XCTAssertNil(problem, problem ?? "") }
        // The batch is shown now: worked out again, Gate One is already in Brand New and the list has it.
        for _ in 0..<50 where library.artemisRequest?.ask.title != "Change \u{201C}Gate Two\u{201D}'s About card?" { await Task.yield() }
        let question = try XCTUnwrap(library.artemisRequest?.ask)
        XCTAssertEqual(question.title, "Change \u{201C}Gate Two\u{201D}'s About card?")
        XCTAssertEqual(question.sections.last?.lines, ["Gate One"], "already as asked")
        do { let problem = await library.confirmArtemisRequest(); XCTAssertNil(problem, problem ?? "") }
        XCTAssertEqual(try current(library, two).record.category, .init(name: "Brand New"))
    }

    func testItemRefusals() async throws {
        let library = library()
        let one = try make(library, "Gate One")
        let registry = try registry(library)
        do { let refusal = await refused(registry, ["name": "X", "items": items([(one, [:])])]); XCTAssertNotNil(refusal) }
        do { let refusal = await refused(registry, ["items": .array([])]); XCTAssertNotNil(refusal) }
        do { let refusal = await refused(registry, ["items": ["not an object"]]); XCTAssertNotNil(refusal) }
        do { let refusal = await refused(registry, ["items": items([(one, ["colour": "red"])])]); XCTAssertNotNil(refusal) }
        do { let refusal = await refused(registry, ["items": [["photoshoot": "no-such-id"]]]); XCTAssertNotNil(refusal) }
        do { let refusal = await refused(registry, [:]); XCTAssertNotNil(refusal, "a photoshoot or items") }
        XCTAssertNil(library.artemisRequest)
    }
}
