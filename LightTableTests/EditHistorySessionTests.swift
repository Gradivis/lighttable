//
//  EditHistorySessionTests.swift
//  LightTableTests
//
//  HIST2b, from the caller: a photo's history is kept on this Mac and comes back at the next
//  open (after a close or a step to another photo), checked against the sidecar as it is now (the sidecar always
//  wins, and opening never writes it); Reset to Original is one undo step whose save takes only LightTable's edits off
//  the sidecar; Neural Denoise is part of undo. The engine is a fake whose document is a crop angle and an exposure
//  read from the sidecar's `lc:settings` (the untouched RAW: both 0). Every file, the history folder included, is in
//  this run's own temporary folder.
//

import LightTableKit
import XCTest

/// A stand-in engine: `{"crop":{"angle":A},"light":{"exposure":E},"profile":{"id":"lc.color"}}`, read from the sidecar's
/// `lc:settings`, else the untouched RAW (A = 0, E = 0).
private final class FakeHistoryEngine: @unchecked Sendable {
    // @unchecked: every field is behind the lock.
    private let lock = NSLock()
    private var _untouchedReads = 0
    var untouchedReads: Int { lock.withLock { _untouchedReads } }

    static func text(angle: Double = 0, exposure: Double = 0) -> String {
        EditState.canonical(["crop": ["angle": angle], "light": ["exposure": exposure], "profile": ["id": "lc.color"]])!
    }

    static func values(_ text: String) -> (angle: Double, exposure: Double) {
        let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? NSDictionary
        return ((object?.value(forKeyPath: "crop.angle") as? Double) ?? 0, (object?.value(forKeyPath: "light.exposure") as? Double) ?? 0)
    }

    private func onDisk(_ original: URL) -> String {
        LightCraft.sidecar(of: original).flatMap { SidecarReader.read($0)?.lcSettings } ?? Self.text()
    }

    private func developed(_ original: URL, _ edits: EditSession.EngineEdits) -> (angle: Double, exposure: Double) {
        var start = Self.values(edits.document ?? onDisk(original))
        if let exposure = edits.overrides["light.exposure"] { start.exposure = exposure }
        return start
    }

    private static func controls(_ value: (angle: Double, exposure: Double)) -> [String: Double] {
        ["light.exposure": value.exposure, "crop.angle": value.angle]
    }

    func environment(history: EditHistoryLocation?) -> EditSession.Environment {
        var environment = EditSession.Environment(settings: { [self] original, edits in
            let result = developed(original, edits)
            return Self.text(angle: result.angle, exposure: result.exposure)
        }, base: { [self] original in
            Self.controls(Self.values(onDisk(original))).filter { $0.value != 0 }
        }, now: { Date(timeIntervalSince1970: 1_800_000_000) }, idle: .seconds(600),
        document: { [self] original in onDisk(original) },
        develop: { [self] original, edits, command in
            var result = developed(original, edits)
            if let command, command.id == "crop.straighten",
               let object = try? JSONSerialization.jsonObject(with: Data(command.params.utf8)) as? [String: Any],
               let angle = (object["angle"] as? NSNumber)?.doubleValue { result.angle = angle }
            return .init(document: Self.text(angle: result.angle, exposure: result.exposure), controls: Self.controls(result))
        })
        environment.cropRefusal = { _, _, _ in nil }
        environment.history = { _ in history }
        environment.untouched = { [self] _ in
            lock.withLock { _untouchedReads += 1 }
            return .init(document: Self.text(), controls: Self.controls((0, 0)))
        }
        return environment
    }
}

@MainActor
final class EditHistorySessionTests: XCTestCase {
    private var folder: URL!
    private var historyRoot: URL!
    private let fm = FileManager.default
    private let catalogue = ControlCatalogue([
        Control(id: "light.exposure", label: "Exposure", section: "light", min: -5, max: 5, defaultValue: 0, step: 0.01, decimals: 2, track: "centered"),
        Control(id: "crop.angle", label: "Angle", section: "crop", min: -45, max: 45, defaultValue: 0, step: 0.1, decimals: 1, track: "centered"),
    ])
    private var exposure: Control { catalogue["light.exposure"]! }

    override func setUpWithError() throws {
        let run = fm.testTemporaryDirectory.appending(path: "LightTableHIST2/\(UUID().uuidString)", directoryHint: .isDirectory)
        folder = run.appending(path: "photos", directoryHint: .isDirectory)
        historyRoot = run.appending(path: "History", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("fake raw".utf8).write(to: raw)
    }

    private var raw: URL { folder.appending(path: "IMG_0001.CR3") }
    private var sidecar: URL { folder.appending(path: "IMG_0001.xmp") }
    private var location: EditHistoryLocation {
        EditHistoryLocation.photoshoot("shoot-1", photo: LicencePhoto(hash: "0123abcd", path: raw.path), root: historyRoot)
    }

    private func stroke(_ id: String) -> NeuralStroke {
        NeuralStroke(id: id, points: [[0.1, 0.2], [0.3, 0.4]], size: 0.02, feather: 0.5, model: .init(id: "lama", version: "1", adapter: "coreml"),
                     basis: .init(w: 6000, h: 4000), rect: [1, 2, 3, 4], settingsHash: "h", created: "2026-12-03T10:00:00Z")
    }

    /// A sidecar Lightroom and LightTable both wrote: `crs:` as attributes and an element, an unknown namespace, and
    /// (optionally) LightTable's own three properties.
    private func packet(exposure crs: String = "+0.50", lightTable: Bool) -> String {
        let own = lightTable ? """
           <lc:settings>\(FakeHistoryEngine.text(angle: 3, exposure: 1.5))</lc:settings>
           <lt:neuralStrokes>\(NeuralStrokesFile.encode([stroke("s1")]))</lt:neuralStrokes>
           <lt:superDenoise>{"amount":40,"on":true}</lt:superDenoise>
        """ : ""
        return """
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about=""
            xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/"
            xmlns:lc="http://ns.lightcraft.app/lc/1.0/"
            xmlns:lt="http://ns.lighttable.app/lt/1.0/"
            xmlns:foo="http://example.com/foo/"
            crs:Exposure2012="\(crs)" crs:Contrast2012="+12" crs:HasCrop="True" crs:CropTop="0.1">
           <crs:ToneCurvePV2012><rdf:Seq><rdf:li>0, 0</rdf:li><rdf:li>255, 255</rdf:li></rdf:Seq></crs:ToneCurvePV2012>
           <foo:thing a="1">kept</foo:thing>
        \(own)
          </rdf:Description>
         </rdf:RDF>
        </x:xmpmeta>
        """
    }

    private func open(_ engine: FakeHistoryEngine, history: EditHistoryLocation?? = nil) async throws -> EditSession {
        let opened = try await EditSession.open(raw, catalogue: catalogue, environment: engine.environment(history: history ?? location)) { true }
        return try XCTUnwrap(opened)
    }

    private func set(_ session: EditSession, exposure value: Double) async {
        session.edit { $0.set(exposure, to: value) }
        await session.save()
    }

    private func savedHistory() throws -> EditHistoryFile {
        guard case let .history(file) = EditHistoryFile.read(at: location.url) else {
            XCTFail("no history at \(location.url.path)")
            throw CocoaError(.fileReadNoSuchFile)
        }
        return file
    }

    // MARK: Kept across close, reopen and stepping

    func testTheHistorySurvivesCloseAndReopen() async throws {
        try Data(packet(lightTable: false).utf8).write(to: sidecar)
        let engine = FakeHistoryEngine()
        let first = try await open(engine)
        XCTAssertEqual(first.history.steps.count, 1, "an untouched photo starts at its Original")
        XCTAssertEqual(first.historySteps.first?.kind, "original")
        await set(first, exposure: 0.5)
        await set(first, exposure: 1.0)
        _ = await first.close()

        let again = try await open(engine)
        XCTAssertEqual(again.history.steps.count, 3)
        XCTAssertEqual(again.history.currentIndex, 2)
        XCTAssertEqual(again.edits.value(exposure), 1.0)
        XCTAssertFalse(again.hasUnsavedEdits, "the sidecar is what is shown")
        XCTAssertEqual(again.historySteps.map(\.label), ["Original", "Exposure", "Exposure"])
        XCTAssertTrue(again.undo())
        XCTAssertEqual(again.edits.value(exposure), 0.5)
        await again.save()
        XCTAssertEqual(FakeHistoryEngine.values(try XCTUnwrap(SidecarReader.read(sidecar)?.lcSettings)).exposure, 0.5)
        _ = await again.close()

        let third = try await open(engine)
        XCTAssertEqual(third.history.currentIndex, 1, "the pointer moved by undo is kept")
        XCTAssertTrue(third.canRedo, "the undone step stays for redo")
        XCTAssertTrue(third.redo())
        XCTAssertEqual(third.edits.value(exposure), 1.0)
    }

    func testTheHistorySurvivesSteppingToAnotherPhoto() async throws {
        try Data(packet(lightTable: false).utf8).write(to: sidecar)
        let engine = FakeHistoryEngine()
        let sessions = EditSessions()
        let environment = engine.environment(history: location)
        let opened = try await sessions.open(raw, catalogue: catalogue, environment: environment) { true }
        let first = try XCTUnwrap(opened)
        first.edit { $0.set(exposure, to: 0.7) }
        let left = await sessions.leave(raw)
        XCTAssertTrue(left)
        XCTAssertNil(sessions.session(for: raw), "the session is let go on the step, as before HIST2")
        let reopened = try await sessions.open(raw, catalogue: catalogue, environment: environment) { true }
        let back = try XCTUnwrap(reopened)
        XCTAssertFalse(back === first)
        XCTAssertEqual(back.history.steps.count, 2)
        XCTAssertTrue(back.undo(), "the step made before leaving can be undone")
        XCTAssertEqual(back.edits.value(exposure), 0)
    }

    // MARK: The check against the sidecar

    func testALightroomOnlyChangeAddsAMarkerAndWritesNothing() async throws {
        try Data(packet(lightTable: true).utf8).write(to: sidecar)
        let engine = FakeHistoryEngine()
        let first = try await open(engine)
        await set(first, exposure: 2.0)
        _ = await first.close()

        // Lightroom changes only its own settings.
        let mine = try String(contentsOf: sidecar, encoding: .utf8)
        try Data(mine.replacingOccurrences(of: #"crs:Exposure2012="+0.50""#, with: #"crs:Exposure2012="+1.25""#).utf8).write(to: sidecar)
        let theirs = try Data(contentsOf: sidecar)

        let again = try await open(engine)
        let last = try XCTUnwrap(again.historySteps.last)
        XCTAssertEqual(last.label, "Changed in Lightroom")
        XCTAssertEqual(last.kind, "outside")
        XCTAssertEqual(again.edits.value(exposure), 2.0, "LightTable's own state is unchanged")
        XCTAssertFalse(again.hasUnsavedEdits)
        _ = await again.close()
        XCTAssertEqual(try Data(contentsOf: sidecar), theirs, "opening and closing never write the sidecar")
        XCTAssertEqual(try savedHistory().steps.last?.label, "Changed in Lightroom", "the marker is kept, so it is not added again")
        let third = try await open(engine)
        XCTAssertEqual(third.historySteps.filter { $0.kind == "outside" }.count, 1)
    }

    func testALightTableChangeMadeElsewhereBecomesAStepOfItsOwn() async throws {
        try Data(packet(lightTable: false).utf8).write(to: sidecar)
        let engine = FakeHistoryEngine()
        let first = try await open(engine)
        await set(first, exposure: 0.4)
        _ = await first.close()

        // Another copy of LightTable (a restored backup, another Mac) writes its own settings.
        _ = try SidecarWriter.update(sidecar: sidecar, expected: PathStamp.of(sidecar)) {
            SidecarWriter.setSettings(FakeHistoryEngine.text(exposure: 3.3), in: $0)
        }
        let theirs = try Data(contentsOf: sidecar)
        let again = try await open(engine)
        XCTAssertEqual(again.historySteps.last?.label, "Changed outside LightTable")
        XCTAssertEqual(again.edits.value(exposure), 3.3, "the sidecar wins")
        XCTAssertEqual(again.history.steps.count, 3)
        XCTAssertTrue(again.undo(), "the older steps stay clickable")
        XCTAssertEqual(again.edits.value(exposure), 0.4)
        XCTAssertEqual(try Data(contentsOf: sidecar), theirs, "nothing is written until a save")
    }

    func testOnlyLookingAtAPhotoWritesNoHistory() async throws {
        try Data(packet(lightTable: true).utf8).write(to: sidecar)
        let before = try Data(contentsOf: sidecar)
        let session = try await open(FakeHistoryEngine())
        _ = await session.close()
        XCTAssertFalse(fm.fileExists(atPath: location.url.path))
        XCTAssertEqual(try Data(contentsOf: sidecar), before)
    }

    func testAPhotoEditedBeforeHistoryOpensWithABeforeHistoryRow() async throws {
        try Data(packet(lightTable: true).utf8).write(to: sidecar)
        let session = try await open(FakeHistoryEngine())
        XCTAssertEqual(session.historySteps.map(\.label), ["Original", "Before history"])
        XCTAssertEqual(session.historySteps.map(\.kind), ["original", "before"])
        XCTAssertEqual(session.history.currentIndex, 1)
        XCTAssertEqual(session.edits.value(exposure), 1.5)
        XCTAssertEqual(session.originalState?.document, FakeHistoryEngine.text(), "the Original is the untouched RAW")
    }

    func testAHistoryFileNeverMakesTheSidecarLoseAKey() async throws {
        try Data(packet(lightTable: true).utf8).write(to: sidecar)
        // A history that says it is in sync with this very sidecar, but whose current step holds nothing.
        let bare = EditState(document: FakeHistoryEngine.text(exposure: 9), controls: EditSettings(baseProfile: "lc.color"))
        let file = EditHistoryFile(image: .init(key: location.key, paths: []), sidecar: EditHistoryFile.hashes(ofSidecar: try Data(contentsOf: sidecar)),
                                   current: 1, steps: [.init(kind: .original, label: "Original", at: "x", state: EditState(document: FakeHistoryEngine.text())),
                                                       .init(kind: .edit, label: "Exposure", at: "x", state: bare)])
        try EditHistoryFile.write(file, to: location.url)
        let before = try Data(contentsOf: sidecar)

        let session = try await open(FakeHistoryEngine())
        XCTAssertEqual(session.edits.value(exposure), 1.5, "the sidecar's state, never the history's")
        XCTAssertEqual(session.neuralStrokes.map(\.id), ["s1"])
        XCTAssertEqual(session.superDenoise, SuperDenoiseSettings(on: true, amount: 40))
        XCTAssertFalse(session.hasUnsavedEdits)
        _ = await session.close()
        XCTAssertEqual(try Data(contentsOf: sidecar), before)
    }

    func testANewerHistoryFileIsLeftUntouched() async throws {
        try Data(packet(lightTable: false).utf8).write(to: sidecar)
        try fm.createDirectory(at: location.folder, withIntermediateDirectories: true)
        let newer = Data(#"{"version":2,"steps":[{"from":"the future"}]}"#.utf8)
        try newer.write(to: location.url)
        let session = try await open(FakeHistoryEngine())
        XCTAssertEqual(session.historyRefusal, "Saved history from a newer LightTable is kept as it is.")
        await set(session, exposure: 0.8)
        _ = await session.close()
        XCTAssertEqual(FakeHistoryEngine.values(try XCTUnwrap(SidecarReader.read(sidecar)?.lcSettings)).exposure, 0.8, "the edit is still saved")
        XCTAssertEqual(try Data(contentsOf: location.url), newer, "the newer history is left as it is")
    }

    // MARK: Reset to Original

    func testResetThenUndoRestoresDocumentStrokesAndDenoise() async throws {
        try Data(packet(lightTable: true).utf8).write(to: sidecar)
        let patches = folder.appending(path: ".IMG_0001.lt-patches", directoryHint: .isDirectory)
        try fm.createDirectory(at: patches, withIntermediateDirectories: true)
        try Data("png".utf8).write(to: patches.appending(path: "s1.png"))
        let denoised = folder.appending(path: "IMG_0001.superdenoise.dng")
        try Data("dng".utf8).write(to: denoised)
        let session = try await open(FakeHistoryEngine())
        let edited = session.history.current

        XCTAssertTrue(session.resetToOriginal())
        XCTAssertEqual(session.history.current, session.originalState)
        XCTAssertEqual(session.neuralStrokes, [])
        XCTAssertFalse(session.superDenoise.on)
        XCTAssertEqual(session.historySteps.last?.label, "Reset to Original")
        XCTAssertEqual(session.historySteps.last?.kind, "reset")
        await session.save()
        let cleared = try XCTUnwrap(SidecarReader.read(sidecar))
        XCTAssertNil(cleared.lcSettings, "never a copy of the Original in lc:settings")
        XCTAssertNil(cleared.ltNeural)
        XCTAssertNil(cleared.ltSuperDenoise)
        XCTAssertTrue(fm.fileExists(atPath: patches.appending(path: "s1.png").path), "the heal patches stay")
        XCTAssertTrue(fm.fileExists(atPath: denoised.path), "the Neural Denoise file stays")

        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.history.current, edited, "document, strokes and Neural Denoise come back")
        await session.save()
        let back = try XCTUnwrap(SidecarReader.read(sidecar))
        XCTAssertEqual(FakeHistoryEngine.values(try XCTUnwrap(back.lcSettings)).exposure, 1.5)
        XCTAssertEqual(NeuralStrokesFile.read(back.ltNeural).strokes.map(\.id), ["s1"])
        XCTAssertEqual(SuperDenoiseSettings.read(back.ltSuperDenoise).settings, SuperDenoiseSettings(on: true, amount: 40))
    }

    func testResetKeepsEveryCrsKeyAndUnknownXML() async throws {
        try Data(packet(lightTable: true).utf8).write(to: sidecar)
        let before = try XCTUnwrap(SidecarReader.read(sidecar))
        let session = try await open(FakeHistoryEngine())
        XCTAssertTrue(session.resetToOriginal())
        await session.save()
        let text = try String(contentsOf: sidecar, encoding: .utf8)
        let after = try XCTUnwrap(SidecarReader.read(sidecar))
        XCTAssertEqual(after.crsValues.sorted(), before.crsValues.sorted(), "every crs: key as it was")
        XCTAssertEqual(after.crsCrop, before.crsCrop)
        XCTAssertTrue(text.contains(#"<foo:thing a="1">kept</foo:thing>"#))
        XCTAssertTrue(text.contains(#"<crs:ToneCurvePV2012><rdf:Seq><rdf:li>0, 0</rdf:li><rdf:li>255, 255</rdf:li></rdf:Seq></crs:ToneCurvePV2012>"#))
        XCTAssertTrue(text.contains(#"crs:Exposure2012="+0.50" crs:Contrast2012="+12" crs:HasCrop="True" crs:CropTop="0.1""#))
        XCTAssertTrue(fm.fileExists(atPath: sidecar.path), "the sidecar itself is never removed")
    }

    func testJumpingToTheOriginalRowSavesTheSameWay() async throws {
        try Data(packet(lightTable: true).utf8).write(to: sidecar)
        let session = try await open(FakeHistoryEngine())
        XCTAssertTrue(session.jump(to: 0))
        await session.save()
        XCTAssertNil(SidecarReader.read(sidecar)?.lcSettings)
        XCTAssertFalse(session.hasUnsavedEdits)
        // An edit after it names the whole document: the sidecar has no lc:settings to start from.
        await set(session, exposure: 0.2)
        let saved = FakeHistoryEngine.values(try XCTUnwrap(SidecarReader.read(sidecar)?.lcSettings))
        XCTAssertEqual(saved.exposure, 0.2)
        XCTAssertEqual(saved.angle, 0, "from the Original, not from what was cleared")
    }

    func testResetWithoutASavedHistoryResetsTheControlsOnly() async throws {
        try Data(packet(lightTable: true).utf8).write(to: sidecar)
        let session = try await open(FakeHistoryEngine(), history: .some(nil))
        XCTAssertNil(session.originalState)
        session.edit { $0.set(exposure, to: 4) }
        XCTAssertTrue(session.resetToOriginal())
        XCTAssertEqual(session.edits.value(exposure), 1.5, "the photo's own value")
        XCTAssertEqual(session.neuralStrokes.map(\.id), ["s1"])
    }

    // MARK: Neural Denoise is part of undo

    func testNeuralDenoiseIsAnUndoStep() async throws {
        try Data(packet(lightTable: false).utf8).write(to: sidecar)
        let session = try await open(FakeHistoryEngine())
        session.setSuperDenoise(SuperDenoiseSettings(on: true, amount: 30))
        session.setSuperDenoise(SuperDenoiseSettings(on: true, amount: 50))
        session.setSuperDenoise(SuperDenoiseSettings(on: true, amount: 60))
        session.endGesture()
        XCTAssertEqual(session.history.steps.count, 3, "the switch, then one drag of the Amount")
        XCTAssertEqual(session.historySteps.last?.label, "Neural Denoise")
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.superDenoise, SuperDenoiseSettings(on: true, amount: 30))
        XCTAssertTrue(session.undo())
        XCTAssertFalse(session.superDenoise.on)
    }

    // MARK: Film Grain (G1c)

    private let grain = GrainSettings(amount: 40, size: 30, roughness: 55, colour: 20, tone: -10, iso: 800, seed: 123_456)

    private func withGrain(_ text: String) -> String {
        packet(lightTable: false).replacingOccurrences(of: "<foo:thing a=\"1\">kept</foo:thing>",
                                                       with: "<foo:thing a=\"1\">kept</foo:thing><lt:grain>\(text)</lt:grain>")
    }

    func testFilmGrainIsSavedUndoableAndResetTakesItOff() async throws {
        try Data(packet(lightTable: false).utf8).write(to: sidecar)
        let session = try await open(FakeHistoryEngine())
        session.setGrain(grain)
        XCTAssertEqual(session.historySteps.last?.label, "Film Grain")
        await session.save()
        let saved = try XCTUnwrap(SidecarReader.read(sidecar))
        XCTAssertEqual(GrainSettings.read(saved.ltGrain).grain, grain)
        XCTAssertNil(saved.lcSettings, "Film Grain alone at the Original: no lc:settings, so never Film Grain inside it")
        XCTAssertEqual(try savedHistory().steps.last?.state.grain, grain, "the history step carries it")
        _ = await session.close()

        let again = try await open(FakeHistoryEngine())
        XCTAssertEqual(again.grain, grain, "a saved Film Grain comes back")
        XCTAssertTrue(again.resetToOriginal())
        XCTAssertNil(again.grain)
        await again.save()
        XCTAssertNil(try XCTUnwrap(SidecarReader.read(sidecar)).ltGrain, "Reset takes it off")
        XCTAssertTrue(again.undo())
        await again.save()
        XCTAssertEqual(GrainSettings.read(try XCTUnwrap(SidecarReader.read(sidecar)).ltGrain).grain, grain)
        again.setGrain(nil)
        await again.save()
        XCTAssertNil(try XCTUnwrap(SidecarReader.read(sidecar)).ltGrain, "switched off: no key")
    }

    func testANewerOrUnreadableFilmGrainIsNeverWrittenOver() async throws {
        for text in [#"{"amount":40,"seed":9,"v":2}"#, "not json"] {
            try Data(withGrain(text).utf8).write(to: sidecar)
            let session = try await open(FakeHistoryEngine())
            XCTAssertTrue(session.grainLocked, text)
            XCTAssertNil(session.grain, "drawn as none")
            session.setGrain(grain)
            XCTAssertNil(session.grain, "can't be changed")
            await set(session, exposure: 0.7)
            XCTAssertEqual(SidecarReader.read(sidecar)?.ltGrain, text, "an edit leaves it as it is")
            XCTAssertTrue(session.resetToOriginal())
            await session.save()
            XCTAssertEqual(SidecarReader.read(sidecar)?.ltGrain, text, "Reset leaves it as it is")
            _ = await session.close()
        }
    }

    func testRenderArgumentsCarryFilmGrainAndANeuralFillsInputDoesNot() async throws {
        try Data(packet(lightTable: false).utf8).write(to: sidecar)
        let session = try await open(FakeHistoryEngine())
        XCTAssertNil(EmbeddedRenderEngine.grain(session.renderArguments), "a photo that never had Film Grain: the arguments it always had")
        session.setGrain(grain)
        let named = try XCTUnwrap(EmbeddedRenderEngine.grain(session.renderArguments))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(named.utf8)) as? [String: Any])
        XCTAssertEqual(object["seed"] as? Int, 123_456)
        XCTAssertNil(object["v"], "the engine is given its own keys only")
        XCTAssertEqual(EmbeddedRenderEngine.grain(EditSession.withoutGrain(session.renderArguments)), "null")
        XCTAssertEqual(EmbeddedRenderEngine.values(session.renderArguments), EmbeddedRenderEngine.values(EditSession.withoutGrain(session.renderArguments)))
        await session.save()
        session.setGrain(nil)
        XCTAssertEqual(EmbeddedRenderEngine.grain(session.renderArguments), "null", "once saved, switching it off is named")
    }

    func testASidecarWithFilmGrainAlwaysNamesIt() async throws {
        try Data(withGrain(grain.json).utf8).write(to: sidecar)
        let session = try await open(FakeHistoryEngine())
        XCTAssertEqual(session.grain, grain)
        session.setGrain(nil)
        XCTAssertEqual(EmbeddedRenderEngine.grain(session.renderArguments), "null")
    }

    func testTheFilmGrainRowWritesLtGrainAsOneUndoableGesture() async throws {
        try Data(packet(lightTable: false).utf8).write(to: sidecar)
        let session = try await open(FakeHistoryEngine())
        session.setGrain(FilmGrainControls.set(FilmGrainControls.size.id, to: 60, in: session.grain))
        XCTAssertNil(session.grain, "with Amount at 0 the other controls switch nothing on")
        session.setGrain(FilmGrainControls.set(FilmGrainControls.amount.id, to: 10, in: session.grain))
        session.setGrain(FilmGrainControls.set(FilmGrainControls.amount.id, to: 35, in: session.grain))
        session.endGesture()
        let on = try XCTUnwrap(session.grain)
        XCTAssertNotEqual(on.seed, 0, "switched on with a seed of its own")
        XCTAssertEqual(on.amount, 35)
        session.setGrain(FilmGrainControls.set(FilmGrainControls.colour.id, to: 40, in: session.grain))
        session.endGesture()
        session.setGrain(FilmGrainControls.setISO(3200, in: session.grain))
        session.endGesture()
        XCTAssertEqual(session.grain?.seed, on.seed, "the seed stays while it is changed")
        await session.save()
        let saved = try XCTUnwrap(GrainSettings.read(try XCTUnwrap(SidecarReader.read(sidecar)).ltGrain).grain)
        XCTAssertEqual([saved.amount, saved.colour, saved.size], [35, 40, 25])
        XCTAssertEqual(saved.iso, 3200)
        XCTAssertEqual(saved.seed, on.seed)
        XCTAssertNil(try XCTUnwrap(SidecarReader.read(sidecar)).lcSettings, "never in lc:settings")
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.grain?.iso, 400)
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.grain?.colour, 0)
        XCTAssertTrue(session.undo())
        XCTAssertNil(session.grain, "the Amount drag was one step")
    }

    func testPasteNeverCopiesTheSeed() async throws {
        try Data(packet(lightTable: false).utf8).write(to: sidecar)
        let session = try await open(FakeHistoryEngine())
        session.setGrain(grain)
        var clip = try await session.copySnapshot()
        clip.groups = [EditCopyGroups.grainGroup]
        XCTAssertEqual(clip.grain, grain)

        session.setGrain(GrainSettings(amount: 5, iso: 100, seed: 99))
        let pasted = try await session.paste(clip)
        XCTAssertTrue(pasted)
        XCTAssertEqual(session.grain?.amount, 40)
        XCTAssertEqual(session.grain?.iso, 800)
        XCTAssertEqual(session.grain?.seed, 99, "the photo keeps its own seed")

        session.setGrain(nil)
        let pastedAgain = try await session.paste(clip)
        XCTAssertTrue(pastedAgain)
        let fresh = try XCTUnwrap(session.grain)
        XCTAssertNotEqual(fresh.seed, grain.seed, "a photo with none gets a fresh seed, never the source's")

        clip.groups = []
        session.setGrain(nil)
        _ = try await session.paste(clip)
        XCTAssertNil(session.grain, "not ticked: left as it is")
    }

    // MARK: Where it lives

    func testAProvisionalHistoryMovesUnderTheHashOnceKnown() async throws {
        try Data(packet(lightTable: false).utf8).write(to: sidecar)
        let provisional = EditHistoryLocation.photoshoot("shoot-1", photo: LicencePhoto(path: raw.path), root: historyRoot)
        XCTAssertTrue(provisional.url.lastPathComponent.hasPrefix("path-"))
        let first = try await open(FakeHistoryEngine(), history: provisional)
        await set(first, exposure: 0.3)
        _ = await first.close()
        XCTAssertTrue(fm.fileExists(atPath: provisional.url.path))

        let again = try await open(FakeHistoryEngine(), history: location)
        XCTAssertEqual(again.history.steps.count, 2)
        XCTAssertTrue(fm.fileExists(atPath: location.url.path))
        XCTAssertFalse(fm.fileExists(atPath: provisional.url.path), "moved, never copied")
        XCTAssertEqual(location.url.lastPathComponent, "0123abcd~main.lthistory")
        XCTAssertEqual(location.url.deletingLastPathComponent().lastPathComponent, "shoot-1")
    }

    func testALoosePhotoIsKeptByItsPath() {
        let loose = EditHistoryLocation.loose(raw, root: historyRoot)
        XCTAssertEqual(loose.folder.lastPathComponent, "Loose")
        XCTAssertEqual(loose.url.lastPathComponent, EditHistoryFile.hex(Data(Library.pathKey(raw).utf8)) + "~main.lthistory")
        XCTAssertEqual(loose.key, "path:" + Library.pathKey(raw))
        XCTAssertTrue(EditHistoryLocation.root.path.contains("LightTableTestHistory-"), "never the real folder under the tests")
    }

    // MARK: HIST2c: the History panel

    func testTheOriginalRowJumpsToStepZeroWithRedoKept() async throws {
        try Data(packet(lightTable: true).utf8).write(to: sidecar)
        let session = try await open(FakeHistoryEngine())
        await set(session, exposure: 0.5)
        let content = HistoryPanelContent(session, catalogue: catalogue)
        let original = try XCTUnwrap(content.original, "a saved history has its Original fixed at the bottom")
        XCTAssertEqual(original.index, 0)
        XCTAssertEqual(original.label, "Original")
        XCTAssertEqual(content.rows.map(\.label), ["Exposure", "Before history"], "the Original is not among the scrolling rows")
        XCTAssertEqual(content.rows.first?.place, .current)

        let jumped = await HistoryJump().go(to: original.index, in: session) { XCTFail("no change made outside to ask about"); return false }
        XCTAssertTrue(jumped)
        XCTAssertEqual(session.history.currentIndex, 0)
        XCTAssertEqual(session.history.steps.count, 3, "nothing dropped")
        XCTAssertTrue(session.canRedo, "every later step stays for Redo")
        let after = HistoryPanelContent(session, catalogue: catalogue)
        XCTAssertEqual(after.original?.place, .current)
        XCTAssertEqual(after.rows.map(\.place), [.future, .future])
        XCTAssertTrue(session.redo())
        XCTAssertEqual(session.edits.value(exposure), 1.5)
    }

    func testTheStepKindsCarryTheirOwnLabels() async throws {
        try Data(packet(lightTable: true).utf8).write(to: sidecar)
        let session = try await open(FakeHistoryEngine())
        XCTAssertTrue(session.resetToOriginal())
        let content = HistoryPanelContent(session, catalogue: catalogue)
        XCTAssertEqual(content.rows.map(\.label), ["Reset to Original", "Before history"])
        XCTAssertEqual(content.original?.label, "Original")
    }

    func testGoingBackPastAChangeMadeOutsideAsksOncePerPhoto() async throws {
        try Data(packet(lightTable: false).utf8).write(to: sidecar)
        let engine = FakeHistoryEngine()
        let first = try await open(engine)
        await set(first, exposure: 0.4)
        _ = await first.close()
        _ = try SidecarWriter.update(sidecar: sidecar, expected: PathStamp.of(sidecar)) {
            SidecarWriter.setSettings(FakeHistoryEngine.text(exposure: 3.3), in: $0)
        }
        let session = try await open(engine)
        XCTAssertEqual(session.historySteps.map(\.label), ["Original", "Exposure", "Changed outside LightTable"])
        let jump = HistoryJump()
        var asked = 0

        let declined = await jump.go(to: 1, in: session) { asked += 1; return false }
        XCTAssertFalse(declined)
        XCTAssertEqual(session.history.currentIndex, 2, "declined: nothing moves")
        let went = await jump.go(to: 1, in: session) { asked += 1; return true }
        XCTAssertTrue(went)
        XCTAssertEqual(asked, 2, "a declined ask is asked again")
        XCTAssertEqual(session.edits.value(exposure), 0.4)

        XCTAssertTrue(session.redo())
        let again = await jump.go(to: 0, in: session) { asked += 1; return true }
        XCTAssertTrue(again)
        XCTAssertEqual(asked, 2, "once confirmed, not asked again for this photo")

        let fresh = HistoryJump()
        XCTAssertTrue(session.redo())
        let notPast = await fresh.go(to: 2, in: session) { asked += 1; return true }
        XCTAssertTrue(notPast)
        XCTAssertEqual(asked, 2, "going forward never asks")
        XCTAssertTrue(HistoryJump.passesOutside(session.historySteps, from: 2, to: 1))
        XCTAssertFalse(HistoryJump.passesOutside(session.historySteps, from: 1, to: 0), "the change made outside is later: not passed")
    }

    func testTheRefusalLineShowsForANewerHistoryFile() async throws {
        try Data(packet(lightTable: false).utf8).write(to: sidecar)
        try fm.createDirectory(at: location.folder, withIntermediateDirectories: true)
        try Data(#"{"version":2,"steps":[{"from":"the future"}]}"#.utf8).write(to: location.url)
        let session = try await open(FakeHistoryEngine())
        let content = HistoryPanelContent(session, catalogue: catalogue)
        XCTAssertEqual(content.refusal, "Saved history from a newer LightTable is kept as it is.")
        XCTAssertNil(content.original, "no saved history to show: H1's rows")

        try Data(packet(lightTable: false).utf8).write(to: folder.appending(path: "IMG_0002.xmp"))
        try Data("fake raw".utf8).write(to: folder.appending(path: "IMG_0002.CR3"))
        let other = EditHistoryLocation.photoshoot("shoot-1", photo: LicencePhoto(hash: "4567cdef", path: folder.appending(path: "IMG_0002.CR3").path),
                                                   root: historyRoot)
        let opened = try await EditSession.open(folder.appending(path: "IMG_0002.CR3"), catalogue: catalogue,
                                                environment: FakeHistoryEngine().environment(history: other)) { true }
        let fine = try XCTUnwrap(opened)
        XCTAssertNil(HistoryPanelContent(fine, catalogue: catalogue).refusal)
    }

    // MARK: RST1: Reset to Original on several photos

    func testResetOnSeveralPhotosGivesOneUndoableStepEach() async throws {
        let second = folder.appending(path: "IMG_0002.CR3")
        try Data("fake raw".utf8).write(to: second)
        try Data(packet(lightTable: true).utf8).write(to: sidecar)
        try Data(packet(lightTable: true).utf8).write(to: folder.appending(path: "IMG_0002.xmp"))
        let locations = [raw.path: location,
                         second.path: EditHistoryLocation.photoshoot("shoot-1", photo: LicencePhoto(hash: "4567cdef", path: second.path), root: historyRoot)]
        let engine = FakeHistoryEngine()
        var environment = engine.environment(history: nil)
        environment.history = { locations[$0.path] }
        let fixed = environment
        let list = catalogue
        let context = LoupeEditor.Context(catalogue: { list }, environment: { _ in fixed }, confirmLightroom: { true })
        let sessions = EditSessions()

        let changed = await ResetToOriginal().reset([raw, second], context: context, sessions: sessions)
        XCTAssertEqual(changed, [raw, second])
        for file in [raw, second] {
            XCTAssertNil(sessions.session(for: file), "saved and let go")
            let xmp = file.deletingPathExtension().appendingPathExtension("xmp")
            XCTAssertNil(SidecarReader.read(xmp)?.lcSettings, "LightTable's edits taken off")
            XCTAssertNotNil(SidecarReader.read(xmp)?.crsValues.first, "Lightroom's kept")
            let opened = try await sessions.open(file, catalogue: catalogue, environment: environment) { true }
            let session = try XCTUnwrap(opened)
            XCTAssertEqual(session.historySteps.map(\.label), ["Original", "Before history", "Reset to Original"], "exactly one step")
            XCTAssertTrue(session.undo())
            XCTAssertEqual(session.edits.value(exposure), 1.5, "\(file.lastPathComponent): Undo brings the edits back")
            XCTAssertEqual(session.neuralStrokes.map(\.id), ["s1"])
            XCTAssertTrue(session.superDenoise.on)
            await sessions.leave(file)
        }
    }

    // MARK: A restored Neural Denoise whose file is gone

    func testARestoredNeuralDenoiseWhoseFileIsGoneOffersTheRunAsSwitchingItOn() async throws {
        try Data(packet(lightTable: true).utf8).write(to: sidecar)
        let session = try await open(FakeHistoryEngine())
        XCTAssertTrue(session.resetToOriginal())
        XCTAssertTrue(session.undo())
        XCTAssertTrue(session.superDenoise.on, "the restored step has Neural Denoise on")
        XCTAssertFalse(fm.fileExists(atPath: SuperDenoisePaths.derived(for: raw).path))

        let restored = SuperDenoiseRow(runner: HeldRunner(), fresh: { await SuperDenoiseRow.freshStamp($0) }, size: { _ in nil })
        await restored.show(raw, on: session.superDenoise.on)
        let switchedOn = SuperDenoiseRow(runner: HeldRunner(), fresh: { await SuperDenoiseRow.freshStamp($0) }, size: { _ in nil })
        await switchedOn.show(raw, on: true)
        XCTAssertEqual(restored.state, .needsSetup, "the row offers the run")
        XCTAssertEqual(restored.state, switchedOn.state, "as switching it on today")
        restored.cancel()
        switchedOn.cancel()
        await restored.settled()
        await switchedOn.settled()
    }
}

/// Never set up, and a setup that waits until it is cancelled: nothing runs for real.
private actor HeldRunner: SuperDenoiseRunning {
    var isSetUp: Bool { false }
    func setUp(progress: @escaping SuperDenoiseRunner.Progress) async throws { try await Task.sleep(for: .seconds(60)) }
    func run(raw: URL, quality: SuperDenoiseQuality, size: (width: Int, height: Int)?,
             progress: @escaping SuperDenoiseRunner.Progress) async throws -> URL { throw CancellationError() }
    func cancel() {}
}
