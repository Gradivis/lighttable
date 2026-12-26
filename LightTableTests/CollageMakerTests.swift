//
//  CollageMakerTests.swift
//  LightTableTests
//
//  COL-M2: a collage's names, its recipe, and its write plan: identical copies into every involved photoshoot's
//  Collages folder, only under Collages' guards, never over anything, and nothing else in Collages touched. Synthetic
//  images in temporary folders only; nothing is deleted, the folders are left for the job-end cleanup.
//

import CollageKit
import ImageIO
import XCTest

final class CollageMakerTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default
    private let utc = TimeZone(identifier: "UTC")!
    /// 2026-12-07 14:30 UTC.
    private let date = Date(timeIntervalSince1970: 1_796_653_800)

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableCollageMakerTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private func shoot(_ name: String, collages: Bool = true, relinked: Bool = false) throws -> Photoshoot {
        let folder = root.appending(path: "Studio/\(name)", directoryHint: .isDirectory)
        let finals = folder.appending(path: "Finals", directoryHint: .isDirectory)
        try fm.createDirectory(at: finals, withIntermediateDirectories: true)
        if collages { try fm.createDirectory(at: Collages.folder(in: folder), withIntermediateDirectories: false) }
        try jpeg(width: 40, height: 30).write(to: finals.appending(path: "\(name) 1.jpg"))
        var record = PhotoshootRecord(id: "id-\(name)", name: name, kind: .portfolio, persona: "fx", client: nil, created: .now,
                                      finalsPath: finals.path, photoDumpPath: root.appending(path: "Bench/\(name)").path,
                                      backups: [], galleries: [])
        if relinked { record.previousOriginals = [PhotoshootRecord.PreviousOriginals(path: "/Volumes/Old/\(name)", until: .now)] }
        try record.write(in: folder)
        return Photoshoot(folder: folder, record: record)
    }

    private func jpeg(width: Int, height: Int) throws -> Data {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(red: 0.8, green: 0.2, blue: 0.1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try XCTUnwrap(CollageFiles.jpeg(context.makeImage()!))
    }

    private func document(_ sources: [CollageSource?], layout: String = "triptych-landscape") -> CollageDocument {
        var doc = CollageDocument(layout: CollageLayout.named(layout)!)
        for (index, source) in sources.enumerated() { if let source { doc.place(source, at: index) } }
        return doc
    }

    private func names(_ folder: URL) throws -> [String] { try fm.contentsOfDirectory(atPath: folder.path).sorted() }

    // MARK: Names

    func testTheNameIsCollageWithTheDateAndTimeAndTheRecipeSitsBesideIt() {
        XCTAssertEqual(CollageFiles.baseName(at: date, timeZone: utc), "Collage 2026-12-07 1430")
        let names = CollageFiles.names(base: "Collage 2026-12-07 1430", in: [root])
        XCTAssertEqual(names.image, "Collage 2026-12-07 1430.jpg")
        XCTAssertEqual(names.recipe, "Collage 2026-12-07 1430.collage.json")
    }

    func testANameTakenInAnyFolderGivesEveryCopyTheNextNumber() throws {
        let a = root.appending(path: "A"), b = root.appending(path: "B")
        try fm.createDirectory(at: a, withIntermediateDirectories: true)
        try fm.createDirectory(at: b, withIntermediateDirectories: true)
        try Data([1]).write(to: b.appending(path: "Collage 2026-12-07 1430.jpg"))
        XCTAssertEqual(CollageFiles.names(base: "Collage 2026-12-07 1430", in: [a, b]).image, "Collage 2026-12-07 1430-2.jpg")
        try Data([1]).write(to: a.appending(path: "Collage 2026-12-07 1430-2.collage.json"))
        let third = CollageFiles.names(base: "Collage 2026-12-07 1430", in: [a, b])
        XCTAssertEqual(third.image, "Collage 2026-12-07 1430-3.jpg", "a recipe alone takes the name too")
        XCTAssertEqual(third.recipe, "Collage 2026-12-07 1430-3.collage.json")
    }

    // MARK: The document

    func testTheInvolvedPhotoshootsAreEachNamedOnceInCellOrder() {
        let doc = document([CollageSource(photoshoot: "b", final: "1.jpg"), nil, CollageSource(photoshoot: "a", final: "2.jpg")], layout: "grid4-square")
        var more = doc
        more.place(CollageSource(photoshoot: "b", final: "3.jpg"), at: 3)
        XCTAssertEqual(more.photoshoots, ["b", "a"])
        XCTAssertEqual(more.firstEmpty, 1)
    }

    func testSwappingMovesTheSourceAndItsPanTogether() {
        var doc = document([CollageSource(photoshoot: "a", final: "1.jpg"), CollageSource(photoshoot: "b", final: "2.jpg")], layout: "diptych-landscape")
        doc.recipe.cells[0].offset = CGPoint(x: -1, y: 0)
        doc.recipe.cells[0].zoom = 2
        doc.swap(0, 1)
        XCTAssertEqual(doc.sources.map { $0?.final }, ["2.jpg", "1.jpg"])
        XCTAssertEqual(doc.recipe.cells[1].zoom, 2)
        XCTAssertEqual(doc.recipe.cells[1].offset.x, -1)
        doc.swap(0, 9)
        XCTAssertEqual(doc.sources.map { $0?.final }, ["2.jpg", "1.jpg"], "a cell that is not there changes nothing")
    }

    func testAnotherLayoutKeepsTheCellsInOrderAndTheSettings() {
        var doc = document([CollageSource(photoshoot: "a", final: "1.jpg"), CollageSource(photoshoot: "a", final: "2.jpg")], layout: "diptych-landscape")
        doc.recipe.borderPercent = 3
        doc.recipe.background = .white
        doc.use(CollageLayout.named("grid4-square")!)
        XCTAssertEqual(doc.recipe.cells.count, 4)
        XCTAssertEqual(doc.sources.map { $0?.final }, ["1.jpg", "2.jpg", nil, nil])
        XCTAssertEqual(doc.recipe.borderPercent, 3)
        doc.use(CollageLayout.named("diptych-portrait")!)
        XCTAssertEqual(doc.sources.count, 2)
        XCTAssertEqual(doc.recipe.background, .white)
    }

    func testTheRecipeRoundTripsAndNamesNoFullPath() throws {
        var doc = document([CollageSource(photoshoot: "id-A", final: "sub/A 1.jpg"), nil, nil])
        doc.recipe.cells[0].offset = CGPoint(x: 0.5, y: -0.25)
        doc.recipe.colorSpace = .displayP3
        let data = try doc.encoded()
        XCTAssertEqual(try JSONDecoder().decode(CollageDocument.self, from: data), doc)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains("/Users"))
        XCTAssertFalse(text.contains(root.path))
        for key in ["layoutID", "canvas", "background", "borderPercent", "gutterPercent", "colorSpace", "cells", "sources", "version"] {
            XCTAssertTrue(text.contains("\"\(key)\""), key)
        }
    }

    // MARK: Pan and swap by dragging

    func testDraggingMovesThePhotoWithThePointerWithinItsEdges() {
        // A 2:1 photo in a square cell of 100: drawn 200 wide, 50 to spare each side.
        let cell = CollageEditing.panned(CollageCell(), by: CGSize(width: 25, height: 10), cell: CGSize(width: 100, height: 100), image: CGSize(width: 200, height: 100))
        XCTAssertEqual(cell.offset.x, -0.5, accuracy: 0.0001, "dragged right, more of the left shows")
        XCTAssertEqual(cell.offset.y, 0, "no overflow down, nothing moves")
        let far = CollageEditing.panned(cell, by: CGSize(width: 500, height: 0), cell: CGSize(width: 100, height: 100), image: CGSize(width: 200, height: 100))
        XCTAssertEqual(far.offset.x, -1, "never past the photo's edge")
    }

    func testThePointerFindsItsCell() {
        let doc = document([], layout: "diptych-landscape")
        let (w, h) = doc.recipe.canvas.pixelSize
        let size = CGSize(width: 300, height: 300 * CGFloat(h) / CGFloat(w))
        XCTAssertEqual(CollageEditing.cell(at: CGPoint(x: 50, y: size.height / 2), in: size, recipe: doc.recipe), 0)
        XCTAssertEqual(CollageEditing.cell(at: CGPoint(x: 250, y: size.height / 2), in: size, recipe: doc.recipe), 1)
        XCTAssertNil(CollageEditing.cell(at: CGPoint(x: 1, y: 1), in: size, recipe: doc.recipe), "the border is no cell")
    }

    // MARK: The write plan

    func testACollageFromTwoPhotoshootsIsWrittenIdenticallyIntoBothAndNothingElseIsTouched() throws {
        let a = try shoot("A"), b = try shoot("B", collages: false)
        let theirs = Collages.folder(in: a.folder).appending(path: "Their Diptych.psd")
        try Data("layers".utf8).write(to: theirs)
        let doc = document([CollageSource(photoshoot: "id-A", final: "A 1.jpg"), CollageSource(photoshoot: "id-B", final: "B 1.jpg"), nil])
        let plan = CollageFiles.plan(doc, shoots: [a, b], at: date, timeZone: utc)
        XCTAssertEqual(plan.targets.map(\.photoshoot), ["id-A", "id-B"])
        XCTAssertFalse(fm.fileExists(atPath: Collages.folder(in: b.folder).path), "planning makes nothing")
        let jpeg = try jpeg(width: 8, height: 8), recipe = try doc.encoded()
        let before = try names(b.folder)
        let result = CollageFiles.write(plan, jpeg: jpeg, recipe: recipe)
        XCTAssertEqual(result.problems, [])
        XCTAssertEqual(result.written.count, 2)
        for shoot in [a, b] {
            let folder = Collages.folder(in: shoot.folder)
            XCTAssertEqual(try Data(contentsOf: folder.appending(path: "Collage 2026-12-07 1430.jpg")), jpeg)
            XCTAssertEqual(try Data(contentsOf: folder.appending(path: "Collage 2026-12-07 1430.collage.json")), recipe)
        }
        XCTAssertEqual(try names(Collages.folder(in: a.folder)), ["Collage 2026-12-07 1430.collage.json", "Collage 2026-12-07 1430.jpg", "Their Diptych.psd"])
        XCTAssertEqual(try Data(contentsOf: theirs), Data("layers".utf8))
        XCTAssertEqual(try names(b.folder), (before + ["Collages"]).sorted(), "only Collages was made beside Finals")
    }

    func testASecondSaveInTheSameMinuteNeverOverwritesTheFirst() throws {
        let a = try shoot("A")
        let doc = document([CollageSource(photoshoot: "id-A", final: "A 1.jpg"), nil, nil])
        let first = try jpeg(width: 8, height: 8)
        _ = CollageFiles.write(CollageFiles.plan(doc, shoots: [a], at: date, timeZone: utc), jpeg: first, recipe: try doc.encoded())
        let second = CollageFiles.plan(doc, shoots: [a], at: date, timeZone: utc)
        XCTAssertEqual(second.imageName, "Collage 2026-12-07 1430-2.jpg")
        _ = CollageFiles.write(second, jpeg: try jpeg(width: 9, height: 9), recipe: try doc.encoded())
        XCTAssertEqual(try Data(contentsOf: Collages.folder(in: a.folder).appending(path: "Collage 2026-12-07 1430.jpg")), first)
        // Even a stale plan whose name is now taken writes nothing over it.
        let stale = CollageFiles.write(second, jpeg: try jpeg(width: 10, height: 10), recipe: Data())
        XCTAssertEqual(stale.written, [])
        XCTAssertEqual(stale.problems.count, 1)
    }

    func testAPhotoshootTheGuardsRefuseIsSkippedAndNamedAndNothingIsWrittenElsewhere() throws {
        let a = try shoot("A"), relinked = try shoot("Relinked", collages: false, relinked: true), linked = try shoot("Linked", collages: false)
        let elsewhere = root.appending(path: "Elsewhere/Collages")
        try fm.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: Collages.folder(in: linked.folder), withDestinationURL: elsewhere)
        let doc = document([CollageSource(photoshoot: "id-Relinked", final: "Relinked 1.jpg"), CollageSource(photoshoot: "id-A", final: "A 1.jpg"),
                            CollageSource(photoshoot: "id-Linked", final: "Linked 1.jpg")])
        let plan = CollageFiles.plan(doc, shoots: [a, relinked, linked], at: date, timeZone: utc)
        XCTAssertEqual(plan.targets.map(\.photoshoot), ["id-A"])
        XCTAssertEqual(plan.skipped, ["Relinked was skipped: its originals were relinked.",
                                      "Linked was skipped: something that is not a folder is called Collages there."])
        let result = CollageFiles.write(plan, jpeg: try jpeg(width: 8, height: 8), recipe: Data("{}".utf8))
        XCTAssertEqual(result.written.map(\.lastPathComponent), ["Collage 2026-12-07 1430.jpg"])
        XCTAssertEqual(result.problems, plan.skipped)
        XCTAssertFalse(fm.fileExists(atPath: Collages.folder(in: relinked.folder).path))
        XCTAssertEqual(try names(elsewhere), [], "never written through a link")
    }

    func testAFinalsFolderThatIsThePhotoshootsOwnFolderGetsNoCollage() throws {
        var a = try shoot("A")
        a.record.finalsPath = a.folder.path
        let plan = CollageFiles.plan(document([CollageSource(photoshoot: "id-A", final: "x.jpg"), nil, nil]), shoots: [a], at: date)
        XCTAssertEqual(plan.targets, [])
        XCTAssertEqual(plan.skipped, ["A was skipped: its Finals is not a real folder inside the photoshoot's folder."])
    }

    // MARK: Render and save

    func testSaveRendersTheFinalsAndEmbedsTheChosenProfileWithNoGPS() throws {
        let a = try shoot("A"), b = try shoot("B")
        var doc = document([CollageSource(photoshoot: "id-A", final: "A 1.jpg"), CollageSource(photoshoot: "id-B", final: "B 1.jpg")], layout: "diptych-landscape")
        doc.recipe.canvas.longEdge = 300
        doc.recipe.colorSpace = .displayP3
        let result = CollageFiles.save(doc, shoots: [a, b], at: date)
        XCTAssertEqual(result.problems, [])
        XCTAssertEqual(result.written.count, 2)
        let copies = try result.written.map { try Data(contentsOf: $0) }
        XCTAssertEqual(copies[0], copies[1], "identical bytes")
        let source = try XCTUnwrap(CGImageSourceCreateWithData(copies[0] as CFData, nil))
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertEqual(props[kCGImagePropertyPixelWidth] as? Int, 300)
        XCTAssertNil(props[kCGImagePropertyGPSDictionary])
        XCTAssertEqual(props[kCGImagePropertyProfileName] as? String, "Display P3")
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(image.colorSpace?.name, CGColorSpace.displayP3)
        let saved = try JSONDecoder().decode(CollageDocument.self, from: Data(contentsOf: result.written[0].deletingPathExtension().appendingPathExtension("collage.json")))
        XCTAssertEqual(saved, doc)
    }

    @MainActor func testUndoAndRedoStepThroughTheSettledChanges() {
        let history = CollageHistory(), undo = UndoManager()
        undo.groupsByEvent = false
        var document = CollageDocument(layout: CollageLayout.all[0])
        history.apply = { document = $0 }
        history.settle(document, undo: undo)
        XCTAssertFalse(undo.canUndo, "the starting collage is not a step")
        let empty = document
        document.place(CollageSource(photoshoot: "a", final: "1.jpg"), at: 0)
        let placed = document
        history.settle(document, undo: undo)
        history.settle(document, undo: undo)
        document.recipe.borderPercent += 1
        let bordered = document
        history.settle(document, undo: undo)
        undo.undo()
        XCTAssertEqual(document, placed)
        undo.undo()
        XCTAssertEqual(document, empty)
        XCTAssertFalse(undo.canUndo)
        undo.redo()
        undo.redo()
        XCTAssertEqual(document, bordered)
        XCTAssertFalse(undo.canRedo)
    }

    func testTheDefaultIsSRGB() throws {
        let a = try shoot("A")
        var doc = document([CollageSource(photoshoot: "id-A", final: "A 1.jpg")], layout: "diptych-landscape")
        doc.recipe.canvas.longEdge = 200
        let written = try XCTUnwrap(CollageFiles.save(doc, shoots: [a], at: date).written.first)
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(written as CFURL, nil))
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertEqual(props[kCGImagePropertyProfileName] as? String, "sRGB IEC61966-2.1")
    }

    func testAnExampleOrUnlistedPhotoshootIsNeverWrittenTo() throws {
        var demo = try shoot("Demo")
        demo.isDemo = true
        let doc = document([CollageSource(photoshoot: "id-Demo", final: "Demo 1.jpg"), CollageSource(photoshoot: "gone", final: "x.jpg"), nil])
        let result = CollageFiles.save(doc, shoots: [demo], at: date)
        XCTAssertEqual(result.written, [])
        XCTAssertEqual(result.problems, ["Demo was skipped: it is an example.", "A photoshoot that is no longer listed was skipped."])
        XCTAssertEqual(try names(Collages.folder(in: demo.folder)), [])
    }

    // MARK: The Finals side

    func testTheFinalsSideListsTheCollageButNotItsRecipe() throws {
        let a = try shoot("A")
        let result = CollageFiles.write(CollageFiles.plan(document([CollageSource(photoshoot: "id-A", final: "A 1.jpg"), nil, nil]), shoots: [a], at: date, timeZone: utc),
                                        jpeg: try jpeg(width: 8, height: 8), recipe: Data("{}".utf8))
        XCTAssertEqual(result.written.count, 1)
        XCTAssertEqual(Collages.list(in: a.folder), ["Collage 2026-12-07 1430.jpg"])
        XCTAssertEqual(CollageItem.items(in: a.folder, isDataless: { _ in false }).map(\.url.lastPathComponent), ["Collage 2026-12-07 1430.jpg"])
    }
}
