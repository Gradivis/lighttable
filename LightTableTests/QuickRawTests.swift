//
//  QuickRawTests.swift
//  LightTableTests
//
//  QUICK-RAW: a RAW opened from Finder in no gallery goes to its own Quick RAW window,
//  its edit is `<stem>.xmp` beside it, nothing is copied and no photoshoot is made; a photoshoot's RAW opens that
//  photoshoot's edit (the same sidecar and session); Export asks into the RAW's own folder, never over a file, and the
//  sheet keeps its last choices. Fake folders, bytes and engine under a unique temporary folder; nothing is deleted.
//

import AppKit
import LightTableKit
import XCTest

@MainActor
final class QuickRawTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    private let catalogue = ControlCatalogue([
        Control(id: "light.exposure", label: "Exposure", section: "light", min: -5, max: 5, defaultValue: 0, step: 0.01, decimals: 2, track: "centered"),
    ])
    private var exposure: Control { catalogue["light.exposure"]! }

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableQuickRaw/\(UUID().uuidString)", directoryHint: .isDirectory)
        for folder in ["Photography/IL", "Bench", "Desktop/Loose", "Gallery", "Settings", "Out"] {
            try fm.createDirectory(at: root.appending(path: folder), withIntermediateDirectories: true)
        }
    }

    private func library() -> Library {
        let registry = PersonaRegistry(folder: root.appending(path: "Settings/Registry-\(UUID().uuidString)"), keys: KeyStore.memory().store)
        var p = registry.add(name: "Intrepid Libertine", id: "intrepid-libertine")
        p.finalsFolder = FolderRef(root.appending(path: "Photography/IL"))
        p.photoDumpFolder = FolderRef(root.appending(path: "Bench"))
        registry.update(p)
        let library = Library(persist: false, showDemo: false, personas: registry,
                              places: StoragePlaces(folder: root.appending(path: "Settings/\(UUID().uuidString)")))
        library.artemisWorkbenchPlace = { _ in nil }
        return library
    }

    private func photo(_ path: String, seed: Int = 1) throws -> URL {
        let url = root.appending(path: path)
        try Data((0..<(20_000 + seed)).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ seed) }).write(to: url)
        return url
    }

    private func names(_ folder: String) -> [String] { ((try? fm.contentsOfDirectory(atPath: root.appending(path: folder).path)) ?? []).sorted() }

    /// The Quick RAW window's editor for `file`: QuickRaw's binding (history, version) over the fake engine.
    private func editor(_ file: URL, in library: Library, sessions: EditSessions, bridge: FakeEditBridge) -> LoupeEditor {
        let bound = QuickRaw.binding(for: file, in: library)
        var environment = bridge.environment
        environment.history = bound.history
        let (catalogue, env) = (catalogue, environment)
        return LoupeEditor(sessions: sessions,
                           context: LoupeEditor.Context(catalogue: { catalogue }, environment: { _ in env }, confirmLightroom: { true },
                                                        version: bound.version),
                           presets: EditPresetPanel(list: { EditPresetListing() }),
                           preference: EditPanelPreference(load: { false }, save: { _ in }),
                           favouritesStore: FavouritesStore(load: { nil }, save: { _ in }, keepUnreadable: { _ in }),
                           panelOrderStore: PreferencesStore(folder: nil))
    }

    // MARK: Which files open in a Quick RAW window

    func testEveryRawGoesToQuickRawNeverTheMainWindow() throws {
        let loose = try photo("Desktop/Loose/IMG_0001.CR2")
        let raf = try photo("Desktop/Loose/DSCF0001.RAF")
        let inGallery = try photo("Gallery/IMG_0002.CR2")
        let jpeg = try photo("Desktop/Loose/IMG_0003.jpg")
        let missing = root.appending(path: "Desktop/Loose/IMG_0004.CR2")
        let folder = root.appending(path: "Desktop/Loose", directoryHint: .isDirectory)
        let (quick, rest) = QuickRaw.split([loose, raf, inGallery, jpeg, missing, folder])
        XCTAssertEqual(quick, [loose, raf, inGallery], "a gallery's RAW too: the main window only when he asks")
        XCTAssertEqual(rest, [jpeg, missing, folder], "other photos and non-files go as before")
        // Dropped on a Quick RAW window: each RAW gets a window of its own; nothing else is taken.
        XCTAssertEqual(QuickRaw.dropped([jpeg, loose, folder, raf]), [loose, raf])
        XCTAssertEqual(QuickRaw.dropped([jpeg]), [])
    }

    func testTheStripIsOneSessionQueueLaterRawsJoinItAndAreSelected() throws {
        let queue = QuickRawQueue()
        let first = try photo("Desktop/Loose/IMG_0001.CR2")
        let second = try photo("Desktop/Loose/DSCF0001.RAF")
        let jpeg = try photo("Desktop/Loose/IMG_0003.jpg")
        XCTAssertFalse(queue.add([jpeg]), "no RAW: nothing opens")
        XCTAssertTrue(queue.add([first]))
        XCTAssertEqual(queue.files, [first.standardizedFileURL])
        XCTAssertEqual(queue.selected, first.standardizedFileURL)
        let revision = queue.revision
        XCTAssertTrue(queue.add([second, jpeg]), "a later open, Dock drop or window drop")
        XCTAssertEqual(queue.files, [first, second].map(\.standardizedFileURL), "appended, never a second window")
        XCTAssertEqual(queue.selected, second.standardizedFileURL, "the new one is shown")
        XCTAssertGreaterThan(queue.revision, revision)
        XCTAssertTrue(queue.add([first]))
        XCTAssertEqual(queue.files.count, 2, "a photo already in the strip is selected again, not added twice")
        XCTAssertEqual(queue.selected, first.standardizedFileURL)

        // Edits made here and not exported are what the close question counts.
        queue.edited(first)
        queue.edited(second)
        queue.edited(jpeg)
        XCTAssertEqual(queue.unexported, [first, second].map(\.standardizedFileURL).reduce(into: Set()) { $0.insert($1) })
        XCTAssertTrue(queue.isUnexported(key: Originals.key(first.standardizedFileURL, in: QuickRawQueue.root)))
        queue.exported([first])
        XCTAssertEqual(queue.unexported, [second.standardizedFileURL])
        XCTAssertEqual(QuickRaw.closeMessage(1), "1 photo has edits made here that were not exported. The edits are kept in each RAW's sidecar.")

        // Closing the window: nothing kept.
        queue.clear()
        XCTAssertEqual(queue.files, [])
        XCTAssertNil(queue.selected)
        XCTAssertTrue(queue.unexported.isEmpty)
    }

    func testExportAllTakesTheWholeStripUnderTheSameGuard() throws {
        let library = library()
        let a = try photo("Desktop/Loose/IMG_0001.CR2")
        let b = try photo("Gallery/IMG_0002.CR2")
        let ask = QuickRaw.exportAsk(for: [a, b], in: library)
        XCTAssertEqual(ask.files, [a, b])
        XCTAssertTrue(ask.quickRaw)
        XCTAssertNil(ask.finalsDefault, "never a RAW's own folder preset")
        XCTAssertEqual(ask.startFolder, a.deletingLastPathComponent())
    }

    func testAColdLaunchOnlyForRawsHidesTheMainWindowFromItsFirstFrame() throws {
        let raw = try photo("Desktop/Loose/IMG_0001.CR2")
        let raf = try photo("Desktop/Loose/DSCF0001.RAF")
        let jpeg = try photo("Desktop/Loose/IMG_0003.jpg")
        XCTAssertTrue(QuickRaw.hidesMainAtLaunch([(urls: [raw], copyLoose: false)]))
        XCTAssertTrue(QuickRaw.hidesMainAtLaunch([(urls: [raw], copyLoose: false), (urls: [raf], copyLoose: false)]))
        XCTAssertFalse(QuickRaw.hidesMainAtLaunch([]), "a plain launch shows the main window")
        XCTAssertFalse(QuickRaw.hidesMainAtLaunch([(urls: [raw, jpeg], copyLoose: false)]), "another photo opens in the main window")
        XCTAssertFalse(QuickRaw.hidesMainAtLaunch([(urls: [raw], copyLoose: true)]), "the Services item goes to Randoms in the main window")
        XCTAssertFalse(QuickRaw.hidesMainAtLaunch([(urls: [root.appending(path: "Desktop/Loose/gone.CR2")], copyLoose: false)]))
    }

    // MARK: A loose RAW

    func testALooseRawIsEditedIntoItsOwnSidecarWithNothingCopiedAndNoPhotoshoot() async throws {
        let library = library()
        let raw = try photo("Desktop/Loose/IMG_0001.CR2")
        let before = try Data(contentsOf: raw)
        let bound = QuickRaw.binding(for: raw, in: library)
        XCTAssertNil(bound.photoshoot)
        XCTAssertNil(bound.version, "version 1: the sidecar")
        let history = await bound.history(raw)
        XCTAssertEqual(history, EditHistoryLocation.loose(raw), "History/Loose, not a photoshoot's")

        let bridge = FakeEditBridge()
        let panel = editor(raw, in: library, sessions: EditSessions(), bridge: bridge)
        await panel.open(raw)
        let session = try XCTUnwrap(panel.session)
        session.edit { $0.set(exposure, to: 1.25) }
        await session.flush()
        XCTAssertEqual(session.saving, .saved)
        let sidecar = root.appending(path: "Desktop/Loose/IMG_0001.xmp")
        XCTAssertEqual(session.createdSidecar, sidecar, "<stem>.xmp beside the RAW")
        XCTAssertEqual(SidecarReader.read(sidecar)?.lcSettings, FakeEditBridge.json(["light.exposure": 1.25]))
        XCTAssertEqual(names("Desktop/Loose"), ["IMG_0001.CR2", "IMG_0001.xmp"])
        XCTAssertEqual(try Data(contentsOf: raw), before, "the RAW is only read")
        XCTAssertEqual(names("Bench"), [], "nothing copied to the RAW Workbench")
        XCTAssertTrue(library.photoshoots.isEmpty, "no photoshoot made")

        // Opened again (a second double-click after the window closed): the same sidecar is updated, never made again.
        let again = editor(raw, in: library, sessions: EditSessions(), bridge: FakeEditBridge())
        await again.open(raw)
        let reopened = try XCTUnwrap(again.session)
        reopened.edit { $0.set(exposure, to: 2) }
        await reopened.flush()
        XCTAssertEqual(reopened.saving, .saved)
        XCTAssertNil(reopened.createdSidecar, "update, not create")
        XCTAssertEqual(SidecarReader.read(sidecar)?.lcSettings, FakeEditBridge.json(["light.exposure": 2]))
        XCTAssertEqual(names("Desktop/Loose"), ["IMG_0001.CR2", "IMG_0001.xmp", "IMG_0001.xmp.bak"])
    }

    // MARK: A photoshoot's RAW

    func testAPhotoshootsRawOpensThatPhotoshootsEditAndSession() async throws {
        let library = library()
        let source = try photo("Desktop/Loose/IMG_0005.CR2")
        let (shoot, _) = try await OpenInRandoms.copy([source], into: library)
        await library.ingestJob(for: shoot)?.finished()
        let workbench = try XCTUnwrap(library.originalsFolder(of: shoot))
        let raw = try XCTUnwrap(fm.enumerator(at: workbench, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL }
            .first { $0.lastPathComponent == "IMG_0005.CR2" })

        XCTAssertEqual(QuickRaw.photoshoot(holding: raw, in: library)?.id, shoot.id)
        XCTAssertNil(QuickRaw.photoshoot(holding: source, in: library), "the copied-from file is not the photoshoot's")
        let bound = QuickRaw.binding(for: raw, in: library)
        XCTAssertEqual(bound.photoshoot?.id, shoot.id)
        XCTAssertNotNil(bound.version, "the photoshoot's current version")
        let history = await bound.history(raw)
        XCTAssertEqual(history?.folder.lastPathComponent, shoot.record.id, "the photoshoot's history, not History/Loose")

        // The main window's editor and the Quick RAW window's share one session: the same sidecar, never a conflict.
        let sessions = EditSessions(), bridge = FakeEditBridge()
        let main = editor(raw, in: library, sessions: sessions, bridge: bridge)
        let quick = editor(raw, in: library, sessions: sessions, bridge: bridge)
        await main.open(raw)
        await quick.open(raw)
        XCTAssertTrue(try XCTUnwrap(main.session) === quick.session)

        XCTAssertEqual(QuickRaw.exportAsk(for: [raw], in: library), library.makeExportRequest(files: [raw], of: shoot),
                       "the photoshoot's own export: its RAW Workbench is never written into")
    }

    // MARK: Export

    private func exportModel(_ ask: ExportAsk, preferences: PreferencesStore) -> ExportSheetModel {
        ExportSheetModel(request: ask, preferences: preferences, year: 2031,
                         runner: { original, folder, settings, metadata, _ in
                             let target = folder.appending(path: original.deletingPathExtension().lastPathComponent + "." + settings.format.fileExtension)
                             return await FakeFinalExporter().export(original, to: target, expecting: nil, metadata: metadata)
                         }, pixels: { _ in (6_000, 4_000) }, calibrator: { _, _ in nil }, planDelay: .zero,
                         remembersIn: ask.finalsPlace?.shootFolder)
    }

    func testExportAsksForAFolderNeverTheRawsOwnNeverOverwritesAndKeepsTheLastChoices() async throws {
        let library = library()
        let raw = try photo("Desktop/Loose/IMG_0001.CR2")
        let out = root.appending(path: "Out", directoryHint: .isDirectory)
        _ = try photo("Out/IMG_0001.jpg", seed: 2)
        let ask = QuickRaw.exportAsk(for: [raw], in: library)
        XCTAssertEqual(ask.files, [raw])
        XCTAssertTrue(ask.quickRaw)
        XCTAssertNil(ask.persona)
        XCTAssertNil(ask.finalsPlace, "no photoshoot's finals record")
        XCTAssertEqual(ask.startFolder, raw.deletingLastPathComponent(), "the picker opens beside the RAW")

        let preferences = PreferencesStore(folder: nil)
        let first = exportModel(ask, preferences: preferences)
        XCTAssertNil(first.destination, "nothing chosen yet: the sheet asks")
        // The export write guard: never into the RAW's own folder.
        first.chooseDestination(raw.deletingLastPathComponent())
        await first.settled()
        XCTAssertNil(first.plan.first?.target)
        XCTAssertTrue(first.plan.first?.refusal?.contains("holds originals") == true, first.plan.first?.refusal ?? "-")

        first.chooseDestination(out)
        await first.settled()
        XCTAssertEqual(first.plan.first?.target?.lastPathComponent, "IMG_0001-2.jpg",
                       "a name that exists gets a number (\(first.plan.first?.refusal ?? "-"))")
        first.fullSize = false
        first.longEdgeText = "3000"
        first.quality = 90
        await first.run()

        let second = exportModel(QuickRaw.exportAsk(for: [raw], in: library), preferences: preferences)
        XCTAssertFalse(second.fullSize)
        XCTAssertEqual(second.longEdge, 3000)
        XCTAssertEqual(second.quality, 90)
        XCTAssertEqual(second.destination?.standardizedFileURL.path, out.standardizedFileURL.path, "the folder last chosen")
        XCTAssertEqual(exportModel(ExportAsk(files: [raw], persona: "someone"), preferences: preferences).longEdge, nil,
                       "another export (not Quick RAW) reads none of the choices")
    }
}
