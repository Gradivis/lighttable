//
//  AlphaSeventyNineTests.swift
//  LightTableTests
//
//  S3a step 3: EditSession, the editor's one path to a sidecar (through SidecarWriter), and EditCLIBridge's reading of
//  lightcraft-cli's answers. The CLI is a fake; the sidecars are real files in a unique temporary folder each. Nothing
//  is deleted (a moved original is moved back).
//

import Foundation
import LightTableKit
import XCTest

/// Stands in for EditCLIBridge: the settings JSON it "builds" names the overrides, so a test can see what was saved.
final class FakeEditBridge: @unchecked Sendable {
    private let lock = NSLock()
    private var _settingsCalls: [[String: Double]] = []
    private var _base: [String: Double] = [:]
    private var _failure: String?
    private var released = true

    var settingsCalls: [[String: Double]] { lock.withLock { _settingsCalls } }
    var base: [String: Double] { get { lock.withLock { _base } } set { lock.withLock { _base = newValue } } }
    var failure: String? { get { lock.withLock { _failure } } set { lock.withLock { _failure = newValue } } }
    /// Holds the next settings call until `release()`, so a test can edit while a save is under way.
    func hold() { lock.withLock { released = false } }
    func release() { lock.withLock { released = true } }

    static func json(_ overrides: [String: Double]) -> String {
        let list = overrides.keys.sorted().map { "\"\($0)=\(overrides[$0] ?? 0)\"" }.joined(separator: ",")
        return "{\"version\":1,\"process\":8,\"edited\":[\(list)]}"
    }

    var environment: EditSession.Environment {
        EditSession.Environment(settings: { [self] _, edits in
            let overrides = edits.overrides
            lock.withLock { _settingsCalls.append(overrides) }
            while !lock.withLock({ released }) { try? await Task.sleep(for: .milliseconds(5)) }
            if let failure = lock.withLock({ _failure }) { throw RenderEngineError.other(failure) }
            return Self.json(overrides)
        }, base: { [self] _ in lock.withLock { _base } }, now: { Date(timeIntervalSince1970: 1_800_000_000) }, idle: .milliseconds(60))
    }
}

@MainActor
final class EditSessionTests: XCTestCase {
    private var folder: URL!
    private let fm = FileManager.default
    private let catalogue = ControlCatalogue([
        Control(id: "light.exposure", label: "Exposure", section: "light", min: -5, max: 5, defaultValue: 0, step: 0.01, decimals: 2, track: "centered"),
        Control(id: "light.contrast", label: "Contrast", section: "light", min: -100, max: 100, defaultValue: 0, step: 1, decimals: 0, track: "centered"),
        Control(id: "color.vibrance", label: "Vibrance", section: "color", min: -100, max: 100, defaultValue: 0, step: 1, decimals: 0, track: "centered"),
    ])
    private var exposure: Control { catalogue["light.exposure"]! }
    private var contrast: Control { catalogue["light.contrast"]! }

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTableAlpha79Tests/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func original(sidecar: String? = LightCraftSidecarFixture.edited) throws -> URL {
        let raw = folder.appending(path: "IMG_0001.CR3")
        try Data("fake raw".utf8).write(to: raw)
        if let sidecar { try Data(sidecar.utf8).write(to: raw.deletingPathExtension().appendingPathExtension("xmp")) }
        return raw
    }

    private func sidecarURL() -> URL { folder.appending(path: "IMG_0001.xmp") }
    private func settingsInSidecar() -> String? { SidecarReader.read(sidecarURL())?.lcSettings }
    private func names() -> [String] { ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }

    private func open(_ bridge: FakeEditBridge, sidecar: String? = LightCraftSidecarFixture.edited, lightroomOK: Bool = true) async throws -> EditSession {
        let raw = try original(sidecar: sidecar)
        let session = try await EditSession.open(raw, catalogue: catalogue, environment: bridge.environment) { lightroomOK }
        return try XCTUnwrap(session)
    }

    private func waitUntil(_ session: EditSession, _ saving: EditSession.Saving) async {
        for _ in 0..<200 where session.saving != saving { try? await Task.sleep(for: .milliseconds(10)) }
    }

    // MARK: Opening

    func testAnUnreachableOriginalIsRefusedWithoutTouchingAnything() async throws {
        let bridge = FakeEditBridge()
        let missing = folder.appending(path: "IMG_9999.CR3")
        do {
            _ = try await EditSession.open(missing, catalogue: catalogue, environment: bridge.environment) { true }
            XCTFail("unreachable")
        } catch let error as RenderEngineError {
            XCTAssertEqual(error, .originalUnreachable(missing.path))
        }
        XCTAssertEqual(names(), [])
    }

    func testALightroomSidecarAsksFirstAndDecliningOpensNothing() async throws {
        let bridge = FakeEditBridge()
        let lightroom = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        <rdf:Description rdf:about="" xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/">
        <crs:ProcessVersion>15.4</crs:ProcessVersion><crs:Exposure2012>+0.50</crs:Exposure2012></rdf:Description></rdf:RDF></x:xmpmeta>
        """
        let raw = try original(sidecar: lightroom)
        var asked = 0
        let declined = try await EditSession.open(raw, catalogue: catalogue, environment: bridge.environment) { asked += 1; return false }
        XCTAssertNil(declined)
        XCTAssertEqual(asked, 1)
        let accepted = try await EditSession.open(raw, catalogue: catalogue, environment: bridge.environment) { true }
        XCTAssertNotNil(accepted)
    }

    func testAnLightCraftSidecarDoesNotAskAndTakesItsBaseFromTheCLI() async throws {
        let bridge = FakeEditBridge()
        bridge.base = ["light.exposure": -0.3]
        let raw = try original()
        var asked = false
        let opened = try await EditSession.open(raw, catalogue: catalogue, environment: bridge.environment) { asked = true; return true }
        let session = try XCTUnwrap(opened)
        XCTAssertFalse(asked)
        XCTAssertEqual(session.edits.value(exposure), -0.3)
        XCTAssertFalse(session.hasUnsavedEdits)
        XCTAssertEqual(session.saving, .saved)
    }

    // MARK: Autosave

    func testAnEditIsSavedThroughTheWriterAfterTheIdleTimeAndLeavesTheOwnerMarker() async throws {
        let bridge = FakeEditBridge()
        let session = try await open(bridge)
        session.edit(gesture: "light.exposure") { $0.set(exposure, to: 0.8) }
        XCTAssertEqual(session.saving, .pending)
        XCTAssertTrue(session.hasUnsavedEdits)
        XCTAssertNotEqual(settingsInSidecar(), FakeEditBridge.json(["light.exposure": 0.8]), "not before the idle time")
        await waitUntil(session, .saved)
        XCTAssertEqual(session.saving, .saved)
        XCTAssertFalse(session.hasUnsavedEdits)
        XCTAssertEqual(settingsInSidecar(), FakeEditBridge.json(["light.exposure": 0.8]))
        XCTAssertEqual(SidecarReader.read(sidecarURL())?.lt["editor"], "lightcraft")
        XCTAssertEqual(names(), ["IMG_0001.CR3", "IMG_0001.xmp", "IMG_0001.xmp.bak"], "the original, its sidecar and the once-only .bak: nothing hidden left")
    }

    func testManyChangesInOneBurstAreOneWrite() async throws {
        let bridge = FakeEditBridge()
        let session = try await open(bridge)
        for value in [0.1, 0.2, 0.3, 0.4] { session.edit(gesture: "light.exposure") { $0.set(exposure, to: value) } }
        await waitUntil(session, .saved)
        XCTAssertEqual(bridge.settingsCalls.count, 1)
        XCTAssertEqual(bridge.settingsCalls.first, ["light.exposure": 0.4])
    }

    func testFlushSavesAtOnceForSteppingClosingAndQuitting() async throws {
        let bridge = FakeEditBridge()
        let session = try await open(bridge)
        session.edit { $0.set(contrast, to: 20) }
        let stepAllowed = await session.flush()
        XCTAssertTrue(stepAllowed)
        XCTAssertEqual(session.saving, .saved)
        XCTAssertEqual(settingsInSidecar(), FakeEditBridge.json(["light.contrast": 20]))
    }

    func testUndoBackToWhatIsOnDiskLeavesNothingToWrite() async throws {
        let bridge = FakeEditBridge()
        let session = try await open(bridge)
        session.edit { $0.set(contrast, to: 20) }
        await session.flush()
        let writes = bridge.settingsCalls.count
        session.edit { $0.set(contrast, to: 30) }
        XCTAssertTrue(session.undo())
        XCTAssertFalse(session.hasUnsavedEdits)
        XCTAssertEqual(session.saving, .saved)
        await session.flush()
        XCTAssertEqual(bridge.settingsCalls.count, writes, "nothing written for an undone change")
    }

    func testAnEditMadeWhileTheWriteIsUnderWayIsSavedByTheNextRound() async throws {
        let bridge = FakeEditBridge()
        let session = try await open(bridge)
        bridge.hold()
        session.edit { $0.set(contrast, to: 20) }
        let saving = Task { await session.save() }
        for _ in 0..<100 where session.saving != .saving { try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(session.saving, .saving)
        session.edit { $0.set(contrast, to: 40) }
        bridge.release()
        await saving.value
        XCTAssertTrue(session.hasUnsavedEdits, "the second value is not on disk yet")
        await waitUntil(session, .saved)
        XCTAssertEqual(settingsInSidecar(), FakeEditBridge.json(["light.contrast": 40]))
    }

    func testFlushWaitsForASaveUnderWayInsteadOfReportingDone() async throws {
        let bridge = FakeEditBridge()
        let session = try await open(bridge)
        bridge.hold()
        session.edit { $0.set(contrast, to: 20) }
        let first = Task { await session.save() }
        for _ in 0..<100 where session.saving != .saving { try? await Task.sleep(for: .milliseconds(5)) }
        var flushed = false
        let flushing = Task { _ = await session.flush(); flushed = true }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(flushed, "flush must not return while the write is still under way")
        bridge.release()
        await first.value
        await flushing.value
        XCTAssertTrue(flushed)
        XCTAssertFalse(session.hasUnsavedEdits)
        XCTAssertEqual(settingsInSidecar(), FakeEditBridge.json(["light.contrast": 20]))
    }

    func testClosingStopsTheTimerForGood() async throws {
        let bridge = FakeEditBridge()
        let session = try await open(bridge)
        session.edit { $0.set(contrast, to: 20) }
        _ = await session.close()
        let writes = bridge.settingsCalls.count
        session.edit { $0.set(contrast, to: 30) }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(bridge.settingsCalls.count, writes, "no timer after close")
    }

    // MARK: Refusals

    func testKeepMineWritesEvenWhenMyEditsEqualWhatWasLastWritten() async throws {
        let bridge = FakeEditBridge()
        let session = try await open(bridge)
        session.edit { $0.set(exposure, to: 1) }
        await session.flush()
        session.edit { $0.set(exposure, to: 2) }
        try Data((LightCraftSidecarFixture.edited + "\n<!-- theirs: exposure 7 -->").utf8).write(to: sidecarURL())
        await session.flush()
        XCTAssertTrue(session.stepHeld)
        session.undo()
        XCTAssertEqual(session.edits.value(exposure), 1)
        let writes = bridge.settingsCalls.count
        await session.keepMine()
        XCTAssertEqual(session.saving, .saved)
        XCTAssertEqual(bridge.settingsCalls.count, writes + 1, "written, not skipped as unchanged")
        XCTAssertEqual(settingsInSidecar(), FakeEditBridge.json(["light.exposure": 1]))
    }

    func testAnotherAppChangingTheSidecarIsNeverOverwrittenAndTheStepIsHeld() async throws {
        let bridge = FakeEditBridge()
        let session = try await open(bridge)
        let theirs = LightCraftSidecarFixture.edited + "\n<!-- LightCraft saved meanwhile -->"
        try Data(theirs.utf8).write(to: sidecarURL())
        session.edit { $0.set(exposure, to: 1) }
        let stepAllowed = await session.flush()
        XCTAssertFalse(stepAllowed)
        XCTAssertEqual(session.saving, .conflict(.changedElsewhere))
        XCTAssertTrue(session.stepHeld)
        XCTAssertTrue(session.hasUnsavedEdits, "kept in memory")
        XCTAssertEqual(try String(contentsOf: sidecarURL(), encoding: .utf8), theirs, "left as the other app wrote it")
        XCTAssertEqual(session.edits.value(exposure), 1)
    }

    func testKeepMineReadsAgainAndWritesOverTheNewerSidecar() async throws {
        let bridge = FakeEditBridge()
        let session = try await open(bridge)
        try Data((LightCraftSidecarFixture.edited + "\n<!-- theirs -->").utf8).write(to: sidecarURL())
        bridge.base = ["light.contrast": 50]
        session.edit { $0.set(exposure, to: 1) }
        await session.flush()
        XCTAssertTrue(session.stepHeld)
        await session.keepMine()
        XCTAssertEqual(session.saving, .saved)
        XCTAssertFalse(session.stepHeld)
        XCTAssertEqual(settingsInSidecar(), FakeEditBridge.json(["light.exposure": 1]))
        XCTAssertEqual(session.edits.value(contrast), 50, "their values are the base now")
    }

    func testLoadTheirsDropsMyEditsAndLeavesTheirSidecar() async throws {
        let bridge = FakeEditBridge()
        let session = try await open(bridge)
        let theirs = LightCraftSidecarFixture.edited + "\n<!-- theirs -->"
        try Data(theirs.utf8).write(to: sidecarURL())
        bridge.base = ["light.exposure": 0.25]
        session.edit { $0.set(exposure, to: 1) }
        await session.flush()
        await session.loadTheirs()
        XCTAssertEqual(session.saving, .saved)
        XCTAssertFalse(session.hasUnsavedEdits)
        XCTAssertEqual(session.edits.value(exposure), 0.25)
        XCTAssertEqual(try String(contentsOf: sidecarURL(), encoding: .utf8), theirs)
        XCTAssertTrue(session.edits.isEmpty)
    }

    func testAnUnreadableSidecarIsNeverWrittenAndKeepMineCannotForceIt() async throws {
        let bridge = FakeEditBridge()
        let session = try await open(bridge, sidecar: "this is not XMP")
        session.edit { $0.set(exposure, to: 1) }
        await session.flush()
        XCTAssertEqual(session.saving, .conflict(.unreadable))
        await session.keepMine()
        XCTAssertEqual(session.saving, .conflict(.unreadable))
        XCTAssertEqual(try String(contentsOf: sidecarURL(), encoding: .utf8), "this is not XMP")
        XCTAssertEqual(names(), ["IMG_0001.CR3", "IMG_0001.xmp"])
    }

    func testASidecarThatAppearedAfterOpeningIsNotOursToWriteOver() async throws {
        let bridge = FakeEditBridge()
        let session = try await open(bridge, sidecar: nil)
        try Data(LightCraftSidecarFixture.edited.utf8).write(to: sidecarURL())
        session.edit { $0.set(exposure, to: 1) }
        await session.flush()
        XCTAssertEqual(session.saving, .conflict(.changedElsewhere))
        XCTAssertEqual(try String(contentsOf: sidecarURL(), encoding: .utf8), LightCraftSidecarFixture.edited)
    }

    // MARK: Nowhere to save

    /// First sidecar (2026-11-20): no sidecar now means one is made at the first save (FirstSidecarTests has the rest).
    func testNoSidecarMakesOneAtTheFirstSave() async throws {
        let bridge = FakeEditBridge()
        let session = try await open(bridge, sidecar: nil)
        session.edit { $0.set(exposure, to: 1) }
        let stepAllowed = await session.flush()
        XCTAssertTrue(stepAllowed)
        XCTAssertEqual(session.saving, .saved)
        XCTAssertFalse(session.hasUnsavedEdits)
        XCTAssertEqual(names(), ["IMG_0001.CR3", "IMG_0001.xmp"], "no .bak, no hidden file")
        XCTAssertEqual(settingsInSidecar(), FakeEditBridge.json(["light.exposure": 1]))
    }

    func testAVolumeLostWhileEditingKeepsMemoryOnlyAndSavesWhenItIsBack() async throws {
        let bridge = FakeEditBridge()
        let session = try await open(bridge)
        let raw = session.original
        let away = folder.appending(path: "gone.CR3")
        try fm.moveItem(at: raw, to: away)
        session.edit { $0.set(exposure, to: 1) }
        await session.flush()
        XCTAssertEqual(session.saving, .notSaved(.originalUnreachable))
        XCTAssertTrue(session.hasUnsavedEdits)
        XCTAssertNotEqual(settingsInSidecar(), FakeEditBridge.json(["light.exposure": 1]))
        try fm.moveItem(at: away, to: raw)
        await session.flush()
        XCTAssertEqual(session.saving, .saved)
        XCTAssertEqual(settingsInSidecar(), FakeEditBridge.json(["light.exposure": 1]))
    }

    func testAnEngineFailureKeepsTheEditsAndWritesNothing() async throws {
        let bridge = FakeEditBridge()
        let session = try await open(bridge)
        bridge.failure = "lightcraft-cli: could not read the photo"
        session.edit { $0.set(exposure, to: 1) }
        await session.flush()
        XCTAssertEqual(session.saving, .notSaved(.engineFailed("lightcraft-cli: could not read the photo")))
        XCTAssertTrue(session.hasUnsavedEdits)
        XCTAssertEqual(names(), ["IMG_0001.CR3", "IMG_0001.xmp"], "no .bak: the sidecar was never touched")
        bridge.failure = nil
        await session.flush()
        XCTAssertEqual(session.saving, .saved)
    }

    func testRevisionCountsEveryChangeForThePictureToFollow() async throws {
        let session = try await open(FakeEditBridge())
        let start = session.revision
        session.edit { $0.set(exposure, to: 1) }
        session.undo()
        XCTAssertEqual(session.revision, start + 2)
        XCTAssertEqual(session.renderArguments, [])
        session.redo()
        XCTAssertEqual(session.renderArguments, ["--set", "light.exposure=1.00"])
    }
}

final class EditCLIBridgeTests: XCTestCase {
    private let catalogue = ControlCatalogue([
        Control(id: "light.exposure", label: "Exposure", section: "light", min: -5, max: 5, defaultValue: 0, step: 0.01, decimals: 2, track: "centered"),
        Control(id: "bw.red", label: "Red", section: "bwMix", min: -100, max: 100, defaultValue: 0, step: 1, decimals: 0, track: "plain"),
    ])

    private func bridge(_ answer: ConnectionTest.Output, record: RecordedArguments = RecordedArguments()) -> EditCLIBridge {
        EditCLIBridge(cli: "/fake/lightcraft-cli", runner: { _, arguments in record.set(arguments); return answer })
    }

    final class RecordedArguments: @unchecked Sendable {
        private let lock = NSLock()
        private var value: [String] = []
        func set(_ arguments: [String]) { lock.withLock { value = arguments } }
        var arguments: [String] { lock.withLock { value } }
    }

    func testSettingsAreAskedForByIdThenReadBackAsCompactSortedJSON() async throws {
        let record = RecordedArguments()
        let answer = ConnectionTest.Output(status: 0, stdout: """
        {"command":"develop.set","ok":true,"result":null,"ms":0.0}
        {"command":"develop.get","ok":true,"result":{"light":{"exposure":1.5},"bw_mix":{"red":10.0}},"ms":0.0}

        """)
        let text = try await bridge(answer, record: record).settings(of: URL(fileURLWithPath: "/x/IMG.CR3"), overrides: ["bw.red": 10, "light.exposure": 1.5], catalogue: catalogue)
        XCTAssertEqual(record.arguments, ["run", "--import", "/x/IMG.CR3", "develop.set", "control=bw.red", "value=10", "develop.set", "control=light.exposure", "value=1.50", "develop.get"])
        XCTAssertEqual(text, #"{"bw_mix":{"red":10},"light":{"exposure":1.5}}"#)
    }

    func testBaseValuesAreTheControlsAwayFromTheirDefault() async throws {
        let answer = ConnectionTest.Output(status: 0, stdout: """
        {"command":"develop.controls","ok":true,"result":[{"id":"light.exposure","value":-0.3,"default":0.0},{"id":"bw.red","value":0.0,"default":0.0},{"id":"unknown.thing","value":4.0,"default":0.0}],"ms":1.0}
        """)
        let base = try await bridge(answer).baseValues(of: URL(fileURLWithPath: "/x/IMG.CR3"), catalogue: catalogue)
        XCTAssertEqual(base, ["light.exposure": -0.3])
    }

    func testAFailedCommandThrowsTheCLIsOwnWords() async throws {
        let answer = ConnectionTest.Output(status: 1, stdout: #"{"command":"develop.set","ok":false,"error":"unknown control `x`","ms":0.0}"#)
        do {
            _ = try await bridge(answer).settings(of: URL(fileURLWithPath: "/x/IMG.CR3"), overrides: ["light.exposure": 1], catalogue: catalogue)
            XCTFail("failed")
        } catch let error as RenderEngineError {
            XCTAssertEqual(error, .other("unknown control `x`"))
        }
        let nothing = ConnectionTest.Output(status: 0, stdout: "")
        do {
            _ = try await bridge(nothing).settings(of: URL(fileURLWithPath: "/x/IMG.CR3"), overrides: [:], catalogue: catalogue)
            XCTFail("no answer")
        } catch let error as RenderEngineError {
            XCTAssertEqual(error, .other("lightcraft-cli gave no settings"))
        }
    }

    /// The real CLI on a copy of the approved CR2 with the 0.21.1 sidecar beside it: skipped where either is missing.
    /// Proves the parsing against real output, that an edit lands in the returned JSON, and that nothing is written.
    func testTheRealCLIGivesBaseValuesAndMergedSettingsAndWritesNothing() async throws {
        let cli = try RealSample.cli()
        let sample = try RealSample.cr2()
        let folder = FileManager.default.testTemporaryDirectory.appending(path: "LightTableAlpha79Real/\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let raw = folder.appending(path: "IMG.CR2")
        try FileManager.default.copyItem(at: sample, to: raw)
        let sidecar = folder.appending(path: "IMG.xmp")
        try Data(LightCraftSidecarFixture.edited.utf8).write(to: sidecar)
        let before = try Data(contentsOf: sidecar)
        let real = EditCLIBridge(cli: cli, runner: LightCraft.runner)

        let base = try await real.baseValues(of: raw, catalogue: catalogue)
        XCTAssertEqual(base["light.exposure"], -0.3)
        XCTAssertNil(base["bw.red"], "at its default: not a base value")
        let text = try await real.settings(of: raw, overrides: ["light.exposure": 1.5], catalogue: catalogue)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        XCTAssertEqual((object["light"] as? [String: Any])?["exposure"] as? Double, 1.5)
        XCTAssertEqual((object["light"] as? [String: Any])?["contrast"] as? Double, 22, "the photo's own other values stay")
        XCTAssertEqual(try Data(contentsOf: sidecar), before, "the CLI wrote no sidecar")
        XCTAssertEqual(((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted(), ["IMG.CR2", "IMG.xmp"])
    }
}
