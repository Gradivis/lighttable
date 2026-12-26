//
//  LensProfileMigrationTests.swift
//  LightTableTests
//
//  LENS1b, from the caller: the one-time run that switches the lens profile on for saved
//  photos whose lens the engine knows. A fake engine (exposure and `optics.lens_profile` read from the sidecar's
//  `lc:settings`; the untouched RAW has its profile on only for a file named KNOWN) and one run on the real engine with
//  the approved CR2. Every file, the history, the journal and the backups are in this run's own temporary folder.
//

import LightTableKit
import XCTest

private final class FakeLensEngine: @unchecked Sendable {
    static func text(exposure: Double = 0, lens: Bool) -> String {
        EditState.canonical(["light": ["exposure": exposure], "optics": ["lens_profile": lens], "profile": ["id": "lc.color"]])!
    }

    private func onDisk(_ original: URL) -> String {
        LightCraft.sidecar(of: original).flatMap { SidecarReader.read($0)?.lcSettings } ?? Self.text(lens: Self.known(original))
    }

    static func known(_ original: URL) -> Bool { original.lastPathComponent.contains("KNOWN") }

    private static func exposure(_ text: String) -> Double {
        ((try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? NSDictionary)?.value(forKeyPath: "light.exposure") as? Double ?? 0
    }

    private func developed(_ original: URL, _ edits: EditSession.EngineEdits, _ command: EditSession.EngineCommand?) -> String {
        var document = edits.document ?? onDisk(original)
        if let exposure = edits.overrides["light.exposure"] {
            document = EditState.merging(#"{"light":{"exposure":\#(exposure)}}"#, over: document)!
        }
        if let command, command.id == "develop.merge",
           let params = try? JSONSerialization.jsonObject(with: Data(command.params.utf8)) as? [String: Any],
           let settings = (params["settings"] as? [String: Any]).flatMap({ EditState.canonical($0) }) {
            document = EditState.merging(settings, over: document)!
        }
        return EditState.canonical(document)!
    }

    func environment(history: EditHistoryLocation?) -> EditSession.Environment {
        var environment = EditSession.Environment(settings: { [self] original, edits in developed(original, edits, nil) },
                                                  base: { [self] original in
                                                      let value = Self.exposure(onDisk(original))
                                                      return value == 0 ? [:] : ["light.exposure": value]
                                                  }, now: { Date(timeIntervalSince1970: 1_800_000_000) }, idle: .seconds(600),
                                                  document: { [self] original in onDisk(original) },
                                                  develop: { [self] original, edits, command in
                                                      let document = developed(original, edits, command)
                                                      return .init(document: document, controls: ["light.exposure": Self.exposure(document)])
                                                  })
        environment.history = { _ in history }
        environment.untouched = { original in
            .init(document: Self.text(lens: Self.known(original)), controls: ["light.exposure": 0])
        }
        return environment
    }
}

@MainActor
final class LensProfileMigrationTests: XCTestCase {
    private let fm = FileManager.default
    private var run: URL!
    private var photos: URL!
    private var historyRoot: URL!
    private var folder: LensProfileMigration.Folder!
    private let engine = FakeLensEngine()
    private let catalogue = ControlCatalogue([
        Control(id: "light.exposure", label: "Exposure", section: "light", min: -5, max: 5, defaultValue: 0, step: 0.01, decimals: 2, track: "centered"),
    ])

    override func setUpWithError() throws {
        run = fm.testTemporaryDirectory.appending(path: "LightTableLENS1b/\(UUID().uuidString)", directoryHint: .isDirectory)
        photos = run.appending(path: "photos", directoryHint: .isDirectory)
        historyRoot = run.appending(path: "History", directoryHint: .isDirectory)
        folder = LensProfileMigration.Folder(root: run.appending(path: "Migrations/LENS1b", directoryHint: .isDirectory))
        try fm.createDirectory(at: photos, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: photos.path)
    }

    // MARK: Fixtures

    /// A raw and a sidecar LightTable saved (exposure 1.5, the given lens profile), with Lightroom's `crs:` beside it.
    @discardableResult
    private func photo(_ name: String, lens: Bool?, lightTable: Bool = true) throws -> URL {
        let raw = photos.appending(path: "\(name).CR2")
        try Data("fake raw \(name)".utf8).write(to: raw)
        guard let lens else { return raw }
        let own = lightTable ? "<lc:settings>\(FakeLensEngine.text(exposure: 1.5, lens: lens))</lc:settings>" : ""
        let packet = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about=""
            xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/"
            xmlns:lc="http://ns.lightcraft.app/lc/1.0/"
            xmlns:foo="http://example.com/foo/"
            crs:Exposure2012="+0.50" crs:LensProfileEnable="0" crs:HasCrop="True" crs:CropTop="0.1">
           <crs:ToneCurvePV2012><rdf:Seq><rdf:li>0, 0</rdf:li><rdf:li>255, 255</rdf:li></rdf:Seq></crs:ToneCurvePV2012>
           <foo:thing a="1">kept</foo:thing>
           \(own)
          </rdf:Description>
         </rdf:RDF>
        </x:xmpmeta>
        """
        try Data(packet.utf8).write(to: sidecar(raw))
        return raw
    }

    private func sidecar(_ raw: URL) -> URL { raw.deletingPathExtension().appendingPathExtension("xmp") }

    private func location(_ raw: URL) -> EditHistoryLocation {
        EditHistoryLocation.photoshoot("shoot-1", photo: LicencePhoto(hash: "hash-\(raw.lastPathComponent)", path: raw.path), root: historyRoot)
    }

    private func entry(_ raw: URL) -> LensProfileMigration.Photo {
        let location = location(raw)
        return LensProfileMigration.Photo(original: raw, version: nil, history: { _ in location })
    }

    private func migrate(_ raws: [URL], complete: Bool = true, sessions: EditSessions? = nil) async -> LensProfileMigration.Outcome? {
        await LensProfileMigration.run(raws.map(entry), complete: complete, folder: folder, catalogue: catalogue, sessions: sessions ?? EditSessions()) { [engine] photo in
            var environment = engine.environment(history: nil)
            environment.history = photo.history
            return environment
        }
    }

    private func lens(_ raw: URL) throws -> Bool {
        LensProfileMigration.isOn(try XCTUnwrap(SidecarReader.read(sidecar(raw))?.lcSettings))
    }

    private func open(_ raw: URL) async throws -> EditSession {
        let opened = try await EditSession.open(raw, catalogue: catalogue, environment: engine.environment(history: location(raw))) { true }
        return try XCTUnwrap(opened)
    }

    /// Everything in the sidecar but LightTable's own part (`lc:settings` and the edit-owner marker).
    private func notLightTables(_ raw: URL) throws -> String {
        let text = try String(contentsOf: sidecar(raw), encoding: .utf8)
        return text.replacingOccurrences(of: #"<lc:settings>[^<]*</lc:settings>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"<lt:[a-zA-Z]+>[^<]*</lt:[a-zA-Z]+>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s+(xmlns:)?lt(:[a-zA-Z]+)?="[^"]*""#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
    }

    // MARK: What is switched

    func testAKnownLensSavedOffIsSwitchedOnAsOneHistoryStepThatUndoes() async throws {
        let raw = try photo("KNOWN_0001", lens: false)
        let crsBefore = try XCTUnwrap(SidecarReader.read(sidecar(raw))).crsDigest
        let otherBefore = try notLightTables(raw)

        let migrated = await migrate([raw])
        let outcome = try XCTUnwrap(migrated)
        XCTAssertEqual(outcome.changed, 1)
        XCTAssertTrue(outcome.finished)
        XCTAssertTrue(try lens(raw), "the profile is on in lc:settings")
        let settings = try XCTUnwrap(SidecarReader.read(sidecar(raw))?.lcSettings)
        XCTAssertEqual(settings, FakeLensEngine.text(exposure: 1.5, lens: true), "nothing else in the edit changed")
        XCTAssertEqual(try XCTUnwrap(SidecarReader.read(sidecar(raw))).crsDigest, crsBefore, "Lightroom's crs: values are never touched")
        XCTAssertEqual(try notLightTables(raw), otherBefore, "every byte LightTable does not own is kept")

        guard case let .history(file) = EditHistoryFile.read(at: location(raw).url) else { return XCTFail("no history written") }
        XCTAssertEqual(file.steps.map(\.label), ["Original", "Before history", HistoryWords.lensCorrectionOn])
        XCTAssertEqual(file.current, 2)

        let session = try await open(raw)
        XCTAssertFalse(session.hasUnsavedEdits)
        XCTAssertEqual(session.historySteps.last?.label, "Lens correction on", "one labelled step in History")
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.lensProfileOn, false)
        await session.save()
        XCTAssertFalse(try lens(raw), "undo puts the profile back off")
        XCTAssertEqual(try XCTUnwrap(SidecarReader.read(sidecar(raw))?.lcSettings), FakeLensEngine.text(exposure: 1.5, lens: false))
    }

    func testAPhotoWithAHistoryGetsOneStepOnTopOfIt() async throws {
        let raw = try photo("KNOWN_0002", lens: false)
        let session = try await open(raw)
        session.edit { $0.set(catalogue["light.exposure"]!, to: 0.8) }
        await session.save()
        _ = await session.close()

        let outcome = await migrate([raw])
        XCTAssertEqual(outcome?.changed, 1)
        guard case let .history(file) = EditHistoryFile.read(at: location(raw).url) else { return XCTFail("no history") }
        XCTAssertEqual(file.steps.map(\.label), ["Original", "Before history", "Exposure", "Lens correction on"])
        XCTAssertEqual(try XCTUnwrap(SidecarReader.read(sidecar(raw))?.lcSettings), FakeLensEngine.text(exposure: 0.8, lens: true))
    }

    func testAPhotoWhoseLensHasNoProfileIsLeftByteForByte() async throws {
        let raw = try photo("IMG_0003", lens: false)
        let before = try Data(contentsOf: sidecar(raw))
        let outcome = await migrate([raw])
        XCTAssertEqual(outcome?.noProfile, 1)
        XCTAssertEqual(outcome?.changed, 0)
        XCTAssertEqual(try Data(contentsOf: sidecar(raw)), before)
        XCTAssertFalse(fm.fileExists(atPath: location(raw).url.path), "no history written")
    }

    func testAPhotoAlreadyOnIsLeftByteForByte() async throws {
        let raw = try photo("KNOWN_0004", lens: true)
        let before = try Data(contentsOf: sidecar(raw))
        let outcome = await migrate([raw])
        XCTAssertEqual(outcome?.alreadyOn, 1)
        XCTAssertEqual(try Data(contentsOf: sidecar(raw)), before)
    }

    func testPhotosLightTableNeverSavedAreLeftAlone() async throws {
        let none = try photo("KNOWN_0005", lens: nil)
        let lightroom = try photo("KNOWN_0006", lens: false, lightTable: false)
        let before = try Data(contentsOf: sidecar(lightroom))
        let outcome = await migrate([none, lightroom])
        XCTAssertEqual(outcome?.notLightTable, 2)
        XCTAssertFalse(fm.fileExists(atPath: sidecar(none).path), "no sidecar is made")
        XCTAssertEqual(try Data(contentsOf: sidecar(lightroom)), before)
    }

    // MARK: Once, resumable, backed up

    func testItRunsOnceAndNeverAgainAfterItFinishes() async throws {
        let raw = try photo("KNOWN_0007", lens: false)
        let first = await migrate([raw])
        XCTAssertEqual(first?.changed, 1)
        XCTAssertTrue(folder.isDone, "the marker is written")

        // He switches it off himself afterwards: a later launch leaves that alone.
        let session = try await open(raw)
        _ = try await session.setLensProfile(false)
        await session.save()
        _ = await session.close()
        let before = try Data(contentsOf: sidecar(raw))
        let again = await migrate([raw, try photo("KNOWN_0008", lens: false)])
        XCTAssertNil(again, "a finished run never runs again")
        XCTAssertEqual(try Data(contentsOf: sidecar(raw)), before)
    }

    func testAnInterruptedRunResumesWithoutSwitchingTwice() async throws {
        let a = try photo("KNOWN_0009", lens: false)
        let b = try photo("KNOWN_0010", lens: false)
        // A drive was offline: the run is not finished for good.
        let first = await migrate([a], complete: false)
        XCTAssertEqual(first?.changed, 1)
        XCTAssertFalse(first?.finished ?? true)
        XCTAssertFalse(folder.isDone)

        // Turned off by hand since: the journal says it is done, so the next launch does not turn it on again.
        let session = try await open(a)
        _ = try await session.setLensProfile(false)
        await session.save()
        _ = await session.close()
        let aBefore = try Data(contentsOf: sidecar(a))
        let stepsBefore = try XCTUnwrap(historyLabels(a))

        let second = await migrate([a, b])
        XCTAssertEqual(second?.changed, 1, "only the photo not yet done")
        XCTAssertTrue(second?.finished ?? false)
        XCTAssertEqual(try Data(contentsOf: sidecar(a)), aBefore)
        XCTAssertEqual(try historyLabels(a), stepsBefore)
        XCTAssertTrue(try lens(b))
    }

    func testAPhotoCutOffAfterItsWriteIsCountedOnceAndNotSwitchedAgain() async throws {
        let raw = try photo("KNOWN_0011", lens: false)
        _ = await migrate([raw], complete: false)
        // As if the app stopped between the write and the journal's "changed": the journal still says started.
        var journal = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: folder.journal)) as? [String: Any])
        var entries = try XCTUnwrap(journal["photos"] as? [String: [String: Any]])
        let id = try XCTUnwrap(entries.keys.first)
        entries[id]?["state"] = "started"
        journal["photos"] = entries
        try JSONSerialization.data(withJSONObject: journal).write(to: folder.journal)
        let before = try Data(contentsOf: sidecar(raw))
        let labels = try historyLabels(raw)

        let again = await migrate([raw])
        XCTAssertEqual(again?.changed, 1)
        XCTAssertEqual(try Data(contentsOf: sidecar(raw)), before, "found on, so nothing is written")
        XCTAssertEqual(try historyLabels(raw), labels, "no second step")
    }

    func testTheBackupIsMadeBeforeTheChange() async throws {
        let raw = try photo("KNOWN_0012", lens: false)
        let session = try await open(raw)
        session.edit { $0.set(catalogue["light.exposure"]!, to: 0.6) }
        await session.save()
        _ = await session.close()
        let sidecarBefore = try Data(contentsOf: sidecar(raw))
        let historyBefore = try Data(contentsOf: location(raw).url)

        _ = await migrate([raw])
        let journal = LensProfileMigration.Journal.read(folder.journal)
        let backups = try XCTUnwrap(journal.photos.values.first?["backups"] as? [[String: String]])
        XCTAssertEqual(backups.map { $0["from"] }, [sidecar(raw).path, location(raw).url.path])
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: try XCTUnwrap(backups[0]["copy"]))), sidecarBefore, "the sidecar as it was")
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: try XCTUnwrap(backups[1]["copy"]))), historyBefore, "the history as it was")
        XCTAssertNotEqual(try Data(contentsOf: sidecar(raw)), sidecarBefore)
    }

    // MARK: Failures and the editor

    func testAFailedWriteLeavesThePhotoExactlyAsItWasAndTheRunGoesOn() async throws {
        let locked = try photo("KNOWN_0013", lens: false)
        let before = try Data(contentsOf: sidecar(locked))
        let sessions = EditSessions()
        // The folder can't be written: SidecarWriter's temporary file can't be made, so the save is refused.
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: photos.path)
        let outcome = await migrate([locked], sessions: sessions)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: photos.path)
        XCTAssertEqual(outcome?.failed, 1)
        XCTAssertEqual(try Data(contentsOf: sidecar(locked)), before, "the sidecar is intact")
        XCTAssertNil(sessions.session(for: locked), "nothing is left unsaved in memory")
        XCTAssertFalse(try lens(locked))

        let next = try photo("KNOWN_0014", lens: false)
        let later = await LensProfileMigration.run([entry(locked), entry(next)], complete: true,
                                                   folder: LensProfileMigration.Folder(root: run.appending(path: "Other")),
                                                   catalogue: catalogue, sessions: EditSessions()) { [engine] photo in
            var environment = engine.environment(history: nil)
            environment.history = photo.history
            return environment
        }
        XCTAssertEqual(later?.changed, 2, "with the folder writable again both are switched")
    }

    func testAPhotoOpenInTheEditorIsLeftForTheNextLaunch() async throws {
        let raw = try photo("KNOWN_0015", lens: false)
        let sessions = EditSessions()
        let environment = engine.environment(history: location(raw))
        let opened = try await sessions.open(raw, catalogue: catalogue, environment: environment) { true }
        XCTAssertNotNil(opened)
        let before = try Data(contentsOf: sidecar(raw))

        let first = await migrate([raw], sessions: sessions)
        XCTAssertEqual(first?.busy, 1)
        XCTAssertFalse(folder.isDone, "not finished while a photo waits")
        XCTAssertEqual(try Data(contentsOf: sidecar(raw)), before)

        await sessions.leave(raw)
        let second = await migrate([raw], sessions: sessions)
        XCTAssertEqual(second?.changed, 1)
        XCTAssertTrue(folder.isDone)
    }

    func testTheEditorOpeningAPhotoMidRunMakesTheMigrationSkipIt() async throws {
        let a = try photo("KNOWN_0016", lens: false)
        let b = try photo("KNOWN_0017", lens: false)
        let before = try Data(contentsOf: sidecar(b))
        let sessions = EditSessions()
        let editor = EditorOpen()
        let catalogue = catalogue
        let environmentB = engine.environment(history: location(b))
        let outcome = await LensProfileMigration.run([entry(a), entry(b)], complete: true, folder: folder, catalogue: catalogue,
                                                     sessions: sessions) { [engine] photo in
            var environment = engine.environment(history: nil)
            environment.history = photo.history
            guard photo.original == a else { return environment }
            // While the migration works on A, he opens B in the editor.
            let untouched = environment.untouched
            environment.untouched = { original in
                await MainActor.run {
                    editor.task = Task { try? await sessions.open(b, catalogue: catalogue, environment: environmentB) { true } }
                }
                return try await untouched(original)
            }
            return environment
        }
        let opened = await editor.task?.value
        let session = try XCTUnwrap(opened.flatMap { $0 })
        XCTAssertEqual(outcome?.changed, 1, "A")
        XCTAssertEqual(outcome?.busy, 1, "B is his: skipped")
        XCTAssertFalse(folder.isDone, "B is done at a later launch")
        XCTAssertEqual(try Data(contentsOf: sidecar(b)), before, "B untouched on disk")
        XCTAssertEqual(session.lensProfileOn, false)
        XCTAssertFalse(session.hasUnsavedEdits, "no step landed in his session")
        XCTAssertFalse(session.historySteps.contains { $0.label == HistoryWords.lensCorrectionOn })
    }

    func testTheEditorOpeningAPhotoTheMigrationHoldsWaitsAndOpensWhatWasWritten() async throws {
        let raw = try photo("KNOWN_0018", lens: false)
        let sessions = EditSessions()
        let editor = EditorOpen()
        let catalogue = catalogue
        let editorEnvironment = engine.environment(history: location(raw))
        let outcome = await LensProfileMigration.run([entry(raw)], complete: true, folder: folder, catalogue: catalogue,
                                                     sessions: sessions) { [engine] photo in
            var environment = engine.environment(history: nil)
            environment.history = photo.history
            let develop = environment.develop
            // He opens the photo in the editor just as the migration's step is being made.
            environment.develop = { original, edits, command in
                if command?.id == "develop.merge" {
                    await MainActor.run {
                        XCTAssertTrue(sessions.isClaimed(raw))
                        editor.task = Task { try? await sessions.open(raw, catalogue: catalogue, environment: editorEnvironment) { true } }
                    }
                }
                return try await develop(original, edits, command)
            }
            return environment
        }
        XCTAssertEqual(outcome?.changed, 1)
        let opened = await editor.task?.value
        let session = try XCTUnwrap(opened.flatMap { $0 })
        XCTAssertFalse(sessions.isClaimed(raw))
        XCTAssertEqual(session.lensProfileOn, true, "opened after the write, from the sidecar")
        XCTAssertFalse(session.hasUnsavedEdits, "the step is saved, not an unsaved change in his session")
        XCTAssertEqual(session.historySteps.last?.label, HistoryWords.lensCorrectionOn)
        XCTAssertTrue(try lens(raw))
    }

    // MARK: Versions 2+

    func testASecondVersionIsSwitchedThroughItsRevisionAndUndoesApartFromVersionOne() async throws {
        let raw = try photo("KNOWN_0019", lens: false)
        let store = VersionStore(url: run.appending(path: VersionFile.fileName))
        let licence = LicencePhoto(hash: "hash-\(raw.lastPathComponent)", path: raw.path)
        let second = try store.duplicate(licence, of: VersionFile.mainID,
                                         mainEdit: VersionEdit(document: FakeLensEngine.text(exposure: 0.3, lens: false), neuralStrokes: "[]",
                                                               superDenoise: #"{"on":false}"#))
        let target = VersionTarget(store: store, photo: licence, id: second.id)
        var versionLocation = location(raw)
        versionLocation.versionID = second.id
        let history = location(raw)
        let entries = [entry(raw), LensProfileMigration.Photo(original: raw, version: target, history: { _ in history })]

        let outcome = await LensProfileMigration.run(entries, complete: true, folder: folder, catalogue: catalogue,
                                                     sessions: EditSessions()) { [engine] photo in
            var environment = engine.environment(history: nil)
            environment.history = photo.history
            return environment
        }
        XCTAssertEqual(outcome?.changed, 2, "version 1 and version 2, each on its own")
        let stored = try store.version(licence, second.id)
        XCTAssertEqual(stored.revision, second.revision + 1, "written through the revision check")
        XCTAssertEqual(stored.edit.document, FakeLensEngine.text(exposure: 0.3, lens: true))
        XCTAssertEqual(try XCTUnwrap(SidecarReader.read(sidecar(raw))?.lcSettings), FakeLensEngine.text(exposure: 1.5, lens: true))
        guard case let .history(file) = EditHistoryFile.read(at: versionLocation.url) else { return XCTFail("no version history") }
        XCTAssertEqual(file.steps.filter { $0.label == HistoryWords.lensCorrectionOn }.count, 1, "one step")
        XCTAssertEqual(file.steps.last?.label, HistoryWords.lensCorrectionOn)

        let opened = try await EditSession.open(raw, catalogue: catalogue, environment: engine.environment(history: history), version: target) { true }
        let session = try XCTUnwrap(opened)
        XCTAssertTrue(session.undo())
        await session.save()
        XCTAssertEqual(try store.version(licence, second.id).edit.document, FakeLensEngine.text(exposure: 0.3, lens: false), "undo restores off")
        XCTAssertTrue(try lens(raw), "version 1 keeps its own switch")
    }

    func testTheSummaryIsOneLine() {
        var outcome = LensProfileMigration.Outcome()
        outcome.changed = 3
        outcome.noProfile = 2
        outcome.failed = 1
        outcome.finished = true
        XCTAssertEqual(outcome.summary, "LENS1b: changed 3, skipped no profile 2, already on 0, not LightTable's 0, failed 1, left open in the editor 0, finished")
    }

    // MARK: The real engine

    func testTheRealEngineSwitchesTheCanonFiftyOn() async throws {
        let sample = try RealSample.cr2()
        let raw = photos.appending(path: sample.lastPathComponent)
        try fm.copyItem(at: sample, to: raw)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: raw.path)
        let real = try EmbeddedRenderEngine(configFolder: run.appending(path: "config", directoryHint: .isDirectory))
        let photo = try await real.open(raw)
        // An edit besides the profile, so the saved state is not the Original (whose save takes lc:settings off).
        try await real.setSettings(#"{"optics": {"lens_profile": false}, "light": {"exposure": 0.5}}"#, of: photo)
        let off = try await real.settings(of: photo)
        await real.closePhoto(photo)
        XCTAssertFalse(LensProfileMigration.isOn(off))
        _ = try SidecarWriter.create(sidecar: sidecar(raw)) { SidecarWriter.setSettings(off, in: $0) }

        let catalogue = try await real.catalogue()
        let history = location(raw)
        let outcome = await LensProfileMigration.run([LensProfileMigration.Photo(original: raw, version: nil, history: { _ in history })],
                                                     complete: true, folder: folder, catalogue: catalogue,
                                                     sessions: EditSessions()) { photo in
            var environment = EditSession.Environment.embedded(real, catalogue: catalogue)
            environment.history = photo.history
            return environment
        }
        XCTAssertEqual(outcome?.changed, 1)
        XCTAssertTrue(try lens(raw), "the EF50mm f/1.8 STM is in the database: switched on")
        guard case let .history(file) = EditHistoryFile.read(at: history.url) else { return XCTFail("no history") }
        XCTAssertEqual(file.steps.last?.label, "Lens correction on")
    }

    private func historyLabels(_ raw: URL) throws -> [String] {
        guard case let .history(file) = EditHistoryFile.read(at: location(raw).url) else { throw CocoaError(.fileReadNoSuchFile) }
        return file.steps.map(\.label)
    }
}

/// The editor's open, started from inside an engine call of the migration.
@MainActor
private final class EditorOpen {
    var task: Task<EditSession?, Never>?
}
