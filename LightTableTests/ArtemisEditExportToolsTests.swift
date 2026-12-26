//
//  ArtemisEditExportToolsTests.swift
//  LightTableTests
//
//  MCP-EDIT: get_edit_settings, set_edit_settings and export_photos through the registry, on a throwaway photoshoot
//  whose originals are fake files with LightCraft sidecars, a stand-in engine that keeps each photo's settings by path,
//  and a stand-in export model whose runners write small files. Also the preset order rules for Film Grain on a session.
//  MCP-VERSIONS-REARRANGE: arrange_versions (make main, rename, order) and profile.id in set_edit_settings.
//  Every file is under this run's own temporary folder; the "Trash" is a folder there too. Nothing is deleted.
//

import LightTableKit
import XCTest

/// A stand-in engine keeping each photo's settings by path (as PasteToSelectionTests' shelf engine): a save writes them,
/// as the real one writes the sidecar. Two controls: light.exposure and detail.nr_luminance.
private final class ShelfEngine: @unchecked Sendable {
    // @unchecked: every field is behind the lock.
    private let lock = NSLock()
    private var disk: [String: [String: Any]] = [:]

    static let paths = ["light.exposure": ("light", "exposure"), "detail.nr_luminance": ("detail", "nr_luminance")]

    func put(_ object: [String: Any], for file: URL) { lock.withLock { disk[file.path] = object } }
    func onDisk(_ file: URL) -> [String: Any] { lock.withLock { disk[file.path] ?? [:] } }

    static func controls(_ object: [String: Any]) -> [String: Double] {
        var values: [String: Double] = [:]
        for (id, path) in paths { values[id] = ((object[path.0] as? [String: Any])?[path.1] as? NSNumber)?.doubleValue ?? 0 }
        return values
    }

    private func developed(_ file: URL, _ edits: EditSession.EngineEdits) -> String {
        var object = (edits.document.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) } as? [String: Any]) ?? onDisk(file)
        for (id, value) in edits.overrides {
            guard let path = Self.paths[id] else { continue }
            var inner = object[path.0] as? [String: Any] ?? [:]
            inner[path.1] = value
            object[path.0] = inner
        }
        // MCP-VERSIONS-REARRANGE: a picked profile lands in the document, as the engine writes `profile.id`.
        if let profile = edits.profile { object["profile"] = ["id": profile] }
        return EditState.canonical(object)!
    }

    var environment: EditSession.Environment {
        var environment = EditSession.Environment(
            settings: { [self] file, edits in
                let text = developed(file, edits)
                put((try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:], for: file)
                return text
            },
            base: { [self] file in Self.controls(onDisk(file)).filter { $0.value != 0 } },
            idle: .seconds(600),
            document: { [self] file in EditState.canonical(onDisk(file)) },
            develop: { [self] file, edits, _ in
                let text = developed(file, edits)
                let object = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] ?? [:]
                return .init(document: text, controls: Self.controls(object))
            })
        environment.cropRefusal = { _, _, _ in nil }
        environment.profiles = { [ProfileChoice(id: "lc.color", name: "Color", group: "Basic"), ProfileChoice(id: "lc.mono", name: "Monochrome", group: "Basic")] }
        // MCP-DUP: a "Mono" preset that sets luminance noise reduction to 40 at 100% and leaves exposure.
        environment.preset = { _, edits, _, _, amount in
            var values = edits.overrides
            values["detail.nr_luminance"] = 40 * Double(amount) / 100
            return .init(controls: values)
        }
        return environment
    }
}

@MainActor
final class ArtemisEditExportToolsTests: XCTestCase {
    private var root: URL!
    private var values: ArtemisSwitches.Values!
    private let fm = FileManager.default
    private let engine = ShelfEngine()
    private let catalogue = ControlCatalogue([
        Control(id: "light.exposure", label: "Exposure", section: "light", min: -5, max: 5, defaultValue: 0, step: 0.01, decimals: 2, track: "centered"),
        Control(id: "detail.nr_luminance", label: "Luminance", section: "detail", min: 0, max: 100, defaultValue: 0, step: 1, decimals: 0, track: "plain"),
    ])

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableMCPEdit/\(UUID().uuidString)", directoryHint: .isDirectory)
        for folder in [root.appending(path: "Photography/Fixture Studio"), root.appending(path: "Bench"), root.appending(path: "Trash")] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        values = ArtemisSwitches.Values()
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
        let (catalogue, engine) = (catalogue, engine)
        library.artemisEditorContextSeam = { shoot in
            let workingCopy = library.originalsFolder(of: shoot)!
            return LoupeEditor.Context(catalogue: { catalogue }, environment: { _ in engine.environment }, confirmLightroom: { true },
                                       version: VersionLookup.photoshoot(shoot.folder, workingCopy: workingCopy).resolver)
        }
        library.artemisEditPresets = { [EditPreset(id: "mono-1", name: "Mono", group: "Presets", file: URL(fileURLWithPath: "/presets/mono.lcpreset"))] }
        let trash = root.appending(path: "Trash")
        library.artemisTrash = { url in try FileManager.default.moveItem(at: url, to: trash.appending(path: UUID().uuidString + "-" + url.lastPathComponent)) }
        library.artemisExportModelSeam = { ask, store, delivered in
            let write: (URL, URL, String) -> ExportResult = { folder, original, stem in
                // As the engine does: a taken name gets the next free number, never written over.
                let target = ExportWriteGuard.freeTarget(for: folder.appending(path: stem)) ?? folder.appending(path: stem)
                return (try? Data("new \(original.lastPathComponent)".utf8).write(to: target)) == nil ? .failed("no") : .done
            }
            return ExportSheetModel(request: ask, preferences: store, year: 2031, runner: { original, folder, settings, _, _ in
                write(folder, original, ExportFileName.name(of: original, versionName: nil, settings: settings))
            }, pixels: { _ in nil }, calibrator: { _, _ in nil }, planDelay: .zero, neuralCheck: { _ in .none }, delivered: delivered,
            versionRunner: { original, version, folder, settings, _, _, _, _ in
                write(folder, original, ExportFileName.name(of: original, versionName: version.name, settings: settings))
            }, versionCheck: { _, _ in .none })
        }
        return library
    }

    private func shoot(_ library: Library) throws -> Photoshoot {
        let p = try XCTUnwrap(library.personas.persona("fx-studio"))
        let (record, _) = try library.createPhotoshootWithGallery(PhotoshootPlan.make(name: "Gate Test", kind: .portfolio, persona: p, client: nil, places: library.places))
        let shoot = try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
        let bench = try XCTUnwrap(library.originalsFolder(of: shoot))
        try fm.createDirectory(at: bench, withIntermediateDirectories: true)
        for name in ["IMG_0001", "IMG_0002"] {
            try Data("fake raw".utf8).write(to: bench.appending(path: "\(name).CR3"))
            try Data(LightCraftSidecarFixture.edited.utf8).write(to: bench.appending(path: "\(name).xmp"))
            engine.put(["light": ["exposure": 1.25], "detail": ["nr_luminance": 8]], for: bench.appending(path: "\(name).CR3"))
        }
        try fm.createDirectory(at: URL(fileURLWithPath: shoot.record.finalsPath), withIntermediateDirectories: true)
        return shoot
    }

    private func raw(_ library: Library, _ shoot: Photoshoot, _ name: String) throws -> URL {
        try XCTUnwrap(library.originalsFolder(of: shoot)).appending(path: "\(name).CR3")
    }

    /// A version 2 of the photo, its document the stand-in engine's for it now.
    @discardableResult
    private func version(_ library: Library, _ shoot: Photoshoot, _ file: URL, name: String) throws -> PhotoVersion {
        let place = try XCTUnwrap(VersionLookup.photoshoot(shoot.folder, workingCopy: try XCTUnwrap(library.originalsFolder(of: shoot))).place(file))
        return try place.store.duplicate(place.photo, of: VersionFile.mainID, mainEdit: VersionEdit(document: EditState.canonical(engine.onDisk(file))!), name: name)
    }

    private func versionGrain(_ library: Library, _ shoot: Photoshoot, _ file: URL, _ id: String) throws -> GrainSettings? {
        let place = try XCTUnwrap(VersionLookup.photoshoot(shoot.folder, workingCopy: try XCTUnwrap(library.originalsFolder(of: shoot))).place(file))
        return GrainSettings.read(place.store.image(place.photo).versions[id]?.edit.grain).grain
    }

    private func registry(_ library: Library) throws -> ToolRegistry {
        try ArtemisTools(library: library, navigator: Navigator(start: .personas), switches: ArtemisSwitches(values: values)).makeRegistry()
    }

    private func run(_ registry: ToolRegistry, _ tool: String, _ a: [String: JSON]) async throws -> ToolResult {
        try await XCTUnwrap(registry.tools[tool]).run(a)
    }

    private func sidecar(_ raw: URL) -> URL { raw.deletingPathExtension().appendingPathExtension("xmp") }

    private func grainOnDisk(_ raw: URL) -> GrainSettings? { GrainSettings.read(SidecarReader.read(sidecar(raw))?.ltGrain).grain }

    // MARK: Catalogue and switch

    func testTheThreeToolsAreCataloguedAndTheSwitchIsOffUntilTurnedOn() throws {
        let tools = try registry(library()).tools
        XCTAssertEqual(tools["get_edit_settings"]?.mayNeedConfirmation, false)
        XCTAssertEqual(tools["set_edit_settings"]?.mayNeedConfirmation, true)
        XCTAssertEqual(tools["export_photos"]?.mayNeedConfirmation, true)
        XCTAssertEqual(tools["duplicate_photos"]?.mayNeedConfirmation, true)
        XCTAssertFalse(ArtemisSwitches(values: values).editExport)
        XCTAssertTrue(SetupRules.assistantKeys.contains(ArtemisSwitches.editExportKey))
    }

    func testSwitchOffAsksAndChangesNothingThenDoItSavesOnlyTheGrain() async throws {
        let library = library()
        let shoot = try shoot(library)
        let registry = try registry(library)
        let file = try raw(library, shoot, "IMG_0001")
        let before = try Data(contentsOf: sidecar(file))
        let result = try await run(registry, "set_edit_settings", ["photoshoot": "Gate Test",
                                                                   "items": [["photo": "IMG_0001", "film_grain": ["amount": 30]]]])
        guard case let .needsConfirmation(pending) = result else { return XCTFail("ran without asking") }
        XCTAssertTrue(pending.summary.contains("IMG_0001.CR3"), pending.summary)
        XCTAssertTrue(pending.summary.contains("Film Grain amount 30"), pending.summary)
        XCTAssertEqual(try Data(contentsOf: sidecar(file)), before, "nothing written before Do It")

        let problem = await library.confirmArtemisRequest()
        XCTAssertNil(problem)
        XCTAssertEqual(grainOnDisk(file)?.amount, 30)
        XCTAssertNotEqual(grainOnDisk(file)?.seed, 0, "switched on with a seed of its own")
        XCTAssertEqual(((engine.onDisk(file)["light"] as? [String: Any])?["exposure"] as? NSNumber)?.doubleValue, 1.25, "the other settings are untouched")
        XCTAssertEqual(((engine.onDisk(file)["detail"] as? [String: Any])?["nr_luminance"] as? NSNumber)?.doubleValue, 8)
        XCTAssertEqual(library.artemisOutcomes[pending.id]?.state, .done)
    }

    func testDryRunGivesBeforeAndAfterAndWritesNothing() async throws {
        let library = library()
        let shoot = try shoot(library)
        values.set[ArtemisSwitches.editExportKey] = true
        let registry = try registry(library)
        let file = try raw(library, shoot, "IMG_0001")
        let before = try Data(contentsOf: sidecar(file))
        let result = try await run(registry, "set_edit_settings", ["photoshoot": "Gate Test", "dry_run": true,
                                                                   "items": [["photo": "IMG_0001", "film_grain": ["amount": 20], "controls": ["detail.nr_luminance": 25]]]])
        guard case let .ok(out) = result, let item = out["items"]?.arrayValue?.first else { return XCTFail("no answer") }
        XCTAssertEqual(item["before"]?["film_grain"], .null)
        XCTAssertEqual(item["after"]?["film_grain"]?["amount"], 20)
        XCTAssertEqual(item["before"]?["controls"]?["detail.nr_luminance"], 8)
        XCTAssertEqual(item["after"]?["controls"]?["detail.nr_luminance"], 25)
        XCTAssertEqual(try Data(contentsOf: sidecar(file)), before)
        XCTAssertEqual(((engine.onDisk(file)["detail"] as? [String: Any])?["nr_luminance"] as? NSNumber)?.doubleValue, 8)
    }

    func testSwitchOnPatchesMainAndEveryVersionAndLeavesTheRest() async throws {
        let library = library()
        let shoot = try shoot(library)
        let file = try raw(library, shoot, "IMG_0001")
        let two = try version(library, shoot, file, name: "Two")
        values.set[ArtemisSwitches.editExportKey] = true
        let registry = try registry(library)
        let result = try await run(registry, "set_edit_settings", ["photoshoot": "Gate Test",
                                                                   "items": [["photo": "IMG_0001", "versions": "all", "film_grain": ["amount": 15, "size": 30]]]])
        guard case let .ok(out) = result else { return XCTFail("asked with the switch on") }
        XCTAssertEqual(out["items"]?.arrayValue?.count, 2, "main and Two")
        XCTAssertEqual(out["items"]?.arrayValue?.compactMap { $0["problem"] }, [.null, .null])
        XCTAssertEqual(grainOnDisk(file)?.amount, 15)
        XCTAssertEqual(grainOnDisk(file)?.size, 30)
        XCTAssertEqual(grainOnDisk(file)?.roughness, 50, "a field left out keeps its value")
        XCTAssertEqual(try versionGrain(library, shoot, file, two.id)?.amount, 15)
        XCTAssertNil(grainOnDisk(try raw(library, shoot, "IMG_0002")), "another photo is untouched")

        // get_edit_settings reads both back.
        guard case let .ok(read) = try await run(registry, "get_edit_settings", ["photoshoot": "Gate Test", "photos": ["IMG_0001"]]) else { return XCTFail() }
        let versions = read["photos"]?.arrayValue?.first?["versions"]?.arrayValue ?? []
        XCTAssertEqual(versions.map { $0["film_grain"]?["amount"] }, [15, 15])
    }

    func testAnUnknownSliderOrPhotoIsRefusedBeforeAnythingIsAsked() async throws {
        let library = library()
        _ = try shoot(library)
        let registry = try registry(library)
        do {
            _ = try await run(registry, "set_edit_settings", ["photoshoot": "Gate Test", "items": [["photo": "IMG_0001", "controls": ["light.nope": 1]]]])
            XCTFail("an unknown slider was accepted")
        } catch let error as ToolError { XCTAssertTrue(error.message.contains("light.nope"), error.message) }
        do {
            _ = try await run(registry, "set_edit_settings", ["photoshoot": "Gate Test", "items": [["photo": "IMG_9999", "film_grain": ["amount": 1]]]])
            XCTFail("an unknown photo was accepted")
        } catch is ToolError {}
        XCTAssertTrue(library.artemisWaiting.isEmpty)
    }

    // MARK: Presets leave the grain (Part A)

    private func session(_ file: URL, presetGrain: GrainSettings? = nil) async throws -> (EditSession, EditPreset) {
        var environment = engine.environment
        environment.preset = { _, edits, _, _, amount in
            var values = edits.overrides
            values["light.exposure"] = 0.5 * Double(amount) / 100
            return .init(controls: values)
        }
        let opened = try await EditSession.open(file, catalogue: catalogue, environment: environment) { true }
        let session = try XCTUnwrap(opened)
        return (session, EditPreset(id: "warm", name: "Warm", group: "Presets", file: URL(fileURLWithPath: "/presets/warm.lcpreset"), grain: presetGrain))
    }

    func testAPresetWithoutGrainLeavesTheGrainInEitherOrder() async throws {
        let library = library()
        let shoot = try shoot(library)
        let (session, preset) = try await session(try raw(library, shoot, "IMG_0001"))
        let grain = GrainSettings(amount: 14, seed: 42)
        session.setGrain(grain)
        session.endGesture()
        try await session.applyPreset(preset, amount: 100)
        XCTAssertEqual(session.grain, grain, "grain, then a preset without grain")
        session.endGesture()
        try await session.applyPreset(preset, amount: 60)
        session.setGrain(GrainSettings(amount: 20, seed: 42))
        session.endGesture()
        try await session.applyPreset(preset, amount: 100)
        XCTAssertEqual(session.grain?.amount, 20, "a preset, then grain, then the preset's Amount again: the grain stays")
    }

    // MARK: export_photos

    func testExportOverFinalsAlwaysAsksAndDoItReplacesEachFileTheOldToTheTrash() async throws {
        let library = library()
        let shoot = try shoot(library)
        let file = try raw(library, shoot, "IMG_0001")
        try version(library, shoot, file, name: "Two")
        values.set[ArtemisSwitches.editExportKey] = true
        let registry = try registry(library)
        let finals = URL(fileURLWithPath: shoot.record.finalsPath, isDirectory: true)
        let names = ["Gate-Test-IMG_0001.png", "Gate-Test-IMG_0001-two.png"]
        for name in names { try Data("old".utf8).write(to: finals.appending(path: name)) }

        let result = try await run(registry, "export_photos", ["photoshoot": "Gate Test", "photos": ["IMG_0001"], "format": "png",
                                                               "bit_depth": 8, "overwrite_in_place": true])
        guard case let .needsConfirmation(pending) = result else { return XCTFail("an export over finals ran without asking") }
        XCTAssertTrue(pending.summary.contains("Replaces (2)"), pending.summary)
        for name in names { XCTAssertEqual(try Data(contentsOf: finals.appending(path: name)), Data("old".utf8)) }

        let problem = await library.confirmArtemisRequest()
        XCTAssertNil(problem)
        for name in names { XCTAssertEqual(try String(contentsOf: finals.appending(path: name), encoding: .utf8), "new IMG_0001.CR3", name) }
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: finals.path).filter { $0.hasSuffix(".png") }.sorted(), names.sorted(), "no numbered copies")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.appending(path: "Trash").path).count, 2, "both old files in the Trash")
        XCTAssertEqual(library.artemisOutcomes[pending.id]?.state, .done)
        XCTAssertTrue(library.artemisOutcomes[pending.id]?.note?.contains("Replaced 2") ?? false, library.artemisOutcomes[pending.id]?.note ?? "")
    }

    /// LT-EXPORT-ROWS: the finals moved over the old ones are recorded, each with the stamp it has in Finals now.
    func testExportOverFinalsRecordsEachMovedFinalAsTheExportSheetsWithItsStamp() async throws {
        let library = library()
        let shoot = try shoot(library)
        let file = try raw(library, shoot, "IMG_0001")
        let two = try version(library, shoot, file, name: "Two")
        values.set[ArtemisSwitches.editExportKey] = true
        let registry = try registry(library)
        let finals = URL(fileURLWithPath: shoot.record.finalsPath, isDirectory: true)
        let names = ["Gate-Test-IMG_0001.png", "Gate-Test-IMG_0001-two.png"]
        for name in names { try Data("old".utf8).write(to: finals.appending(path: name)) }
        guard case .needsConfirmation = try await run(registry, "export_photos", ["photoshoot": "Gate Test", "photos": ["IMG_0001"], "format": "png",
                                                                                  "bit_depth": 8, "overwrite_in_place": true]) else {
            return XCTFail("an export over finals ran without asking")
        }
        let problem = await library.confirmArtemisRequest()
        XCTAssertNil(problem)
        let rows = FinalsRecord.read(in: shoot.folder, finals: finals).records
        for name in names {
            let row = try XCTUnwrap(rows[name], name)
            XCTAssertEqual(row.source, .export, name)
            XCTAssertEqual(row.original, "IMG_0001.CR3", name)
            XCTAssertEqual(row.format, "png", name)
            XCTAssertTrue(row.finalStamp.same(FileStamp.of(finals.appending(path: name))), "the moved file's own stamp: \(name)")
        }
        XCTAssertNil(rows["Gate-Test-IMG_0001.png"]?.version)
        XCTAssertEqual(rows["Gate-Test-IMG_0001-two.png"]?.version, two.id)
    }

    func testAnExportWithTheSwitchOnRunsAndNeverOverwrites() async throws {
        let library = library()
        let shoot = try shoot(library)
        values.set[ArtemisSwitches.editExportKey] = true
        let registry = try registry(library)
        let finals = URL(fileURLWithPath: shoot.record.finalsPath, isDirectory: true)
        try Data("old".utf8).write(to: finals.appending(path: "Gate-Test-IMG_0002.jpg"))
        guard case let .ok(out) = try await run(registry, "export_photos", ["photoshoot": "Gate Test", "photos": ["IMG_0002"]]),
              let id = out["id"]?.stringValue else { return XCTFail("asked with the switch on") }
        XCTAssertEqual(out["files"], ["Gate-Test-IMG_0002-2.jpg"])
        while library.artemisOutcomes[id] == nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(library.artemisOutcomes[id]?.state, .done)
        XCTAssertEqual(try Data(contentsOf: finals.appending(path: "Gate-Test-IMG_0002.jpg")), Data("old".utf8))
        XCTAssertTrue(fm.fileExists(atPath: finals.appending(path: "Gate-Test-IMG_0002-2.jpg").path))
    }

    /// LT-PNG-DITHER: dither is taken for an 8-bit PNG only, named in the ask, and reaches the export's settings.
    func testExportPhotosTakesTheDitherForAnEightBitPngOnly() async throws {
        let library = library()
        _ = try shoot(library)
        let base = try XCTUnwrap(library.artemisExportModelSeam)
        var models: [ExportSheetModel] = []
        library.artemisExportModelSeam = { ask, store, delivered in
            let model = base(ask, store, delivered)
            models.append(model)
            return model
        }
        let registry = try registry(library)
        for (format, depth) in [("jpeg", 8), ("tiff", 8), ("png", 16)] {
            do {
                _ = try await run(registry, "export_photos", ["photoshoot": "Gate Test", "photos": ["IMG_0002"], "format": .string(format),
                                                              "bit_depth": .number(Double(depth)), "dither": true])
                XCTFail("dither on \(format) \(depth)-bit was asked")
            } catch is ToolError {}
        }
        guard case let .needsConfirmation(pending) = try await run(registry, "export_photos", ["photoshoot": "Gate Test", "photos": ["IMG_0002"],
                                                                                              "format": "png", "bit_depth": 8, "dither": true])
        else { return XCTFail("asked with the switch off") }
        XCTAssertTrue(pending.summary.contains("dithered"), pending.summary)
        XCTAssertEqual(models.last?.settings.pngDither, true)
        XCTAssertEqual(models.last?.settings.bitDepth, 8)
    }

    // MARK: MCP-DUP: duplicate_photos, presets and relative changes, one version exported

    private func versionsImage(_ library: Library, _ shoot: Photoshoot, _ file: URL) throws -> ImageVersions {
        let place = try XCTUnwrap(VersionLookup.photoshoot(shoot.folder, workingCopy: try XCTUnwrap(library.originalsFolder(of: shoot))).place(file))
        return place.store.image(place.photo)
    }

    private func control(_ document: String?, _ section: String, _ key: String) -> Double? {
        let object = document.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) } as? [String: Any]
        return ((object?[section] as? [String: Any])?[key] as? NSNumber)?.doubleValue
    }

    func testDuplicatePhotosMakesVersionsWithMainsEditsAndLeavesTheCurrentOne() async throws {
        let library = library()
        let shoot = try shoot(library)
        values.set[ArtemisSwitches.editExportKey] = true
        let registry = try registry(library)
        let (one, two) = (try raw(library, shoot, "IMG_0001"), try raw(library, shoot, "IMG_0002"))
        let sidecarBefore = try Data(contentsOf: sidecar(one))
        let result = try await run(registry, "duplicate_photos", ["photoshoot": "Gate Test", "items": [
            ["photo": "IMG_0001"], ["photo": "IMG_0001", "name": "BW"], ["photo": "IMG_0002"]]])
        guard case let .ok(out) = result, let items = out["items"]?.arrayValue else { return XCTFail("asked with the switch on") }
        XCTAssertEqual(items.map { $0["name"] }, ["Version 2", "BW", "Version 2"])
        XCTAssertEqual(items.map { $0["problem"] }, [.null, .null, .null])
        let image = try versionsImage(library, shoot, one)
        XCTAssertEqual(image.currentID, VersionFile.mainID, "the current version stays")
        let bw = try XCTUnwrap(image.versions.values.first { $0.name == "BW" })
        XCTAssertEqual(items[1]["id"]?.stringValue, bw.id)
        XCTAssertEqual(control(bw.edit.document, "light", "exposure"), 1.25, "a copy of main's edits")
        XCTAssertEqual(try versionsImage(library, shoot, two).versions.count, 1)
        XCTAssertEqual(try Data(contentsOf: sidecar(one)), sidecarBefore, "main is untouched")

        do {
            _ = try await run(registry, "duplicate_photos", ["photoshoot": "Gate Test", "items": [["photo": "IMG_0001", "name": "bw"]]])
            XCTFail("a taken name was accepted")
        } catch let error as ToolError { XCTAssertTrue(error.message.contains("already"), error.message) }
    }

    func testDuplicateSwitchOffAsksThenDoItMakesItAndTheNoteGivesItsID() async throws {
        let library = library()
        let shoot = try shoot(library)
        let registry = try registry(library)
        let file = try raw(library, shoot, "IMG_0001")
        let result = try await run(registry, "duplicate_photos", ["photoshoot": "Gate Test", "items": [["photo": "IMG_0001", "name": "BW"]]])
        guard case let .needsConfirmation(pending) = result else { return XCTFail("ran without asking") }
        XCTAssertTrue(pending.summary.contains("IMG_0001.CR3: BW"), pending.summary)
        XCTAssertTrue(try versionsImage(library, shoot, file).versions.isEmpty, "nothing made before Do It")
        let problem = await library.confirmArtemisRequest()
        XCTAssertNil(problem)
        let made = try XCTUnwrap(try versionsImage(library, shoot, file).versions.values.first)
        XCTAssertEqual(made.name, "BW")
        XCTAssertEqual(library.artemisOutcomes[pending.id]?.state, .done)
        XCTAssertTrue(library.artemisOutcomes[pending.id]?.note?.contains(made.id) ?? false, library.artemisOutcomes[pending.id]?.note ?? "")
    }

    func testDuplicateThenPresetThenRelativeExposureThenExportThatVersionOnly() async throws {
        let library = library()
        let shoot = try shoot(library)
        values.set[ArtemisSwitches.editExportKey] = true
        let registry = try registry(library)
        let file = try raw(library, shoot, "IMG_0001")
        let sidecarBefore = try Data(contentsOf: sidecar(file))
        guard case let .ok(made) = try await run(registry, "duplicate_photos", ["photoshoot": "Gate Test", "items": [["photo": "IMG_0001", "name": "BW"]]]),
              let id = made["items"]?.arrayValue?.first?["id"]?.stringValue else { return XCTFail("no duplicate") }

        let dry = try await run(registry, "set_edit_settings", ["photoshoot": "Gate Test", "dry_run": true, "items": [
            ["photo": "IMG_0001", "versions": .string(id), "preset": "mono", "adjust": ["light.exposure": .number(-0.5)]]]])
        guard case let .ok(preview) = dry, let planned = preview["items"]?.arrayValue?.first else { return XCTFail("no dry run") }
        XCTAssertEqual(planned["after"]?["controls"]?["light.exposure"], .number(0.75))
        XCTAssertEqual(planned["after"]?["preset"], "Mono")

        let result = try await run(registry, "set_edit_settings", ["photoshoot": "Gate Test", "items": [
            ["photo": "IMG_0001", "versions": .string(id), "preset": "Mono", "adjust": ["light.exposure": .number(-0.5)]]]])
        guard case let .ok(out) = result, let item = out["items"]?.arrayValue?.first else { return XCTFail("asked with the switch on") }
        XCTAssertEqual(item["problem"], JSON.null)
        XCTAssertEqual(item["version"], "BW")
        XCTAssertEqual(item["before"]?["controls"]?["light.exposure"], .number(1.25))
        XCTAssertEqual(item["after"]?["controls"]?["light.exposure"], .number(0.75))
        let bw = try XCTUnwrap(try versionsImage(library, shoot, file).versions[id])
        XCTAssertEqual(control(bw.edit.document, "light", "exposure"), 0.75, "half a stop down from its own value")
        XCTAssertEqual(control(bw.edit.document, "detail", "nr_luminance"), 40, "the preset landed")
        XCTAssertEqual(bw.lastPreset?.name, "Mono")
        XCTAssertEqual(try Data(contentsOf: sidecar(file)), sidecarBefore, "main is untouched")

        guard case let .ok(export) = try await run(registry, "export_photos", ["photoshoot": "Gate Test", "photos": ["IMG_0001"], "versions": "bw"]),
              let request = export["id"]?.stringValue else { return XCTFail("asked with the switch on") }
        XCTAssertEqual(export["files"], ["Gate-Test-IMG_0001-bw.jpg"], "that version only")
        while library.artemisOutcomes[request] == nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(library.artemisOutcomes[request]?.state, .done)
        let finals = URL(fileURLWithPath: shoot.record.finalsPath, isDirectory: true)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: finals.path).filter { $0.hasSuffix(".jpg") }, ["Gate-Test-IMG_0001-bw.jpg"])
    }

    func testAPresetOrVersionThatIsNotThereIsRefusedBeforeAnythingIsAsked() async throws {
        let library = library()
        _ = try shoot(library)
        let registry = try registry(library)
        for item: JSON in [["photo": "IMG_0001", "preset": "Sepia"], ["photo": "IMG_0001", "versions": "BW", "adjust": ["light.exposure": .number(-0.5)]],
                           ["photo": "IMG_0001", "controls": ["light.exposure": .number(1)], "adjust": ["light.exposure": .number(-0.5)]]] {
            do {
                _ = try await run(registry, "set_edit_settings", ["photoshoot": "Gate Test", "items": [item]])
                XCTFail("accepted \(item)")
            } catch is ToolError {}
        }
        do {
            _ = try await run(registry, "export_photos", ["photoshoot": "Gate Test", "photos": ["IMG_0001"], "versions": "BW"])
            XCTFail("an export of a version that is not there was accepted")
        } catch is ToolError {}
        XCTAssertTrue(library.artemisWaiting.isEmpty)
    }

    // MARK: MCP-VERSIONS-REARRANGE: arrange_versions, profile.id

    /// A version of the photo whose saved document is `object` (made as New Version makes one, then saved over).
    @discardableResult
    private func version(_ library: Library, _ shoot: Photoshoot, _ file: URL, name: String, object: [String: Any]) throws -> PhotoVersion {
        let made = try version(library, shoot, file, name: name)
        let place = try XCTUnwrap(VersionLookup.photoshoot(shoot.folder, workingCopy: try XCTUnwrap(library.originalsFolder(of: shoot))).place(file))
        try place.store.save(place.photo, made.id, document: EditState.canonical(object)!, expected: made.revision)
        return try place.store.version(place.photo, made.id)
    }

    private func mainDocument(_ raw: URL) -> String? { SidecarReader.read(sidecar(raw))?.lcSettings }

    func testMakeMainSwapsMainAndTheNamedVersionKeepsBothAndLeavesTheCurrentOne() async throws {
        let library = library()
        let shoot = try shoot(library)
        values.set[ArtemisSwitches.editExportKey] = true
        let registry = try registry(library)
        let file = try raw(library, shoot, "IMG_0001")
        // As on Juniper: main is the mono one, Version 2 the colour one.
        guard case .ok = try await run(registry, "set_edit_settings", ["photoshoot": "Gate Test", "items": [["photo": "IMG_0001", "controls": ["light.exposure": .number(0.5)]]]])
        else { return XCTFail("main not set up") }
        let colour = try version(library, shoot, file, name: "Version 2", object: ["light": ["exposure": -1.0], "detail": ["nr_luminance": 8]])
        let before = try versionsImage(library, shoot, file)
        XCTAssertEqual(control(mainDocument(file), "light", "exposure"), 0.5)

        let result = try await run(registry, "arrange_versions", ["photoshoot": "Gate Test", "items": [["photo": "IMG_0001", "make_main": "version 2"]]])
        guard case let .ok(out) = result, let item = out["items"]?.arrayValue?.first else { return XCTFail("asked with the switch on") }
        XCTAssertEqual(item["problem"], JSON.null)
        XCTAssertEqual(item["changed"], true)
        XCTAssertEqual(control(mainDocument(file), "light", "exposure"), -1, "main has the version's edits")
        let after = try versionsImage(library, shoot, file)
        XCTAssertEqual(control(after.versions[colour.id]?.edit.document, "light", "exposure"), 0.5, "the version has main's")
        XCTAssertEqual(Set(after.versions.keys), [colour.id], "both kept, nothing new")
        XCTAssertTrue(after.deleted.isEmpty, "nothing deleted")
        XCTAssertEqual(after.mainName, "Main", "names stay where they are")
        XCTAssertEqual(after.versions[colour.id]?.name, "Version 2")
        XCTAssertEqual(after.currentID, before.currentID, "the current version stays the same one")

        // swap_names: the names go with the edits; done twice, everything is back where it was.
        guard case let .ok(again) = try await run(registry, "arrange_versions", ["photoshoot": "Gate Test",
                                                                                 "items": [["photo": "IMG_0001", "make_main": .string(colour.id), "swap_names": true]]])
        else { return XCTFail("asked with the switch on") }
        XCTAssertEqual(again["items"]?.arrayValue?.first?["problem"], JSON.null)
        let back = try versionsImage(library, shoot, file)
        XCTAssertEqual(control(mainDocument(file), "light", "exposure"), 0.5)
        XCTAssertEqual(control(back.versions[colour.id]?.edit.document, "light", "exposure"), -1)
        XCTAssertEqual(back.mainName, "Version 2")
        XCTAssertEqual(back.versions[colour.id]?.name, "Main")
        XCTAssertTrue(back.deleted.isEmpty)
    }

    // MARK: MCP-SWAP-FINALS

    func testAfterMakeMainBothFinalsStayCurrentAndUpdateFinalsRecordsTheSwapInsteadOfRemakingThem() async throws {
        let library = library()
        let shoot = try shoot(library)
        values.set[ArtemisSwitches.editExportKey] = true
        let registry = try registry(library)
        let file = try raw(library, shoot, "IMG_0001")
        guard case .ok = try await run(registry, "set_edit_settings", ["photoshoot": "Gate Test", "items": [["photo": "IMG_0001", "controls": ["light.exposure": .number(0.5)]]]])
        else { return XCTFail("main not set up") }
        let colour = try version(library, shoot, file, name: "Version 2", object: ["light": ["exposure": -1.0], "detail": ["nr_luminance": 8]])
        let work = try XCTUnwrap(library.originalsFolder(of: shoot))
        let finals = URL(fileURLWithPath: shoot.record.finalsPath)
        let mainFinal = "Gate Test IMG_0001.jpg", colourFinal = "Gate Test IMG_0001-version-2.jpg"
        // Both finals as Export to Finals records them: main's by its sidecar's hash, Version 2's by its own and its id.
        var rows: [String: FinalRecord] = [:]
        for (name, version) in [(mainFinal, nil), (colourFinal, colour)] as [(String, PhotoVersion?)] {
            try Data("jpeg \(name)".utf8).write(to: finals.appending(path: name))
            var row = FinalsRecord.entry(for: file, workingCopy: work, source: .lightTable)
            (row.finalStamp, row.engineVersion, row.version) = (try XCTUnwrap(FileStamp.of(finals.appending(path: name))), PreviewKey.engineVersion, version?.id)
            row.settingsHash = version?.edit.settingsHash ?? FinalsRecord.settingsHash(sidecar: sidecar(file))
            rows[name] = row
        }
        try FinalsRecord.write(rows, in: shoot.folder, finals: finals, photoshoot: shoot.record.id)
        let place = FinalsExport.Place(shootFolder: shoot.folder, workingCopy: work, photoshoot: shoot.record.id, shootName: "Gate Test")
        func statuses() -> [String: FinalStatus] {
            FinalsWatch.read(finalsFolder: finals, workingCopy: work, shootFolder: shoot.folder, photoshoot: shoot.record.id, record: false).statuses
        }
        func recorded(_ name: String) -> FinalRecord? { FinalsRecord.read(in: shoot.folder, finals: finals).records[name] }
        XCTAssertEqual(statuses()[mainFinal]?.state, .current)
        XCTAssertEqual(statuses()[colourFinal]?.state, .current)
        let bytes = try [mainFinal, colourFinal].map { try Data(contentsOf: finals.appending(path: $0)) }

        guard case .ok = try await run(registry, "arrange_versions", ["photoshoot": "Gate Test", "items": [["photo": "IMG_0001", "make_main": "version 2"]]])
        else { return XCTFail("make main refused") }
        // Each final now shows the other id's look: both current, each made from the other.
        let swapped = statuses()
        XCTAssertEqual(swapped[mainFinal]?.state, .current, "main's old look is Version 2's now")
        XCTAssertEqual(swapped[mainFinal]?.version, colour.id)
        XCTAssertEqual(swapped[colourFinal]?.state, .current, "Version 2's old look is main's now")
        XCTAssertNil(swapped[colourFinal]?.version)
        XCTAssertEqual(FinalsSync.staleCount(swapped, only: nil), 0)

        // Update finals remakes nothing and records the swap; the finals themselves are not touched.
        let plan = FinalsExport.planUpdate(finals: finals, place: place, only: [mainFinal])
        XCTAssertEqual(plan.summary, "Every final is up to date.")
        XCTAssertEqual(try [mainFinal, colourFinal].map { try Data(contentsOf: finals.appending(path: $0)) }, bytes)
        XCTAssertEqual(recorded(mainFinal)?.version, colour.id, "the whole pair, though only one was named")
        XCTAssertEqual(recorded(mainFinal)?.settingsHash, try XCTUnwrap(versionsImage(library, shoot, file).versions[colour.id]).edit.settingsHash)
        XCTAssertNil(recorded(colourFinal)?.version)
        XCTAssertEqual(recorded(colourFinal)?.settingsHash, FinalsRecord.settingsHash(sidecar: sidecar(file)))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: FinalsRecord.url(in: shoot.folder, finals: finals))) as? [String: Any])
        XCTAssertNil(((json["finals"] as? [String: Any])?[colourFinal] as? [String: Any])?["version"], "a main row keeps no version id")
        XCTAssertTrue(statuses().values.allSatisfy { $0.state == .current && $0.swappedTo == nil }, "current by their own records now")

        // Swapped back: the same again, each record back where it started.
        guard case .ok = try await run(registry, "arrange_versions", ["photoshoot": "Gate Test", "items": [["photo": "IMG_0001", "make_main": .string(colour.id)]]])
        else { return XCTFail("make main refused") }
        XCTAssertEqual(statuses()[mainFinal]?.swappedTo, VersionFile.mainID)
        XCTAssertEqual(FinalsExport.planUpdate(finals: finals, place: place, only: nil).summary, "Every final is up to date.")
        XCTAssertNil(recorded(mainFinal)?.version)
        XCTAssertEqual(recorded(colourFinal)?.version, colour.id)

        // A real edit is still a real edit: main's final is remade, Version 2's left as it is.
        guard case .ok = try await run(registry, "set_edit_settings", ["photoshoot": "Gate Test", "items": [["photo": "IMG_0001", "controls": ["light.exposure": .number(2)]]]])
        else { return XCTFail("main not edited") }
        let edited = FinalsExport.planUpdate(finals: finals, place: place, only: nil)
        XCTAssertEqual(edited.names, [mainFinal])
        XCTAssertNil(edited.versions[mainFinal])
    }

    func testRenameAndOrderKeepEveryVersionAndADryRunWritesNothing() async throws {
        let library = library()
        let shoot = try shoot(library)
        let file = try raw(library, shoot, "IMG_0001")
        let a = try version(library, shoot, file, name: "A")
        let b = try version(library, shoot, file, name: "B")
        values.set[ArtemisSwitches.editExportKey] = true
        let registry = try registry(library)
        let sidecarBefore = try Data(contentsOf: sidecar(file))
        let before = try versionsImage(library, shoot, file)
        let items: JSON = [["photo": "IMG_0001", "rename": "main", "to": "Mono"], ["photo": "IMG_0001", "order": ["b", .string(a.id)]],
                           ["photo": "IMG_0001", "rename": "A", "to": "Colour"]]

        guard case let .ok(dry) = try await run(registry, "arrange_versions", ["photoshoot": "Gate Test", "dry_run": true, "items": items]),
              let planned = dry["items"]?.arrayValue else { return XCTFail("no dry run") }
        XCTAssertEqual(planned.map { $0["after"]?.arrayValue?.compactMap { $0["name"]?.stringValue } ?? [] },
                       [["Mono", "A", "B"], ["Mono", "B", "A"], ["Mono", "B", "Colour"]], "each item from the one before")
        XCTAssertEqual(try versionsImage(library, shoot, file), before, "a dry run writes nothing")

        guard case let .ok(out) = try await run(registry, "arrange_versions", ["photoshoot": "Gate Test", "items": items]),
              let done = out["items"]?.arrayValue else { return XCTFail("asked with the switch on") }
        XCTAssertEqual(done.map { $0["problem"] }, [.null, .null, .null])
        let after = try versionsImage(library, shoot, file)
        XCTAssertEqual(after.mainName, "Mono")
        XCTAssertEqual(after.ids, [VersionFile.mainID, b.id, a.id])
        XCTAssertEqual(after.versions[a.id]?.name, "Colour")
        XCTAssertEqual(after.versions[a.id]?.edit, a.edit, "a rename leaves the edits")
        XCTAssertEqual(after.versions.count, 2)
        XCTAssertTrue(after.deleted.isEmpty, "nothing deleted")
        XCTAssertEqual(try Data(contentsOf: sidecar(file)), sidecarBefore, "renaming main never touches the sidecar")

        for item: JSON in [["photo": "IMG_0001", "rename": "B", "to": "colour"], ["photo": "IMG_0001", "order": ["B"]],
                           ["photo": "IMG_0001", "make_main": "main"], ["photo": "IMG_0001", "rename": "B", "order": ["B", "Colour"]],
                           ["photo": "IMG_0001", "rename": "B"], ["photo": "IMG_0001", "make_main": "Nope"]] {
            do {
                _ = try await run(registry, "arrange_versions", ["photoshoot": "Gate Test", "items": [item]])
                XCTFail("accepted \(item)")
            } catch is ToolError {}
        }
        XCTAssertEqual(try versionsImage(library, shoot, file), after, "a refused item changes nothing")
    }

    func testArrangeAsksWithTheSwitchOffAndDoItRefusesWhenTheVersionsChanged() async throws {
        let library = library()
        let shoot = try shoot(library)
        let registry = try registry(library)
        let file = try raw(library, shoot, "IMG_0001")
        let a = try version(library, shoot, file, name: "A")
        let place = try XCTUnwrap(VersionLookup.photoshoot(shoot.folder, workingCopy: try XCTUnwrap(library.originalsFolder(of: shoot))).place(file))

        let first = try await run(registry, "arrange_versions", ["photoshoot": "Gate Test", "items": [["photo": "IMG_0001", "rename": "A", "to": "Colour"]]])
        guard case let .needsConfirmation(pending) = first else { return XCTFail("ran without asking") }
        XCTAssertTrue(pending.summary.contains("IMG_0001.CR3: rename A to Colour"), pending.summary)
        XCTAssertEqual(try versionsImage(library, shoot, file).versions[a.id]?.name, "A", "nothing changed before Do It")
        try place.store.rename(place.photo, a.id, to: "Other")
        let refused = await library.confirmArtemisRequest()
        XCTAssertTrue(refused?.contains("changed since the assistant asked") == true, refused ?? "ran")
        XCTAssertEqual(try versionsImage(library, shoot, file).versions[a.id]?.name, "Other", "Do It changed nothing")

        guard case .needsConfirmation = try await run(registry, "arrange_versions", ["photoshoot": "Gate Test",
                                                                                      "items": [["photo": "IMG_0001", "rename": "Other", "to": "Colour"]]])
        else { return XCTFail("ran without asking") }
        let problem = await library.confirmArtemisRequest()
        XCTAssertNil(problem)
        XCTAssertEqual(try versionsImage(library, shoot, file).versions[a.id]?.name, "Colour")
        XCTAssertTrue(try XCTUnwrap(registry.tools["arrange_versions"]).mayNeedConfirmation)
    }

    func testProfileIDIsSetOnAVersionByIDOrNameAndAnUnknownOneIsRefused() async throws {
        let library = library()
        let shoot = try shoot(library)
        values.set[ArtemisSwitches.editExportKey] = true
        let registry = try registry(library)
        let file = try raw(library, shoot, "IMG_0001")
        let colour = try version(library, shoot, file, name: "Colour", object: ["light": ["exposure": 1.25], "profile": ["id": "lc.color"]])
        let sidecarBefore = try Data(contentsOf: sidecar(file))

        guard case let .ok(out) = try await run(registry, "set_edit_settings", ["photoshoot": "Gate Test", "items": [
            ["photo": "IMG_0001", "versions": "Colour", "controls": ["profile.id": "lc.mono"]]]]),
              let item = out["items"]?.arrayValue?.first else { return XCTFail("asked with the switch on") }
        XCTAssertEqual(item["problem"], JSON.null)
        XCTAssertEqual(item["before"]?["profile"], "lc.color")
        XCTAssertEqual(item["after"]?["profile"], "lc.mono")
        let saved = try XCTUnwrap(try versionsImage(library, shoot, file).versions[colour.id]?.edit.document)
        XCTAssertEqual(EditState.profileID(inSettings: saved), "lc.mono")
        XCTAssertEqual(control(saved, "light", "exposure"), 1.25, "the rest is left")
        XCTAssertEqual(try Data(contentsOf: sidecar(file)), sidecarBefore, "main is untouched")

        guard case let .ok(byName) = try await run(registry, "set_edit_settings", ["photoshoot": "Gate Test", "items": [
            ["photo": "IMG_0001", "versions": "Colour", "profile": "color"]]]) else { return XCTFail() }
        XCTAssertEqual(byName["items"]?.arrayValue?.first?["after"]?["profile"], "lc.color")

        for item: JSON in [["photo": "IMG_0001", "profile": "Sepia"], ["photo": "IMG_0001", "controls": ["profile.id": .number(1)]],
                           ["photo": "IMG_0001", "profile": "lc.mono", "controls": ["profile.id": "lc.mono"]]] {
            do {
                _ = try await run(registry, "set_edit_settings", ["photoshoot": "Gate Test", "items": [item]])
                XCTFail("accepted \(item)")
            } catch let error as ToolError { XCTAssertFalse(error.message.contains("must be a number"), error.message) }
        }
        XCTAssertTrue(library.artemisWaiting.isEmpty)
    }

    // MARK: match_to_frame (MATCH1)

    func testMatchToFrameAlwaysAsksOrangeThenDoItMatchesColourAndToneOnly() async throws {
        let library = library()
        let shoot = try shoot(library)
        values.set[ArtemisSwitches.editExportKey] = true
        let registry = try registry(library)
        let frame = try raw(library, shoot, "IMG_0001")
        let other = try raw(library, shoot, "IMG_0002")
        engine.put(["light": ["exposure": -2], "detail": ["nr_luminance": 3]], for: other)
        let frameBefore = try Data(contentsOf: sidecar(frame))
        let otherBefore = try Data(contentsOf: sidecar(other))

        let result = try await run(registry, "match_to_frame", ["photoshoot": "Gate Test", "reference": "IMG_0001"])
        guard case let .needsConfirmation(pending) = result else { return XCTFail("a match ran without asking, with the switch on") }
        XCTAssertEqual(library.artemisRequest?.safety, .listing, "orange")
        XCTAssertTrue(pending.summary.contains(MatchFrameWords.wholeQuestion), pending.summary)
        XCTAssertTrue(pending.summary.contains("IMG_0002.CR3"), pending.summary)
        XCTAssertEqual(try Data(contentsOf: sidecar(other)), otherBefore, "nothing written before Do It")

        let problem = await library.confirmArtemisRequest()
        XCTAssertNil(problem)
        XCTAssertEqual(((engine.onDisk(other)["light"] as? [String: Any])?["exposure"] as? NSNumber)?.doubleValue, 1.25, "the frame's exposure (no metadata to move it by)")
        XCTAssertEqual(((engine.onDisk(other)["detail"] as? [String: Any])?["nr_luminance"] as? NSNumber)?.doubleValue, 3, "detail is never carried")
        XCTAssertEqual(try Data(contentsOf: sidecar(frame)), frameBefore, "the frame is never changed")
        XCTAssertEqual(BatchPaste.shared.run?.kind, .match)
        XCTAssertTrue(BatchPaste.shared.canUndo, "one Undo in LightTable")
        BatchPaste.shared.dismiss()

        do {
            _ = try await run(registry, "match_to_frame", ["photoshoot": "Gate Test", "reference": "IMG_0001", "photos": ["IMG_0001"]])
            XCTFail("matching the frame to itself was asked")
        } catch let error as ToolError { XCTAssertTrue(error.message.contains(MatchFrameWords.nothingToMatch), error.message) }
    }
}
