//
//  ArtemisFinalMetaToolsTests.swift
//  LightTableTests
//
//  FINAL-META: set_final_metadata and export_finals_meta through the registry, from Artemis's side: set words and stars,
//  then export, then read finals-meta.json as a script would. A throwaway photoshoot whose finals are a few bytes named
//  .jpg (never a photo), its own captions with no model, and a counter on analysis.json writes. Every file is under this
//  run's own temporary folder; a final "deleted" in a test is moved to a folder there. Nothing is deleted.
//

import XCTest

@MainActor
final class ArtemisFinalMetaToolsTests: XCTestCase {
    private var root: URL!
    private var values: ArtemisSwitches.Values!
    private var captions: FinalsCaptions!
    private let fm = FileManager.default
    private let writes = Counter()

    private final class Counter { var analysis = 0 }

    private struct NoModel: PhotoDescriber {
        var model: String { "none" }
        func unavailable() async -> String? { "No model in tests." }
        func describe(_ photo: URL) async throws -> GeneratedCaption { throw AnalysisProblem(reason: "No model in tests.") }
    }

    private struct Idle: IdleGate { func waitUntilIdle() async {} }

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableFinalMeta/\(UUID().uuidString)", directoryHint: .isDirectory)
        for folder in [root.appending(path: "Photography/Fixture Studio"), root.appending(path: "Bench"), root.appending(path: "Moved")] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        values = ArtemisSwitches.Values()
        captions = FinalsCaptions(indexURL: root.appending(path: "Support/analysis.json"), describer: NoModel(), vision: NoVision(), gate: Idle(), pause: .zero)
    }

    // MARK: Set-up

    private func library() -> Library {
        let registry = PersonaRegistry(folder: root.appending(path: "Settings/Registry-\(UUID().uuidString)"), keys: KeyStore.memory().store)
        var p = registry.add(name: "Fixture Studio", id: "fx-studio")
        p.finalsFolder = FolderRef(root.appending(path: "Photography/Fixture Studio"))
        p.photoDumpFolder = FolderRef(root.appending(path: "Bench"))
        registry.update(p)
        let library = Library(persist: false, showDemo: false, personas: registry,
                              places: StoragePlaces(folder: root.appending(path: "Settings/\(UUID().uuidString)")))
        let captions = captions!, writes = writes
        library.artemisCaptions = { captions }
        library.artemisAnalysisUpdate = { url, change in
            writes.analysis += 1
            return try ShootAnalysis.update(url, change: change)
        }
        return library
    }

    private func shoot(_ library: Library) throws -> Photoshoot {
        let p = try XCTUnwrap(library.personas.persona("fx-studio"))
        let (record, _) = try library.createPhotoshootWithGallery(PhotoshootPlan.make(name: "Gate Test", kind: .portfolio, persona: p, client: nil, places: library.places))
        let shoot = try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
        try fm.createDirectory(at: finals(shoot), withIntermediateDirectories: true)
        return shoot
    }

    private func finals(_ shoot: Photoshoot) -> URL { URL(fileURLWithPath: shoot.record.finalsPath, isDirectory: true) }
    private func analysisFile(_ shoot: Photoshoot) -> URL { shoot.folder.appending(path: ShootAnalysis.fileName) }
    private func metaFile(_ shoot: Photoshoot) -> URL { shoot.folder.appending(path: FinalMeta.fileName) }

    /// A final of a few bytes; with `original`, recorded in finals.json as LightTable's export of it (`version`: a version 2+).
    @discardableResult
    private func final(_ name: String, in shoot: Photoshoot, original: String? = nil, version: String? = nil) throws -> URL {
        let url = finals(shoot).appending(path: name)
        try Data("not a photo".utf8).write(to: url)
        if let original {
            var record = FinalRecord(original: original, originalStamp: FileStamp(size: 1, modified: 1), sidecar: nil, sidecarStamp: nil,
                                     edits: .none, exported: .now, engine: "test", finalStamp: FileStamp(size: 11, modified: 1), source: .lightTable)
            record.version = version
            try FinalsRecord.write([name: record], in: shoot.folder, photoshoot: shoot.record.id)
        }
        return url
    }

    private func stored(_ name: String, in shoot: Photoshoot, raw: RawIdentity? = nil) -> Caption {
        ShootAnalysis.load(analysisFile(shoot))?.entry(final: name, raw: raw) ?? Caption()
    }

    private func starsOnDisk(_ shoot: Photoshoot) -> [String: Int] { PhotoshootPicks.readChecked(in: shoot.folder)?.ratings[.finals] ?? [:] }

    private func registry(_ library: Library) throws -> ToolRegistry {
        try ArtemisTools(library: library, navigator: Navigator(start: .personas), switches: ArtemisSwitches(values: values)).makeRegistry()
    }

    private func run(_ registry: ToolRegistry, _ tool: String, _ a: [String: JSON]) async throws -> ToolResult {
        try await XCTUnwrap(registry.tools[tool]).run(a)
    }

    private func refused(_ registry: ToolRegistry, _ tool: String, _ a: [String: JSON]) async -> String? {
        do { _ = try await run(registry, tool, a); return nil } catch let error as ToolError { return error.message } catch { return "\(error)" }
    }

    private func set(_ registry: ToolRegistry, _ a: [String: JSON]) async throws -> JSON {
        var a = a
        a["photoshoot"] = "Gate Test"
        guard case let .ok(out) = try await run(registry, "set_final_metadata", a) else { throw ToolError("asked with the switch on") }
        return out
    }

    /// Runs export_finals_meta and reads the file back as a script would, with no app.
    private func export(_ registry: ToolRegistry, _ shoot: Photoshoot) async throws -> [String: Any] {
        guard case let .ok(out) = try await run(registry, "export_finals_meta", ["photoshoot": "Gate Test"]) else { throw ToolError("export asked") }
        XCTAssertEqual(out["file"]?.stringValue, metaFile(shoot).path)
        let data = try Data(contentsOf: metaFile(shoot))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func entry(_ document: [String: Any], _ name: String) throws -> [String: Any] {
        try XCTUnwrap((document["finals"] as? [String: Any])?[name] as? [String: Any], name)
    }

    // MARK: Catalogue

    func testBothToolsAreCataloguedTheWriteMayAskAndTheExportNeverDoes() throws {
        let tools = try registry(library()).tools
        XCTAssertEqual(tools["set_final_metadata"]?.mayNeedConfirmation, true)
        XCTAssertEqual(tools["export_finals_meta"]?.mayNeedConfirmation, false)
        for name in ArtemisTools.finalMetaToolNames { XCTAssertFalse(ToolRegistry.isSensitiveName(name), name) }
    }

    // MARK: set_final_metadata

    func testSwitchOffAsksAndWritesNothingThenDoItSavesHisWordsAndTheStars() async throws {
        let library = library()
        let shoot = try shoot(library)
        try final("A.jpg", in: shoot)
        let registry = try registry(library)
        let result = try await run(registry, "set_final_metadata", ["photoshoot": "Gate Test", "finals": ["A.jpg"], "description": "A gate on the wall.",
                                                                    "keywords": ["gate", "Red light"], "stars": 4])
        guard case let .needsConfirmation(pending) = result else { return XCTFail("ran without asking") }
        XCTAssertTrue(pending.summary.contains("A.jpg"), pending.summary)
        XCTAssertFalse(fm.fileExists(atPath: analysisFile(shoot).path), "nothing written before Do It")
        XCTAssertEqual(starsOnDisk(shoot), [:])

        let problem = await library.confirmArtemisRequest()
        XCTAssertNil(problem)
        let caption = stored("A.jpg", in: shoot)
        XCTAssertEqual(caption.description, "A gate on the wall.")
        XCTAssertEqual(caption.keywords, ["gate", "Red light"], "his own words keep their case")
        XCTAssertEqual(caption.descriptionSource, .user, "saved as his, so Analyse Finals never writes over it")
        XCTAssertEqual(caption.keywordsSource, .user)
        XCTAssertEqual(starsOnDisk(shoot)["A.jpg"], 4)
        XCTAssertEqual(library.artemisOutcomes[pending.id]?.state, .done)
    }

    func testDryRunSummarisesFromAndToWithUnknownNamesAndWritesNothing() async throws {
        let library = library()
        let shoot = try shoot(library)
        try final("A.jpg", in: shoot)
        try ShootAnalysis.update(analysisFile(shoot)) { $0.set(Caption(description: "Old", keywords: ["sea"], descriptionSource: .user, keywordsSource: .user), final: "A.jpg", raw: nil) }
        let before = try Data(contentsOf: analysisFile(shoot))
        let registry = try registry(library)
        writes.analysis = 0
        let out = try await set(registry, ["finals": ["A.jpg", "Nope.jpg"], "keywords": ["rock"], "stars": 3, "dry_run": true])
        XCTAssertEqual(out["dry_run"], true)
        XCTAssertEqual(out["unknown"], ["Nope.jpg"])
        let item = try XCTUnwrap(out["finals"]?.arrayValue?.first)
        XCTAssertEqual(item["final"], "A.jpg")
        XCTAssertEqual(item["keywords"]?["from"], ["sea"])
        XCTAssertEqual(item["keywords"]?["to"], ["sea", "rock"], "add is the default")
        XCTAssertEqual(item["stars"]?["from"], 0)
        XCTAssertEqual(item["stars"]?["to"], 3)
        XCTAssertNil(item["description"], "a field not given is not answered")
        XCTAssertEqual(try Data(contentsOf: analysisFile(shoot)), before)
        XCTAssertEqual(writes.analysis, 0)
        XCTAssertEqual(starsOnDisk(shoot), [:])
    }

    func testAnUnknownFinalRefusesTheWholeCall() async throws {
        let library = library()
        let shoot = try shoot(library)
        try final("A.jpg", in: shoot)
        values.set[ArtemisSwitches.editExportKey] = true
        let registry = try registry(library)
        let problem = await refused(registry, "set_final_metadata", ["photoshoot": "Gate Test", "finals": ["A.jpg", "Nope.jpg"], "stars": 2])
        XCTAssertTrue(problem?.contains("Nope.jpg") == true, problem ?? "ran")
        XCTAssertEqual(starsOnDisk(shoot), [:], "nothing set, not even the known one")
        let nothing = await refused(registry, "set_final_metadata", ["photoshoot": "Gate Test", "finals": ["A.jpg"]])
        XCTAssertNotNil(nothing, "a call that sets nothing is refused")
    }

    func testOnlyTheFieldsGivenChangeAndReplaceAndZeroStarsClear() async throws {
        let library = library()
        let shoot = try shoot(library)
        try final("A.jpg", in: shoot)
        values.set[ArtemisSwitches.editExportKey] = true
        let registry = try registry(library)
        _ = try await set(registry, ["finals": ["A.jpg"], "description": "Kept.", "keywords": ["one", "two"], "stars": 5])
        _ = try await set(registry, ["finals": ["A.jpg"], "keywords": ["three"], "keywords_mode": "replace"])
        XCTAssertEqual(stored("A.jpg", in: shoot).description, "Kept.", "description not given, left as it is")
        XCTAssertEqual(stored("A.jpg", in: shoot).keywords, ["three"])
        XCTAssertEqual(starsOnDisk(shoot)["A.jpg"], 5, "stars not given, left as they are")
        _ = try await set(registry, ["finals": ["A.jpg"], "stars": 0])
        XCTAssertNil(starsOnDisk(shoot)["A.jpg"], "0 clears to unrated")
        XCTAssertEqual(stored("A.jpg", in: shoot).keywords, ["three"])
    }

    func testABatchIsOneAnalysisWriteForAllItsFinals() async throws {
        let library = library()
        let shoot = try shoot(library)
        for name in ["A.jpg", "B.jpg", "C.jpg"] { try final(name, in: shoot) }
        values.set[ArtemisSwitches.editExportKey] = true
        let registry = try registry(library)
        writes.analysis = 0
        let out = try await set(registry, ["finals": ["A.jpg", "B.jpg", "C.jpg"], "keywords": ["batch"], "stars": 2])
        XCTAssertEqual(out["finals"]?.arrayValue?.compactMap { $0["problem"] }, [.null, .null, .null])
        XCTAssertEqual(writes.analysis, 1, "one coordinated write of analysis.json for the three")
        for name in ["A.jpg", "B.jpg", "C.jpg"] {
            XCTAssertEqual(stored(name, in: shoot).keywords, ["batch"], name)
            XCTAssertEqual(starsOnDisk(shoot)[name], 2, name)
        }
    }

    func testApplyToVariantsAlsoSetsTheVersionsOfTheSameRawAndSaysWhich() async throws {
        let library = library()
        let shoot = try shoot(library)
        try final("A.jpg", in: shoot, original: "IMG_0001.CR3")
        try final("A-BW.jpg", in: shoot, original: "IMG_0001.CR3", version: "v-bw")
        try final("B.jpg", in: shoot, original: "IMG_0002.CR3")
        values.set[ArtemisSwitches.editExportKey] = true
        let registry = try registry(library)
        let raw = RawIdentity(name: "IMG_0001.CR3", captured: nil)

        let alone = try await set(registry, ["finals": ["A.jpg"], "keywords": ["neon"]])
        XCTAssertEqual(alone["variants_added"], [])
        XCTAssertEqual(stored("A-BW.jpg", in: shoot, raw: raw).keywords, [], "without the flag only the final named")

        let out = try await set(registry, ["finals": ["A.jpg"], "description": "Neon portrait.", "stars": 4, "apply_to_variants": true])
        XCTAssertEqual(out["variants_added"], [["final": "A-BW.jpg", "partner_of": "A.jpg"]])
        XCTAssertEqual(out["finals"]?.arrayValue?.compactMap { $0["final"] }, ["A.jpg", "A-BW.jpg"])
        XCTAssertEqual(stored("A-BW.jpg", in: shoot, raw: raw).description, "Neon portrait.")
        XCTAssertEqual(stored("A.jpg", in: shoot, raw: raw).description, "Neon portrait.", "kept under its RAW")
        XCTAssertEqual(starsOnDisk(shoot)["A-BW.jpg"], 4)
        XCTAssertNil(starsOnDisk(shoot)["B.jpg"], "another RAW's final is not a partner")
    }

    // MARK: export_finals_meta

    func testTheExportListsEveryFinalWithAcceptedWordsStarsAndVariants() async throws {
        let library = library()
        let shoot = try shoot(library)
        try final("A.jpg", in: shoot, original: "IMG_0001.CR3")
        try final("A-BW.jpg", in: shoot, original: "IMG_0001.CR3", version: "v-bw")
        try final("Suggested.jpg", in: shoot)
        try final("Old.jpg", in: shoot)
        try final("Bare.jpg", in: shoot)
        let pending = Suggestions(description: Suggested(value: "A model's sentence", model: "test", date: "2026-12-18"),
                                  keywords: [Suggested(value: "model word", model: "test", date: "2026-12-18")])
        try ShootAnalysis.update(analysisFile(shoot)) { file in
            file.set(Caption(suggested: pending), final: "Suggested.jpg", raw: nil)
            // Written by a run before SG1: read as accepted.
            file.set(Caption(description: "From an early run", keywords: ["early"], descriptionSource: .generated, keywordsSource: .generated, model: "old"),
                     final: "Old.jpg", raw: nil)
        }
        values.set[ArtemisSwitches.editExportKey] = true
        let registry = try registry(library)
        _ = try await set(registry, ["finals": ["A.jpg"], "description": "Neon portrait.", "keywords": ["neon"], "stars": 4])

        let document = try await export(registry, shoot)
        XCTAssertEqual(document["version"] as? Int, 1)
        XCTAssertEqual(document["photoshoot"] as? String, "Gate Test")
        XCTAssertNotNil((document["generated"] as? String).flatMap(ISO8601DateFormatter().date(from:)))
        XCTAssertEqual(((document["finals"] as? [String: Any]) ?? [:]).keys.sorted(), ["A-BW.jpg", "A.jpg", "Bare.jpg", "Old.jpg", "Suggested.jpg"])

        let a = try entry(document, "A.jpg")
        XCTAssertEqual(a["description"] as? String, "Neon portrait.")
        XCTAssertEqual(a["keywords"] as? [String], ["neon"])
        XCTAssertEqual(a["stars"] as? Int, 4)
        XCTAssertEqual((a["raw"] as? [String: Any])?["name"] as? String, "IMG_0001.CR3")
        XCTAssertTrue((a["raw"] as? [String: Any])?["captured"] is NSNull, "no capture time known")
        XCTAssertTrue(a["variant_of"] is NSNull)

        let bw = try entry(document, "A-BW.jpg")
        XCTAssertEqual(bw["variant_of"] as? String, "A.jpg")
        XCTAssertTrue(bw["stars"] is NSNull, "unrated is null, never 0")
        XCTAssertEqual(bw["keywords"] as? [String], [])

        let suggested = try entry(document, "Suggested.jpg")
        XCTAssertEqual(suggested["description"] as? String, "", "a pending suggestion is never exported")
        XCTAssertEqual(suggested["keywords"] as? [String], [])
        XCTAssertTrue(suggested["raw"] is NSNull, "no RAW known")
        XCTAssertNil(suggested["suggested"])

        XCTAssertEqual(try entry(document, "Old.jpg")["keywords"] as? [String], ["early"], "generated and accepted counts")
        XCTAssertEqual(try entry(document, "Bare.jpg")["description"] as? String, "")
    }

    func testTheFileIsBesideAnalysisJsonPlainSortedJsonAndReplacedWhole() async throws {
        let library = library()
        let shoot = try shoot(library)
        try final("A.jpg", in: shoot)
        try final("B.jpg", in: shoot)
        let registry = try registry(library)
        _ = try await export(registry, shoot)
        XCTAssertFalse(fm.fileExists(atPath: finals(shoot).appending(path: FinalMeta.fileName).path), "never inside a Finals folder")
        let data = try Data(contentsOf: metaFile(shoot))
        let object = try JSONSerialization.jsonObject(with: data)
        let sorted = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        XCTAssertEqual(data, sorted + Data("\n".utf8), "keys sorted")
        XCTAssertNotNil(String(data: data, encoding: .utf8))

        try fm.moveItem(at: finals(shoot).appending(path: "B.jpg"), to: root.appending(path: "Moved/B.jpg"))
        let again = try await export(registry, shoot)
        XCTAssertEqual((again["finals"] as? [String: Any])?.keys.sorted(), ["A.jpg"], "current files only")
    }

    func testAFinalReExportedUnderTheSameNameKeepsItsWords() async throws {
        let library = library()
        let shoot = try shoot(library)
        try final("A.jpg", in: shoot, original: "IMG_0001.CR3")
        values.set[ArtemisSwitches.editExportKey] = true
        let registry = try registry(library)
        _ = try await set(registry, ["finals": ["A.jpg"], "description": "Neon portrait.", "keywords": ["neon"]])

        try fm.moveItem(at: finals(shoot).appending(path: "A.jpg"), to: root.appending(path: "Moved/A.jpg"))
        let gone = try await export(registry, shoot)
        XCTAssertNil((gone["finals"] as? [String: Any])?["A.jpg"])
        try Data("a new export".utf8).write(to: finals(shoot).appending(path: "A.jpg"))

        let again = try await export(registry, shoot)
        let back = try entry(again, "A.jpg")
        XCTAssertEqual(back["description"] as? String, "Neon portrait.")
        XCTAssertEqual(back["keywords"] as? [String], ["neon"])
    }

    func testStarsAreNullUntilSetAndNullAgainOnceCleared() async throws {
        let library = library()
        let shoot = try shoot(library)
        try final("A.jpg", in: shoot)
        values.set[ArtemisSwitches.editExportKey] = true
        let registry = try registry(library)
        let unrated = try entry(try await export(registry, shoot), "A.jpg")
        XCTAssertTrue(unrated["stars"] is NSNull)
        _ = try await set(registry, ["finals": ["A.jpg"], "stars": 3])
        let rated = try entry(try await export(registry, shoot), "A.jpg")
        XCTAssertEqual(rated["stars"] as? Int, 3)
        _ = try await set(registry, ["finals": ["A.jpg"], "stars": 0])
        let cleared = try entry(try await export(registry, shoot), "A.jpg")
        XCTAssertTrue(cleared["stars"] is NSNull)
    }

    /// 207-A: he rates and flags the CR2s; a final with none of its own carries its original's stars and content flags,
    /// its own winning field by field.
    func testAFinalWithNoMarksOfItsOwnCarriesItsOriginalsStarsAndContentFlags() async throws {
        let library = library()
        let shoot = try shoot(library)
        try final("A.jpg", in: shoot, original: "IMG_0001.CR2")
        try final("B.jpg", in: shoot, original: "IMG_0002.CR2")
        try final("Loose.jpg", in: shoot)
        try await library.mark(["IMG_0001.CR2", "IMG_0002.CR2"], .rating(4), side: .originals, in: shoot, selectRated: false).value
        try await library.mark(["IMG_0001.CR2"], .content(.sexual, true), side: .originals, in: shoot).value
        try await library.mark(["IMG_0001.CR2"], .content(.nudity, true), side: .originals, in: shoot).value
        try await library.mark(["IMG_0002.CR2"], .content(.explicit, true), side: .originals, in: shoot).value
        try await library.mark(["B.jpg"], .rating(2), side: .finals, in: shoot).value
        let registry = try registry(library)

        let document = try await export(registry, shoot)
        let a = try entry(document, "A.jpg")
        XCTAssertEqual(a["stars"] as? Int, 4)
        XCTAssertEqual(a["content"] as? [String], ["nudity", "sexual"])
        let b = try entry(document, "B.jpg")
        XCTAssertEqual(b["stars"] as? Int, 2, "the final's own stars win")
        XCTAssertEqual(b["content"] as? [String], ["explicit"], "flags read through on their own")
        let loose = try entry(document, "Loose.jpg")
        XCTAssertTrue(loose["stars"] is NSNull)
        XCTAssertEqual(loose["content"] as? [String], [])
        XCTAssertEqual(starsOnDisk(shoot), ["B.jpg": 2], "read through, never copied into the Finals side")
    }

    func testFinalMarksReadThroughFieldByField() {
        let originalOf = ["A.jpg": "A.CR2", "B.jpg": "B.CR2", "C.jpg": "Gone.CR2"]
        XCTAssertEqual(FinalMarks.ratings(["B.jpg": 5, "D.jpg": 1], originals: ["A.CR2": 3, "B.CR2": 1], originalOf: originalOf),
                       ["A.jpg": 3, "B.jpg": 5, "D.jpg": 1])
        XCTAssertEqual(FinalMarks.content(["A.jpg": [], "B.jpg": ["nudity"]], originals: ["A.CR2": ["explicit"], "B.CR2": ["sexual"]], originalOf: originalOf),
                       ["A.jpg": ["explicit"], "B.jpg": ["nudity"]])
    }

    // MARK: record_unrecorded_finals (LT-EXPORT-ROWS)

    func testRecordUnrecordedFinalsListsOnADryRunAsksThenWritesOnlyFinalsJson() async throws {
        let library = library()
        let shoot = try shoot(library)
        let work = URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        try Data("raw".utf8).write(to: work.appending(path: "IMG_0001.CR3"))
        let made = try final("Gate-Test-IMG_0001.png", in: shoot)
        try final("Mystery.png", in: shoot)
        let before = try Data(contentsOf: made)
        let records = FinalsRecord.url(in: shoot.folder)
        let registry = try registry(library)
        XCTAssertEqual(registry.tools["record_unrecorded_finals"]?.mayNeedConfirmation, true)

        guard case let .ok(dry) = try await run(registry, "record_unrecorded_finals", ["photoshoot": "Gate Test", "dry_run": true]) else {
            return XCTFail("a dry run asked")
        }
        XCTAssertEqual(dry["finals"]?.arrayValue?.compactMap { $0["final"]?.stringValue }, ["Gate-Test-IMG_0001.png"])
        XCTAssertEqual(dry["finals"]?.arrayValue?.first?["raw"]?.stringValue, "IMG_0001.CR3")
        XCTAssertEqual(dry["unresolved"]?.arrayValue?.compactMap { $0.stringValue }, ["Mystery.png"])
        XCTAssertFalse(fm.fileExists(atPath: records.path), "a dry run writes nothing")

        guard case let .needsConfirmation(pending) = try await run(registry, "record_unrecorded_finals", ["photoshoot": "Gate Test"]) else {
            return XCTFail("ran with the switch off")
        }
        XCTAssertTrue(pending.summary.contains("Gate-Test-IMG_0001.png"), pending.summary)
        XCTAssertFalse(fm.fileExists(atPath: records.path), "nothing before Do It")
        let problem = await library.confirmArtemisRequest()
        XCTAssertNil(problem)
        let row = try XCTUnwrap(FinalsRecord.read(in: shoot.folder).records["Gate-Test-IMG_0001.png"])
        XCTAssertEqual(row.source, .export)
        XCTAssertEqual(row.original, "IMG_0001.CR3")
        XCTAssertNil(FinalsRecord.read(in: shoot.folder).records["Mystery.png"])
        XCTAssertEqual(try Data(contentsOf: made), before, "the final itself is untouched")

        values.set[ArtemisSwitches.editExportKey] = true
        let switchedOn = try self.registry(library)
        let refusal = await refused(switchedOn, "record_unrecorded_finals", ["photoshoot": "Gate Test"])
        XCTAssertNotNil(refusal, "only Mystery.png is left, with no RAW")
    }
}
