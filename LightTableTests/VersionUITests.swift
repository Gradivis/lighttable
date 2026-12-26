//
//  VersionUITests.swift
//  LightTableTests
//
//  VC1c, from the caller, with a fake engine: the version strip's chips and menu (Delete never
//  on version 1, the deleted list and Restore), New Version (no key since VC1d: the current edit, saved first, becomes a new current
//  version the panel opens), EditSessions keeping two versions of one photo apart, the grid card following the current
//  version with its badge count, the export names, and Paste to selection and Reset to Original acting on each photo's
//  current version only. VC1e: F and click-to-zoom draw the card's current version with the panel shut, the badge's
//  click is its own (AppKit events sent to a transparent window off every screen), and the Develop menu's New Version works with no strip on screen. Every file is in this run's own temporary folder; nothing here reads the
//  real library.
//

import AppKit
import LightTableKit
import SwiftUI
import XCTest

/// `{"crop":{"angle":A},"light":{"exposure":E},"profile":{"id":"lc.color"}}`; with no document named, read from the
/// sidecar's `lc:settings`, else the untouched RAW (A = 0, E = 0). As VersionSessionTests' fake.
private final class FakeVC1cEngine: @unchecked Sendable {
    static func text(angle: Double = 0, exposure: Double = 0) -> String {
        EditState.canonical(["crop": ["angle": angle], "light": ["exposure": exposure], "profile": ["id": "lc.color"]])!
    }

    static func exposure(_ text: String?) -> Double? {
        guard let text, let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? NSDictionary else { return nil }
        return (object.value(forKeyPath: "light.exposure") as? NSNumber)?.doubleValue ?? 0
    }

    private static func values(_ text: String) -> (angle: Double, exposure: Double) {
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

    var environment: EditSession.Environment { environment(history: nil) }

    func environment(history: EditHistoryLocation?) -> EditSession.Environment {
        var environment = EditSession.Environment(settings: { [self] original, edits in
            let result = developed(original, edits)
            return Self.text(angle: result.angle, exposure: result.exposure)
        }, base: { [self] original in
            Self.controls(Self.values(onDisk(original))).filter { $0.value != 0 }
        }, now: { Date(timeIntervalSince1970: 1_800_000_000) }, idle: .seconds(600),
        document: { [self] original in onDisk(original) },
        develop: { [self] original, edits, _ in
            let result = developed(original, edits)
            return .init(document: Self.text(angle: result.angle, exposure: result.exposure), controls: Self.controls(result))
        })
        environment.history = { _ in history }
        environment.untouched = { _ in .init(document: Self.text(), controls: Self.controls((0, 0))) }
        return environment
    }
}

/// Makes the final it is asked for (a few bytes) and says it wrote it.
private struct WritingExporter: FinalExporter {
    func export(_ original: URL, to target: URL, expecting: ExpectedFinal?, metadata: ExportMetadata) async -> ExportResult {
        await exportWritten(original, to: target, expecting: expecting, metadata: metadata).result
    }

    func exportWritten(_ original: URL, to target: URL, expecting: ExpectedFinal?, metadata: ExportMetadata) async -> (result: ExportResult, written: URL?) {
        guard (try? Data("jpg".utf8).write(to: target)) != nil else { return (.failed("not written"), nil) }
        return (.done, target)
    }
}

/// The grid's engine: never asked to draw here (a version's preview goes through `developDocument`).
private actor GridEngine: EditorEngine {
    nonisolated let info = LightTableKit.EngineInfo(version: "test", process: 0)
    nonisolated let key = "test"
    nonisolated let draftsAndRegions = false
    private(set) var developed: [URL] = []
    func open(_ original: URL) async throws -> PhotoID { PhotoID("p") }
    func settings(of photo: PhotoID) async throws -> String { "{}" }
    func setSettings(_ json: String, of photo: PhotoID) async throws {}
    func setEdits(_ arguments: [String], of photo: PhotoID) async throws {}
    func closePhoto(_ photo: PhotoID) async {}
    func render(_ request: RenderRequest) async throws -> RenderedImage { try await render(request, priority: .editor) }
    func render(_ request: RenderRequest, priority: CLIRenderEngine.Priority) async throws -> RenderedImage { throw RenderEngineError.cancelled }
    func develop(_ original: URL, to target: URL, maxPixelSize: Int) async throws { developed.append(target) }
    func fullSize(_ original: URL) async throws -> CGImage { throw RenderEngineError.cancelled }
    func fullSize(of photo: PhotoID) async throws -> CGImage { throw RenderEngineError.cancelled }
}

/// The documents drawn for versions, by target.
private final class Drawn: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [URL: String] = [:]
    var documents: [URL: String] { lock.withLock { all } }
    func add(_ document: String, _ target: URL) { lock.withLock { all[target] = document } }
}

@MainActor
final class VersionUITests: XCTestCase {
    private var folder: URL!
    private let fm = FileManager.default
    private let engine = FakeVC1cEngine()
    private let catalogue = ControlCatalogue([
        Control(id: "light.exposure", label: "Exposure", section: "light", min: -5, max: 5, defaultValue: 0, step: 0.01, decimals: 2, track: "centered"),
        Control(id: "crop.angle", label: "Angle", section: "crop", min: -45, max: 45, defaultValue: 0, step: 0.1, decimals: 1, track: "centered"),
    ])
    private var exposure: Control { catalogue["light.exposure"]! }

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTableVC1c/\(UUID().uuidString)/photos", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("fake raw".utf8).write(to: raw)
        try Data(packet.utf8).write(to: sidecar)
    }

    private var raw: URL { folder.appending(path: "5DM03933.CR2") }
    private var sidecar: URL { folder.appending(path: "5DM03933.xmp") }
    private var photo: LicencePhoto { LicencePhoto(hash: "0123abcd", path: raw.path) }
    private var store: VersionStore { VersionStore(url: folder.appending(path: VersionFile.fileName)) }
    private var place: VersionPlace { VersionPlace(store: store, photo: photo) }
    private var lookup: VersionLookup { let photo = photo; return VersionLookup(store: store, identify: { _ in photo }) }

    /// Version 1: angle 3, exposure 1.5.
    private let packet = """
    <x:xmpmeta xmlns:x="adobe:ns:meta/">
     <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
      <rdf:Description rdf:about=""
        xmlns:lc="http://ns.lightcraft.app/lc/1.0/">
       <lc:settings>\(FakeVC1cEngine.text(angle: 3, exposure: 1.5))</lc:settings>
      </rdf:Description>
     </rdf:RDF>
    </x:xmpmeta>
    """

    @discardableResult
    private func makeVersion(exposure value: Double, name: String? = nil) throws -> PhotoVersion {
        try store.duplicate(photo, of: VersionFile.mainID, mainEdit: VersionEdit(document: FakeVC1cEngine.text(angle: 3, exposure: value)), name: name)
    }

    private func storedExposure(_ id: String) throws -> Double? { FakeVC1cEngine.exposure(try store.version(photo, id).edit.document) }

    private var context: LoupeEditor.Context {
        let (catalogue, environment) = (catalogue, engine.environment)
        return LoupeEditor.Context(catalogue: { catalogue }, environment: { _ in environment }, confirmLightroom: { true },
                                   version: lookup.resolver)
    }

    private func editor(_ sessions: EditSessions) -> LoupeEditor {
        LoupeEditor(sessions: sessions, context: context, presets: EditPresetPanel(list: { EditPresetListing() }),
                    preference: EditPanelPreference(load: { false }, save: { _ in }),
                    favouritesStore: FavouritesStore(load: { nil }, save: { _ in }, keepUnreadable: { _ in }),
                    panelOrderStore: PreferencesStore(folder: nil))
    }

    // MARK: The strip and its menu

    func testTheStripListsEveryVersionWithTheCurrentOneSelectedAndDeleteIsNeverOnVersionOne() async throws {
        let second = try makeVersion(exposure: -1)
        let strip = VersionStrip()
        strip.show(raw, place: place)

        XCTAssertTrue(strip.offered)
        XCTAssertEqual(strip.chips.map(\.name), [VersionFile.defaultMainName, "Version 2"])
        XCTAssertEqual(strip.chips.filter(\.isCurrent).map(\.id), [second.id], "a new version is the current one")
        XCTAssertFalse(strip.canDelete(VersionFile.mainID), "version 1 is the sidecar")
        XCTAssertEqual(strip.chips.map(\.canDelete), [false, true])

        await strip.rename(VersionFile.mainID, to: "Marketplace")
        await strip.rename(second.id, to: "Agencia")
        XCTAssertEqual(strip.chips.map(\.name), ["Marketplace", "Agencia"])

        await strip.delete(VersionFile.mainID, editor: nil)
        XCTAssertEqual(strip.chips.count, 2, "version 1 is never deleted")
        await strip.delete(second.id, editor: nil)
        XCTAssertEqual(strip.chips.map(\.id), [VersionFile.mainID])
        XCTAssertEqual(strip.currentID, VersionFile.mainID, "deleting the current version makes version 1 current")
        XCTAssertEqual(strip.deleted.map(\.name), ["Agencia"], "kept in the Deleted Versions list")

        await strip.restore(second.id)
        XCTAssertEqual(strip.chips.map(\.name), ["Marketplace", "Agencia"])
        XCTAssertTrue(strip.deleted.isEmpty)

        await strip.select(second.id, editor: nil)
        XCTAssertEqual(store.image(photo).currentID, second.id, "the chip clicked is the current version")
    }

    func testAFolderWithNoPhotoshootOffersNoVersionsAndSaysWhy() throws {
        let lookup = VersionLookup.photoshoot(folder, workingCopy: folder)
        XCTAssertNil(lookup.store)
        XCTAssertEqual(lookup.refusal, VersionWords.noPhotoshoot)
        let strip = VersionStrip()
        strip.show(raw, place: lookup.place(raw), refusal: lookup.refusal)
        XCTAssertFalse(strip.offered)
        XCTAssertEqual(strip.problem, VersionWords.noPhotoshoot)
    }

    func testNewVersionNamesFollowOnUntilRenamed() async throws {
        let strip = VersionStrip()
        strip.untouched = { _ in FakeVC1cEngine.text() }
        strip.show(raw, place: place)
        await strip.newFromOriginal(editor: nil)
        await strip.newFromOriginal(editor: nil)
        XCTAssertEqual(strip.chips.map(\.name), [VersionFile.defaultMainName, "Version 2", "Version 3"])
        XCTAssertEqual(try storedExposure(strip.currentID), 0, "from original: no edits")
    }

    // MARK: New Version (the strip's +; no key since VC1d)

    func testNewVersionFromTheCurrentEditIsANewCurrentVersionThePanelOpens() async throws {
        let sessions = EditSessions()
        let editor = editor(sessions)
        await editor.open(raw)
        let main = try XCTUnwrap(editor.session)
        XCTAssertNil(main.version, "version 1 is the sidecar's session")
        XCTAssertEqual(main.edits.value(exposure), 1.5)
        main.edit { $0.set(exposure, to: -0.7) }

        let strip = VersionStrip()
        var refreshed = 0
        strip.changed = { refreshed += 1 }
        strip.show(raw, place: place)
        await strip.newVersion(editor: editor, mainLastPreset: LastPreset(id: "p1", name: "Agencia look"))

        let made = store.image(photo)
        let id = made.currentID
        XCTAssertNotEqual(id, VersionFile.mainID)
        XCTAssertEqual(made.name(of: id), "Version 2")
        XCTAssertEqual(try storedExposure(id), -0.7, "the copy carries the unsaved edit")
        XCTAssertEqual(try store.version(photo, id).lastPreset?.name, "Agencia look")
        XCTAssertEqual(FakeVC1cEngine.exposure(SidecarReader.read(sidecar)?.lcSettings), -0.7, "version 1 was saved first")
        XCTAssertEqual(editor.versionID, id, "the panel is on the new version")
        XCTAssertEqual(editor.session?.version?.id, id)
        XCTAssertEqual(editor.session?.edits.value(exposure), -0.7)
        XCTAssertEqual(strip.chips.filter(\.isCurrent).map(\.id), [id])
        XCTAssertEqual(refreshed, 1, "the grid follows")
        await editor.close()
    }

    func testNewVersionOfAVersionCopiesItsSavedEdit() async throws {
        let second = try makeVersion(exposure: 2)
        let sessions = EditSessions()
        let editor = editor(sessions)
        await editor.open(raw)
        XCTAssertEqual(editor.session?.version?.id, second.id, "the panel opens the current version")
        editor.session?.edit { $0.set(exposure, to: 0.25) }

        let strip = VersionStrip()
        strip.show(raw, place: place)
        await strip.newVersion(editor: editor)

        let third = store.image(photo).currentID
        XCTAssertNotEqual(third, second.id)
        XCTAssertEqual(try storedExposure(second.id), 0.25, "the source was saved before it was copied")
        XCTAssertEqual(try storedExposure(third), 0.25)
        XCTAssertEqual(try store.version(photo, third).basedOn, second.id)
        await editor.close()
    }

    // MARK: The filmstrip: Duplicate Photo, Copy Settings and the badges

    func testTheCopiesBarStartsHiddenAndShowingItMakesNoCopy() {
        let strip = VersionStrip()
        strip.show(raw, place: place)
        XCTAssertFalse(strip.barShown)
        strip.barShown.toggle()
        strip.barShown.toggle()
        XCTAssertTrue(store.image(photo).versions.isEmpty)
        XCTAssertFalse(fm.fileExists(atPath: store.url.path))
    }

    func testDuplicatePhotoOfAPhotoNotOnScreenMakesOneCopyAndShowsTheBar() async throws {
        let sessions = EditSessions()
        let editor = editor(sessions)
        let strip = VersionStrip()
        let made = await strip.duplicatePhoto(raw, place: place, editor: editor, mainLastPreset: nil)
        XCTAssertTrue(made)
        XCTAssertTrue(strip.barShown)
        XCTAssertEqual(store.image(photo).versions.count, 1)
        XCTAssertEqual(try storedExposure(store.image(photo).currentID), 1.5)
        XCTAssertTrue(sessions.sessions.isEmpty)
    }

    func testCopySettingsOfAPhotoNotOnScreenLeavesItsSidecarAlone() async throws {
        let before = try Data(contentsOf: sidecar)
        let sessions = EditSessions()
        let (snapshot, _) = try await editor(sessions).copySnapshot(of: raw)
        XCTAssertEqual(snapshot.values["light.exposure"], 1.5)
        XCTAssertEqual(try Data(contentsOf: sidecar), before)
        XCTAssertTrue(sessions.sessions.isEmpty)
    }

    func testEveryFilmstripBadgeHasItsOwnCornerASymbolAndATooltip() {
        let kinds = StripBadge.allCases
        XCTAssertEqual(kinds.map(\.corner), [.topLeading, .topTrailing, .bottomTrailing])
        for kind in kinds {
            XCTAssertNotNil(NSImage(systemSymbolName: kind.symbol, accessibilityDescription: nil), kind.symbol)
            XCTAssertFalse(kind.help.isEmpty)
        }
    }

    func testTheBadgesNameTheShownVersionOnlyWhenItIsNotMain() throws {
        XCTAssertNil(VersionStripWords.shownName(nil), "no versions: no name")
        XCTAssertNil(VersionStripWords.shownName(store.read().image(photo)), "main only: no name")

        let bw = try makeVersion(exposure: -1, name: "BW")
        XCTAssertEqual(VersionStripWords.shownName(store.read().image(photo)), "BW", "an alternate shown: its name")

        try store.setCurrent(photo, VersionFile.mainID)
        try store.rename(photo, VersionFile.mainID, to: "Colour")
        XCTAssertNil(VersionStripWords.shownName(store.read().image(photo)), "main shown, even renamed: no name")

        try store.setCurrent(photo, bw.id)
        try store.rename(photo, bw.id, to: "Black and white")
        XCTAssertEqual(VersionStripWords.shownName(store.read().image(photo)), "Black a…")
        XCTAssertEqual(VersionStripWords.shortName("Version 12"), "V12")
        XCTAssertEqual(VersionStripWords.shortName("Warm2026"), "Warm2026")
    }

    // MARK: EditSessions keeps versions apart

    func testTwoVersionsOfOnePhotoAreKeptApartAndNeverReachTheSidecar() async throws {
        let second = try makeVersion(exposure: 1)
        let third = try makeVersion(exposure: 2)
        let sidecarBefore = try Data(contentsOf: sidecar)
        let sessions = EditSessions()
        let target = { (id: String) in VersionTarget(store: self.store, photo: self.photo, id: id) }

        let openedA = try await sessions.open(raw, catalogue: catalogue, environment: engine.environment, version: target(second.id)) { true }
        let openedB = try await sessions.open(raw, catalogue: catalogue, environment: engine.environment, version: target(third.id)) { true }
        let openedMain = try await sessions.open(raw, catalogue: catalogue, environment: engine.environment) { true }
        let a = try XCTUnwrap(openedA), b = try XCTUnwrap(openedB), main = try XCTUnwrap(openedMain)
        XCTAssertFalse(a === b)
        XCTAssertFalse(a === main)
        XCTAssertEqual(sessions.sessions.count, 3)
        XCTAssertTrue(sessions.session(for: raw, version: second.id) === a)
        XCTAssertTrue(sessions.session(for: raw) === main)

        a.edit { $0.set(exposure, to: -3) }
        XCTAssertEqual(b.edits.value(exposure), 2, "the other version's session never sees it")
        XCTAssertEqual(main.edits.value(exposure), 1.5)
        await sessions.leave(raw, version: second.id)
        await sessions.leave(raw, version: third.id)
        await sessions.leave(raw)

        XCTAssertEqual(try storedExposure(second.id), -3)
        XCTAssertEqual(try storedExposure(third.id), 2, "untouched")
        XCTAssertEqual(try Data(contentsOf: sidecar), sidecarBefore, "the sidecar is never written by a version")
        XCTAssertTrue(sessions.sessions.isEmpty)
        XCTAssertNotEqual(EditSessions.key(raw, version: second.id), EditSessions.key(raw))
        XCTAssertEqual(EditSessions.key(raw, version: VersionFile.mainID), EditSessions.key(raw), "version 1 keeps today's key")
    }

    // MARK: The grid card

    /// VERSIONS-VIEW-MODE: the cards' entries follow the view mode, display only: versions.json is never written.
    func testTheGridsPreviewEntriesFollowTheModeAndNothingIsWritten() async throws {
        let v2 = try makeVersion(exposure: -1)
        _ = try store.duplicate(photo, of: v2.id, name: "BW")
        try store.setCurrent(photo, VersionFile.mainID)
        let before = try Data(contentsOf: store.url)
        let previews = folder.deletingLastPathComponent().appending(path: "Previews", directoryHint: .isDirectory)
        let developed = DevelopedOriginals(engine: GridEngine())
        developed.developDocument = { _, _, _, _ in }
        let key = "5DM03933.CR2"
        let holder = VersionModeHolder()
        var modal = lookup
        modal.viewMode = holder
        await developed.refresh([(key, raw)], in: previews, versions: modal)
        XCTAssertNil(developed.shownDocument(key), "off: the stored current, version 1")
        XCTAssertNil(developed.mode)

        holder.mode = .alt
        await developed.refresh([(key, raw)], in: previews, versions: modal)
        XCTAssertEqual(developed.mode, .alt)
        XCTAssertEqual(developed.shownID(key), v2.id)
        XCTAssertEqual(developed.shownDocument(key), v2.edit.document, "the card draws the first alternate")
        XCTAssertEqual(VersionStripWords.shownName(developed.versions[key], mode: developed.mode), "V2")

        holder.mode = .main
        await developed.refresh([(key, raw)], in: previews, versions: modal)
        XCTAssertNil(developed.shownDocument(key), "version 1 is the sidecar's own preview")
        XCTAssertNil(VersionStripWords.shownName(developed.versions[key], mode: developed.mode))

        holder.mode = nil
        await developed.refresh([(key, raw)], in: previews, versions: modal)
        XCTAssertNil(developed.shownDocument(key))
        XCTAssertEqual(try Data(contentsOf: store.url), before, "no refresh and no mode change writes versions.json")
        XCTAssertEqual(store.image(photo).currentID, VersionFile.mainID)
    }

    /// VERSIONS-VIEW-MODE: the editor's resolver reads the mode when it resolves, so a flip reaches an open loupe.
    func testTheResolverReadsTheModeAtResolveTime() async throws {
        let v2 = try makeVersion(exposure: -1)
        try store.setCurrent(photo, VersionFile.mainID)
        let holder = VersionModeHolder()
        var modal = lookup
        modal.viewMode = holder
        let resolve = modal.resolver
        let off = await resolve(raw)
        XCTAssertEqual(off?.id, VersionFile.mainID)
        holder.mode = .alt
        let alt = await resolve(raw)
        XCTAssertEqual(alt?.id, v2.id, "the same resolver, the new mode")
        XCTAssertEqual(lookup.current(raw)?.id, VersionFile.mainID, "a lookup with no mode (the assistant, Export) keeps the stored current")
    }

    /// VERSIONS-VIEW-MODE: the strip's chips mark the version on screen; a flip writes nothing; a pick Main mode would
    /// hide turns the mode off.
    func testTheStripMarksTheShownVersionAndAFlipWritesNothing() async throws {
        let v2 = try makeVersion(exposure: -1)
        let bw = try store.duplicate(photo, of: v2.id, name: "BW")
        try store.setCurrent(photo, VersionFile.mainID)
        let before = try Data(contentsOf: store.url)
        let strip = VersionStrip()
        var handedBack: [VersionMode?] = []
        strip.modeChanged = { handedBack.append($0) }
        strip.show(raw, place: place)
        XCTAssertEqual(strip.chips.filter(\.isCurrent).map(\.id), [VersionFile.mainID])

        await strip.flip(to: .alt, editor: nil)
        XCTAssertEqual(strip.mode, .alt)
        XCTAssertEqual(strip.currentID, v2.id)
        XCTAssertEqual(strip.chips.filter(\.isCurrent).map(\.id), [v2.id], "the effective version is the lit chip")
        XCTAssertFalse(strip.altFallsBack)
        XCTAssertEqual(strip.neighbour(1), bw.id, "the keys step from the version on screen")
        await strip.flip(to: .main, editor: nil)
        XCTAssertEqual(strip.chips.filter(\.isCurrent).map(\.id), [VersionFile.mainID])
        XCTAssertEqual(try Data(contentsOf: store.url), before, "flipping writes nothing")
        XCTAssertEqual(handedBack, [.alt, .main])

        await strip.select(bw.id, editor: nil)
        XCTAssertNil(strip.mode, "a pick of an alternate in Main mode turns the mode off")
        XCTAssertEqual(handedBack.last, .some(nil))
        XCTAssertEqual(store.image(photo).currentID, bw.id, "a pick is a real write")
        XCTAssertEqual(strip.currentID, bw.id)

        await strip.flip(to: .alt, editor: nil)
        XCTAssertEqual(strip.currentID, bw.id, "Alt keeps the hand pick")
        await strip.delete(bw.id, editor: nil)
        XCTAssertEqual(strip.currentID, v2.id, "deleting the shown alternate under Alt shows the next one")
    }

    func testAVersionsGridPreviewAndFullSizeAreDrawnWithItsOwnFilmGrain() async throws {
        let grain = GrainSettings(amount: 30, iso: 800, seed: 77).json
        let second = try store.duplicate(photo, of: VersionFile.mainID,
                                         mainEdit: VersionEdit(document: FakeVC1cEngine.text(angle: 3, exposure: -1), grain: grain), name: nil)
        XCTAssertEqual(second.edit.grain, grain)
        let previews = folder.deletingLastPathComponent().appending(path: "Previews", directoryHint: .isDirectory)
        let developed = DevelopedOriginals(engine: GridEngine())
        let sent = Drawn()
        developed.developDocument = { _, _, grain, target in
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("jpg".utf8).write(to: target)
            sent.add(grain ?? "none", target)
        }
        let key = "5DM03933.CR2"
        await developed.refresh([(key, raw)], in: previews, versions: lookup)
        XCTAssertEqual(developed.shownGrain(key), grain, "the card's F and zoom draw the version's grain")
        let target = try XCTUnwrap(developed.wanted[key])
        await developed.render(key, original: raw, to: target)
        XCTAssertEqual(sent.documents[target], grain, "the grid preview is sent the version's Film Grain")
        XCTAssertEqual(EmbeddedRenderEngine.grain(EditSession.versionGrainArguments(grain)),
                       EditSession.grainArguments(GrainSettings.read(grain).grain).last)
        XCTAssertEqual(EmbeddedRenderEngine.grain(EditSession.versionGrainArguments(nil)), "null",
                       "a version with none names none, so version 1's sidecar grain never shows on it")
    }

    /// EDITED1: any version with a non-default edit counts (not only the current one); the untouched document is asked once.
    func testTheEditedIconCountsAnyVersionAndNeedsTheEngineOnlyOnce() async throws {
        try Data("<x:xmpmeta xmlns:x=\"adobe:ns:meta/\"><rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\"><rdf:Description rdf:about=\"\"/></rdf:RDF></x:xmpmeta>".utf8).write(to: sidecar)
        let untouched = FakeVC1cEngine.text()
        let plain = try store.duplicate(photo, of: VersionFile.mainID, mainEdit: VersionEdit(document: untouched), name: "Same")
        let previews = folder.deletingLastPathComponent().appending(path: "Previews", directoryHint: .isDirectory)
        let developed = DevelopedOriginals(engine: GridEngine())
        let asked = Drawn()
        developed.untouchedDocument = { original in asked.add("asked", original); return untouched }
        let key = "5DM03933.CR2"
        await developed.refresh([(key, raw)], in: previews, versions: lookup)
        await developed.untouchedSettled()
        XCTAssertFalse(developed.edited.contains(key), "a version equal to the untouched RAW, and a plain sidecar: no icon")

        // Version 2 edited, the photo still on version 1 (current): the icon shows for the photo.
        let second = try makeVersion(exposure: -1)
        XCTAssertNotEqual(second.id, plain.id)
        await developed.refresh([(key, raw)], in: previews, versions: lookup)
        await developed.untouchedSettled()
        XCTAssertTrue(developed.edited.contains(key), "any version counts")

        // The version goes back to the untouched document (undo, or a reset): the icon goes.
        try store.save(photo, second.id, document: untouched, expected: second.revision)
        await developed.refresh([(key, raw)], in: previews, versions: lookup)
        await developed.untouchedSettled()
        XCTAssertFalse(developed.edited.contains(key))
        XCTAssertEqual(asked.documents.count, 1, "the untouched document is asked once per photo, not on every refresh")
    }

    func testTheGridCardShowsTheCurrentVersionsPreviewAndCountsItsVersions() async throws {
        let second = try makeVersion(exposure: -1, name: "Agencia")
        let previews = folder.deletingLastPathComponent().appending(path: "Previews", directoryHint: .isDirectory)
        let developed = DevelopedOriginals(engine: GridEngine())
        let drawn = Drawn()
        developed.developDocument = { _, document, _, target in
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("jpg".utf8).write(to: target)
            drawn.add(document, target)
        }
        let key = "5DM03933.CR2"
        await developed.refresh([(key, raw)], in: previews, versions: lookup)

        XCTAssertEqual(developed.versions[key]?.ids.count, 2, "the badge counts two versions")
        XCTAssertEqual(developed.owners[key], .lightCraft)
        let target = try XCTUnwrap(developed.wanted[key])
        XCTAssertTrue(target.lastPathComponent.hasPrefix("\(key)~\(second.id)-"), "the version's own preview")
        await developed.render(key, original: raw, to: target)
        XCTAssertEqual(developed.images[key], target)
        XCTAssertEqual(drawn.documents[target], second.edit.document, "drawn from the version's document")

        try store.setCurrent(photo, VersionFile.mainID)
        await developed.refresh([(key, raw)], in: previews, versions: lookup)
        let shown = developed.wanted[key] ?? developed.images[key]
        XCTAssertFalse(shown?.lastPathComponent.contains("~") ?? false, "version 1's card is the sidecar's preview")
        XCTAssertEqual(developed.versions[key]?.ids.count, 2, "the badge stays")

        try store.delete(photo, second.id)
        await developed.refresh([(key, raw)], in: previews, versions: lookup)
        XCTAssertNil(developed.versions[key], "one version: no badge")
    }

    // MARK: Export names

    func testExportNamesAVersionAfterItAndRunsItsOwnEdit() async throws {
        let second = try makeVersion(exposure: -1, name: "Agencia")
        let out = folder.deletingLastPathComponent().appending(path: "Out", directoryHint: .isDirectory)
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        let other = folder.appending(path: "5DM03934.CR2")
        try Data("fake raw".utf8).write(to: other)
        let ran = Drawn()
        let ask = ExportAsk(files: [raw, other], persona: nil, startFolder: nil, versions: [raw: second])
        let model = ExportSheetModel(request: ask, preferences: PreferencesStore(folder: nil), year: 2031, runner: { original, folder, settings, _, _ in
            let target = folder.appending(path: original.deletingPathExtension().lastPathComponent + "." + settings.format.fileExtension)
            return (try? Data("jpg".utf8).write(to: target)) == nil ? .failed("no") : .done
        }, pixels: { _ in nil }, calibrator: { _, _ in nil }, planDelay: .zero, neuralCheck: { _ in .none },
        versionRunner: { original, version, folder, settings, _, _, _, _ in
            let target = folder.appending(path: VersionNaming.exportStem(original, versionName: version.name) + "." + settings.format.fileExtension)
            ran.add(version.id, target)
            return (try? Data("jpg".utf8).write(to: target)) == nil ? .failed("no") : .done
        }, versionCheck: { _, _ in .none })
        model.chooseDestination(out)
        await model.settled()
        XCTAssertEqual(model.plan.compactMap(\.target?.lastPathComponent), ["5DM03933-agencia.jpg", "5DM03934.jpg"])
        await model.run()
        XCTAssertEqual(ran.documents.values.sorted(), [second.id], "only the version runs its own edit")
        XCTAssertTrue(fm.fileExists(atPath: out.appending(path: "5DM03933-agencia.jpg").path))
        XCTAssertTrue(fm.fileExists(atPath: out.appending(path: "5DM03934.jpg").path))
        XCTAssertEqual(VersionNaming.exportStem(raw, versionName: "Agencia B&W"), "5DM03933-agencia-b-w")
    }

    func testExportMakesEveryVersionOfEachPhotoEachUnderItsOwnName() async throws {
        let second = try makeVersion(exposure: -1, name: "Agencia")
        let third = try makeVersion(exposure: 1, name: "Noir")
        let out = folder.deletingLastPathComponent().appending(path: "Out", directoryHint: .isDirectory)
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        let other = folder.appending(path: "5DM03934.CR2")
        try Data("fake raw".utf8).write(to: other)
        let ran = Drawn()
        var delivered: [String?] = []
        let ask = ExportAsk(files: [raw, other], persona: nil, startFolder: nil, everyVersion: [raw: [second, third]])
        XCTAssertEqual(ask.items.count, 4, "two photos, one with three versions: four files")
        XCTAssertEqual(ExportWords.heading(ask.items.count), "Export 4 photos")
        let model = ExportSheetModel(request: ask, preferences: PreferencesStore(folder: nil), year: 2031, runner: { original, folder, settings, _, _ in
            let target = folder.appending(path: original.deletingPathExtension().lastPathComponent + "." + settings.format.fileExtension)
            return (try? Data("jpg".utf8).write(to: target)) == nil ? .failed("no") : .done
        }, pixels: { _ in nil }, calibrator: { _, _ in nil }, planDelay: .zero, neuralCheck: { _ in .none },
        delivered: { made, _ in delivered = made.map(\.version) },
        versionRunner: { original, version, folder, settings, _, _, _, _ in
            let target = folder.appending(path: VersionNaming.exportStem(original, versionName: version.name) + "." + settings.format.fileExtension)
            ran.add(version.id, target)
            return (try? Data("jpg".utf8).write(to: target)) == nil ? .failed("no") : .done
        }, versionCheck: { _, _ in .none })
        model.chooseDestination(out)
        await model.settled()
        let names = ["5DM03933.jpg", "5DM03933-agencia.jpg", "5DM03933-noir.jpg", "5DM03934.jpg"]
        XCTAssertEqual(model.plan.compactMap(\.target?.lastPathComponent), names)
        await model.run()
        XCTAssertEqual(Set(ran.documents.values), [second.id, third.id], "each version runs its own edit")
        for name in names { XCTAssertTrue(fm.fileExists(atPath: out.appending(path: name).path), name) }
        XCTAssertEqual(delivered, [nil, second.id, third.id, nil], "each delivery names its own version")
    }

    func testExportToFinalsNamesAVersionsFinalAndNeedsTheLinkedInEngineForIt() async throws {
        let second = try makeVersion(exposure: -1, name: "Agencia")
        let finals = folder.deletingLastPathComponent().appending(path: "Finals", directoryHint: .isDirectory)
        try fm.createDirectory(at: finals, withIntermediateDirectories: true)
        let other = folder.appending(path: "5DM03934.CR2")
        try Data("fake raw".utf8).write(to: other)
        let export = FinalsExport()
        await export.run([raw, other], finals: finals, settings: LightCraftSettings(), runner: { _, _ in .init(status: 1, stdout: "") },
                         exists: { _ in true }, maker: .engine(WritingExporter()), versions: [raw: second])
        XCTAssertTrue(fm.fileExists(atPath: finals.appending(path: "5DM03934.jpg").path), "version 1 originals as before")
        XCTAssertFalse(fm.fileExists(atPath: finals.appending(path: "5DM03933.jpg").path), "never version 1's final in its place")
        XCTAssertEqual(export.failures.map(\.reason), [VersionWords.needsEngine], "a version's final is the linked-in engine's")
        XCTAssertEqual(LightCraft.exportTarget(raw, finals: finals, stem: VersionNaming.exportStem(raw, versionName: second.name))?.lastPathComponent,
                       "5DM03933-agencia.jpg")
    }

    // MARK: Paste and Reset act on the current version

    func testPasteToSelectionGoesToTheCurrentVersionOnly() async throws {
        let second = try makeVersion(exposure: 1, name: "Agencia")
        let third = try makeVersion(exposure: 2, name: "Soft")
        try store.setCurrent(photo, second.id)
        let sidecarBefore = try Data(contentsOf: sidecar)
        let clip = EditClipboard(values: ["light.exposure": -2, "crop.angle": 0], profile: nil, document: nil, superDenoise: nil,
                                 groups: Set(EditCopyGroups.groups(for: catalogue).filter { $0.sections.contains("light") }.map(\.id)))
        XCTAssertFalse(clip.groups.isEmpty)
        let batch = BatchPaste()
        await batch.paste(clip, to: [raw], context: context, sessions: EditSessions())

        XCTAssertEqual(batch.run?.changed, [raw], "\(batch.run?.skipped ?? [])")
        XCTAssertEqual(try storedExposure(second.id), -2, "the current version took the paste")
        XCTAssertEqual(try storedExposure(third.id), 2, "another version is untouched")
        XCTAssertEqual(try Data(contentsOf: sidecar), sidecarBefore, "version 1 is untouched")
        XCTAssertEqual(batch.run.map(EditWords.batchPasteSummary), "Settings pasted onto 1 photo: Agencia 1.", "ALT-PASTE-TARGET: the report names the version")

        await batch.undo()
        XCTAssertEqual(try storedExposure(second.id), 1, "undo puts the version back")
        XCTAssertEqual(try Data(contentsOf: sidecar), sidecarBefore)
        XCTAssertEqual(batch.run.map(EditWords.batchPasteSummary), "Settings put back on 1 photo: Agencia 1.")
    }

    // MARK: ALT-PASTE-TARGET, the reports name the version that took the change

    func testPasteOnMainSaysMainByItsOwnName() async throws {
        _ = try makeVersion(exposure: 1, name: "Agencia")
        try store.setCurrent(photo, VersionFile.mainID)
        let clip = EditClipboard(values: ["light.exposure": -2, "crop.angle": 0], profile: nil, document: nil, superDenoise: nil,
                                 groups: Set(EditCopyGroups.groups(for: catalogue).filter { $0.sections.contains("light") }.map(\.id)))
        let batch = BatchPaste()
        await batch.paste(clip, to: [raw], context: context, sessions: EditSessions())
        XCTAssertEqual(batch.run?.changed, [raw], "\(batch.run?.skipped ?? [])")
        XCTAssertEqual(batch.run.map(EditWords.batchPasteSummary), "Settings pasted onto 1 photo: Main 1.")
    }

    func testTheTallyCountsEachVersionNameInTheOrderMet() {
        var tally = VersionTally()
        for name in ["Main", "BW", "Main", "Main"] { tally.add(name) }
        XCTAssertEqual(tally.text, "Main 3, BW 1")
        XCTAssertEqual(tally.sentence("Settings pasted onto 4 photos"), "Settings pasted onto 4 photos: Main 3, BW 1.")
        XCTAssertEqual(VersionTally().sentence("Settings pasted onto 0 photos"), "Settings pasted onto 0 photos.", "nothing changed: no tally")
        XCTAssertEqual(EditWords.resetSummary(4, tally), "Reset to Original on 4 photos: Main 3, BW 1.")
        XCTAssertEqual(EditWords.resetSummary(1, VersionTally()), "Reset to Original on 1 photo.")
    }

    func testDenoiseRuleSaysWhichVersionTookIt() async throws {
        let second = try makeVersion(exposure: 1, name: "Agencia")
        try store.setCurrent(photo, second.id)
        let withDenoise = ControlCatalogue(catalogue.controls + [
            Control(id: DenoiseWords.classicID, label: "Denoise", section: "enhance", min: 0, max: 100, defaultValue: 0, step: 1, decimals: 0, track: "left"),
        ])
        let environment = engine.environment
        let context = LoupeEditor.Context(catalogue: { withDenoise }, environment: { _ in environment }, confirmLightroom: { true }, version: lookup.resolver)
        let summary = await DenoiseRuleApply.apply(to: [raw], rules: [DenoiseRule(camera: "", isoFrom: 100, isoTo: nil, amount: 30)], context: context,
                                                   sessions: EditSessions(), facts: { _ in (nil, 3200) })
        XCTAssertEqual(summary.changed, [raw], summary.text)
        XCTAssertEqual(summary.text, "Classic Denoise set on 1 photo: Agencia 1.")
    }

    func testResetToOriginalResetsTheCurrentVersionOnly() async throws {
        let second = try makeVersion(exposure: 1, name: "Agencia")
        let third = try makeVersion(exposure: 2, name: "Soft")
        let sidecarBefore = try Data(contentsOf: sidecar)
        XCTAssertEqual(store.image(photo).currentID, third.id)
        // The Original is HIST2's first step, so the reset needs the history kept (in this run's folder).
        let location = EditHistoryLocation.photoshoot("shoot-1", photo: photo, root: folder.deletingLastPathComponent().appending(path: "History"))
        var context = context
        let environment = engine.environment(history: location)
        context.environment = { _ in environment }
        let reset = ResetToOriginal()
        let changed = await reset.reset([raw], context: context, sessions: EditSessions())

        XCTAssertEqual(changed, [raw])
        XCTAssertEqual(EditWords.resetSummary(changed.count, reset.lastVersions), "Reset to Original on 1 photo: Soft 1.", "ALT-PASTE-TARGET")
        XCTAssertEqual(try storedExposure(third.id), 0, "the current version is back to its Original")
        XCTAssertEqual(try storedExposure(second.id), 1)
        XCTAssertEqual(try Data(contentsOf: sidecar), sidecarBefore)
    }
}

// MARK: VC1e

/// F's and click-to-zoom's engine: records what it is asked and gives a small picture.
private actor FullSizeEngine: EditorEngine {
    nonisolated let info = LightTableKit.EngineInfo(version: "test", process: 0)
    nonisolated let key = "test"
    nonisolated let draftsAndRegions = true
    private(set) var edits: [[String]] = []
    private(set) var sidecarFullSize = 0
    func open(_ original: URL) async throws -> PhotoID { PhotoID("p") }
    func settings(of photo: PhotoID) async throws -> String { "{}" }
    func setSettings(_ json: String, of photo: PhotoID) async throws {}
    func setEdits(_ arguments: [String], of photo: PhotoID) async throws { edits.append(arguments) }
    func closePhoto(_ photo: PhotoID) async {}
    func render(_ request: RenderRequest) async throws -> RenderedImage { try await render(request, priority: .editor) }
    func render(_ request: RenderRequest, priority: CLIRenderEngine.Priority) async throws -> RenderedImage {
        RenderedImage(width: 3, height: 2, stride: 12, rgba: Data(count: 24), requestID: request.requestID)
    }
    func develop(_ original: URL, to target: URL, maxPixelSize: Int) async throws {}
    func fullSize(_ original: URL) async throws -> CGImage {
        sidecarFullSize += 1
        return Self.picture
    }
    func fullSize(of photo: PhotoID) async throws -> CGImage { Self.picture }
    func fullSize(of photo: PhotoID, cropTool: Bool) async throws -> CGImage { Self.picture }

    static var picture: CGImage {
        let context = CGContext(data: nil, width: 4, height: 2, bitsPerComponent: 8, bytesPerRow: 16, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return context.makeImage()!
    }
}

extension VersionUITests {
    // Gap 1: F and click-to-zoom with the panel shut draw the card's current version, not version 1.

    func testFullScreenAndZoomDrawTheCardsCurrentVersionWithThePanelShut() async throws {
        let second = try makeVersion(exposure: -1, name: "Agencia")
        let previews = folder.deletingLastPathComponent().appending(path: "Previews", directoryHint: .isDirectory)
        let developed = DevelopedOriginals(engine: GridEngine())
        developed.developDocument = { _, _, _, _ in }
        let key = "5DM03933.CR2"
        await developed.refresh([(key, raw)], in: previews, versions: lookup)
        let document = try XCTUnwrap(developed.shownDocument(key))
        XCTAssertEqual(document, second.edit.document, "the card's version")

        let screen = FullSizeEngine()
        let picture = await FullSizePictures.screenSized(raw, engine: screen, box: FitRenderSize.Box(square: 512), document: document)
        XCTAssertNotNil(picture)
        let screenEdits = await screen.edits
        XCTAssertEqual(screenEdits, [[EditSession.documentFlag, second.edit.document, EditSession.grainFlag, "null"]], "F draws the version's own document (G1d: and its Film Grain, none here)")

        let zoom = FullSizeEngine()
        let full = await FullSizePictures.load(raw, engine: zoom, document: document)
        XCTAssertEqual(full?.size, NSSize(width: 4, height: 2))
        let zoomEdits = await zoom.edits
        let sidecarRenders = await zoom.sidecarFullSize
        XCTAssertEqual(zoomEdits, [[EditSession.documentFlag, second.edit.document, EditSession.grainFlag, "null"]], "zoom draws the version's own document and Film Grain")
        XCTAssertEqual(sidecarRenders, 0, "never the sidecar's picture")

        try store.setCurrent(photo, VersionFile.mainID)
        await developed.refresh([(key, raw)], in: previews, versions: lookup)
        XCTAssertNil(developed.shownDocument(key), "version 1 is the sidecar's, as before")
        let mainZoom = FullSizeEngine()
        _ = await FullSizePictures.load(raw, engine: mainZoom, document: nil)
        let mainEdits = await mainZoom.edits
        let mainSidecar = await mainZoom.sidecarFullSize
        XCTAssertTrue(mainEdits.isEmpty)
        XCTAssertEqual(mainSidecar, 1, "version 1 keeps the sidecar's full-size render")
    }

    // Gap 2: the badge's click is the badge's alone, through the real view and AppKit's own event path (no pointer:
    // events are sent to a transparent window off every screen).

    func testTheBadgesClickCyclesTheVersionAndNeverReachesTheTile() throws {
        _ = NSApplication.shared
        var (tile, badge) = (0, 0)
        let (width, height): (CGFloat, CGFloat) = (220, 260)
        let window = hostedTile(width: width, height: height, versions: ["Main", "Agencia"], tile: { tile += 1 }, badge: { badge += 1 })
        defer { window.close() }
        let picture = width / 1.1
        // Just inside the badge's bottom-right corner (8 points in from the picture area's), in the window's bottom-up points.
        let onBadge = CGPoint(x: width - 8 - 6, y: height - (picture - 8 - 6))
        let onTile = CGPoint(x: width / 2, y: height / 2)

        click(window, at: onBadge)
        XCTAssertEqual(badge, 1, "the badge's click cycles the version")
        XCTAssertEqual(tile, 0, "and the tile's own click does not also fire")
        click(window, at: onTile)
        XCTAssertEqual(tile, 1, "a click elsewhere is the tile's (so the clicks above did arrive)")
        XCTAssertEqual(badge, 1)

        var single = 0
        let one = hostedTile(width: width, height: height, versions: ["Main"], tile: { single += 1 }, badge: { XCTFail("no badge with one version") })
        defer { one.close() }
        click(one, at: onBadge)
        XCTAssertEqual(single, 1, "one version: no badge, the corner is the tile's")
    }

    private func hostedTile(width: CGFloat, height: CGFloat, versions: [String], tile: @escaping () -> Void,
                            badge: @escaping () -> Void) -> NSWindow {
        let view = VersionBadgedTile(action: tile, pictureRatio: 1.1, versions: versions, currentVersion: versions.first, cycleVersion: badge) {
            Color.gray.frame(width: width, height: height)
        }
        // Far off every screen and fully transparent: AppKit delivers clicks only to a window that is ordered in, and this
        // one is never seen and never takes focus (not made key, the app not activated).
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: width, height: height), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        let host = NSHostingView(rootView: view.frame(width: width, height: height))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        window.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        return window
    }

    private func click(_ window: NSWindow, at point: CGPoint) {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            window.sendEvent(event)
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
    }

    // Gap 3: The Develop menu's New Version (no key since VC1d) acts on the photo in the loupe whether the strip is on screen or not.

    func testNewVersionCommandWorksWithNoStripOnScreenAndSavesFirst() async throws {
        let sessions = EditSessions()
        let editor = editor(sessions)
        await editor.open(raw)
        let main = try XCTUnwrap(editor.session)
        main.edit { $0.set(exposure, to: -0.7) }

        // The model only: no VersionStripView is ever made.
        let strip = VersionStrip()
        XCTAssertNil(NewVersionCommand.make(strip: strip, file: raw, editor: editor, mainLastPreset: nil), "nothing shown yet")
        strip.show(raw, place: place)
        XCTAssertNil(NewVersionCommand.make(strip: strip, file: raw, editor: nil, mainLastPreset: nil), "no panel, no command")
        XCTAssertNil(NewVersionCommand.make(strip: strip, file: folder.appending(path: "other.CR2"), editor: editor, mainLastPreset: nil),
                     "only for the photo in the loupe")
        let refused = VersionStrip()
        refused.show(raw, place: nil, refusal: VersionWords.noPhotoshoot)
        XCTAssertNil(NewVersionCommand.make(strip: refused, file: raw, editor: editor, mainLastPreset: nil), "no photoshoot, no command")

        let command = try XCTUnwrap(NewVersionCommand.make(strip: strip, file: raw, editor: editor,
                                                           mainLastPreset: LastPreset(id: "p1", name: "Agencia look")))
        await command.run()

        let id = store.image(photo).currentID
        XCTAssertNotEqual(id, VersionFile.mainID)
        XCTAssertEqual(try storedExposure(id), -0.7, "the copy carries the unsaved edit")
        XCTAssertEqual(FakeVC1cEngine.exposure(SidecarReader.read(sidecar)?.lcSettings), -0.7, "version 1 was saved first")
        XCTAssertEqual(try store.version(photo, id).lastPreset?.name, "Agencia look")
        XCTAssertEqual(editor.session?.version?.id, id, "the panel is on the new version")
        await editor.close()
    }

    // MARK: ALT-SWITCH-KEY: Photo › Version lists the versions, ⌥[ and ⌥] step through them, the strip shows by itself

    func testTheStripShowsItselfOnAPhotoWithTwoOrMoreVersionsOnly() throws {
        let single = VersionStrip()
        single.show(raw, place: place)
        XCTAssertFalse(single.barShown, "one version: hidden until asked for")

        try makeVersion(exposure: -1)
        let strip = VersionStrip()
        strip.show(raw, place: place)
        XCTAssertTrue(strip.barShown, "two versions: shown on arrival")
        strip.barShown = false
        strip.show(raw, place: place)
        XCTAssertFalse(strip.barShown, "hidden by hand (or by a brush) stays hidden on the same photo")
        XCTAssertEqual(store.image(photo).versions.count, 1, "showing it makes no copy")
    }

    func testPreviousAndNextVersionWrapThroughTheStripsOrderAndSwitch() async throws {
        let strip = VersionStrip()
        strip.show(raw, place: place)
        XCTAssertNil(strip.neighbour(1), "one version: nothing to step to")
        XCTAssertNil(strip.neighbour(-1))

        let second = try makeVersion(exposure: -1)
        let third = try makeVersion(exposure: 2)
        strip.reload()
        XCTAssertEqual(strip.currentID, third.id)
        XCTAssertEqual(strip.neighbour(1), VersionFile.mainID, "next from the last wraps to version 1, as the grid's badge")
        XCTAssertEqual(strip.neighbour(-1), second.id)

        await strip.select(strip.neighbour(1)!, editor: nil)
        XCTAssertEqual(store.image(photo).currentID, VersionFile.mainID)
        XCTAssertEqual(strip.neighbour(-1), third.id, "previous from version 1 wraps to the last")
        await strip.select(strip.neighbour(1)!, editor: nil)
        XCTAssertEqual(store.image(photo).currentID, second.id)
    }

    func testThePhotoMenusVersionListTicksTheOneShownAndCarriesTheKeys() throws {
        var picked: [String] = []
        let menu = PhotoMenuCommands.version(duplicate: {}, rename: {}, delete: {}, newFromOriginal: {}, deleted: [],
                                             versions: [("Main", false, { picked.append("Main") }), ("Agencia", true, { picked.append("Agencia") })],
                                             previous: { picked.append("previous") }, next: { picked.append("next") })
        XCTAssertEqual(menu.map(\.title), ["Main", "Agencia", VersionStripWords.previousVersion, VersionStripWords.nextVersion,
                                           VersionStripWords.duplicate, VersionStripWords.rename, VersionStripWords.delete,
                                           VersionStripWords.newFromOriginal, VersionStripWords.deletedVersions])
        XCTAssertEqual(menu.prefix(2).map(\.checked), [false, true], "the version shown is ticked")
        XCTAssertEqual(menu[2].key, VersionSwitchKey.previous)
        XCTAssertEqual(menu[3].key, VersionSwitchKey.next)
        XCTAssertTrue(menu[2].startsGroup && menu[4].startsGroup)
        menu.prefix(4).forEach { $0.run?() }
        XCTAssertEqual(picked, ["Main", "Agencia", "previous", "next"])

        let typing = PhotoMenuCommands.version(duplicate: nil, rename: nil, delete: nil, newFromOriginal: nil, deleted: [],
                                               versions: [("Main", true, nil)], keys: false)
        XCTAssertNil(typing[1].key, "no key while a field is being typed in, so ⌥[ still types there")
        XCTAssertNil(typing[1].run, "one version: Previous and Next greyed")
        XCTAssertEqual(PhotoMenuCommands.version(duplicate: nil, rename: nil, delete: nil, newFromOriginal: nil, deleted: []).first?.title,
                       VersionStripWords.duplicate, "the strip's own chip menu is unchanged")
    }

    /// Every menu key in the app's source, as (key, modifiers): the version keys clash with none of them, nor with the brush keys.
    func testTheVersionKeysClashWithNoOtherKey() throws {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let pattern = try NSRegularExpression(pattern: #"keyboardShortcut\("(.)"(?:, modifiers: ([^)]*))?\)"#)
        var taken: [String] = []
        let files = FileManager.default.enumerator(at: repo.appending(path: "LightTable"), includingPropertiesForKeys: nil)!
        for case let file as URL in files where file.pathExtension == "swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                let key = String(text[Range(match.range(at: 1), in: text)!])
                let modifiers = Range(match.range(at: 2), in: text).map { String(text[$0]) } ?? ".command"
                let set = ["command", "option", "shift", "control"].filter { modifiers.contains($0) }
                taken.append(key + "+" + set.joined(separator: "+"))
            }
        }
        XCTAssertTrue(taken.contains("[+command"), "the scan finds Back (⌘[): \(taken)")
        XCTAssertTrue(taken.contains("[+command+option"), "and the galleries (⌥⌘[)")
        for shortcut in [VersionSwitchKey.previous, VersionSwitchKey.next] {
            XCTAssertEqual(shortcut.modifiers, .option)
            XCTAssertFalse(taken.contains(String(shortcut.key.character) + "+option"), "⌥\(shortcut.key.character) is the version key's alone")
        }
        XCTAssertNotEqual(VersionSwitchKey.previous, VersionSwitchKey.next)
        XCTAssertEqual(NewVersionCommand.key, nil, "New Version stays keyless")
        // ⌥[ and ⌥] type “ and ‘ on a US layout: never a brush key (those take the bare brackets only).
        XCTAssertNil(BrushKey.of("\u{201C}"))
        XCTAssertNil(BrushKey.of("\u{2018}"))
    }
}
