//
//  PasteToSelectionTests.swift
//  LightTableTests
//
//  PRE1a (decisions 11 and 13): Paste Settings onto several photos, each saved as
//  the loupe saves it, and undone as one batch; Save as Preset writes a new `.lcpreset` and never replaces one unasked.
//  Every file is in this run's own temporary folder (LightTestRunRoot), never the real Presets folder.
//

import LightTableKit
import XCTest

/// A stand-in engine keeping each photo's settings by path: a save (`settings`) writes them, as the real one writes the
/// sidecar; the two numeric controls live at `light.exposure` and `effects.clarity` and are left out at 0.
private final class FakeShelfEngine: @unchecked Sendable {
    // @unchecked: every field is behind the lock.
    private let lock = NSLock()
    private var disk: [String: [String: Any]] = [:]

    static let paths = ["light.exposure": ("light", "exposure"), "effects.clarity": ("effects", "clarity")]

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
        return environment
    }
}

@MainActor
final class PasteToSelectionTests: XCTestCase {
    private let fm = FileManager.default
    private var folder: URL!
    private let engine = FakeShelfEngine()
    private let catalogue = ControlCatalogue([
        Control(id: "light.exposure", label: "Exposure", section: "light", min: -5, max: 5, defaultValue: 0, step: 0.01, decimals: 2, track: "centered"),
        Control(id: "effects.clarity", label: "Clarity", section: "effects", min: -100, max: 100, defaultValue: 0, step: 1, decimals: 0, track: "centered"),
    ])

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTablePRE1a/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private var context: LoupeEditor.Context {
        let (catalogue, engine) = (catalogue, engine)
        return LoupeEditor.Context(catalogue: { catalogue }, environment: { _ in engine.environment }, confirmLightroom: { true })
    }

    /// A photo with its sidecar and these settings on "disk".
    private func photo(_ name: String, _ settings: [String: Any]) throws -> URL {
        let raw = folder.appending(path: "\(name).CR3")
        try Data("fake raw".utf8).write(to: raw)
        try Data(LightCraftSidecarFixture.edited.utf8).write(to: folder.appending(path: "\(name).xmp"))
        engine.put(settings, for: raw)
        return raw
    }

    private func sidecarBytes(_ raw: URL) throws -> Data { try Data(contentsOf: raw.deletingPathExtension().appendingPathExtension("xmp")) }

    private static let curve: [String: Any] = ["points": [[0, 0], [0.5, 0.7], [1, 1]]]

    /// Copy Settings on a source with exposure 1.5, clarity 30 and a point curve, Basic tone and Tone curve ticked.
    private func clip() async throws -> EditClipboard {
        let source = try photo("SOURCE", ["light": ["exposure": 1.5], "effects": ["clarity": 30], "curve": Self.curve])
        let sessions = EditSessions()
        let session = try must(try await sessions.open(source, catalogue: catalogue, environment: engine.environment) { true })
        var clip = try await session.copySnapshot()
        clip.groups = ["light", "curve"]
        await sessions.leave(source)
        return clip
    }

    private func light(_ raw: URL) -> Double? { ((engine.onDisk(raw)["light"] as? [String: Any])?["exposure"] as? NSNumber)?.doubleValue }
    private func clarity(_ raw: URL) -> Double? { ((engine.onDisk(raw)["effects"] as? [String: Any])?["clarity"] as? NSNumber)?.doubleValue }

    // MARK: Paste to selection

    func testPasteGoesOnlyToTheSelectedPhotosAndEachIsSaved() async throws {
        let clip = try await clip()
        let a = try photo("A", ["light": ["exposure": -1], "effects": ["clarity": 10]])
        let b = try photo("B", ["effects": ["clarity": -20]])
        let c = try photo("C", ["light": ["exposure": 0.5]])
        let untouched = try sidecarBytes(c)
        let batch = BatchPaste()
        let sessions = EditSessions()
        var refreshed = 0
        await batch.paste(clip, to: [a, b], context: context, sessions: sessions, saved: { refreshed += 1 })

        XCTAssertEqual(batch.run?.changed, [a, b])
        XCTAssertEqual(batch.run?.skipped, [])
        XCTAssertEqual(batch.run?.done, 2)
        XCTAssertTrue(batch.run?.finished ?? false)
        XCTAssertEqual(light(a), 1.5)
        XCTAssertEqual(light(b), 1.5)
        XCTAssertEqual(clarity(a), 10, "Presence was not ticked")
        XCTAssertEqual(clarity(b), -20)
        XCTAssertNotNil(engine.onDisk(b)["curve"], "the point curve went with Tone curve")
        XCTAssertEqual(light(c), 0.5, "a photo not selected is never touched")
        XCTAssertEqual(try sidecarBytes(c), untouched)
        XCTAssertTrue(sessions.sessions.isEmpty, "each photo was saved and let go")
        XCTAssertEqual(refreshed, 1)
        XCTAssertTrue(batch.canUndo)
    }

    func testAnUnreachablePhotoIsSkippedWithWhyAndTheRestArePasted() async throws {
        let clip = try await clip()
        let a = try photo("A", [:])
        let gone = folder.appending(path: "GONE.CR3")
        let batch = BatchPaste()
        await batch.paste(clip, to: [gone, a], context: context, sessions: EditSessions())
        XCTAssertEqual(batch.run?.changed, [a])
        XCTAssertEqual(batch.run?.skipped, [BatchPaste.Skip(file: gone, reason: EditWords.batchPasteOffline)])
        XCTAssertEqual(batch.run?.done, 2)
        XCTAssertFalse(fm.fileExists(atPath: folder.appending(path: "GONE.xmp").path), "nothing is made for a missing photo")
    }

    private static let lightroomSidecar = """
        <?xpacket begin="\u{FEFF}" id="W5M0MpCehiHzreSzNTczkc9d"?>
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about="" xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/">
           <crs:ProcessVersion>15.4</crs:ProcessVersion>
           <crs:Exposure2012>+0.50</crs:Exposure2012>
          </rdf:Description>
         </rdf:RDF>
        </x:xmpmeta>
        <?xpacket end="w"?>
        """

    func testTheLightroomQuestionIsAskedOnceForTheBatchAndADeclineSkipsThem() async throws {
        let clip = try await clip()
        let files = try ["A", "B", "C"].map { try photo($0, [:]) }
        for file in files {
            let sidecar = file.deletingPathExtension().appendingPathExtension("xmp")
            try Data(Self.lightroomSidecar.utf8).write(to: sidecar)
            XCTAssertEqual(EditOwner.owner(sidecar), .lightroom)
        }
        let untouched = try sidecarBytes(files[1])
        var asked = 0
        var context = context
        context.confirmLightroom = { asked += 1; return false }
        let batch = BatchPaste()
        await batch.paste(clip, to: files, context: context, sessions: EditSessions())
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(batch.run?.changed, [])
        XCTAssertEqual(batch.run?.skipped.map(\.reason), Array(repeating: EditWords.batchPasteDeclined, count: 3))
        XCTAssertEqual(try sidecarBytes(files[1]), untouched)
        XCTAssertFalse(batch.canUndo)
    }

    func testUndoPasteToSelectionPutsEachPhotoBackAsOneBatch() async throws {
        let clip = try await clip()
        let a = try photo("A", ["light": ["exposure": -1], "effects": ["clarity": 10]])
        let b = try photo("B", ["effects": ["clarity": -20]])
        let beforeA = EditState.canonical(engine.onDisk(a))
        let beforeB = EditState.canonical(engine.onDisk(b))
        let batch = BatchPaste()
        let sessions = EditSessions()
        await batch.paste(clip, to: [a, b], context: context, sessions: sessions)
        XCTAssertEqual(light(a), 1.5)

        await batch.undo()
        XCTAssertEqual(batch.run?.kind, .undo)
        XCTAssertEqual(batch.run?.changed, [a, b])
        XCTAssertEqual(batch.run?.skipped, [])
        XCTAssertEqual(EditState.canonical(engine.onDisk(a)), beforeA, "the light group is back, the curve that was not there is gone")
        XCTAssertEqual(EditState.canonical(engine.onDisk(b)), beforeB)
        XCTAssertFalse(batch.canUndo, "one undo per batch")
    }

    func testUndoLeavesAPhotoEditedSinceThePaste() async throws {
        let clip = try await clip()
        let a = try photo("A", ["light": ["exposure": -1]])
        let b = try photo("B", ["light": ["exposure": -2]])
        let batch = BatchPaste()
        let sessions = EditSessions()
        await batch.paste(clip, to: [a, b], context: context, sessions: sessions)
        // Another edit of B, saved after the paste: its sidecar is no longer as the paste left it.
        let sidecarB = b.deletingPathExtension().appendingPathExtension("xmp")
        try (try sidecarBytes(b) + Data("\n".utf8)).write(to: sidecarB)

        await batch.undo()
        XCTAssertEqual(batch.run?.changed, [a])
        XCTAssertEqual(batch.run?.skipped, [BatchPaste.Skip(file: b, reason: EditWords.batchPasteChangedSince)])
        XCTAssertEqual(light(a), -1)
        XCTAssertEqual(light(b), 1.5, "left as it was")
    }

    func testStopEndsTheBatchBetweenPhotos() async throws {
        let clip = try await clip()
        let files = try ["A", "B", "C"].map { try photo($0, [:]) }
        let batch = BatchPaste()
        var context = context
        let catalogue = catalogue
        context.catalogue = { [weak batch] in
            await MainActor.run { batch?.stop() }
            return catalogue
        }
        await batch.paste(clip, to: files, context: context, sessions: EditSessions())
        XCTAssertTrue(batch.run?.stopped ?? false)
        XCTAssertEqual(batch.run?.changed, [])
        XCTAssertNil(light(files[0]), "nothing after Stop")
    }

    // MARK: Save as Preset

    private func presetsPanel(_ shelf: URL) -> EditPresetPanel {
        EditPresetPanel(list: { EditPresetLibrary.read(folder: shelf) })
    }

    func testSaveAsPresetWritesTheTickedGroupsAndListsItAtOnce() async throws {
        let source = try photo("SOURCE", ["light": ["exposure": 1.5], "effects": ["clarity": 30], "curve": Self.curve])
        let session = try must(try await EditSession.open(source, catalogue: catalogue, environment: engine.environment) { true })
        let shelf = folder.appending(path: "Presets", directoryHint: .isDirectory)
        let panel = presetsPanel(shelf)
        let file = try await panel.save(from: session, name: "Bright / Day", family: "Mine", ticked: ["light", "curve", "masks"], folder: shelf)

        XCTAssertEqual(file.lastPathComponent, "Bright - Day.lcpreset")
        let listed = try XCTUnwrap(panel.listing?.presets.first)
        XCTAssertEqual(listed.name, "Bright / Day")
        XCTAssertEqual(listed.group, "Mine")
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        XCTAssertEqual(json["format"] as? String, "lightcraft.preset")
        XCTAssertEqual(json["version"] as? Int, 1)
        let preset = try XCTUnwrap((json["presets"] as? [[String: Any]])?.first)
        let settings = try XCTUnwrap(preset["settings"] as? [String: Any])
        XCTAssertEqual(Set(settings.keys), ["light", "curve"], "only the ticked groups the photo has; Presence was not ticked")
        XCTAssertEqual(((settings["light"] as? [String: Any])?["exposure"] as? NSNumber)?.doubleValue, 1.5)
        guard case let .success(parsed, problems) = EditPresetLibrary.parse(try Data(contentsOf: file), file: file) else { return XCTFail("parses") }
        XCTAssertEqual(parsed.map(\.name), ["Bright / Day"])
        XCTAssertEqual(problems, [])
    }

    func testSaveAsPresetNeverReplacesAFile() async throws {
        let source = try photo("SOURCE", ["light": ["exposure": 1.5]])
        let session = try must(try await EditSession.open(source, catalogue: catalogue, environment: engine.environment) { true })
        let shelf = folder.appending(path: "Presets", directoryHint: .isDirectory)
        let panel = presetsPanel(shelf)
        let file = try await panel.save(from: session, name: "Warm", family: "Mine", ticked: ["light"], folder: shelf)
        let first = try Data(contentsOf: file)

        session.edit { $0.set(catalogue["light.exposure"]!, to: -2) }
        for name in ["Warm", "warm", " WARM "] {
            do {
                try await panel.save(from: session, name: name, family: "Mine", ticked: ["light"], folder: shelf)
                XCTFail("\(name): a Preset of that name is there")
            } catch let failure as EditPresetWriter.Failure {
                XCTAssertEqual(failure, .exists(file), name)
            }
        }
        XCTAssertEqual(try Data(contentsOf: file), first, "never written over")
        XCTAssertEqual(panel.listing?.presets.count, 1)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: shelf.path), ["Warm.lcpreset"], "no second file, no temporary file left")
    }

    // MARK: SP-SAVE: Save Current Edit as Preset

    func testANameAPresetInAnotherFileHasIsRefused() async throws {
        let shelf = folder.appending(path: "Presets", directoryHint: .isDirectory)
        try fm.createDirectory(at: shelf, withIntermediateDirectories: true)
        let looks = shelf.appending(path: "Looks.lcpreset")
        try Data(#"{"format":"lightcraft.preset","version":1,"presets":[{"id":"m","name":"Moody","group":"Looks","settings":{}}]}"#.utf8).write(to: looks)
        let source = try photo("SOURCE", ["light": ["exposure": 1.5]])
        let session = try must(try await EditSession.open(source, catalogue: catalogue, environment: engine.environment) { true })
        let panel = presetsPanel(shelf)
        await panel.refresh()
        XCTAssertEqual(panel.clash("moody", folder: shelf), looks)
        XCTAssertNil(panel.clash("Moody Two", folder: shelf))
        XCTAssertNil(panel.clash("  ", folder: shelf))
        do {
            try await panel.save(from: session, name: "Moody", family: "Looks", ticked: ["light"], folder: shelf)
            XCTFail("Moody is listed already")
        } catch let failure as EditPresetWriter.Failure {
            XCTAssertEqual(failure, .exists(looks))
            XCTAssertEqual(SavePresetWords.failure(failure, name: "Moody"), SavePresetWords.nameTaken("Moody"))
        }
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: shelf.path), ["Looks.lcpreset"])
    }

    func testThePresetDefaultsLeaveThePhotosOwnGroupsOut() throws {
        let groups = EditCopyGroups.groups(for: catalogue)
        let store = PreferencesStore(folder: folder)
        let ticked = EditCopyGroups.load(groups: groups, from: store, key: EditCopyGroups.presetPreferencesKey)
        XCTAssertEqual(ticked, ["profile", "color", "light", "effects", "curve", "mixer", "bwMix", "grading", "detail", "vignetteGrain", "calibration"])
        XCTAssertTrue(ticked.isDisjoint(with: ["optics", "lensBlur", "geometry", "healing", "masks"]))
        XCTAssertTrue(EditCopyGroups.load(groups: groups, from: store).contains("optics"), "Copy Settings' own defaults are unchanged")
    }

    func testWhatIsOffIsNotWrittenAndNeitherIsAnythingOfThePhotosOwn() async throws {
        let source = try photo("SOURCE", [
            "version": 1, "process": 8, "orientation": "Rotate90", "disabled_sections": ["light"],
            "light": ["exposure": 1.5], "effects": ["clarity": 30], "curve": Self.curve,
            "wb": ["mode": "asShot", "temp": 5123.0, "tint": 7.0, "scale": "kelvin"],
            "optics": ["lens_profile": true], "lens_blur": ["enabled": true], "geometry": ["vertical": 12.0],
            "crop": ["angle": 3.0], "spots": [["x": 0.5]], "red_eye": [["x": 0.2]], "masks": [["kind": "brush"]],
        ])
        let session = try must(try await EditSession.open(source, catalogue: catalogue, environment: engine.environment) { true })
        let shelf = folder.appending(path: "Presets", directoryHint: .isDirectory)
        let panel = presetsPanel(shelf)
        let groups = EditCopyGroups.groups(for: catalogue)
        let file = try await panel.save(from: session, name: "Look", family: "Mine", ticked: EditCopyGroups.presetDefaultSelection(groups), folder: shelf)
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let settings = try XCTUnwrap(((json["presets"] as? [[String: Any]])?.first)?["settings"] as? [String: Any])
        XCTAssertEqual(Set(settings.keys), ["light", "effects", "curve", "wb"])
        XCTAssertEqual(settings["wb"] as? [String: String], ["mode": "asShot"], "the mode, never the photo's as-shot numbers")
        XCTAssertEqual(panel.listing?.presets.map(\.name), ["Look"], "listed at once")
    }

    func testAChosenWhiteBalanceKeepsItsNumbers() {
        let wb: [String: Any] = ["mode": "custom", "temp": 5200.0, "tint": 6.0, "scale": "kelvin"]
        let document = EditState.canonical(["wb": wb, "process": 8])!
        let settings = EditCopyGroups.presetSettings(document, keys: ["wb"])
        XCTAssertEqual(settings?["wb"] as? NSDictionary, wb as NSDictionary)
        XCTAssertNil(settings?["process"])
    }

    func testTheSheetsWords() {
        XCTAssertEqual(SavePresetWords.menu, "Save Current Edit as Preset…")
        XCTAssertEqual(SavePresetWords.namePlaceholder(URL(fileURLWithPath: "/x/IMG_0042.CR3")), "IMG_0042 Preset")
        XCTAssertEqual(SavePresetWords.failure(.badName, name: " "), SavePresetWords.nameNeeded)
        let shown = [SavePresetWords.menu, SavePresetWords.help, SavePresetWords.title, SavePresetWords.name, SavePresetWords.family,
                     SavePresetWords.note, SavePresetWords.save, SavePresetWords.needsEngine, SavePresetWords.nameNeeded,
                     SavePresetWords.nameTaken("X"), SavePresetWords.namePlaceholder(URL(fileURLWithPath: "/a.CR3"))]
        for text in shown { XCTAssertFalse(text.lowercased().contains("recipe"), text) }
    }

    func testSaveAsPresetNeedsADocument() async throws {
        let source = try photo("SOURCE", ["light": ["exposure": 1.5]])
        var environment = engine.environment
        environment.document = { _ in nil }
        let session = try must(try await EditSession.open(source, catalogue: catalogue, environment: environment) { true })
        let shelf = folder.appending(path: "Presets", directoryHint: .isDirectory)
        do {
            try await presetsPanel(shelf).save(from: session, name: "CLI", family: "Mine", ticked: ["light"], folder: shelf)
            XCTFail("the CLI path holds no document")
        } catch {
            XCTAssertEqual(error as? RenderEngineError, .other(SavePresetWords.needsEngine))
        }
        XCTAssertFalse(fm.fileExists(atPath: shelf.path))
    }

    func testABadNameWritesNothing() {
        XCTAssertNil(EditPresetWriter.file(named: " ..  ", in: folder))
        XCTAssertThrowsError(try EditPresetWriter.write(name: "  ", group: "Mine", settings: [:], to: folder)) {
            XCTAssertEqual($0 as? EditPresetWriter.Failure, .badName)
        }
        XCTAssertNotEqual(EditPresetWriter.newID(for: "Warm & Soft"), EditPresetWriter.newID(for: "Warm & Soft"))
        XCTAssertTrue(EditPresetWriter.newID(for: "Warm & Soft").hasPrefix("warm-soft-"))
    }

    func testSavePresetTicksAreKeptApartFromCopySettings() throws {
        let store = PreferencesStore(folder: folder)
        let groups = EditCopyGroups.groups(for: catalogue)
        EditCopyGroups.save(["light"], groups: groups, to: store, key: EditCopyGroups.presetPreferencesKey)
        XCTAssertEqual(EditCopyGroups.load(groups: groups, from: store, key: EditCopyGroups.presetPreferencesKey), ["light"])
        XCTAssertEqual(EditCopyGroups.load(groups: groups, from: store), EditCopyGroups.defaultSelection(groups), "Copy Settings' ticks untouched")
    }
}

/// PRE1a round trip on the linked-in engine (as EditModelEngineTests: skipped where the approved raw sample is missing,
/// the sample only copied): Save as Preset, then that Preset on a fresh copy of the photo gives the ticked groups' settings.
@MainActor
final class SavePresetEngineTests: XCTestCase {
    private let fm = FileManager.default
    private var folder: URL!

    override func setUpWithError() throws {
        let sample = ProcessInfo.processInfo.environment["LT_RAW_SAMPLE"].map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: TestSamples.folder + "/lt-raw-sample/5DM39758.CR2")
        try XCTSkipUnless(fm.fileExists(atPath: sample.path), "no raw sample")
        folder = fm.testTemporaryDirectory.appending(path: "LightTablePRE1aEngine/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in ["IMG.CR2", "FRESH.CR2"] {
            try fm.copyItem(at: sample, to: folder.appending(path: name))
            try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: folder.appending(path: name).path)
        }
        try Data(LightCraftSidecarFixture.edited.utf8).write(to: folder.appending(path: "IMG.xmp"))
    }

    private func object(_ text: String?) throws -> [String: Any] {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(XCTUnwrap(text).utf8)) as? [String: Any])
    }

    func testSaveThenApplyOnAFreshPhotoGivesTheTickedGroups() async throws {
        let engine = try EmbeddedRenderEngine(configFolder: folder.appending(path: "config", directoryHint: .isDirectory))
        let catalogue = try await engine.catalogue()
        var environment = EditSession.Environment.embedded(engine, catalogue: catalogue)
        environment.idle = .seconds(600)
        let source = try must(try await EditSession.open(folder.appending(path: "IMG.CR2"), catalogue: catalogue, environment: environment) { true })
        let exposure = try XCTUnwrap(catalogue["light.exposure"])
        source.edit { $0.set(exposure, to: 0.6) }
        let shelf = folder.appending(path: "Presets", directoryHint: .isDirectory)
        let panel = EditPresetPanel(list: { EditPresetLibrary.read(folder: shelf) })
        try await panel.save(from: source, name: "Round trip", family: "Tests", ticked: ["light", "mixer"], folder: shelf)
        let saved = try object(try await source.copySnapshot().document)
        let preset = try XCTUnwrap(panel.listing?.presets.first { $0.name == "Round trip" })

        let fresh = try must(try await EditSession.open(folder.appending(path: "FRESH.CR2"), catalogue: catalogue, environment: environment) { true })
        let untouched = try object(fresh.document)
        let applied = try await fresh.applyPreset(preset, amount: 100)
        XCTAssertTrue(applied)
        let after = try object(fresh.document)
        for key in ["light", "mixer"] {
            XCTAssertEqual(after[key] as? NSDictionary, saved[key] as? NSDictionary, key)
        }
        XCTAssertEqual((after["light"] as? [String: Any])?["exposure"] as? Double, 0.6)
        for key in ["effects", "vignette", "wb"] {
            XCTAssertEqual(after[key] as? NSDictionary, untouched[key] as? NSDictionary, "\(key) was not ticked")
        }
    }

    /// SP-SAVE: with the sheet's first-time ticks, the look goes onto another photo and the source's lens corrections and
    /// geometry do not.
    func testTheDefaultTicksCarryTheLookButNotThePhotosOwnCorrections() async throws {
        let engine = try EmbeddedRenderEngine(configFolder: folder.appending(path: "config", directoryHint: .isDirectory))
        let catalogue = try await engine.catalogue()
        var environment = EditSession.Environment.embedded(engine, catalogue: catalogue)
        environment.idle = .seconds(600)
        let source = try must(try await EditSession.open(folder.appending(path: "IMG.CR2"), catalogue: catalogue, environment: environment) { true })
        source.edit {
            $0.set(catalogue["light.exposure"]!, to: 0.6)
            $0.set(catalogue["optics.distortion"]!, to: 20)
            $0.set(catalogue["geometry.vertical"]!, to: 15)
        }
        let shelf = folder.appending(path: "Presets", directoryHint: .isDirectory)
        let panel = EditPresetPanel(list: { EditPresetLibrary.read(folder: shelf) })
        let ticked = EditCopyGroups.presetDefaultSelection(EditCopyGroups.groups(for: catalogue))
        let file = try await panel.save(from: source, name: "Defaults", family: "Tests", ticked: ticked, folder: shelf)
        let written = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let settings = try XCTUnwrap(((written["presets"] as? [[String: Any]])?.first)?["settings"] as? [String: Any])
        XCTAssertTrue(Set(settings.keys).isDisjoint(with: ["optics", "geometry", "crop", "orientation", "masks", "spots", "red_eye",
                                                           "lens_blur", "process", "version", "disabled_sections"]), "\(settings.keys)")
        let saved = try object(try await source.copySnapshot().document)
        let preset = try XCTUnwrap(panel.listing?.presets.first { $0.name == "Defaults" })

        let fresh = try must(try await EditSession.open(folder.appending(path: "FRESH.CR2"), catalogue: catalogue, environment: environment) { true })
        let untouched = try object(fresh.document)
        let applied = try await fresh.applyPreset(preset, amount: 100)
        XCTAssertTrue(applied)
        let after = try object(fresh.document)
        for key in ["light", "mixer", "effects", "vignette"] {
            XCTAssertEqual(after[key] as? NSDictionary, saved[key] as? NSDictionary, key)
        }
        XCTAssertEqual((after["wb"] as? [String: Any])?["mode"] as? String, "custom", "the source's chosen white balance")
        for key in ["optics", "geometry", "crop"] {
            XCTAssertEqual(after[key] as? NSDictionary, untouched[key] as? NSDictionary, "\(key) is the photo's own")
        }
    }
}

/// XCTUnwrap takes an autoclosure, which can't hold an `await`.
private func must<T>(_ value: T?, file: StaticString = #filePath, line: UInt = #line) throws -> T {
    try XCTUnwrap(value, file: file, line: line)
}
