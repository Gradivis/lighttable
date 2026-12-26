//
//  BulkEditPanelTests.swift
//  LightTableTests
//
//  BE2: the Info panel's bulk editor from its view model's side. Synthetic files only (a few bytes named .jpg, never a
//  photo), all in the test's own temporary folder; no model runs, no window.
//

import SwiftUI
import XCTest

@MainActor
final class BulkEditPanelTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    private var library: Library!
    private var captions: FinalsCaptions!
    private var shoot: Photoshoot!

    private struct NoModel: PhotoDescriber {
        var model: String { "none" }
        func unavailable() async -> String? { "No model in tests." }
        func describe(_ photo: URL) async throws -> GeneratedCaption { throw AnalysisProblem(reason: "No model in tests.") }
    }

    private struct Idle: IdleGate { func waitUntilIdle() async {} }

    override func setUp() async throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableBE2-\(UUID().uuidString)", directoryHint: .isDirectory)
        let settings = root.appending(path: "Settings")
        library = Library(persist: false, showDemo: false, personas: PersonaRegistry(folder: settings, keys: KeyStore.memory().store),
                          places: StoragePlaces(folder: settings))
        captions = FinalsCaptions(indexURL: root.appending(path: "Support/analysis.json"), describer: NoModel(), vision: NoVision(), gate: Idle(), pause: .zero)
        shoot = try await makeShoot("Shoot")
        captions.places = { [root] in
            AnalysisPlaces(folders: ["Shoot", "Twin"].map { name in
                let folder = root!.appending(path: name, directoryHint: .isDirectory)
                return .init(finals: folder.appending(path: "Finals", directoryHint: .isDirectory), store: folder, shoot: folder)
            })
        }
    }

    // MARK: Fixtures

    private func makeShoot(_ name: String) async throws -> Photoshoot {
        let folder = root.appending(path: name, directoryHint: .isDirectory)
        try fm.createDirectory(at: folder.appending(path: "Finals"), withIntermediateDirectories: true)
        let made = Photoshoot(folder: folder, record: PhotoshootRecord(json: ["id": "shoot-be2", "name": "Shoot"]))
        await library.reloadPicks(of: made)
        return made
    }

    private func finals(_ shoot: Photoshoot) -> URL { shoot.folder.appending(path: "Finals", directoryHint: .isDirectory) }
    private func analysisFile(_ shoot: Photoshoot) -> URL { shoot.folder.appending(path: ShootAnalysis.fileName) }
    private func picksFile(_ shoot: Photoshoot) -> URL { shoot.folder.appending(path: PhotoshootPicks.fileName) }

    private func final(_ name: String, caption: String = "", keywords: [String] = [], suggested: Suggestions? = nil,
                       in shoot: Photoshoot? = nil) throws -> URL {
        let shoot = shoot ?? self.shoot!
        let url = finals(shoot).appending(path: name)
        try Data("not a photo".utf8).write(to: url)
        if !caption.isEmpty || !keywords.isEmpty || suggested != nil {
            try ShootAnalysis.update(analysisFile(shoot)) { file in
                file.set(Caption(description: caption, keywords: keywords, descriptionSource: caption.isEmpty ? nil : .user,
                                 keywordsSource: keywords.isEmpty ? nil : .user, suggested: suggested), final: name, raw: nil)
            }
        }
        return url
    }

    private func stored(_ name: String) -> Caption {
        ShootAnalysis.load(analysisFile(shoot))?.entry(final: name, raw: nil) ?? Caption()
    }

    private func panel(_ photos: [URL], in shoot: Photoshoot? = nil) -> BulkEditPanel {
        let shoot = shoot ?? self.shoot!
        let (library, folder, adapter) = (library!, finals(shoot), BulkCaptionAdapter(captions: captions))
        return BulkEditPanel {
            BulkEditSession(photos: photos, in: folder, side: .finals, shoot: shoot, library: library, analysis: adapter)
        }
    }

    private func suggestion(_ value: String) -> Suggested<String> { Suggested(value: value, model: "test", date: "2026-12-05") }

    private func rating(_ key: String) -> Int { library.ratings(.finals, of: shoot)[key] ?? 0 }

    // MARK: Shown

    func testDifferingValuesShowMixedAndSomePhotosKeywordsShowPartial() async throws {
        let a = try final("A.jpg", caption: "Sea", keywords: ["sea", "beach"])
        let b = try final("B.jpg", caption: "Rocks", keywords: ["sea"])
        try await library.mark(["A.jpg"], .rating(2), side: .finals, in: shoot).value
        try await library.mark(["A.jpg"], .content(.nudity, true), side: .finals, in: shoot).value
        try await library.mark(["A.jpg", "B.jpg"], .content(.sexual, true), side: .finals, in: shoot).value

        let mixed = panel([a, b])
        XCTAssertEqual(mixed.count, 2)
        XCTAssertEqual(mixed.captionPlaceholder, BulkEditPanel.mixed)
        XCTAssertEqual(mixed.captionDraft, "", "a Mixed description shows empty, Mixed as its placeholder")
        XCTAssertNil(mixed.stars, "stars differ")
        XCTAssertNil(mixed.flag(.nudity))
        XCTAssertEqual(mixed.flag(.sexual), true)
        XCTAssertEqual(mixed.flag(.explicit), false)
        XCTAssertEqual(mixed.keywords, [BulkKeyword(word: "sea", count: 2, partial: false), BulkKeyword(word: "beach", count: 1, partial: true)])
        XCTAssertFalse(mixed.hasChanges)

        let c = try final("C.jpg", caption: "Sea")
        let agreed = panel([a, c])
        XCTAssertEqual(agreed.captionDraft, "Sea")
        XCTAssertNotEqual(agreed.captionPlaceholder, BulkEditPanel.mixed)
    }

    // MARK: Only touched fields are written

    func testSaveWritesOnlyTheFieldsTouched() async throws {
        let a = try final("A.jpg", caption: "One", keywords: ["sea"])
        let b = try final("B.jpg", caption: "Two", keywords: ["rock"])
        let undo = UndoManager()
        undo.groupsByEvent = false

        let edit = panel([a, b])
        edit.captionDraft = "   "
        XCTAssertFalse(edit.hasChanges, "a Mixed description left empty is no edit")
        edit.setStars(4)
        let analysisBefore = try Data(contentsOf: analysisFile(shoot))
        edit.save(undo: undo)
        await edit.running?.value
        XCTAssertEqual(try Data(contentsOf: analysisFile(shoot)), analysisBefore, "stars only: analysis.json byte for byte")
        XCTAssertEqual(rating("A.jpg"), 4)
        XCTAssertEqual(rating("B.jpg"), 4)
        XCTAssertNil(edit.note)
        XCTAssertFalse(edit.hasChanges, "the panel reads the photos again after a save")
        XCTAssertEqual(edit.stars, 4)

        let picksBefore = try Data(contentsOf: picksFile(shoot))
        edit.captionDraft = "Both"
        edit.save(undo: undo)
        await edit.running?.value
        XCTAssertEqual(try Data(contentsOf: picksFile(shoot)), picksBefore, "description only: picks.json byte for byte")
        XCTAssertEqual(stored("A.jpg").description, "Both")
        XCTAssertEqual(stored("A.jpg").keywords, ["sea"])
        XCTAssertEqual(stored("B.jpg").keywords, ["rock"])
        XCTAssertEqual(edit.captionDraft, "Both")
    }

    // MARK: The note after a save

    func testAPhotoChangedUnderneathIsNamedInOneLine() async throws {
        let a = try final("A.jpg", keywords: ["sea"])
        let b = try final("B.jpg", keywords: ["sea"])
        let edit = panel([a, b])
        edit.keywordDraft = "beach"
        edit.addKeywords()
        try ShootAnalysis.update(analysisFile(shoot)) { file in
            file.set(Caption(keywords: ["sea", "wave"], keywordsSource: .generated, model: "idle"), final: "B.jpg", raw: nil)
        }

        edit.save(undo: nil)
        await edit.running?.value
        let note = try XCTUnwrap(edit.note)
        XCTAssertTrue(note.contains("B.jpg"), note)
        XCTAssertFalse(note.contains("A.jpg"), note)
        XCTAssertFalse(note.contains("\n"))
        XCTAssertEqual(stored("A.jpg").keywords, ["sea", "beach"])
        XCTAssertEqual(stored("B.jpg").keywords, ["sea", "wave"])
    }

    func testTheNoteNamesSkippedUnreadableAndFailedPhotos() {
        let files = ["x/B.jpg": URL(fileURLWithPath: "/S/Finals/x/B.jpg"), "C.jpg": URL(fileURLWithPath: "/S/Finals/C.jpg")]
        var report = BulkReport(written: ["A.jpg"], changedUnderneath: ["x/B.jpg"])
        XCTAssertEqual(BulkEditPanel.note(report, unreadable: ["C.jpg"], files: files),
                       "Skipped B.jpg: changed since this edit opened. Skipped C.jpg: analysis.json couldn't be read.")
        report.changedUnderneath = []
        report.failures = ["D.jpg: The disk is full."]
        XCTAssertEqual(BulkEditPanel.note(report, unreadable: [], files: files), "D.jpg: The disk is full.")
        XCTAssertNil(BulkEditPanel.note(BulkReport(written: ["A.jpg"]), unreadable: [], files: files))
    }

    // MARK: Undo

    func testOneSaveIsOneUndoStepAndItsRedo() async throws {
        let a = try final("A.jpg", caption: "One", keywords: ["sea", "boat"])
        let b = try final("B.jpg", caption: "Two")
        try await library.mark(["B.jpg"], .content(.explicit, true), side: .finals, in: shoot).value
        let undo = UndoManager()
        undo.groupsByEvent = false

        let edit = panel([a, b])
        edit.captionDraft = "Both"
        edit.removeKeyword("boat")
        edit.setStars(5)
        edit.toggle(.nudity)
        edit.save(undo: undo)
        await edit.running?.value
        XCTAssertTrue(undo.canUndo)
        XCTAssertEqual(undo.undoActionName, BulkEditPanel.undoName)

        undo.undo()
        await edit.running?.value
        XCTAssertFalse(undo.canUndo, "the whole bulk edit was one step")
        XCTAssertEqual(stored("A.jpg").description, "One")
        XCTAssertEqual(stored("A.jpg").keywords, ["sea", "boat"])
        XCTAssertEqual(stored("B.jpg").description, "Two")
        XCTAssertEqual(rating("A.jpg"), 0)
        XCTAssertEqual(rating("B.jpg"), 0)
        XCTAssertEqual(library.content(.finals, of: shoot)["A.jpg"] ?? [], [])
        XCTAssertEqual(library.content(.finals, of: shoot)["B.jpg"], ["explicit"])

        XCTAssertTrue(undo.canRedo)
        undo.redo()
        await edit.running?.value
        XCTAssertEqual(stored("A.jpg").description, "Both")
        XCTAssertEqual(stored("A.jpg").keywords, ["sea"])
        XCTAssertEqual(rating("B.jpg"), 5)
        XCTAssertEqual(library.content(.finals, of: shoot)["B.jpg"], ["explicit", "nudity"])
    }

    /// CRASH-UNDO (alpha 177): the view makes a new panel whenever the checked photos change, so the panel that saved
    /// is let go while its step waits on the window's stack. Undo, undo after that must not reach a freed target.
    func testUndoAfterThePanelIsReplacedStillPutsThePhotosBack() async throws {
        let a = try final("A.jpg", caption: "One")
        let b = try final("B.jpg", caption: "Two")
        let c = try final("C.jpg", caption: "Three")
        var undo: UndoManager? = UndoManager()
        undo?.groupsByEvent = false
        weak var manager = undo

        weak var first: BulkEditPanel?
        do {
            let edit = panel([a, b])
            first = edit
            edit.setStars(3)
            edit.save(undo: undo)
            await edit.running?.value
        }
        XCTAssertNotNil(first, "only the undo step holds the first panel now")
        let second = panel([b, c])
        second.captionDraft = "Renamed"
        second.save(undo: undo)
        await second.running?.value
        XCTAssertEqual(stored("C.jpg").description, "Renamed")

        undo?.undo()
        await second.running?.value
        XCTAssertEqual(stored("C.jpg").description, "Three")
        undo?.undo()
        await first?.running?.value
        XCTAssertEqual(rating("A.jpg"), 0)
        XCTAssertEqual(rating("B.jpg"), 0)
        XCTAssertEqual(undo?.canUndo, false)
        XCTAssertEqual(undo?.canRedo, true)

        autoreleasepool { undo = nil }
        XCTAssertNil(manager, "a step does not keep its undo manager alive")
        XCTAssertNil(first, "nothing but the step held it: as the target it would have been freed under the stack")
    }

    /// The Undo of an earlier panel's Save runs on the panel on screen when it shows any of those photos: its note
    /// shows there, edits not saved yet stay, and a Save made meanwhile queues behind it instead of being dropped.
    func testAnUndoOfAnEarlierPanelReportsOnThePanelOnScreenKeepsItsEditsAndQueuesItsSave() async throws {
        let a = try final("A.jpg", caption: "One")
        let b = try final("B.jpg", caption: "Two")
        let c = try final("C.jpg", caption: "Three")
        let undo = UndoManager()
        undo.groupsByEvent = false
        defer { BulkEditPanel.shown = nil }

        do {
            let edit = panel([a, b])
            edit.setStars(3)
            edit.save(undo: undo)
            await edit.running?.value
        }
        try await library.mark(["A.jpg"], .rating(5), side: .finals, in: shoot).value
        let onScreen = panel([b, c])
        BulkEditPanel.shown = onScreen
        onScreen.captionDraft = "Meanwhile"

        undo.undo()
        XCTAssertTrue(onScreen.busy, "the undo runs on the panel on screen")
        await onScreen.running?.value
        let note = try XCTUnwrap(onScreen.note)
        XCTAssertTrue(note.contains("A.jpg"), note)
        XCTAssertEqual(rating("A.jpg"), 5, "changed since the save: left alone")
        XCTAssertEqual(rating("B.jpg"), 0)
        XCTAssertEqual(onScreen.captionDraft, "Meanwhile", "the undo kept the edit not saved yet")
        XCTAssertTrue(onScreen.hasChanges)

        undo.redo()
        XCTAssertTrue(onScreen.busy, "the redo is in flight")
        onScreen.save(undo: nil)
        await onScreen.running?.value
        XCTAssertEqual(stored("C.jpg").description, "Meanwhile", "the Save queued behind the redo and ran")
        XCTAssertEqual(rating("B.jpg"), 3, "the redo ran first")
        XCTAssertFalse(onScreen.busy)
    }

    /// An Undo onto a panel with edits not saved yet reads the photos it wrote again, so a later Save of another field
    /// (here another flag) is not refused as changed since the edit opened.
    func testAfterAnUndoOntoUnsavedEditsTheirSaveStillWritesThosePhotos() async throws {
        let a = try final("A.jpg")
        let b = try final("B.jpg")
        let c = try final("C.jpg")
        let undo = UndoManager()
        undo.groupsByEvent = false
        defer { BulkEditPanel.shown = nil }

        do {
            let edit = panel([a, b])
            edit.toggle(.sexual)
            edit.save(undo: undo)
            await edit.running?.value
        }
        XCTAssertEqual(library.content(.finals, of: shoot)["B.jpg"], ["sexual"])
        let onScreen = panel([b, c])
        BulkEditPanel.shown = onScreen
        onScreen.toggle(.nudity)

        undo.undo()
        await onScreen.running?.value
        XCTAssertEqual(library.content(.finals, of: shoot)["B.jpg"] ?? [], [])
        XCTAssertTrue(onScreen.hasChanges, "the edit not saved yet stays")

        onScreen.save(undo: nil)
        await onScreen.running?.value
        XCTAssertNil(onScreen.note)
        XCTAssertEqual(library.content(.finals, of: shoot)["B.jpg"], ["nudity"])
        XCTAssertEqual(library.content(.finals, of: shoot)["C.jpg"], ["nudity"])
    }

    /// A panel on screen that shows none of the step's photos is left alone.
    func testAnUndoLeavesAPanelOnScreenForOtherPhotosAlone() async throws {
        let a = try final("A.jpg", caption: "One")
        let b = try final("B.jpg", caption: "Two")
        let c = try final("C.jpg", caption: "Three")
        let d = try final("D.jpg", caption: "Four")
        let undo = UndoManager()
        undo.groupsByEvent = false
        defer { BulkEditPanel.shown = nil }

        let edit = panel([a, b])
        edit.setStars(3)
        edit.save(undo: undo)
        await edit.running?.value
        let other = panel([c, d])
        BulkEditPanel.shown = other

        undo.undo()
        XCTAssertFalse(other.busy)
        await edit.running?.value
        XCTAssertNil(other.note)
        XCTAssertEqual(rating("A.jpg"), 0)
    }

    // MARK: Flags: the single photo's path

    /// The single edit (the loupe's and the grid's) is Library.mark into picks.json and leaves gallery.json alone
    ///; the bulk edit must leave the same files byte for byte.
    func testBulkFlagsLeaveTheSameFilesAsTheSingleEdit() async throws {
        let twin = try await makeShoot("Twin")
        let gallery = Data(#"{"contract_version":1,"photos":{"A.jpg":{"rating":2}}}"#.utf8)
        var twinPhotos: [URL] = []
        for made in [shoot!, twin] {
            try fm.createDirectory(at: made.folder.appending(path: "Gallery"), withIntermediateDirectories: true)
            try gallery.write(to: made.folder.appending(path: "Gallery/\(Gallery.sidecarName)"))
            twinPhotos = try ["A.jpg", "B.jpg"].map { try final($0, in: made) }
        }

        for key in ["A.jpg", "B.jpg"] {
            for flag in [ContentFlag.nudity, .sexual] {
                try await library.mark([key], .content(flag, true), side: .finals, in: shoot).value
            }
        }
        let bulk = panel(twinPhotos, in: twin)
        bulk.toggle(.nudity)
        bulk.toggle(.sexual)
        bulk.save(undo: nil)
        await bulk.running?.value

        XCTAssertEqual(try Data(contentsOf: picksFile(twin)), try Data(contentsOf: picksFile(shoot)), "picks.json the same")
        for made in [shoot!, twin] {
            XCTAssertEqual(try Data(contentsOf: made.folder.appending(path: "Gallery/\(Gallery.sidecarName)")), gallery)
            XCTAssertFalse(fm.fileExists(atPath: analysisFile(made).path), "flags never touch analysis.json")
        }
        XCTAssertEqual(library.content(.finals, of: twin), library.content(.finals, of: shoot))
    }

    // MARK: SELECT-FREEZE: a large selection

    /// The sample of the frozen select-all: every selected photo resolved its RAW alone, so originals.json (thousands of
    /// rows) was read and parsed three times per photo on the main thread. Now once for the snapshot, once for the
    /// suggestions: a count that does not grow with the selection.
    func testOpeningALargeSelectionReadsOriginalsOncePerPassNotPerPhoto() throws {
        let count = 3_000
        let stamp = "2026-12-18T17:33:01Z"
        var rows: [String: Any] = [:]
        var photos: [URL] = []
        for i in 0..<count {
            let name = String(format: "IMG_%04d", i)
            rows["Originals/\(name).RAF"] = ["sha256": "sha-\(i)", "size": 1, "mtime": stamp, "ingested": stamp]
            photos.append(try final("\(name).jpg"))
        }
        let original = RecordStore.url(OriginalsIndex.fileName, in: shoot.folder)
        try JSONSerialization.data(withJSONObject: ["version": OriginalsIndex.version, "photoshoot": "shoot-be2", "originals": rows])
            .write(to: original)
        photos.append(try final("S1.jpg", caption: "Mine", suggested: Suggestions(description: suggestion("A boat at sea"))))
        photos.append(try final("S2.jpg", keywords: ["rock"], suggested: Suggestions(keywords: [suggestion("cliff")])))
        _ = FileReads.takeMainThreadReads(under: root)

        let edit = panel(photos)

        let reads = FileReads.takeMainThreadReads(under: root).filter { $0.hasSuffix("/" + OriginalsIndex.fileName) }
        XCTAssertLessThanOrEqual(reads.count, 8, "originals.json read \(reads.count) times for \(photos.count) photos")
        XCTAssertEqual(edit.count, count + 2)
        XCTAssertEqual(edit.pendingCount(.description), 1)
        XCTAssertEqual(edit.pendingCount(.keywords), 1)
        XCTAssertEqual(edit.captionPlaceholder, BulkEditPanel.mixed)
        XCTAssertEqual(OriginalsIndex.readChecked(in: shoot.folder)?.count, count)
    }

    /// The hand-read stamps give exactly what the formatter gives, and anything else still goes to it.
    func testOriginalsStampsReadAsTheFormatterReadsThem() {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        for text in ["2026-12-18T17:33:01Z", "1999-01-01T00:00:00Z", "2024-02-29T23:59:59Z", "2026-02-31T00:00:00Z",
                     "2026-12-18T17:33:01+01:00", "2026-12-18 17:33:01Z", "2026-12-18T17:33:0aZ", "", "not a date"] {
            XCTAssertEqual(OriginalsIndex.date(text), formatter.date(from: text), text)
        }
        XCTAssertEqual(OriginalsIndex.date("2026-12-18T17:33:01Z"), formatter.date(from: "2026-12-18T17:33:01Z"))
        XCTAssertNotNil(OriginalsIndex.date("2026-12-18T17:33:01Z"))
    }

    // MARK: Suggestions in bulk

    func testBulkAcceptAndDismissWriteOnlyPhotosWithOnePending() async throws {
        let a = try final("A.jpg", caption: "Mine", suggested: Suggestions(description: suggestion("A boat at sea"),
                                                                           keywords: [suggestion("boat"), suggestion("sea")]))
        let b = try final("B.jpg", keywords: ["rock"], suggested: Suggestions(keywords: [suggestion("cliff")]))
        let c = try final("C.jpg", caption: "Plain", keywords: ["field"])
        let edit = panel([a, b, c])
        XCTAssertEqual(edit.pendingCount(.description), 1)
        XCTAssertEqual(edit.pendingCount(.keywords), 2)

        edit.captionDraft = "Typed"
        edit.answer(.description, accept: true)
        XCTAssertNil(edit.running, "refused while an edit waits to be saved")
        edit.revert()

        let bBefore = stored("B.jpg")
        let cBefore = stored("C.jpg")
        edit.answer(.description, accept: true)
        await edit.running?.value
        XCTAssertEqual(stored("A.jpg").description, "A boat at sea")
        XCTAssertEqual(stored("A.jpg").suggested?.description?.state, .accepted)
        XCTAssertEqual(stored("B.jpg"), bBefore, "no description pending: not written")
        XCTAssertEqual(stored("C.jpg"), cBefore)
        XCTAssertEqual(edit.pendingCount(.description), 0)
        XCTAssertEqual(edit.captionDraft, "", "A and C now differ: Mixed")

        edit.answer(.keywords, accept: false)
        await edit.running?.value
        XCTAssertEqual(stored("A.jpg").keywords, [])
        XCTAssertEqual(stored("A.jpg").suggested?.pendingKeywords, [])
        XCTAssertEqual(stored("B.jpg").keywords, ["rock"])
        XCTAssertEqual(stored("B.jpg").suggested?.keywords.first?.state, .dismissed)
        XCTAssertEqual(stored("C.jpg"), cBefore)
        XCTAssertEqual(edit.pendingCount(.keywords), 0)
        XCTAssertNil(edit.note)
    }

    func testBulkAcceptKeywordsAddsEachPhotosOwnSuggestions() async throws {
        let a = try final("A.jpg", keywords: ["sea"], suggested: Suggestions(keywords: [suggestion("boat")]))
        let b = try final("B.jpg", keywords: ["rock"], suggested: Suggestions(keywords: [suggestion("cliff")]))
        let edit = panel([a, b])
        edit.answer(.keywords, accept: true)
        await edit.running?.value
        XCTAssertEqual(stored("A.jpg").keywords, ["sea", "boat"])
        XCTAssertEqual(stored("B.jpg").keywords, ["rock", "cliff"])
        XCTAssertEqual(edit.keywords.map(\.word), ["sea", "boat", "rock", "cliff"])
    }
}

/// CRASH-UNDO: with the editor open, the system's Undo and Redo reach the editor through EditorUndoBridge, after a
/// text field's own typing and never on to the window's older steps. A real SwiftUI TextField in a window that is never
/// shown; the actions go down the responder chain as the menu sends them.
@MainActor
final class EditorUndoBridgeTests: XCTestCase {
    private final class FakeHistory: EditorHistory {
        var steps = 2, undone = 0
        var canUndo: Bool { undone < steps }
        var canRedo: Bool { undone > 0 }
        func undo() -> Bool { guard canUndo else { return false }; undone += 1; return true }
        func redo() -> Bool { guard canRedo else { return false }; undone -= 1; return true }
    }

    private struct Field: View {
        @State var text = "start"
        var body: some View { TextField("", text: $text).frame(width: 200) }
    }

    private final class Target {}
    @MainActor private final class Ran { var yes = false }
    private var kept: [AnyObject] = []

    private func window() throws -> (NSWindow, NSTextField) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 80), styleMask: [.titled],
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: Field())
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        func fields(_ view: NSView) -> [NSTextField] { ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(fields) }
        let field = try XCTUnwrap(fields(host).first)
        kept.append(window)
        return (window, field)
    }

    /// The shape of the app's real window: SwiftUI's WindowGroup gives the content view a hosting controller, which sits
    /// between the view and the window in the chain.
    private func controllerWindow() throws -> (NSWindow, NSTextField, NSViewController) {
        let controller = NSHostingController(rootView: Field())
        let window = NSWindow(contentViewController: controller)
        window.isReleasedWhenClosed = false
        let host = try XCTUnwrap(window.contentView)
        host.layoutSubtreeIfNeeded()
        func fields(_ view: NSView) -> [NSTextField] { ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(fields) }
        let field = try XCTUnwrap(fields(host).first)
        kept.append(window)
        return (window, field, controller)
    }

    private func oldStep(on window: NSWindow, _ ran: Ran) throws {
        let manager = try XCTUnwrap(window.undoManager)
        let target = Target()
        kept.append(target)
        manager.groupsByEvent = false
        manager.beginUndoGrouping()
        manager.registerUndo(withTarget: target) { _ in MainActor.assumeIsolated { ran.yes = true } }
        manager.setActionName("Bulk Edit")
        manager.endUndoGrouping()
    }

    private func type(_ text: String, in window: NSWindow, _ field: NSTextField) throws -> NSTextView {
        XCTAssertTrue(window.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.selectAll(nil)
        editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        return editor
    }

    private func send(_ action: String, in window: NSWindow) -> Bool {
        (window.firstResponder ?? window).tryToPerform(Selector((action)), with: nil)
    }

    private func validate(_ action: String, in window: NSWindow) -> (Bool, String)? {
        let item = NSMenuItem(title: "", action: Selector((action)), keyEquivalent: "")
        var responder: NSResponder? = window.firstResponder
        while let current = responder, !current.responds(to: Selector((action))) { responder = current.nextResponder }
        guard let target = responder as? NSMenuItemValidation else { return nil }
        let enabled = target.validateMenuItem(item)
        return (enabled, item.title)
    }

    func testWithTheEditorOpenUndoTakesTypingFirstThenTheEditorNeverTheWindowsOldStep() throws {
        let (window, field) = try window()
        let old = Ran()
        try oldStep(on: window, old)
        let history = FakeHistory()
        let bridge = EditorUndoBridge()
        bridge.history = history
        bridge.install(in: window)

        let editor = try type("renamed", in: window, field)
        XCTAssertEqual(editor.string, "renamed")
        XCTAssertTrue(send("undo:", in: window))
        XCTAssertEqual(editor.string, "start", "the field's typing is undone first")
        XCTAssertEqual(history.undone, 0)

        XCTAssertTrue(send("undo:", in: window))
        XCTAssertEqual(history.undone, 1, "then the editor's step")
        XCTAssertTrue(send("undo:", in: window))
        XCTAssertEqual(history.undone, 2)
        XCTAssertFalse(old.yes, "the window's old step is never reached while the editor is open")
        XCTAssertTrue(send("redo:", in: window))
        XCTAssertEqual(editor.string, "renamed", "the field's own redo first, as AppKit has it")
        XCTAssertTrue(send("redo:", in: window))
        XCTAssertEqual(history.undone, 1)

        bridge.remove()
        XCTAssertTrue(window.contentView?.nextResponder === window, "taken off the chain again")
    }

    /// BUG-UNDO-KEY: with a hosting controller after the content view (every SwiftUI window), ⌘Z's undo: from the
    /// focused view reaches the editor and is enabled for the menu; on alpha 178 to 191 the bridge never got on the chain.
    func testInAWindowWithAHostingControllerUndoReachesTheEditor() throws {
        let (window, field, controller) = try controllerWindow()
        XCTAssertTrue(window.contentView?.nextResponder === controller, "the real window's shape")
        let old = Ran()
        try oldStep(on: window, old)
        let history = FakeHistory()
        let bridge = EditorUndoBridge()
        bridge.history = history
        bridge.install(in: window)

        XCTAssertTrue(controller.nextResponder === bridge)
        XCTAssertTrue(bridge.nextResponder === window)
        let editor = try type("renamed", in: window, field)
        XCTAssertTrue(send("undo:", in: window))
        XCTAssertEqual(editor.string, "start", "the field's typing first")
        XCTAssertEqual(validate("undo:", in: window)?.0, true, "Edit › Undo (⌘Z) enabled for the editor")
        XCTAssertEqual(validate("undo:", in: window)?.1, EditWords.undo)
        XCTAssertTrue(send("undo:", in: window))
        XCTAssertEqual(history.undone, 1, "then the editor's step")
        XCTAssertTrue(send("redo:", in: window))
        XCTAssertTrue(send("redo:", in: window))
        XCTAssertEqual(history.undone, 0)
        XCTAssertFalse(old.yes, "never the window's old step")

        bridge.remove()
        XCTAssertTrue(controller.nextResponder === window, "taken off the chain again")
        XCTAssertTrue(window.contentView?.nextResponder === controller)
    }

    func testTheMenuIsValidatedFromTheTypingThenTheEditor() throws {
        let (window, field) = try window()
        let history = FakeHistory()
        let bridge = EditorUndoBridge()
        bridge.history = history
        bridge.install(in: window)

        _ = try type("renamed", in: window, field)
        var undo = try XCTUnwrap(validate("undo:", in: window))
        XCTAssertTrue(undo.0)
        XCTAssertNotEqual(undo.1, EditWords.undo, "the typing's own title")
        XCTAssertTrue(send("undo:", in: window))

        undo = try XCTUnwrap(validate("undo:", in: window))
        XCTAssertEqual(undo.1, EditWords.undo)
        XCTAssertTrue(undo.0)
        history.undone = 2
        XCTAssertEqual(validate("undo:", in: window)?.0, false, "computed when asked, never stale")
        XCTAssertEqual(validate("redo:", in: window)?.0, true)
        bridge.remove()
    }

    /// The window as its own first responder (a field committed, Escape, the loupe not focused) would answer Undo itself
    /// and reach the older steps: while the bridge is in, it takes that place and the editor answers.
    func testWithTheWindowAsFirstResponderUndoStillReachesTheEditorNotTheOldStep() throws {
        let (window, field) = try window()
        let old = Ran()
        try oldStep(on: window, old)
        let history = FakeHistory()
        let bridge = EditorUndoBridge()
        bridge.history = history
        bridge.install(in: window)

        _ = try type("renamed", in: window, field)
        XCTAssertTrue(window.makeFirstResponder(nil))
        XCTAssertFalse(window.firstResponder === window, "the bridge takes the window's place")
        XCTAssertTrue(send("undo:", in: window))
        XCTAssertEqual(history.undone, 1)
        XCTAssertFalse(old.yes)
        XCTAssertEqual(validate("undo:", in: window)?.1, EditWords.undo)

        bridge.remove()
        XCTAssertTrue(window.contentView?.nextResponder === window)
        XCTAssertFalse(window.firstResponder === bridge)
    }

    /// Put off the chain by someone else (the content view's next responder set again), it is back at the next change of
    /// first responder.
    func testTakenOffTheChainItIsBackAtTheNextFirstResponderChange() throws {
        let (window, field) = try window()
        let old = Ran()
        try oldStep(on: window, old)
        let history = FakeHistory()
        let bridge = EditorUndoBridge()
        bridge.history = history
        bridge.install(in: window)

        window.contentView?.nextResponder = window
        _ = try type("renamed", in: window, field)
        XCTAssertTrue(send("undo:", in: window))
        XCTAssertTrue(send("undo:", in: window))
        XCTAssertEqual(history.undone, 1)
        XCTAssertFalse(old.yes)
        bridge.remove()
    }

    /// Another window (a sheet, a save panel, an alert, the Edition Register) has a chain of its own: its typing and its
    /// undo manager work as macOS has them, the editor open elsewhere or not.
    func testAnotherWindowKeepsTheStandardUndo() throws {
        let (main, _) = try window()
        let bridge = EditorUndoBridge()
        let history = FakeHistory()
        bridge.history = history
        bridge.install(in: main)

        let (other, field) = try window()
        let old = Ran()
        try oldStep(on: other, old)
        let editor = try type("typed", in: other, field)
        XCTAssertTrue(send("undo:", in: other))
        XCTAssertEqual(editor.string, "start")
        XCTAssertTrue(other.makeFirstResponder(nil))
        XCTAssertTrue(send("undo:", in: other))
        XCTAssertTrue(old.yes, "the window's own undo manager, as before")
        XCTAssertEqual(history.undone, 0)
        bridge.remove()
    }
}
