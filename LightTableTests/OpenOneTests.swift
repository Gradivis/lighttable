//
//  OpenOneTests.swift
//  LightTableTests
//
//  OPEN1 (2 to 8): Open in LightTable into Randoms, the Photo menu's list, a crop suggestion shown once per photo
//  ever, Preset thumbnails following only Exposure, the Presets list's place kept, and the Finals to Photos
//  summary. Fake folders, bytes, engines and launchers under a unique temporary folder; nothing of his is read and
//  nothing is deleted. The real finals-photos-sync launcher is never run.
//

import AppKit
import LightTableKit
import UniformTypeIdentifiers
import XCTest

@MainActor
final class OpenOneTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableOpenOne/\(UUID().uuidString)", directoryHint: .isDirectory)
        for folder in ["Photography/IL", "Bench", "Desktop/Loose", "Desktop/Other", "Settings"] {
            try fm.createDirectory(at: root.appending(path: folder), withIntermediateDirectories: true)
        }
    }

    // MARK: 3. Open in LightTable into Randoms

    /// A library with these personas (their ids, the first with the folders), which opens with `opensWith`.
    private func library(_ ids: [String] = ["intrepid-libertine"], opensWith: String? = nil, showDemo: Bool = false) throws -> Library {
        let registry = PersonaRegistry(folder: root.appending(path: "Settings/Registry-\(UUID().uuidString)"), keys: KeyStore.memory().store)
        for id in ids {
            var p = registry.add(name: id == "intrepid-libertine" ? "Intrepid Libertine" : "Studio \(id)", id: id)
            guard id == ids.first else { continue }
            p.finalsFolder = FolderRef(root.appending(path: "Photography/IL"))
            p.photoDumpFolder = FolderRef(root.appending(path: "Bench"))
            registry.update(p)
        }
        let preferences = PreferencesStore(folder: nil)
        if let opensWith { preferences.setUI(opensWith, forKey: DefaultPersona.key) }
        let library = Library(persist: false, showDemo: showDemo, personas: registry,
                              places: StoragePlaces(folder: root.appending(path: "Settings/\(UUID().uuidString)")), preferences: preferences)
        library.artemisWorkbenchPlace = { _ in nil }
        return library
    }

    private func photo(_ path: String, seed: Int = 1) throws -> URL {
        let url = root.appending(path: path)
        try Data((0..<(20_000 + seed)).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ seed) }).write(to: url)
        return url
    }

    func testAPhotoInNoGalleryIsCopiedIntoRandomsWhichIsMadeOnceAndTheFileIsUntouched() async throws {
        let library = try library()
        let first = try photo("Desktop/Loose/IMG_0001.CR2")
        let before = try Data(contentsOf: first)
        let (shoot, count) = try await OpenInRandoms.copy([first], into: library)
        XCTAssertEqual(count, 1)
        XCTAssertEqual(shoot.record.name, "Randoms")
        XCTAssertEqual(shoot.record.persona, "intrepid-libertine")
        await library.ingestJob(for: shoot)?.finished()
        XCTAssertEqual(library.ingestJob(for: shoot)?.result?.copied.count, 1)
        XCTAssertEqual(try Data(contentsOf: first), before, "the file opened is only read")
        XCTAssertFalse(library.photoshoot(shoot.id)?.record.photoDumpPath.isEmpty ?? true, "the copy is on the RAW Workbench")
    }

    func testQuickOpensAndFilesFromSeveralFoldersAllLandInOneRandoms() async throws {
        let library = try library()
        let one = try photo("Desktop/Loose/a.jpg", seed: 1)
        let two = [try photo("Desktop/Other/scan.tif", seed: 2), try photo("Desktop/Loose/b.png", seed: 3)]
        // Started together: the second waits for the first (no second Randoms, no copy refused as busy).
        async let first = OpenInRandoms.copy([one], into: library)
        async let second = OpenInRandoms.copy(two, into: library)
        let (a, b) = try await (first, second)
        XCTAssertEqual(a.0.id, b.0.id)
        XCTAssertEqual([a.1, b.1], [1, 2], "the second batch's two folders are each copied")
        await library.ingestJob(for: b.0)?.finished()
        XCTAssertEqual(library.photoshoots.filter { $0.record.name == "Randoms" }.count, 1)
        let index = OriginalsIndex.read(in: b.0.folder)
        XCTAssertEqual(Set(index.values.map(\.name)), ["a.jpg", "scan.tif", "b.png"])
    }

    func testARefusedSourceLeavesNoEmptyRandoms() async throws {
        let library = try library()
        // A photo in the folder Randoms itself would be made in: the copy is refused before anything is made.
        let inside = try photo("Photography/IL/x.jpg")
        do {
            _ = try await OpenInRandoms.copy([inside], into: library)
            XCTFail("copied")
        } catch {
            XCTAssertTrue(((error as? ToolError)?.message ?? "").contains("no Randoms photoshoot was made"), "\(error)")
        }
        XCTAssertTrue(library.photoshoots.isEmpty)
        XCTAssertFalse(fm.fileExists(atPath: root.appending(path: "Photography/IL/Randoms").path))
    }

    func testRandomsBelongsToLibertineElseThePersonaItOpensWithElseTheFirst() throws {
        XCTAssertEqual(try library(["one", "intrepid-libertine", "two"], opensWith: "two").randomsPersona?.id, "intrepid-libertine", "whatever opens")
        XCTAssertEqual(try library(["one", "two"], opensWith: "two").randomsPersona?.id, "two")
        for opensWith in [nil, "", "gone"] {
            XCTAssertEqual(try library(["one", "two"], opensWith: opensWith).randomsPersona?.id, "one", opensWith ?? "never chosen")
        }
        let examples = try library([], showDemo: true)
        XCTAssertTrue(!examples.visiblePersonas.isEmpty && examples.visiblePersonas.allSatisfy(\.isExample))
        XCTAssertNil(examples.randomsPersona, "never an example")
        let example = try XCTUnwrap(examples.visiblePersonas.first?.id)
        XCTAssertNil(try library([], opensWith: example, showDemo: true).randomsPersona, "not even when it is the one that opens")
    }

    func testAnyPersonaGetsItsOwnRandoms() async throws {
        let library = try library(["studio-x"])
        let (shoot, count) = try await OpenInRandoms.copy([try photo("Desktop/Loose/a.jpg")], into: library)
        XCTAssertEqual([shoot.record.name, shoot.record.persona], ["Randoms", "studio-x"])
        XCTAssertEqual(count, 1)
        await library.ingestJob(for: shoot)?.finished()
    }

    func testRandomsIsRefusedWithoutAPersonaOrAPhoto() async throws {
        let notes = try photo("Desktop/Loose/notes.txt")
        do {
            _ = try await OpenInRandoms.copy([notes], into: library())
            XCTFail("copied")
        } catch {
            XCTAssertEqual((error as? ToolError)?.message, OpenInRandoms.noPhotos)
        }
        let jpeg = try photo("Desktop/Loose/a.jpg")
        let other = try library([], showDemo: true)
        do {
            _ = try await OpenInRandoms.copy([jpeg], into: other)
            XCTFail("copied")
        } catch {
            XCTAssertEqual((error as? ToolError)?.message, OpenInRandoms.noPersona())
            XCTAssertFalse(OpenInRandoms.noPersona().contains("Libertine"))
        }
        XCTAssertTrue(other.photoshoots.allSatisfy { $0.record.name != OpenInRandoms.photoshootName }, "nothing made")
        XCTAssertTrue(OpenInRandoms.notInGallery(2).hasPrefix("2 of those photos are in no gallery"))
    }

    func testPhotosAreGroupedByTheirFolderInTheOrderNamed() {
        let files = ["/V/Day 2/b.jpg", "/V/Day 1/a.jpg", "/V/Day 2/c.jpg"].map { URL(fileURLWithPath: $0) }
        let groups = Library.byFolder(files)
        XCTAssertEqual(groups.map(\.folder.path), ["/V/Day 2", "/V/Day 1"])
        XCTAssertEqual(groups.map { $0.files.map(\.lastPathComponent) }, [["b.jpg", "c.jpg"], ["a.jpg"]])
    }

    func testInfoPlistOffersOpenInLightTableForTheFinderTypes() throws {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let plist = try XCTUnwrap(NSDictionary(contentsOf: source.appending(path: "LightTable/Info.plist")) as? [String: Any])
        let services = try XCTUnwrap(plist["NSServices"] as? [[String: Any]])
        let service = try XCTUnwrap(services.first)
        XCTAssertEqual((service["NSMenuItem"] as? [String: String])?["default"], "Open in LightTable")
        XCTAssertEqual(service["NSMessage"] as? String, "openInLightTable")
        XCTAssertEqual((service["NSRequiredContext"] as? [String: Any])?.count, 0, "empty: Finder's file selections are not filtered out")
        let types = Set(try XCTUnwrap(service["NSSendFileTypes"] as? [String]))
        XCTAssertTrue(types.isSuperset(of: ["public.jpeg", "public.png", "public.tiff", "public.camera-raw-image"]))
        // QUICK-RAW: camera RAW is its own document type (the default editor); the other photos stay Alternate.
        let documents = try XCTUnwrap((plist["CFBundleDocumentTypes"] as? [[String: Any]])?.first { $0["CFBundleTypeName"] as? String == "Image" })
        XCTAssertEqual(documents["LSHandlerRank"] as? String, "Alternate", "never the default app for JPEG, PNG, TIFF, HEIC or WebP")
        for ext in ["CR2", "RAF", "jpg", "png", "tif"] {
            let type = try XCTUnwrap(UTType(filenameExtension: ext))
            XCTAssertTrue(OpenInLightTable.types.contains { type.conforms(to: $0) }, ext)
        }
        XCTAssertNotNil(plist["NSPhotoLibraryUsageDescription"])
        XCTAssertNotNil(plist["NSAppleEventsUsageDescription"])
    }

    // MARK: 2, 5. The Photo menu

    func testThePhotoMenuHoldsEveryRightClickActionAndShowInFinder() {
        var ran: [String] = []
        let all = PhotoMenuCommands(duplicate: { ran.append("d") }, copySettings: { ran.append("c") }, pasteSettings: { ran.append("p") },
                                    matchToFrame: { ran.append("m") }, export: { ran.append("e") }, resetToOriginal: { ran.append("r") }, showInFinder: { ran.append("f") })
        XCTAssertEqual(all.entries.map(\.title), [VersionStripWords.duplicatePhoto, EditWords.copySettings, EditWords.pasteSettings,
                                                  MatchFrameWords.menuItem, ExportWords.menuItem, EditWords.resetToOriginal, PhotoMenuWords.showInFinder])
        all.entries.forEach { $0.run?() }
        XCTAssertEqual(ran, ["d", "c", "p", "m", "e", "r", "f"])
        XCTAssertTrue(PhotoMenuCommands().entries.allSatisfy { $0.run == nil }, "greyed outside the editor")

        // The version strip's chip menu, under Version, for the photo on screen.
        var restored = false
        var withVersion = all
        withVersion.version = PhotoMenuCommands.version(duplicate: {}, rename: {}, delete: nil, newFromOriginal: {}, deleted: [("Moody", { restored = true })])
        let version = try? XCTUnwrap(withVersion.entries.last)
        XCTAssertEqual(version?.title, PhotoMenuWords.version)
        XCTAssertEqual(version?.children?.map(\.title), [VersionStripWords.duplicate, VersionStripWords.rename, VersionStripWords.delete,
                                                         VersionStripWords.newFromOriginal, VersionStripWords.deletedVersions])
        XCTAssertNil(version?.children?[2].run, "Delete greyed (version 1)")
        version?.children?.last?.children?.first?.run?()
        XCTAssertTrue(restored)
        XCTAssertEqual(PhotoMenuCommands.version(duplicate: nil, rename: nil, delete: nil, newFromOriginal: nil, deleted: []).last?.children?.map(\.title),
                       [VersionStripWords.noneDeleted])
    }

    // MARK: 7. A crop suggestion is shown once per photo, ever

    /// CROP-HINTS-OFF: with the switch off the loupe is given nothing to read a photo with, and draws nothing it read before.
    func testCropSuggestionsAreOfferedOnlyWhileTheirSwitchIsOn() async {
        let ui = UISettings(store: PreferencesStore(folder: nil))
        XCTAssertFalse(ui.cropSuggestions, "off by default")
        let read: ((URL) async -> CropSuggestion.Hints?) = { _ in XCTFail("read"); return nil }
        XCTAssertNil(CropSuggestion.offered(read, on: ui.cropSuggestions))
        let hints = CropSuggestion.Hints(subject: nil, level: 2, size: CGSize(width: 3, height: 2))
        XCTAssertNil(CropSuggestion.offered(hints, on: ui.cropSuggestions))
        ui.cropSuggestions = true
        XCTAssertNotNil(CropSuggestion.offered(read, on: ui.cropSuggestions))
        XCTAssertEqual(CropSuggestion.offered(hints, on: ui.cropSuggestions), hints)
    }

    private var ledgerFile: URL { root.appending(path: "Settings/\(CropSuggestionLedger.fileName)") }

    func testAcceptingOneSuggestionKeepsTheOtherAndOnlyHisOwnEditTakesAPill() {
        let ledger = CropSuggestionLedger(file: ledgerFile)
        let a = URL(fileURLWithPath: "/S/a.CR2")
        XCTAssertTrue(ledger.shows(.crop, for: a))
        ledger.shown([.crop, .level], for: a)
        // Ticking Level (which straightens and shrinks the crop) leaves the crop pill; the overlay redraws many times.
        ledger.done(.level, for: a)
        XCTAssertTrue(ledger.shows(.crop, for: a))
        XCTAssertFalse(ledger.shows(.level, for: a))
        ledger.shown([.crop], for: a)
        XCTAssertTrue(ledger.shows(.crop, for: a), "redrawn in the same viewing")

        // Ticking the crop leaves Level, on another photo.
        ledger.endViewing()
        let b = URL(fileURLWithPath: "/S/b.CR2")
        ledger.shown([.crop, .level], for: b)
        ledger.done(.crop, for: b)
        XCTAssertTrue(ledger.shows(.level, for: URL(fileURLWithPath: "/S/./b.CR2")), "the same file however it is named")
        XCTAssertFalse(ledger.shows(.crop, for: b))
    }

    func testLeavingAndComingBackUndoAVersionAndARelaunchNeverRedraw() {
        let ledger = CropSuggestionLedger(file: ledgerFile)
        let (a, b) = (URL(fileURLWithPath: "/S/a.CR2"), URL(fileURLWithPath: "/S/b.CR2"))
        ledger.shown([.crop, .level], for: a)
        // The crop tool opens on b while a's viewing may already be over; b's own viewing is kept.
        ledger.shown([.crop], for: b)
        ledger.endViewing(keeping: b)
        XCTAssertTrue(ledger.shows(.crop, for: b), "the photo on screen keeps its pills")
        XCTAssertFalse(ledger.shows(.crop, for: a), "back to a: never again, whatever was ticked")
        XCTAssertFalse(ledger.shows(.level, for: a))
        // The crop tool closes; undo, a duplicate version of b (the same RAW) and reopening never draw them.
        ledger.endViewing()
        XCTAssertFalse(ledger.shows(.crop, for: b))
        ledger.shown([.crop], for: b)
        XCTAssertFalse(ledger.shows(.crop, for: b), "a second drawing is never begun")
        // A photo never shown one still gets its first; a relaunch keeps the rest.
        let relaunched = CropSuggestionLedger(file: ledgerFile)
        XCTAssertFalse(relaunched.shows(.crop, for: a))
        XCTAssertFalse(relaunched.shows(.level, for: b))
        XCTAssertTrue(relaunched.shows(.crop, for: URL(fileURLWithPath: "/S/c.CR2")))
        XCTAssertEqual(try String(contentsOf: ledgerFile, encoding: .utf8), "/S/a.CR2\n/S/b.CR2\n", "appended, a line a photo")
        // A photo with nothing drawn is not recorded.
        relaunched.shown([], for: URL(fileURLWithPath: "/S/none.CR2"))
        XCTAssertFalse(relaunched.hasBeenShown(URL(fileURLWithPath: "/S/none.CR2")))
    }

    func testBothEarlierShapesOfTheSettingAreTakenInOnceAndLeftAsTheyAre() {
        let dict = #"{"/S/old.CR2": ["crop"]}"#
        let fromDict = CropSuggestionLedger(file: ledgerFile, legacy: { dict })
        XCTAssertTrue(fromDict.hasBeenShown(URL(fileURLWithPath: "/S/old.CR2")))
        let other = root.appending(path: "Settings/lines.txt")
        let fromLines = CropSuggestionLedger(file: other, legacy: { "/S/x.CR2\n/S/y.CR2" })
        XCTAssertTrue(fromLines.hasBeenShown(URL(fileURLWithPath: "/S/y.CR2")))
        // Once the file exists the setting is not read again.
        var asked = false
        _ = CropSuggestionLedger(file: ledgerFile, legacy: { asked = true; return "/S/z.CR2" })
        XCTAssertFalse(asked)
        XCTAssertEqual(CropSuggestionLedger.paths("/S/1\n\n/S/2").count, 2)
    }

    func testAClickTakesNoPillAndARealEditDoes() {
        let start = CGPoint(x: 100, y: 100)
        XCTAssertFalse(CropSuggestionLedger.isEdit(from: start, to: start), "a click on the photo")
        XCTAssertFalse(CropSuggestionLedger.isEdit(from: start, to: CGPoint(x: 101, y: 101)), "a twitch")
        XCTAssertTrue(CropSuggestionLedger.isEdit(from: start, to: CGPoint(x: 100, y: 130)), "a drag")
        XCTAssertFalse(CropSuggestionLedger.isEdit(picking: .free, lock: nil), "Free while free")
        XCTAssertFalse(CropSuggestionLedger.isEdit(picking: .fourFive, lock: (400, 500)), "the shape already chosen")
        XCTAssertTrue(CropSuggestionLedger.isEdit(picking: .fourFive, lock: nil), "a new shape")
    }

    func testAnAppendAfterATornLineKeepsBothAndMakesTheFolder() throws {
        let nested = root.appending(path: "Fresh/Application Support/LightTable/\(CropSuggestionLedger.fileName)")
        let made = CropSuggestionLedger(file: nested)
        made.shown([.crop], for: URL(fileURLWithPath: "/S/first.CR2"))
        XCTAssertEqual(try String(contentsOf: nested, encoding: .utf8), "/S/first.CR2\n", "the folder is made")
        // Another LightTable's write cut short: a line with no end.
        let handle = try FileHandle(forWritingTo: nested)
        _ = try handle.seekToEnd()
        try handle.write(contentsOf: Data("/S/torn".utf8))
        try handle.close()
        made.shown([.crop], for: URL(fileURLWithPath: "/S/next.CR2"))
        XCTAssertEqual(try String(contentsOf: nested, encoding: .utf8), "/S/first.CR2\n/S/torn\n/S/next.CR2\n")
        let relaunched = CropSuggestionLedger(file: nested)
        XCTAssertTrue(relaunched.hasBeenShown(URL(fileURLWithPath: "/S/next.CR2")), "never swallowed by the torn line")
    }

    func testTwoLightTablesBothKeepTheirLines() throws {
        let one = CropSuggestionLedger(file: ledgerFile)
        let two = CropSuggestionLedger(file: ledgerFile)
        one.shown([.crop], for: URL(fileURLWithPath: "/S/one.CR2"))
        two.shown([.crop], for: URL(fileURLWithPath: "/S/two.CR2"))
        XCTAssertTrue(two.hasBeenShown(URL(fileURLWithPath: "/S/one.CR2")), "read in before its own append")
        one.refresh()
        XCTAssertTrue(one.hasBeenShown(URL(fileURLWithPath: "/S/two.CR2")))
        XCTAssertFalse(two.shows(.crop, for: URL(fileURLWithPath: "/S/one.CR2")))
        XCTAssertEqual(try String(contentsOf: ledgerFile, encoding: .utf8), "/S/one.CR2\n/S/two.CR2\n")
        // Tens of thousands load quickly.
        try Data((0..<30_000).map { "/Shoots/\($0 / 1000)/IMG_\($0).CR2\n" }.joined().utf8).write(to: root.appending(path: "Settings/many.txt"))
        let start = Date()
        XCTAssertTrue(CropSuggestionLedger(file: root.appending(path: "Settings/many.txt")).hasBeenShown(URL(fileURLWithPath: "/Shoots/29/IMG_29999.CR2")))
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
    }

    // MARK: 4. Preset thumbnails follow only Exposure

    private let catalogue = ControlCatalogue([
        Control(id: "light.exposure", label: "Exposure", section: "light", min: -5, max: 5, defaultValue: 0, step: 0.01, decimals: 2, track: "centered"),
        Control(id: "light.contrast", label: "Contrast", section: "light", min: -100, max: 100, defaultValue: 0, step: 1, decimals: 0, track: "centered"),
    ])

    private func session() async throws -> EditSession {
        let raw = root.appending(path: "Desktop/Loose/IMG_0009.CR3")
        try Data("fake raw".utf8).write(to: raw)
        let opened = try await EditSession.open(raw, catalogue: catalogue, environment: FakeEditBridge().environment) { true }
        return try XCTUnwrap(opened)
    }

    func testAThumbnailIsMadeOnceAndAgainOnlyForAnExposureChange() async throws {
        let session = try await session()
        let thumbnails = EditPresetThumbnails()
        var made = 0
        thumbnails.produce = { _, _, _ in
            made += 1
            return RenderedImage(width: 2, height: 2, stride: 8, rgba: Data(repeating: 128, count: 16), requestID: 0)
        }
        let preset = EditPreset(id: "warm", name: "Warm", group: "Color", file: root.appending(path: "a.lcpreset"))
        func ask() async { thumbnails.want(preset, session: session); await thumbnails.settle() }
        await ask()
        XCTAssertEqual(made, 1, "made on first load")
        XCTAssertNotNil(thumbnails.picture(for: preset, original: session.original))
        let key = EditPresetThumbnails.renderKey(of: session)

        let contrast = try XCTUnwrap(catalogue["light.contrast"])
        XCTAssertTrue(session.edit { $0.set(contrast, to: 40) })
        await ask()
        XCTAssertEqual(made, 1, "another edit makes nothing (a crop is one too)")
        XCTAssertEqual(EditPresetThumbnails.renderKey(of: session), key)

        let exposure = try XCTUnwrap(catalogue["light.exposure"])
        XCTAssertTrue(session.edit { $0.set(exposure, to: 0.7) })
        XCTAssertNotEqual(EditPresetThumbnails.renderKey(of: session), key)
        await ask()
        XCTAssertEqual(made, 2, "an Exposure change makes it again")
    }

    // MARK: 6. The Presets list keeps its place

    func testThePresetsListsTabFoldsAndScrollAreKeptAcrossPanelsAndLaunches() throws {
        let store = PreferencesStore(folder: root.appending(path: "Settings", directoryHint: .isDirectory))
        let settings = UISettings(store: store)
        let panel = EditPresetPanel(list: { EditPresetListing() }, browse: settings)
        panel.scrolled(to: 90)
        panel.category = "Meadow"
        XCTAssertEqual(panel.scrollOffset, 0, "each tab keeps its own offset")
        panel.toggleFamily("Neon")
        panel.scrolled(to: 412)
        XCTAssertEqual(settings.presetsBrowse, PresetsBrowse(category: "Meadow", collapsed: ["Neon"], offsets: ["": 90, "Meadow": 412]))

        // Another photo's panel, and a relaunch reading the same file.
        for again in [EditPresetPanel(list: { EditPresetListing() }, browse: settings),
                      EditPresetPanel(list: { EditPresetListing() }, browse: UISettings(store: PreferencesStore(folder: root.appending(path: "Settings", directoryHint: .isDirectory))))] {
            XCTAssertEqual(again.category, "Meadow")
            XCTAssertEqual(again.collapsedFamilies, ["Neon"])
            XCTAssertEqual(again.scrollOffset, 412)
            again.category = nil
            XCTAssertEqual(again.scrollOffset, 90)
            again.category = "Meadow"
        }
        XCTAssertEqual(PresetsBrowse(text: "not json"), nil)
        XCTAssertNil(EditPresetPanel(list: { EditPresetListing() }).category, "no store: nothing kept")
    }

    // MARK: 8. Sync Finals to Photos Now

    func testTheSummaryLineIsSaidInPlainWords() {
        XCTAssertEqual(FinalsPhotosSyncNow.message(status: 0, output: "log line\n" + #"{"batch": "nothing to delete", "deleted": 0, "failed": 1, "imported": 3, "in_icloud": 0, "settling": 0}"# + "\n"),
                       "3 finals imported into Photos, 1 failed.")
        XCTAssertEqual(FinalsPhotosSyncNow.message(status: 0, output: #"{"batch": "done", "deleted": 2, "failed": 0, "imported": 1, "in_icloud": 1, "settling": 0}"#),
                       "1 final imported into Photos, 0 failed. 2 replaced or deleted finals removed from Photos. 1 file still downloading from iCloud.")
        XCTAssertTrue(FinalsPhotosSyncNow.message(status: 0, output: #"{"batch": "confirm timed out, kept", "deleted": 0, "failed": 0, "imported": 0, "in_icloud": 0, "settling": 0}"#)
            .contains("not answered within 15 minutes"))
        XCTAssertTrue(FinalsPhotosSyncNow.message(status: 0, output: #"{"batch": "skipped, a Finals folder cannot be read", "deleted": 0, "failed": 0, "imported": 0}"#)
            .contains("cannot be read"))
        XCTAssertEqual(FinalsPhotosSyncNow.batchWords("something new"), "Photos removals: something new.")
        XCTAssertTrue(FinalsPhotosSyncNow.message(status: 0, output: #"{"busy": true}"#).contains("running now"))
        XCTAssertTrue(FinalsPhotosSyncNow.message(status: 1, output: #"{"error": "Photos automation is not allowed yet", "failed": 0, "imported": 0}"#)
            .hasPrefix("Photos automation is not allowed yet."))
        XCTAssertTrue(FinalsPhotosSyncNow.message(status: 2, output: "").contains("without a result (exit 2)"))
    }

    func testTheLauncherIsRunWithNowAndNoSettleWait() async throws {
        let launcher = root.appending(path: "FakeLauncher")
        let args = root.appending(path: "args.txt")
        try Data("""
        #!/bin/sh
        echo "$@ settle=$FPS_SETTLE_SECONDS" > '\(args.path)'
        echo '{"batch": "nothing to delete", "deleted": 0, "failed": 0, "imported": 2, "in_icloud": 0, "settling": 0}'
        """.utf8).write(to: launcher)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: launcher.path)
        let job = FinalsPhotosSyncNow(launcher: launcher)
        let said = await job.run()
        XCTAssertEqual(said, "2 finals imported into Photos, 0 failed.")
        XCTAssertEqual(try String(contentsOf: args, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), "--now settle=0")
        XCTAssertFalse(job.running)
        let missing = await FinalsPhotosSyncNow(launcher: root.appending(path: "nope")).run()
        XCTAssertTrue(missing.contains("not installed"))
    }

    func testASecondAskSaysItIsRunningAndASlowRunIsStoppedAtItsTimeout() async throws {
        let launcher = root.appending(path: "SlowLauncher")
        try Data("#!/bin/sh\nsleep 30\n".utf8).write(to: launcher)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: launcher.path)
        let job = FinalsPhotosSyncNow(launcher: launcher, timeout: .seconds(1))
        let first = Task { await job.run() }
        while !job.running { await Task.yield() }
        XCTAssertEqual(job.menuTitle, FinalsPhotosSyncNow.runningMenuItem)
        let second = await job.run()
        XCTAssertEqual(second, FinalsPhotosSyncNow.stillRunning)
        let said = await first.value
        XCTAssertTrue(said.contains("stopped after"), said)
        XCTAssertEqual(job.menuTitle, FinalsPhotosSyncNow.menuItem)
    }
}
