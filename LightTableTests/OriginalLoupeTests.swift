//
//  OriginalLoupeTests.swift
//  LightTableTests
//
//  S1c: the loupe for originals. Opening it, stepping through the grid's list as it was, the
//  keys, which picture applies, and a late picture never landing on the wrong original. A fake Runner only (the real
//  lightcraft-cli never runs); fake files in unique temporary folders; nothing deleted.
//

import AppKit
import LightTableKit
import XCTest

@MainActor
final class OriginalLoupeTests: XCTestCase {
    private var folder: URL!
    private var cache: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTableOriginalLoupeTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        cache = folder.appending(path: "cache", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func urls(_ names: String...) -> [URL] { names.map { folder.appending(path: $0) } }

    func testOpensOnThePointerElseTheLastClicked() throws {
        let shown = urls("A.CR3", "B.CR3", "C.CR3")
        let pointed = try XCTUnwrap(OriginalLoupeModel.open(shown: shown, pointer: shown[1], inspected: shown[2], folder: folder))
        XCTAssertEqual(pointed.current, shown[1])
        XCTAssertEqual(pointed.index, 1)
        XCTAssertEqual(OriginalLoupeModel.open(shown: shown, pointer: nil, inspected: shown[2], folder: folder)?.current, shown[2])
        XCTAssertNil(OriginalLoupeModel.open(shown: shown, pointer: nil, inspected: nil, folder: folder), "nothing to open")
        let hidden = folder.appending(path: "D.CR3")
        XCTAssertNil(OriginalLoupeModel.open(shown: shown, pointer: hidden, inspected: nil, folder: folder), "not in the grid")
        XCTAssertEqual(OriginalLoupeModel.open(shown: shown, pointer: hidden, inspected: shown[0], folder: folder)?.current, shown[0])
    }

    func testAFinalOpensOnItsOwnJPEGWithNoDevelopedPreviewAndNoExport() throws {
        let finals = urls("A.jpg", "B.jpg")
        let model = try XCTUnwrap(OriginalLoupeModel.open(shown: finals, pointer: finals[1], inspected: nil, folder: folder))
        XCTAssertEqual(model.current, finals[1], "the exported JPEG itself")
        XCTAssertEqual(OriginalLoupeModel.source(key: model.currentKey, offline: false, missing: false, developed: nil), .original,
                       "no developed preview: the file is decoded directly")
        XCTAssertTrue(OriginalLoupeModel.offersExport(on: .originals))
        XCTAssertFalse(OriginalLoupeModel.offersExport(on: .finals), "a final is already the export")
    }

    func testAFinalKeepsTheSidesOwnOfflineAndMissingStateAndHasNoDevelopedPreview() async throws {
        let edits = developed(FakeCLI())
        let edited = try original("A.jpg", edited: true)
        await edits.refresh([("A.jpg", edited)], in: cache)
        let target = try XCTUnwrap(edits.wanted["A.jpg"])
        func source(_ side: PhotoshootSide, offline: Bool = false, missing: Bool = false) -> OriginalLoupeModel.Source {
            OriginalLoupeModel.source(on: side, key: "A.jpg", offline: offline, missing: missing, developed: edits)
        }
        XCTAssertEqual(source(.finals, offline: true), .offline, "an unplugged finals drive shows the offline note, never a decode")
        XCTAssertEqual(source(.finals, missing: true), .missing)
        // The same key has a developed preview waiting for an original, but a final's own file is the picture: without
        // the side filter in source(on:) this would be .developing(target) and the test would fail.
        XCTAssertEqual(source(.originals), .developing(target))
        XCTAssertEqual(source(.finals), .original)
        XCTAssertEqual(source(.originals, offline: true), .offline)
    }

    func testFileExportActsOnTheLoupesPhotoOrTheSelectionButNeverOnAFinal() {
        let photo = URL(fileURLWithPath: "/w/a.CR3"), other = URL(fileURLWithPath: "/w/b.CR3")
        XCTAssertEqual(OriginalLoupeModel.exportTargets(loupe: photo, side: .originals, selected: [other]), [photo])
        XCTAssertEqual(OriginalLoupeModel.exportTargets(loupe: nil, side: .originals, selected: [other]), [other])
        XCTAssertEqual(OriginalLoupeModel.exportTargets(loupe: photo, side: .finals, selected: [other]), [], "a final is already the export")
        XCTAssertEqual(OriginalLoupeModel.exportTargets(loupe: nil, side: .finals, selected: [other]), [])
    }

    func testTheFooterIsHonestOnFinals() {
        XCTAssertEqual(OriginalLoupeModel.pickLabel(on: .originals), OriginalLoupeModel.pickPhoto)
        XCTAssertEqual(OriginalLoupeModel.pickLabel(on: .finals), "Select as Final", "P on a final selects it as a final")
        XCTAssertEqual(OriginalLoupeModel.help(on: .originals), OriginalLoupeModel.help)
        let finals = OriginalLoupeModel.help(on: .finals)
        XCTAssertTrue(finals.contains("P select as final") && finals.contains("Esc back"))
        XCTAssertFalse(finals.contains("flag") || finals.contains("editing") || finals.contains("Originals"), "nothing a final cannot do")
        XCTAssertTrue(OriginalLoupeModel.canFlag(on: .originals))
        XCTAssertFalse(OriginalLoupeModel.canFlag(on: .finals))
        XCTAssertEqual(OriginalLoupeModel.flagHelp(on: .finals, flagged: false), CheckedAction.finalsCannotFlag)
        XCTAssertEqual(OriginalLoupeModel.flagHelp(on: .originals, flagged: true), PhotoshootPicks.rejectedLabel)
    }

    func testStepsThroughTheListAsItWasWhenOpenedAndReadiesTheNeighbours() throws {
        var shown = urls("A.CR3", "B.CR3", "C.CR3", "D.CR3")
        let model = try XCTUnwrap(OriginalLoupeModel.open(shown: shown, pointer: shown[0], inspected: nil, folder: folder))
        shown.removeAll()
        XCTAssertFalse(model.canStep(-1))
        XCTAssertFalse(model.step(-1))
        XCTAssertEqual(model.index, 0)
        XCTAssertEqual(model.ahead.map(\.key), ["B.CR3", "C.CR3"], "+1 and +2; -1 is out of range")
        XCTAssertTrue(model.step(1))
        XCTAssertEqual(model.currentKey, "B.CR3")
        XCTAssertEqual(model.ahead.map(\.key), ["C.CR3", "A.CR3", "D.CR3"])
        XCTAssertTrue(model.step(1))
        XCTAssertTrue(model.step(1))
        XCTAssertFalse(model.canStep(1))
        XCTAssertFalse(model.step(1))
        XCTAssertEqual(model.currentKey, "D.CR3")
        XCTAssertEqual(model.files.count, 4)
    }

    func testTheKeysMapToTheGridsMarks() {
        for digit in 0...5 { XCTAssertEqual(OriginalLoupeModel.command(String(digit)), .rate(digit)) }
        XCTAssertEqual(OriginalLoupeModel.command("p"), .apply(.pick))
        XCTAssertEqual(OriginalLoupeModel.command("P"), .apply(.pick))
        XCTAssertEqual(OriginalLoupeModel.command("u"), .apply(.unpick))
        XCTAssertEqual(OriginalLoupeModel.command("x"), .apply(.flag))
        for other in ["6", "d", " ", "", "pp", "c"] { XCTAssertNil(OriginalLoupeModel.command(other), other) }
    }

    // as Photoshop. C opens the crop tool, X swaps the crop shape while it is open and flags otherwise;
    // every key comes from the one table.
    func testTheShortcutTableAndWhatEachLetterDoesInTheLoupe() {
        XCTAssertEqual(Set(LoupeShortcut.keys.keys), Set(LoupeShortcut.allCases), "every shortcut has a key in the table")
        XCTAssertEqual(LoupeShortcut.cropTool.key, "c")
        XCTAssertEqual(LoupeShortcut.swapCropShape.key, "x")
        XCTAssertEqual(LoupeShortcut.flag.key, "x")
        XCTAssertEqual(LoupeShortcut.healTool.key, "j")
        XCTAssertEqual(LoupeShortcut.inLoupe("J", cropToolOpen: true), .healTool)
        XCTAssertEqual(CropToolModel.swapKey, LoupeShortcut.swapCropShape.key)
        for open in [false, true] {
            XCTAssertEqual(LoupeShortcut.inLoupe("c", cropToolOpen: open), .cropTool)
            XCTAssertEqual(LoupeShortcut.inLoupe("C", cropToolOpen: open), .cropTool)
            XCTAssertEqual(LoupeShortcut.inLoupe("e", cropToolOpen: open), .editingPanel)
            XCTAssertEqual(LoupeShortcut.inLoupe("p", cropToolOpen: open), .pick)
            XCTAssertNil(LoupeShortcut.inLoupe("d", cropToolOpen: open))
        }
        XCTAssertEqual(LoupeShortcut.inLoupe("x", cropToolOpen: true), .swapCropShape)
        XCTAssertEqual(LoupeShortcut.inLoupe("x", cropToolOpen: false), .flag)
        // Only the ids that share a key are the two that never apply together.
        let shared = Dictionary(grouping: LoupeShortcut.allCases, by: \.key).values.filter { $0.count > 1 }
        XCTAssertEqual(shared.map(Set.init), [[.flag, .swapCropShape]])
    }

    private let lightCraft = #"<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description rdf:about="" xmlns:lc="http://ns.lightcraft.app/lc/1.0/"><lc:settings>{"version":1,"process":8,"light":{"exposure":0.7}}</lc:settings></rdf:Description></rdf:RDF></x:xmpmeta>"#

    private func original(_ name: String, edited: Bool, width: Int = 80, height: Int = 60) throws -> URL {
        let url = folder.appending(path: name)
        FakeCLI.jpeg(width: width, height: height, to: url)
        if edited { try Data(lightCraft.utf8).write(to: url.deletingPathExtension().appendingPathExtension("xmp")) }
        return url
    }

    private func developed(_ cli: FakeCLI) -> DevelopedOriginals {
        DevelopedOriginals(engine: CLIRenderEngine(cli: "/fake/bin/lightcraft-cli", runner: cli.runner,
                                                   temporary: folder.appending(path: "tmp", directoryHint: .isDirectory)))
    }

    func testWhichPictureAppliesToEachOriginal() async throws {
        let cli = FakeCLI()
        let edits = developed(cli)
        let edited = try original("E.jpg", edited: true)
        let plain = try original("P.jpg", edited: false)
        await edits.refresh([("E.jpg", edited), ("P.jpg", plain)], in: cache)
        let target = try XCTUnwrap(edits.wanted["E.jpg"])

        XCTAssertEqual(OriginalLoupeModel.source(key: "E.jpg", offline: false, missing: false, developed: edits), .developing(target))
        XCTAssertEqual(OriginalLoupeModel.source(key: "P.jpg", offline: false, missing: false, developed: edits), .original)
        XCTAssertEqual(OriginalLoupeModel.source(key: "P.jpg", offline: false, missing: false, developed: nil), .original)
        await edits.render("E.jpg", original: edited, to: target)
        XCTAssertEqual(OriginalLoupeModel.source(key: "E.jpg", offline: false, missing: false, developed: edits), .developed(target))
        XCTAssertEqual(OriginalLoupeModel.source(key: "E.jpg", offline: true, missing: false, developed: edits), .offline, "offline wins")
        XCTAssertEqual(OriginalLoupeModel.source(key: "P.jpg", offline: false, missing: true, developed: edits), .missing)
        XCTAssertEqual(cli.calls.count, 1)
    }

    func testAFailedRenderLeavesTheOriginalsOwnPreviewStandingIn() async throws {
        let cli = FakeCLI()
        cli.mode = .fail
        let edits = developed(cli)
        let edited = try original("E.jpg", edited: true, width: 90, height: 30)
        await edits.refresh([("E.jpg", edited)], in: cache)
        let target = try XCTUnwrap(edits.wanted["E.jpg"])
        await edits.render("E.jpg", original: edited, to: target)
        let source = OriginalLoupeModel.source(key: "E.jpg", offline: false, missing: false, developed: edits)
        XCTAssertEqual(source, .developing(target))
        let picture = await OriginalLoupeModel.picture(for: source, file: edited, preview: nil)
        XCTAssertEqual(picture.image?.size, NSSize(width: 90, height: 30), "the original's own preview, never a blank")
        XCTAssertTrue(picture.reached)
        await edits.render("E.jpg", original: edited, to: target)
        XCTAssertEqual(cli.calls.count, 1, "not tried again")
    }

    func testThePictureComesFromTheRightFile() async throws {
        let file = try original("O.jpg", edited: false, width: 120, height: 80)
        let preview = folder.appending(path: "preview.jpg")
        FakeCLI.jpeg(width: 72, height: 48, to: preview)
        let developedFile = folder.appending(path: "developed.jpg")
        FakeCLI.jpeg(width: 60, height: 40, to: developedFile)

        let large = await OriginalLoupeModel.picture(for: .original, file: file, preview: preview)
        XCTAssertEqual(large.image?.size, NSSize(width: 120, height: 80))
        let dev = await OriginalLoupeModel.picture(for: .developed(developedFile), file: file, preview: preview)
        XCTAssertEqual(dev.image?.size, NSSize(width: 60, height: 40))
        let offline = await OriginalLoupeModel.picture(for: .offline, file: file, preview: preview)
        XCTAssertEqual(offline.image?.size, NSSize(width: 72, height: 48), "offline: the cache's preview, the file is never read")
        XCTAssertFalse(offline.reached)

        let gone = folder.appending(path: "RAW Workbench/G.jpg")
        let unreachable = await OriginalLoupeModel.picture(for: .original, file: gone, preview: preview)
        XCTAssertEqual(unreachable.image?.size, NSSize(width: 72, height: 48), "the cache's preview, never a blank")
        XCTAssertFalse(unreachable.reached)
        let missing = await OriginalLoupeModel.picture(for: .missing, file: gone, preview: nil)
        XCTAssertNil(missing.image)
    }

    func testTheWordingUnderThePicture() {
        XCTAssertEqual(OriginalLoupeModel.note(for: .offline, reached: false), PreviewCache.offlineLine)
        XCTAssertEqual(OriginalLoupeModel.note(for: .original, reached: false), PreviewCache.offlineLine)
        XCTAssertEqual(OriginalLoupeModel.note(for: .missing, reached: false), "Not in the RAW Workbench now.")
        XCTAssertNil(OriginalLoupeModel.note(for: .original, reached: true))
        XCTAssertNil(OriginalLoupeModel.note(for: .developed(folder), reached: true))
        for text in [PreviewCache.offlineLine, "Not in the RAW Workbench now.", OriginalLoupeModel.help] {
            for banned in ["project", "shoot", "session", "import", "—"] { XCTAssertFalse(text.lowercased().contains(banned), "\(text): \(banned)") }
        }
    }

    func testEscLetsGoOfATypedNumberFirstThenClosesTheLoupeNeverThePanel() {
        XCTAssertEqual(OriginalLoupeModel.escape(typing: true, panelShown: true), .stopTyping, "a number being typed")
        XCTAssertEqual(OriginalLoupeModel.escape(typing: true, panelShown: false), .stopTyping)
        XCTAssertEqual(OriginalLoupeModel.escape(typing: false, panelShown: true), .closeLoupe, "the docked panel stays: the loupe closes")
        XCTAssertEqual(OriginalLoupeModel.escape(typing: false, panelShown: false), .closeLoupe, "the loupe alone")
        XCTAssertTrue(OriginalLoupeModel.help.contains("E editing panel"))
        XCTAssertTrue(OriginalLoupeModel.help.contains("Esc back"))
    }

    func testSpaceZoomsAndNeverLeavesThePhotoEscDoes() {
        XCTAssertEqual(OriginalLoupeModel.keyAction(nil, space: true, zoomed: false), .zoomIn)
        XCTAssertEqual(OriginalLoupeModel.keyAction(nil, space: true, zoomed: true), .zoomOut)
        XCTAssertEqual(OriginalLoupeModel.keyAction(nil, escape: true, zoomed: true), .closeLoupe)
        XCTAssertEqual(OriginalLoupeModel.keyAction(nil, escape: true, zoomed: false), .closeLoupe)
        for zoomed in [false, true] {
            XCTAssertNotEqual(OriginalLoupeModel.keyAction(nil, space: true, zoomed: zoomed), .closeLoupe)
        }
    }

    func testLMagnifiesAndPlainFTogglesFullScreenWithoutClashing() {
        XCTAssertEqual(LoupeShortcut.inLoupe("l", cropToolOpen: false), .magnifier)
        XCTAssertEqual(LoupeShortcut.inLoupe("F", cropToolOpen: true), .fullScreen)
        XCTAssertEqual(OriginalLoupeModel.keyAction(.magnifier, zoomed: false), .toggleMagnifier)
        XCTAssertEqual(OriginalLoupeModel.keyAction(.fullScreen, zoomed: true), .toggleFullScreen)
        XCTAssertNil(OriginalLoupeModel.keyAction(.pick, zoomed: false))
        XCTAssertNil(OriginalLoupeModel.command("l"), "L is not a mark command")
        XCTAssertNil(OriginalLoupeModel.command("f"))
        let keys = LoupeShortcut.allCases.map(\.key)
        XCTAssertEqual(keys.filter { $0 == "l" }.count, 1)
        XCTAssertEqual(keys.filter { $0 == "f" }.count, 1)
    }

    func testTheHintsAreDistinctShortAndPlain() {
        for side in [PhotoshootSide.originals, .finals] {
            let hints = OriginalLoupeModel.hints(on: side)
            XCTAssertEqual(Set(hints.map(\.key)).count, hints.count, "one hint per key")
            for hint in hints { XCTAssertFalse(hint.key.isEmpty || hint.words.isEmpty || hint.words.contains("—")) }
            XCTAssertTrue(hints.contains(OriginalLoupeModel.Hint(key: "L", words: "magnifier")))
            XCTAssertTrue(hints.contains(OriginalLoupeModel.Hint(key: "Space", words: "zoom")))
            XCTAssertTrue(hints.contains(OriginalLoupeModel.Hint(key: "F", words: "full screen")))
            XCTAssertTrue(hints.contains(OriginalLoupeModel.Hint(key: "Esc", words: "back")))
        }
        XCTAssertEqual(LoupeBars.exportSymbol, "photo.badge.arrow.down")
    }

    func testALatePictureNeverShowsOnTheWrongOriginal() throws {
        let shown = urls("A.CR3", "B.CR3")
        let model = try XCTUnwrap(OriginalLoupeModel.open(shown: shown, pointer: shown[0], inspected: nil, folder: folder))
        let a = NSImage(size: NSSize(width: 1, height: 1)), b = NSImage(size: NSSize(width: 2, height: 2))
        model.step(1)
        model.show(OriginalLoupeModel.Picture(image: a, reached: true), for: "A.CR3")
        XCTAssertNil(model.picture, "A's picture landed after the step")
        model.show(OriginalLoupeModel.Picture(image: b, reached: true), for: "B.CR3")
        XCTAssertTrue(model.picture?.image === b)
        model.show(OriginalLoupeModel.Picture(image: a, reached: true), for: "A.CR3")
        XCTAssertTrue(model.picture?.image === b)
        model.step(-1)
        XCTAssertNil(model.picture, "B's picture is not drawn over A")
    }
    // MARK: Loupe look: with the editor open, the engine's render, never ImageIO's decode.

    func testWithTheEditorOpenNoSourceEverDrawsTheImageIODecodeUnlessTheRenderFailedForGood() {
        let url = URL(fileURLWithPath: "/x/A.CR3")
        for source in [OriginalLoupeModel.Source.original, .developing(url), .developed(url)] {
            for phase in [LoupeEditor.Phase.opening, .editing] {
                let landed = OriginalLoupeModel.look(source: source, panelOpen: true, phase: phase, rendered: true, renderFailed: false)
                XCTAssertEqual(landed, .engineRender, "\(source) \(phase): the engine's picture once it lands")
                let before = OriginalLoupeModel.look(source: source, panelOpen: true, phase: phase, rendered: false, renderFailed: false)
                // A .developed source is already the engine's own picture; every other waits on the tile.
                XCTAssertEqual(before, source == .developed(url) ? .source : .standIn, "\(source) \(phase)")
                // A failure, then a retry in flight (RenderFailure cleared by the new submission): still not the decode.
                var failure = OriginalLoupeModel.RenderFailure()
                failure.failed(for: "A", draft: false)
                failure.submitted()
                let retry = OriginalLoupeModel.look(source: source, panelOpen: true, phase: phase, rendered: false, renderFailed: failure.applies(to: "A"))
                XCTAssertEqual(retry, before, "\(source) \(phase): retry in flight")
            }
        }
    }

    func testARenderFailureIsRememberedOnlyForFinalFailuresOfTheKeyAndEndsWithTheNextSubmission() {
        var failure = OriginalLoupeModel.RenderFailure()
        failure.failed(for: "A", draft: true)
        XCTAssertFalse(failure.applies(to: "A"), "a failed draft is retried by the full render when the control stops")
        failure.failed(for: "A", draft: false)
        XCTAssertTrue(failure.applies(to: "A"))
        XCTAssertFalse(failure.applies(to: "B"), "another photo")
        failure.submitted()
        XCTAssertFalse(failure.applies(to: "A"), "a new render is in flight")
        failure.failed(for: "A", draft: false)
        failure.reset()
        XCTAssertFalse(failure.applies(to: "A"), "panel closed")
    }

    func testTheStandInIsTheTileNotTheDecodeAndAFailedRenderFallsBackToTheFile() {
        let url = URL(fileURLWithPath: "/x/A.CR3")
        XCTAssertEqual(OriginalLoupeModel.look(source: .original, panelOpen: true, phase: .editing, rendered: false, renderFailed: false), .standIn)
        XCTAssertEqual(OriginalLoupeModel.look(source: .developing(url), panelOpen: true, phase: .opening, rendered: false, renderFailed: false), .standIn)
        XCTAssertEqual(OriginalLoupeModel.look(source: .original, panelOpen: true, phase: .editing, rendered: false, renderFailed: true), .source, "never blank, never an error")
        XCTAssertEqual(OriginalLoupeModel.look(source: .developed(url), panelOpen: true, phase: .opening, rendered: false, renderFailed: false), .source, "already the engine's own picture")
    }

    func testWithoutTheEditorTheLookIsToday() {
        let url = URL(fileURLWithPath: "/x/A.CR3")
        for source in [OriginalLoupeModel.Source.original, .developing(url), .developed(url), .offline, .missing] {
            XCTAssertEqual(OriginalLoupeModel.look(source: source, panelOpen: false, phase: .editing, rendered: true, renderFailed: false), .source)
        }
        for source in [OriginalLoupeModel.Source.offline, .missing] {
            XCTAssertEqual(OriginalLoupeModel.look(source: source, panelOpen: true, phase: .editing, rendered: false, renderFailed: false), .source, "nothing to render")
        }
        for phase in [LoupeEditor.Phase.declined, .failed("x")] {
            XCTAssertEqual(OriginalLoupeModel.look(source: .original, panelOpen: true, phase: phase, rendered: false, renderFailed: false), .source, "no editing here")
        }
    }

    // MARK: BUG-EDITOR-FLAG, FILMSTRIP-SELECT-ALL, MULTI-FLAG (2026-12-18)

    private func culled(_ files: [URL], ratings: [String: Int], flags: Set<String> = []) -> [URL] {
        ShownList.compute(ShownInputs(files: files, folder: folder, filter: .keepers, picks: [], flags: flags, notExported: [], ratings: ratings,
                                      content: [:], licensed: [], pending: [], marksFilter: PhotoMarksFilter(), cullFilter: CullFilter(),
                                      cullMarks: CullMarks(), cullHints: true, photoSort: .initial, scores: [:]))
    }

    /// The bug: in Culled Photoshoot a rating under 3 took the photo out of the grid's list while it was still on screen,
    /// and every later key on it was dropped. The photoshoot's own files decide now, whatever the filter.
    func testAPhotoRatedTwoInCulledPhotoshootStillTakesFlagsAndStars() {
        let files = urls("A.CR3", "B.CR3", "C.CR3")
        let keys = files.map { Originals.key($0, in: folder) }
        XCTAssertEqual(keys, ["A.CR3", "B.CR3", "C.CR3"])
        var ratings = ["A.CR3": 4, "B.CR3": 4, "C.CR3": 3]
        XCTAssertTrue(culled(files, ratings: ratings).contains(files[1]), "a 4 star photo is in Culled Photoshoot")
        ratings["B.CR3"] = 2
        XCTAssertFalse(culled(files, ratings: ratings).contains(files[1]), "rated 2, it leaves the filtered list while on screen")
        let listed = Set(keys)
        XCTAssertTrue(OriginalLoupeModel.acceptsMark(key: "B.CR3", listed: listed), "it still takes a mark")
        for characters in ["x", "p", "u", "5", "3"] {
            guard let command = OriginalLoupeModel.command(characters) else { return XCTFail("no command for \(characters)") }
            XCTAssertEqual(OriginalLoupeModel.markTargets(command, current: "B.CR3", checked: [], noAsk: false), .current,
                           "\(characters) marks the photo on screen")
        }
    }

    func testAKeyThatLeftThePhotoshootIsRefused() {
        let listed = Set(urls("A.CR3", "B.CR3").map { Originals.key($0, in: folder) })
        XCTAssertTrue(OriginalLoupeModel.acceptsMark(key: "A.CR3", listed: listed))
        XCTAssertFalse(OriginalLoupeModel.acceptsMark(key: "Gone.CR3", listed: listed), "a file that left the photoshoot takes no mark")
        XCTAssertFalse(OriginalLoupeModel.acceptsMark(key: "A.CR3", listed: []))
    }

    /// ⌘A in the editor checks what the strip shows, and Select mode comes on so the grid shows them checked too.
    func testCommandAInTheEditorChecksEveryPhotoTheStripShows() {
        let strip = urls("A.CR3", "C.CR3", "D.CR3")
        var selection = GridSelection()
        selection.apply(.highlight, on: strip[1], shown: strip)
        XCTAssertFalse(selection.selecting)
        selection.checkAll(strip)
        XCTAssertTrue(selection.selecting)
        XCTAssertEqual(selection.checked.files, Set(strip))
        XCTAssertEqual(selection.inspected, strip[1], "the photo on screen stays the highlighted one")
    }

    func testPUAndXMarkEveryCheckedPhotoOnlyWhenSeveralAreCheckedWithThePhotoOnScreenAmongThem() {
        let pick = OriginalLoupeModel.Command.apply(.pick), unpick = OriginalLoupeModel.Command.apply(.unpick)
        let reject = OriginalLoupeModel.Command.apply(.flag)
        let several: Set<String> = ["A", "B", "C"]
        for command in [pick, unpick, reject] {
            XCTAssertEqual(OriginalLoupeModel.markTargets(command, current: "A", checked: [], noAsk: false), .current, "none checked")
            XCTAssertEqual(OriginalLoupeModel.markTargets(command, current: "A", checked: ["A"], noAsk: false), .current, "one checked")
            XCTAssertEqual(OriginalLoupeModel.markTargets(command, current: "B", checked: ["A"], noAsk: true), .current, "one checked elsewhere")
            XCTAssertEqual(OriginalLoupeModel.markTargets(command, current: "A", checked: several, noAsk: false), .ask(several), "several: asked first")
            XCTAssertEqual(OriginalLoupeModel.markTargets(command, current: "A", checked: several, noAsk: true), .all(several), "Don't ask again")
            XCTAssertEqual(OriginalLoupeModel.markTargets(command, current: "D", checked: several, noAsk: false), .current,
                           "the photo on screen is not among the checked ones")
            XCTAssertEqual(OriginalLoupeModel.markTargets(command, current: "D", checked: several, noAsk: true), .current)
        }
        // BATCH5: the star keys go to the checked photos too, asked first, on either side.
        XCTAssertEqual(OriginalLoupeModel.markTargets(.rate(2), current: "A", checked: several, noAsk: false), .ask(several))
        XCTAssertEqual(OriginalLoupeModel.markTargets(.rate(0), current: "A", checked: several, noAsk: true), .all(several))
        XCTAssertEqual(OriginalLoupeModel.markTargets(.rate(4), current: "A", checked: several, noAsk: false, side: .finals), .ask(several))
        XCTAssertEqual(OriginalLoupeModel.markTargets(.rate(4), current: "D", checked: several, noAsk: false), .current)
        XCTAssertEqual(OriginalLoupeModel.markTargets(.rate(4), current: "A", checked: ["A"], noAsk: false), .current)
        XCTAssertEqual(OriginalLoupeModel.markTargets(.apply(.unflag), current: "A", checked: several, noAsk: false), .current)
        XCTAssertEqual(OriginalLoupeModel.markTargets(.content(.nudity, true), current: "A", checked: several, noAsk: false), .current)
        XCTAssertEqual(OriginalLoupeModel.markTargets(reject, current: "A", checked: several, noAsk: false, side: .finals), .current,
                       "a final can't be rejected")
        XCTAssertEqual(OriginalLoupeModel.markTargets(pick, current: "A", checked: several, noAsk: false, side: .finals), .ask(several))
    }

    /// Don't ask again is kept per photoshoot, in preferences.json's `ui` map, across launches.
    func testDontAskAgainIsRememberedForThatPhotoshootOnly() throws {
        let store = folder.appending(path: "prefs", directoryHint: .isDirectory)
        try fm.createDirectory(at: store, withIntermediateDirectories: true)
        let ui = UISettings(store: PreferencesStore(folder: store))
        XCTAssertEqual(ui.multiFlagNoAsk, [], "asked everywhere until ticked")
        ui.multiFlagNoAsk = MultiFlag.remembering("shoot-a", in: ui.multiFlagNoAsk)
        ui.multiFlagNoAsk = MultiFlag.remembering("shoot-a", in: ui.multiFlagNoAsk)
        XCTAssertEqual(ui.multiFlagNoAsk, ["shoot-a"], "kept once")
        let again = UISettings(store: PreferencesStore(folder: store))
        XCTAssertTrue(again.multiFlagNoAsk.contains("shoot-a"))
        XCTAssertFalse(again.multiFlagNoAsk.contains("shoot-b"), "another photoshoot still asks")
        let json = try XCTUnwrap(JSONFile.read(store.appending(path: PreferencesStore.fileName)))
        XCTAssertEqual((json["ui"] as? [String: Any])?[MultiFlag.key] as? String, #"["shoot-a"]"#)
        XCTAssertEqual(UISettings.kinds[MultiFlag.key].map { "\($0)" }, "text")
        XCTAssertTrue(PreferencesStore.keys.contains(UISettings.preferencesKey), "the ui map is kept in preferences.json")
    }

    func testTheAskSaysWhatItDoesInPlainWords() {
        XCTAssertEqual(MultiFlag.title(count: 4), "Apply to 4 Checked Photos?")
        XCTAssertEqual(MultiFlag.message(label: CheckedAction.flag.label(.originals), count: 4),
                       "Reject applies to all 4 checked photos, not only the one on screen.")
        XCTAssertEqual(MultiFlag.dontAsk, "Don't ask again for this photoshoot")
        XCTAssertEqual(MultiFlag.label(.apply(.pick), side: .originals), "Select for Editing")
        XCTAssertEqual(MultiFlag.label(.rate(4), side: .originals), "Quality 4 Stars")
        XCTAssertEqual(MultiFlag.message(label: MultiFlag.label(.rate(0), side: .finals), count: 3),
                       "No Quality Rating applies to all 3 checked photos, not only the one on screen.")
    }
}
