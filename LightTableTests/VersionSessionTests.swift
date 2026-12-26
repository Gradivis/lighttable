//
//  VersionSessionTests.swift
//  LightTableTests
//
//  VC1b, from the caller, with a fake engine: an editing session on a version 2+ opens that
//  version's own edit, saves it into versions.json by compare-and-swap on its revision (a version changed elsewhere is
//  the usual conflict, Keep mine / Load theirs), keeps its own HIST2 history (`~<version id>.lthistory`, starting
//  "Original" then "Duplicated from <name>"), and never writes the sidecar: a whole version-2 session leaves the
//  sidecar's bytes and the `.lt-patches` listing exactly as they were. Every file is in this run's own temporary folder.
//

import LightTableKit
import XCTest

/// `{"crop":{"angle":A},"light":{"exposure":E},"profile":{"id":"lc.color"}}`; with no document named, read from the
/// sidecar's `lc:settings`, else the untouched RAW (A = 0, E = 0).
private final class FakeVersionEngine: @unchecked Sendable {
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
        environment.history = { _ in history }
        environment.untouched = { _ in .init(document: Self.text(), controls: Self.controls((0, 0))) }
        return environment
    }
}

@MainActor
final class VersionSessionTests: XCTestCase {
    private var folder: URL!
    private var historyRoot: URL!
    private let fm = FileManager.default
    private let engine = FakeVersionEngine()
    private let catalogue = ControlCatalogue([
        Control(id: "light.exposure", label: "Exposure", section: "light", min: -5, max: 5, defaultValue: 0, step: 0.01, decimals: 2, track: "centered"),
        Control(id: "crop.angle", label: "Angle", section: "crop", min: -45, max: 45, defaultValue: 0, step: 0.1, decimals: 1, track: "centered"),
    ])
    private var exposure: Control { catalogue["light.exposure"]! }

    override func setUpWithError() throws {
        let run = fm.testTemporaryDirectory.appending(path: "LightTableVC1b/\(UUID().uuidString)", directoryHint: .isDirectory)
        folder = run.appending(path: "photos", directoryHint: .isDirectory)
        historyRoot = run.appending(path: "History", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("fake raw".utf8).write(to: raw)
        try Data(packet.utf8).write(to: sidecar)
        // A heal patch of version 1's, so the folder's listing is part of what must not change.
        try fm.createDirectory(at: NeuralPatchStore.folder(for: sidecar), withIntermediateDirectories: true)
        try Data("png".utf8).write(to: NeuralPatchStore.url(id: "s1", sidecar: sidecar))
    }

    private var raw: URL { folder.appending(path: "5DM03933.CR2") }
    private var sidecar: URL { folder.appending(path: "5DM03933.xmp") }
    private var photo: LicencePhoto { LicencePhoto(hash: "0123abcd", path: raw.path) }
    private var store: VersionStore { VersionStore(url: folder.appending(path: VersionFile.fileName)) }
    private var location: EditHistoryLocation { EditHistoryLocation.photoshoot("shoot-1", photo: photo, root: historyRoot) }

    /// Lightroom's `crs:` and LightTable's own version 1 (angle 3, exposure 1.5, one stroke).
    private let packet = """
    <x:xmpmeta xmlns:x="adobe:ns:meta/">
     <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
      <rdf:Description rdf:about=""
        xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/"
        xmlns:lc="http://ns.lightcraft.app/lc/1.0/"
        crs:Exposure2012="+0.50" crs:HasCrop="True" crs:CropTop="0.1">
       <lc:settings>\(FakeVersionEngine.text(angle: 3, exposure: 1.5))</lc:settings>
      </rdf:Description>
     </rdf:RDF>
    </x:xmpmeta>
    """

    /// Version 2, duplicated from version 1 (as VC1c's New Version will, from the session's `currentEdit`).
    private func makeVersion(exposure value: Double = 1.5) throws -> PhotoVersion {
        try store.duplicate(photo, of: VersionFile.mainID, mainEdit: VersionEdit(document: FakeVersionEngine.text(angle: 3, exposure: value)))
    }

    private func open(_ id: String, history: Bool = true) async throws -> EditSession {
        let target = VersionTarget(store: store, photo: photo, id: id)
        let opened = try await EditSession.open(raw, catalogue: catalogue, environment: engine.environment(history: history ? location : nil),
                                                version: target) { XCTFail("Lightroom is never asked about a version"); return false }
        return try XCTUnwrap(opened)
    }

    private func patchListing() -> [String] { (try? fm.contentsOfDirectory(atPath: NeuralPatchStore.folder(for: sidecar).path).sorted()) ?? [] }

    // MARK: The XMP is never written

    func testAWholeVersionTwoSessionLeavesTheSidecarAndThePatchListingExactlyAsTheyWere() async throws {
        let sidecarBefore = try Data(contentsOf: sidecar)
        let listingBefore = patchListing()
        let attributesBefore = try fm.attributesOfItem(atPath: sidecar.path)[.modificationDate] as? Date

        let version = try makeVersion()
        try store.rename(photo, version.id, to: "Agencia")
        let session = try await open(version.id)
        XCTAssertEqual(session.edits.value(exposure), 1.5, "opened with the version's own edit")
        session.edit { $0.set(exposure, to: -0.7) }
        let straightened = try await session.perform("crop.straighten", params: #"{"angle":-2}"#)
        XCTAssertTrue(straightened)
        session.undo()
        session.redo()
        await session.save()
        XCTAssertEqual(session.saving, .saved)
        try store.rename(photo, VersionFile.mainID, to: "Marketplace")
        try store.setCurrent(photo, VersionFile.mainID)
        let third = try store.duplicate(photo, of: version.id)
        try store.delete(photo, third.id)
        let closed = await session.close()
        XCTAssertTrue(closed)

        XCTAssertEqual(try Data(contentsOf: sidecar), sidecarBefore, "the sidecar's bytes")
        XCTAssertEqual(try fm.attributesOfItem(atPath: sidecar.path)[.modificationDate] as? Date, attributesBefore)
        XCTAssertEqual(patchListing(), listingBefore, "the .lt-patches listing")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path).filter { !$0.hasPrefix(".") }.sorted(),
                       ["5DM03933.CR2", "5DM03933.xmp", VersionFile.fileName], "no sidecar or backup of the version's own")
        let saved = try store.version(photo, version.id)
        XCTAssertEqual(FakeVersionEngine.values(saved.edit.document).exposure, -0.7)
        XCTAssertEqual(FakeVersionEngine.values(saved.edit.document).angle, -2)
        XCTAssertEqual(saved.revision, 1)
    }

    func testVersionOneIsStillTheSidecar() async throws {
        let target = VersionTarget(store: store, photo: photo, id: VersionFile.mainID)
        let opened = try await EditSession.open(raw, catalogue: catalogue, environment: engine.environment(history: nil), version: target) { true }
        let session = try XCTUnwrap(opened)
        XCTAssertNil(session.version)
        session.edit { $0.set(exposure, to: 0.25) }
        await session.save()
        XCTAssertEqual(FakeVersionEngine.values(try XCTUnwrap(SidecarReader.read(sidecar)?.lcSettings)).exposure, 0.25)
        XCTAssertFalse(fm.fileExists(atPath: store.url.path), "version 1 writes nothing to versions.json")
    }

    // MARK: Compare-and-swap, conflict and undo

    func testAVersionSavedElsewhereIsAConflictAndKeepMineWritesOverItAfterAFreshRevision() async throws {
        let version = try makeVersion()
        let session = try await open(version.id)
        try store.save(photo, version.id, document: FakeVersionEngine.text(angle: 5, exposure: 0), expected: 0)
        session.edit { $0.set(exposure, to: 2) }
        await session.save()
        XCTAssertEqual(session.saving, .conflict(.changedElsewhere))
        XCTAssertEqual(try store.version(photo, version.id).revision, 1, "theirs left as it is")

        await session.keepMine()
        XCTAssertEqual(session.saving, .saved)
        let saved = try store.version(photo, version.id)
        XCTAssertEqual(saved.revision, 2)
        XCTAssertEqual(FakeVersionEngine.values(saved.edit.document).exposure, 2, "mine")
        XCTAssertEqual(FakeVersionEngine.values(saved.edit.document).angle, 5, "over theirs")
    }

    func testLoadTheirsTakesTheStoredVersionAndUndoBringsMineBack() async throws {
        let version = try makeVersion()
        let session = try await open(version.id)
        try store.save(photo, version.id, document: FakeVersionEngine.text(angle: 5, exposure: 0.3), expected: 0)
        session.edit { $0.set(exposure, to: 2) }
        await session.save()
        await session.loadTheirs()
        XCTAssertEqual(session.saving, .saved)
        XCTAssertEqual(session.edits.value(exposure), 0.3)
        XCTAssertFalse(session.hasUnsavedEdits)
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.edits.value(exposure), 2)
        await session.save()
        XCTAssertEqual(FakeVersionEngine.values(try store.version(photo, version.id).edit.document).exposure, 2)
    }

    func testADeletedVersionCantBeSavedAndSaysSo() async throws {
        let version = try makeVersion()
        let session = try await open(version.id)
        try store.delete(photo, version.id)
        session.edit { $0.set(exposure, to: 2) }
        await session.save()
        XCTAssertEqual(session.saving, .conflict(.changedElsewhere))
        XCTAssertNotNil(store.image(photo).deleted[version.id], "kept as deleted, never written to")
        XCTAssertEqual(store.image(photo).deleted[version.id]?.revision, 0)
    }

    func testAMissingVersionDoesNotOpen() async throws {
        do {
            _ = try await open("no-such-version")
            XCTFail("opened")
        } catch {
            XCTAssertEqual(error as? VersionStore.Refusal, .missing)
        }
    }

    // MARK: History per version (HIST2)

    func testANewVersionsHistoryStartsWithOriginalAndDuplicatedFromAndIsKeptUnderItsOwnID() async throws {
        let version = try makeVersion()
        try store.rename(photo, VersionFile.mainID, to: "Marketplace")
        var session = try await open(version.id)
        XCTAssertEqual(session.historySteps.map(\.label), ["Original", "Duplicated from Main"], "named as it was when duplicated")
        XCTAssertFalse(fm.fileExists(atPath: historyRoot.path), "looking writes nothing")

        session.edit { $0.set(exposure, to: 0.4) }
        await session.save()
        let closed = await session.close()
        XCTAssertTrue(closed)
        var file = location
        file.versionID = version.id
        XCTAssertTrue(fm.fileExists(atPath: file.url.path), "~<version id>.lthistory")
        XCTAssertTrue(file.url.lastPathComponent.hasSuffix("~\(version.id).lthistory"))
        XCTAssertFalse(fm.fileExists(atPath: location.url.path), "version 1's history is not touched")

        session = try await open(version.id)
        XCTAssertEqual(session.historySteps.map(\.label), ["Original", "Duplicated from Main", "Exposure"])
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.edits.value(exposure), 1.5)

        // Changed elsewhere since: the next open says so, with the version as stored now.
        await session.save()
        let closedAgain = await session.close()
        XCTAssertTrue(closedAgain)
        let revision = try store.version(photo, version.id).revision
        try store.save(photo, version.id, document: FakeVersionEngine.text(angle: 3, exposure: 4), expected: revision)
        session = try await open(version.id)
        XCTAssertEqual(session.historySteps.last?.label, HistoryWords.changedOutside)
        XCTAssertEqual(session.edits.value(exposure), 4)
    }

    func testNewVersionFromTheSessionCarriesItsUnsavedEditsAndStrokes() async throws {
        let target = VersionTarget(store: store, photo: photo, id: VersionFile.mainID)
        let opened = try await EditSession.open(raw, catalogue: catalogue, environment: engine.environment(history: nil), version: target) { true }
        let session = try XCTUnwrap(opened)
        session.edit { $0.set(exposure, to: -1) }
        let edit = try await session.currentEdit()
        XCTAssertEqual(FakeVersionEngine.values(edit.document).exposure, -1)
        XCTAssertEqual(edit.neuralStrokes, NeuralStrokesFile.encode([]))
        let made = try store.duplicate(photo, of: VersionFile.mainID, mainEdit: edit)
        let versionSession = try await open(made.id, history: false)
        XCTAssertEqual(versionSession.edits.value(exposure), -1)
        XCTAssertEqual(SidecarReader.read(sidecar)?.lcSettings.map { FakeVersionEngine.values($0).exposure }, 1.5, "asking wrote nothing to the sidecar")
    }
}
