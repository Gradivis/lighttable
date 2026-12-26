//
//  CopyPasteSettingsTests.swift
//  LightTableTests
//
//  FB3: Copy Settings and Paste Settings. The groups come from the control
//  catalogue's sections and the settings document's keys; a paste lays only the ticked groups over the target as one
//  undo step, and a ticked group at its default on the source resets it on the target. The engine here is a fake whose
//  document holds `light.exposure`, `effects.clarity`, a point `curve` and a `crop`.
//

import LightTableKit
import XCTest

/// A stand-in engine: the document is the photo's settings; the two numeric controls live in it at `light.exposure` and
/// `effects.clarity` and are left out at 0, as the engine leaves out defaults.
private final class FakePasteEngine: @unchecked Sendable {
    // @unchecked: every field is behind the lock.
    private let lock = NSLock()
    private var _onDisk: [String: Any]
    private var _sent: [EditSession.EngineEdits] = []

    init(_ onDisk: [String: Any]) { _onDisk = onDisk }

    var sent: [EditSession.EngineEdits] { lock.withLock { _sent } }
    var onDisk: String { lock.withLock { EditState.canonical(_onDisk)! } }

    static let paths = ["light.exposure": ("light", "exposure"), "effects.clarity": ("effects", "clarity")]

    static func controls(_ object: [String: Any]) -> [String: Double] {
        var values: [String: Double] = [:]
        for (id, path) in paths {
            values[id] = ((object[path.0] as? [String: Any])?[path.1] as? NSNumber)?.doubleValue ?? 0
        }
        return values
    }

    private func developed(_ edits: EditSession.EngineEdits) -> String {
        var object = (edits.document.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) } as? [String: Any])
            ?? lock.withLock { _onDisk }
        for (id, value) in edits.overrides {
            guard let path = Self.paths[id] else { continue }
            var inner = object[path.0] as? [String: Any] ?? [:]
            inner[path.1] = value
            object[path.0] = inner
        }
        if let profile = edits.profile { object["profile"] = ["id": profile] }
        return EditState.canonical(object)!
    }

    var environment: EditSession.Environment {
        var environment = EditSession.Environment(settings: { [self] _, edits in developed(edits) },
                                                  base: { [self] _ in Self.controls(lock.withLock { _onDisk }).filter { $0.value != 0 } },
                                                  idle: .seconds(600),
                                                  document: { [self] _ in onDisk },
                                                  develop: { [self] _, edits, _ in
                                                      lock.withLock { _sent.append(edits) }
                                                      let text = developed(edits)
                                                      let object = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] ?? [:]
                                                      return .init(document: text, controls: Self.controls(object))
                                                  })
        environment.cropRefusal = { _, _, _ in nil }
        return environment
    }
}

@MainActor
final class CopyPasteSettingsTests: XCTestCase {
    private var folder: URL!
    private let fm = FileManager.default
    private let catalogue = ControlCatalogue([
        Control(id: "light.exposure", label: "Exposure", section: "light", min: -5, max: 5, defaultValue: 0, step: 0.01, decimals: 2, track: "centered"),
        Control(id: "effects.clarity", label: "Clarity", section: "effects", min: -100, max: 100, defaultValue: 0, step: 1, decimals: 0, track: "centered"),
        Control(id: "crop.angle", label: "Angle", section: "geometry", min: -45, max: 45, defaultValue: 0, step: 0.1, decimals: 1, track: "centered"),
    ])
    private var exposure: Control { catalogue["light.exposure"]! }
    private var clarity: Control { catalogue["effects.clarity"]! }
    private var groups: [EditCopyGroup] { EditCopyGroups.groups(for: catalogue) }

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTableFB3Tests/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(at: folder)
    }

    private func fixtureCatalogue() throws -> ControlCatalogue {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "LightTableKit/Tests/LightTableKitTests/Fixtures/controls-0.22.0.json")
        return try ControlCatalogue.decode(Data(contentsOf: url))
    }

    private func open(_ name: String, _ engine: FakePasteEngine) async throws -> EditSession {
        let raw = folder.appending(path: "\(name).CR3")
        try Data("fake raw".utf8).write(to: raw)
        try Data(LightCraftSidecarFixture.edited.utf8).write(to: folder.appending(path: "\(name).xmp"))
        let opened = try await EditSession.open(raw, catalogue: catalogue, environment: engine.environment) { true }
        return try XCTUnwrap(opened)
    }

    private func object(_ text: String?) -> [String: Any] {
        (text.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) } as? [String: Any]) ?? [:]
    }

    private static let curveA: [String: Any] = ["points": [[0, 0], [0.5, 0.7], [1, 1]]]
    private static let curveB: [String: Any] = ["points": [[0, 0.1], [1, 0.9]]]
    private static let cropA: [String: Any] = ["geometry": ["angle": 2, "rect": ["x0": 0.1, "y0": 0.1, "x1": 0.9, "y1": 0.9]]]
    private static let cropB: [String: Any] = ["geometry": ["angle": 0, "rect": ["x0": 0, "y0": 0, "x1": 0.5, "y1": 1]]]

    // MARK: Groups from the catalogue

    func testEveryControlOfTheCatalogueIsInExactlyOneGroup() throws {
        let catalogue = try fixtureCatalogue()
        let groups = EditCopyGroups.groups(for: catalogue)
        for control in catalogue.controls {
            XCTAssertEqual(groups.filter { $0.sections.contains(control.section) }.count, 1, control.id)
        }
        XCTAssertEqual(Set(groups.map(\.id)).count, groups.count, "ids are unique")
        let all = Set(groups.map(\.id))
        XCTAssertEqual(EditCopyGroups.controlIDs(of: all, groups: groups, in: catalogue).count, catalogue.controls.count)
        XCTAssertFalse(groups.contains { $0.label == $0.id && !EditCopyGroups.known.contains($0) },
                       "every 0.22.0 section has a named group, none falls back to its raw name")
    }

    func testDocumentKeysAreEachInOneGroupAndNeverTheProcessOrOrientation() {
        let keys = EditCopyGroups.known.flatMap(\.documentKeys)
        XCTAssertEqual(Set(keys).count, keys.count)
        for never in ["version", "process", "orientation", "disabled_sections"] { XCTAssertFalse(keys.contains(never), never) }
        for key in ["curve", "point_colors", "masks", "spots", "red_eye", "crop", "hdr", "treatment"] { XCTAssertTrue(keys.contains(key), key) }
    }

    func testASectionALaterEngineAddsGetsItsOwnTickedGroup() {
        let newer = ControlCatalogue(catalogue.controls + [Control(id: "glow.amount", label: "Glow", section: "glow", min: 0, max: 1,
                                                                   defaultValue: 0, step: 0.1, decimals: 1, track: "plain")])
        let groups = EditCopyGroups.groups(for: newer)
        XCTAssertEqual(groups.last?.id, "glow")
        XCTAssertTrue(EditCopyGroups.defaultSelection(groups).contains("glow"))
    }

    func testCropSpotsAndMasksAreUntickedByDefault() throws {
        let selection = EditCopyGroups.defaultSelection(EditCopyGroups.groups(for: try fixtureCatalogue()))
        for off in ["geometry", "healing", "masks"] { XCTAssertFalse(selection.contains(off), off) }
        for on in ["light", "color", "curve", "detail", "profile"] { XCTAssertTrue(selection.contains(on), on) }
    }

    // MARK: Copy

    func testCopyKeepsOnlyTheTickedGroupsAndNotTheUnavailable() throws {
        let store = PreferencesStore(folder: folder)
        let model = EditCopyPaste(store: store)
        XCTAssertFalse(model.canPaste, "nothing copied yet")
        let snapshot = EditClipboard(values: ["light.exposure": 1], profile: nil, document: nil, superDenoise: nil, groups: [],
                                     unavailable: ["masks"])
        model.copy(snapshot, ticked: ["light", "masks"], groups: groups)
        XCTAssertTrue(model.canPaste)
        XCTAssertEqual(model.clipboard?.groups, ["light"])
        XCTAssertEqual(model.clipboard?.values, ["light.exposure": 1])
    }

    // MARK: The last ticks

    func testTheLastTicksAreRememberedInTheUIMap() throws {
        let model = EditCopyPaste(store: PreferencesStore(folder: folder))
        let snapshot = EditClipboard(values: [:], profile: nil, document: "{}", superDenoise: nil, groups: [])
        model.copy(snapshot, ticked: ["effects", "geometry"], groups: groups)
        let again = EditCopyPaste(store: PreferencesStore(folder: folder))
        XCTAssertEqual(again.lastSelection(groups), ["effects", "geometry"])
        let json = try XCTUnwrap(JSONFile.read(folder.appending(path: PreferencesStore.fileName)))
        let text = try XCTUnwrap((json["ui"] as? [String: Any])?[EditCopyGroups.preferencesKey] as? String)
        XCTAssertTrue(text.contains("geometry:1") && text.contains("light:0"), text)
        XCTAssertEqual(UISettings.kinds[EditCopyGroups.preferencesKey].map { "\($0)" }, "text")
    }

    func testATickTheSourceCouldNotGiveIsRememberedAsItWas() {
        let model = EditCopyPaste(store: PreferencesStore(folder: folder))
        model.copy(EditClipboard(values: [:], profile: nil, document: "{}", superDenoise: nil, groups: []), ticked: ["light", "masks"], groups: groups)
        model.copy(EditClipboard(values: [:], profile: nil, document: nil, superDenoise: nil, groups: [], unavailable: ["masks", "healing", "geometry"]),
                   ticked: ["light"], groups: groups)
        XCTAssertEqual(model.lastSelection(groups), ["light", "masks"])
        XCTAssertEqual(model.lastSelection(groups, unavailable: ["masks"]), ["light"], "shown unticked where unavailable")
    }

    func testStoredTicksReadOverTheDefaultsAndUnknownIdsAreIgnored() {
        let text = "light:0,masks:1,someday:1,curve:x"
        let selection = EditCopyGroups.selection(from: text, groups: groups)
        XCTAssertFalse(selection.contains("light"))
        XCTAssertTrue(selection.contains("masks"))
        XCTAssertFalse(selection.contains("someday"))
        XCTAssertTrue(selection.contains("curve"), "a value it can't read keeps the default")
        XCTAssertTrue(selection.contains("effects"), "a group the text lacks keeps its default")
        XCTAssertEqual(EditCopyGroups.selection(from: EditCopyGroups.text(of: selection, groups: groups), groups: groups), selection)
    }

    func testAnOlderPreferencesFileLoadsWithTheDefaultTicksAndKeepsItsOtherSettings() throws {
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/compat/alpha119/preferences.json")
        try fm.copyItem(at: fixture, to: folder.appending(path: PreferencesStore.fileName))
        let before = try XCTUnwrap(JSONFile.read(folder.appending(path: PreferencesStore.fileName)))
        let store = PreferencesStore(folder: folder)
        XCTAssertEqual(EditCopyPaste(store: store).lastSelection(groups), EditCopyGroups.defaultSelection(groups))
        EditCopyGroups.save(["light"], groups: groups, to: store)
        let after = try XCTUnwrap(JSONFile.read(folder.appending(path: PreferencesStore.fileName)))
        let oldUI = try XCTUnwrap(before["ui"] as? [String: Any])
        let newUI = try XCTUnwrap(after["ui"] as? [String: Any])
        for (key, value) in oldUI { XCTAssertEqual("\(newUI[key] ?? "-")", "\(value)", key) }
        XCTAssertNotNil(newUI[EditCopyGroups.preferencesKey])
    }

    // MARK: Paste, pure

    func testThePastedDocumentTakesTheTickedKeysAndDropsWhatTheSourceLeftOut() throws {
        let source = EditState.canonical(["curve": Self.curveA, "light": ["exposure": 1]])!
        let target = EditState.canonical(["curve": Self.curveB, "crop": Self.cropB, "light": ["exposure": 0.3], "spots": [["x": 1]]])!
        let pasted = object(EditCopyGroups.pastedDocument(source, over: target, keys: ["curve", "spots"]))
        XCTAssertEqual(pasted["curve"] as? NSDictionary, Self.curveA as NSDictionary)
        XCTAssertNil(pasted["spots"], "default on the source: reset on the target")
        XCTAssertEqual(pasted["crop"] as? NSDictionary, Self.cropB as NSDictionary, "not ticked: theirs")
        XCTAssertEqual((pasted["light"] as? [String: Any])?["exposure"] as? Double, 0.3)
        XCTAssertNil(EditCopyGroups.pastedDocument("nope", over: target, keys: ["curve"]))
    }

    func testLensBlurIsPastedWithoutTheSourcesDepthMapAndKeepsTheTargets() throws {
        let source = EditState.canonical(["lens_blur": ["amount": 60, "depth": true, "depth_map": ["file": "a.depth"]] as [String: Any]])!
        let mine = ["file": "b.depth"]
        let target = EditState.canonical(["lens_blur": ["amount": 10, "depth_map": mine] as [String: Any]])!
        let pasted = try XCTUnwrap(object(EditCopyGroups.pastedDocument(source, over: target, keys: ["lens_blur"]))["lens_blur"] as? [String: Any])
        XCTAssertEqual(pasted["amount"] as? Double, 60)
        XCTAssertEqual(pasted["depth"] as? Bool, true)
        XCTAssertEqual(pasted["depth_map"] as? NSDictionary, mine as NSDictionary, "the depth map belongs to its own photo")

        let bare = EditState.canonical(["light": ["exposure": 0.3]])!
        let onto = try XCTUnwrap(object(EditCopyGroups.pastedDocument(source, over: bare, keys: ["lens_blur"]))["lens_blur"] as? [String: Any])
        XCTAssertNil(onto["depth_map"], "never the source's")

        let preset = try XCTUnwrap(EditCopyGroups.presetSettings(source, keys: ["lens_blur"])?["lens_blur"] as? [String: Any])
        XCTAssertNil(preset["depth_map"], "a Preset never carries one photo's depth map")
        XCTAssertEqual(preset["amount"] as? Double, 60)
    }

    func testPastingControlsChangesOnlyTheTickedGroupsAndADefaultResets() {
        var target = EditSettings(base: ["light.exposure": 0.3, "effects.clarity": 10])
        target.set(clarity, to: 25)
        let clip = EditClipboard(values: ["effects.clarity": 0], profile: "lc.mono", document: nil, superDenoise: nil, groups: ["effects", "light"])
        let result = target.pasting(clip, ticked: ["effects"], groups: groups, in: catalogue)
        XCTAssertEqual(result.value(clarity), 0, "the source at its default resets it")
        XCTAssertEqual(result.value(exposure), 0.3, "not ticked: untouched")
        XCTAssertNil(result.profileEdit, "profile not ticked")
        XCTAssertEqual(target.pasting(clip, ticked: ["profile"], groups: groups, in: catalogue).profile, "lc.mono")
    }

    func testWithoutADocumentOnEitherSideTheDocumentGroupsAreNotPasted() {
        let ticked: Set<String> = ["light", "geometry", "healing", "masks"]
        let withDoc = EditClipboard(values: [:], profile: nil, document: "{}", superDenoise: nil, groups: ticked)
        XCTAssertEqual(withDoc.pastable(groups, targetHasDocument: true), ticked)
        XCTAssertEqual(withDoc.pastable(groups, targetHasDocument: false), ["light"])
        let noDoc = EditClipboard(values: [:], profile: nil, document: nil, superDenoise: nil, groups: ticked)
        XCTAssertEqual(noDoc.pastable(groups, targetHasDocument: true), ["light"])
    }

    // MARK: Paste onto a session

    func testPasteChangesOnlyTheTickedGroupsAsOneUndoStep() async throws {
        let source = try await open("A", FakePasteEngine(["curve": Self.curveA, "crop": Self.cropA, "light": ["exposure": 0.5], "profile": ["id": "lc.color"]]))
        source.edit { $0.set(exposure, to: 1.25) }
        source.edit { $0.set(clarity, to: 40) }
        var clip = try await source.copySnapshot()
        XCTAssertEqual(clip.values["light.exposure"], 1.25, "the slider edit is in the snapshot")
        XCTAssertEqual((object(clip.document)["light"] as? [String: Any])?["exposure"] as? Double, 1.25, "folded into the document")
        XCTAssertEqual(clip.unavailable, [])
        clip.groups = ["light", "curve"]

        let engine = FakePasteEngine(["curve": Self.curveB, "crop": Self.cropB, "light": ["exposure": 0.3], "effects": ["clarity": 5], "profile": ["id": "lc.color"]])
        let target = try await open("B", engine)
        target.edit { $0.set(clarity, to: 12) }
        let before = target.history.current
        let steps = target.history.steps.count
        let pasted = try await target.paste(clip)
        XCTAssertTrue(pasted)
        XCTAssertEqual(target.history.steps.count, steps + 1, "one undo step")
        XCTAssertEqual(target.edits.value(exposure), 1.25)
        XCTAssertEqual(target.edits.value(clarity), 12, "not ticked: my own edit stays")
        let document = object(target.document)
        XCTAssertEqual(document["curve"] as? NSDictionary, Self.curveA as NSDictionary)
        XCTAssertEqual(document["crop"] as? NSDictionary, Self.cropB as NSDictionary, "crop not ticked: untouched")
        XCTAssertNil(engine.sent.last?.overrides["light.exposure"], "the pasted group goes in through the document, never over it")
        XCTAssertEqual(engine.sent.last?.overrides["effects.clarity"], 12, "an unticked edit is still sent")
        XCTAssertTrue(target.hasUnsavedEdits)
        XCTAssertTrue(target.undo())
        XCTAssertEqual(target.history.current, before, "one undo puts it all back")
    }

    func testAGroupAtItsDefaultOnTheSourceResetsTheTarget() async throws {
        let source = try await open("A", FakePasteEngine(["profile": ["id": "lc.color"]]))
        var clip = try await source.copySnapshot()
        clip.groups = ["light", "curve", "geometry"]
        let target = try await open("B", FakePasteEngine(["curve": Self.curveB, "crop": Self.cropB, "light": ["exposure": 0.3], "profile": ["id": "lc.color"]]))
        let pasted = try await target.paste(clip)
        XCTAssertTrue(pasted)
        let document = object(target.document)
        XCTAssertNil(document["curve"])
        XCTAssertNil(document["crop"], "ticked: reset to the source's default")
        XCTAssertEqual(target.edits.value(exposure), 0)
    }

    func testNothingTickedOrNothingCopiedChangesNothing() async throws {
        let target = try await open("B", FakePasteEngine(["light": ["exposure": 0.3], "profile": ["id": "lc.color"]]))
        let model = EditCopyPaste(store: PreferencesStore(folder: folder))
        let nothingCopied = try await model.paste(into: target)
        XCTAssertFalse(nothingCopied, "nothing copied")
        let clip = EditClipboard(values: ["light.exposure": 2], profile: nil, document: nil, superDenoise: nil, groups: [])
        let nothingTicked = try await target.paste(clip)
        XCTAssertFalse(nothingTicked)
        XCTAssertFalse(target.canUndo)
    }

    // MARK: PASTE-LOG

    func testPasteLogLinesNameTheTargetTheGroupsAndTheOutcome() {
        XCTAssertEqual(PasteLog.line(.applied, target: "B.CR3", groups: ["light", "curve"]), "paste onto B.CR3 [curve, light]: applied")
        XCTAssertEqual(PasteLog.line(.unchanged, target: "B.CR3", groups: []), "paste onto B.CR3 []: nothing changed")
        XCTAssertEqual(PasteLog.line(.dropped(PasteWords.editLanded), target: "B.CR3", groups: ["light"], batch: true),
                       "batch paste onto B.CR3 [light]: dropped, another edit landed while the paste was worked out")
    }

    /// The silent `false` an edit landing during the engine work gave is now a reason, logged and noted.
    func testAnEditLandingWhileTheEngineWorksDropsThePasteAndSaysWhy() async throws {
        final class Hook: @unchecked Sendable { var landing: (@MainActor () -> Void)? }
        let hook = Hook()
        let source = try await open("A", FakePasteEngine(["curve": Self.curveA, "profile": ["id": "lc.color"]]))
        var clip = try await source.copySnapshot()
        clip.groups = ["curve"]
        let engine = FakePasteEngine(["curve": Self.curveB, "light": ["exposure": 0.3], "profile": ["id": "lc.color"]])
        var environment = engine.environment
        let develop = environment.develop
        environment.develop = { original, edits, command in
            await MainActor.run { hook.landing?() }
            return try await develop(original, edits, command)
        }
        let raw = folder.appending(path: "B.CR3")
        try Data("fake raw".utf8).write(to: raw)
        try Data(LightCraftSidecarFixture.edited.utf8).write(to: folder.appending(path: "B.xmp"))
        let opened = try await EditSession.open(raw, catalogue: catalogue, environment: environment) { true }
        let target = try XCTUnwrap(opened)
        let control = exposure
        hook.landing = { _ = target.edit { $0.set(control, to: 2) }; hook.landing = nil }
        let model = EditCopyPaste(store: PreferencesStore(folder: folder))
        model.copy(clip, ticked: ["curve"], groups: groups)
        let pasted = try await model.paste(into: target)
        XCTAssertFalse(pasted)
        XCTAssertEqual(target.lastPasteDrop, PasteWords.editLanded)
        XCTAssertEqual(model.dropNote, PasteLog.note(PasteWords.editLanded))
        XCTAssertEqual(target.edits.value(exposure), 2, "the edit that landed wins")
        let again = try await model.paste(into: target)
        XCTAssertTrue(again)
        XCTAssertNil(target.lastPasteDrop)
        XCTAssertNil(model.dropNote, "a paste that applies clears the note")
    }

    func testOnTheCLIPathOnlyTheControlsArePastedAsOneStep() async throws {
        var environment = FakePasteEngine(["light": ["exposure": 0.3]]).environment
        environment.document = { _ in nil }
        environment.develop = { _, _, _ in throw RenderEngineError.other("no engine here") }
        let raw = folder.appending(path: "C.CR3")
        try Data("fake raw".utf8).write(to: raw)
        let opened = try await EditSession.open(raw, catalogue: catalogue, environment: environment) { true }
        let target = try XCTUnwrap(opened)
        let snapshot = try await target.copySnapshot()
        XCTAssertNil(snapshot.document)
        XCTAssertEqual(snapshot.unavailable, ["geometry", "healing", "masks"])
        let clip = EditClipboard(values: ["light.exposure": 2, "effects.clarity": 30], profile: nil, document: nil, superDenoise: nil,
                                 groups: ["light", "masks"])
        let pasted = try await target.paste(clip)
        XCTAssertTrue(pasted)
        XCTAssertEqual(target.edits.value(exposure), 2)
        XCTAssertEqual(target.edits.value(clarity), 0, "not ticked")
        XCTAssertEqual(target.history.steps.count, 2)
        XCTAssertTrue(target.undo())
        XCTAssertEqual(target.edits.value(exposure), 0.3)
    }

    func testSuperDenoiseGoesWithDetail() async throws {
        let target = try await open("B", FakePasteEngine(["profile": ["id": "lc.color"]]))
        var clip = EditClipboard(values: [:], profile: nil, document: nil, superDenoise: SuperDenoiseSettings(on: true, amount: 55), groups: ["light"])
        _ = try await target.paste(clip)
        XCTAssertFalse(target.superDenoise.on, "Detail not ticked")
        clip.groups = ["detail"]
        let pasted = try await target.paste(clip)
        XCTAssertTrue(pasted)
        XCTAssertEqual(target.superDenoise, SuperDenoiseSettings(on: true, amount: 55))
    }
}
