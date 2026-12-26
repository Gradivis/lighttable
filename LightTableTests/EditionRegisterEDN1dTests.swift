//
//  EditionRegisterEDN1dTests.swift
//  LightTableTests
//
//  EDN1d: the Edition Register's rows and filters, the print detail's edit, marking a print
//  returned or cancelled with Undo and Redo, a read-only register, and Export for Print's sold-out warning. Temporary
//  folders only; the real settings are never opened.
//

import XCTest

@MainActor
final class EditionRegisterEDN1dTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default
    private let sha = "1a2b3c4d5e6f708192a3b4c5d6e7f8091a2b3c4d5e6f708192a3b4c5d6e7f809"
    private let other = "ffeeddccbbaa99887766554433221100ffeeddccbbaa99887766554433221100"
    private let ana = LicenceCustomer(kind: LicenceCustomer.buyer, id: "b-ana")
    private let bo = LicenceCustomer(kind: LicenceCustomer.client, id: "c-bo")

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableEditionRegisterTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private var image: LicencePhoto { LicencePhoto(hash: sha, path: "/Shoots/Rooftops/Finals/IMG_1.jpg") }
    private var second: LicencePhoto { LicencePhoto(hash: other, path: "/Shoots/Docks/Finals/IMG_9.jpg") }

    private func sale(_ number: Int? = nil, channel: String = "marketplace", date: String = "2026-12-01", customer: LicenceCustomer? = nil,
                      order: String = "", state: String = EditionPrint.sold) -> EditionPrint {
        EditionPrint(number: number, state: state, channel: channel, date: date, customer: customer, order: order)
    }

    private func seed(_ list: [EditionPrint], on photo: LicencePhoto? = nil) throws {
        for print in list { try EditionFile.apply(.record(print, photo: photo ?? image, limited: true), in: root) }
    }

    private var contents: EditionFile.Contents { EditionFile.read(in: root) }
    private var rows: [EditionRegisterRow] { EditionRegister.rows(contents) }

    private func apply(_ change: EditionFile.Change) -> String? {
        do { try EditionFile.apply(change, in: root) } catch let refused as WebshopRefused { return refused.reason } catch { return "\(error)" }
        return nil
    }

    private func name(_ customer: LicenceCustomer) -> String { customer == ana ? "Ana Silva" : "Bo Gallery" }

    private func undoManager() -> UndoManager {
        let undo = UndoManager()
        undo.groupsByEvent = false
        return undo
    }

    // MARK: Rows and filters

    func testRowsListEveryPrintNewestFirstWithItsImage() throws {
        try seed([sale(1, date: "2026-11-01"), sale(2, date: "2026-12-02")])
        try seed([sale(1, channel: "own-shop", date: "2026-11-20")], on: second)
        XCTAssertEqual(rows.map(\.print.date), ["2026-12-02", "2026-11-20", "2026-11-01"])
        XCTAssertEqual(rows.map(\.image), ["IMG_1.jpg", "IMG_9.jpg", "IMG_1.jpg"])
        XCTAssertEqual(rows.first?.label, "2/7")
        XCTAssertEqual(rows.first?.photo, LicencePhoto(hash: sha, path: image.path), "written back under the key it was read from")
    }

    func testAProvisionalRecordForAPathTheHashListsIsShownOnceUnderTheHash() throws {
        try seed([sale(1)])
        let provisional = LicencePhoto(path: image.path)
        try seed([sale(2)], on: provisional)
        XCTAssertEqual(contents.editions.count, 2, "both records still on disk")
        XCTAssertEqual(Set(rows.map(\.key)), [sha])
        XCTAssertEqual(rows.count, 2)
        let lone = LicencePhoto(path: "/Elsewhere/IMG_5.jpg")
        try seed([sale(1)], on: lone)
        let row = try XCTUnwrap(rows.first { $0.key == lone.key })
        XCTAssertEqual(row.photo, lone)
        XCTAssertEqual(row.image, "IMG_5.jpg")
    }

    func testFiltersByImageChannelStateCustomerAndSearch() throws {
        try seed([sale(1, customer: ana, order: "MK-1234"), sale(2, channel: "own-shop", customer: bo, order: "OS-77"),
                  sale(3, state: EditionPrint.reserved)])
        try seed([sale(1, customer: ana)], on: second)
        let all = rows
        func count(_ filter: EditionRegisterFilter) -> Int { EditionRegister.filtered(all, by: filter, name: name).count }
        XCTAssertEqual(count(EditionRegisterFilter()), 4)
        XCTAssertEqual(count(EditionRegisterFilter(image: other)), 1)
        XCTAssertEqual(count(EditionRegisterFilter(channel: "own-shop")), 1)
        XCTAssertEqual(count(EditionRegisterFilter(state: EditionPrint.reserved)), 1)
        XCTAssertEqual(count(EditionRegisterFilter(customer: ana)), 2)
        XCTAssertEqual(count(EditionRegisterFilter(search: "mk-12")), 1, "by Marketplace order reference, any case")
        XCTAssertEqual(count(EditionRegisterFilter(search: "silva")), 2, "by the buyer's name")
        XCTAssertEqual(count(EditionRegisterFilter(image: sha, customer: ana)), 1, "filters combine")
        XCTAssertEqual(count(EditionRegisterFilter(search: "  ")), 4)
        XCTAssertTrue(EditionRegisterFilter().isEmpty)
    }

    func testFilterChoicesComeFromTheRegisterAndTheChannelList() throws {
        var foreign = sale(4, channel: "gallery-x")
        foreign.state = "consigned"
        try seed([sale(1, customer: ana), foreign])
        try seed([sale(1)], on: second)
        XCTAssertEqual(EditionRegister.images(rows).map(\.name), ["IMG_1.jpg", "IMG_9.jpg"])
        XCTAssertEqual(EditionRegister.states(rows).last, "consigned", "another tool's state can be filtered too")
        XCTAssertEqual(EditionRegister.channels(rows, list: SalesChannel.examples).last?.id, "gallery-x")
        XCTAssertEqual(EditionRegister.customers(rows), [ana])
        XCTAssertEqual(EditionRegister.stateName("consigned"), "consigned")
        XCTAssertEqual(EditionRegister.stateName(EditionPrint.returned), EditionWords.stateReturned)
    }

    // MARK: The print detail

    func testEditingOrderCustomerAndNoteKeepsTheNumberAndUnknownKeys() throws {
        try seed([sale(1)])
        var raw = try JSONSerialization.jsonObject(with: Data(contentsOf: EditionFile.url(in: root))) as! [String: Any]
        var editions = raw["editions"] as! [String: Any]
        var entry = editions[sha] as! [String: Any]
        var list = entry["prints"] as! [[String: Any]]
        list[0]["frame"] = "oak"
        entry["prints"] = list; editions[sha] = entry; raw["editions"] = editions
        try JSONSerialization.data(withJSONObject: raw).write(to: EditionFile.url(in: root))

        let row = try XCTUnwrap(rows.first)
        var edit = EditionPrintEdit(row.print)
        XCTAssertFalse(edit.changed)
        edit.print.order = "  MK-9 "
        edit.print.customer = ana
        edit.print.note = "Framed in oak"
        XCTAssertTrue(edit.changed)
        XCTAssertNil(edit.refusal(EditionRegister.prints(of: row, in: rows)))
        XCTAssertNil(apply(.update(edit.made, photo: row.photo, limited: true)))
        let saved = try XCTUnwrap(rows.first?.print)
        XCTAssertEqual(saved.order, "MK-9")
        XCTAssertEqual(saved.customer, ana)
        XCTAssertEqual(saved.number, 1)
        let text = try String(contentsOf: EditionFile.url(in: root), encoding: .utf8)
        XCTAssertTrue(text.contains("oak\""), "a key this version doesn't know stays")
    }

    func testAnUnnumberedImportedPrintCanBeNumberedOnlyWithAFreeNumber() throws {
        try seed([sale(1), sale(3)])
        try EditionFile.apply(.importSold(["own-shop": 1], photo: image, date: "2026-12-04"), in: root)
        let row = try XCTUnwrap(rows.first { $0.print.number == nil })
        var edit = EditionPrintEdit(row.print)
        let prints = EditionRegister.prints(of: row, in: rows)
        XCTAssertEqual(edit.numbers(prints), [2, 4, 5, 6, 7])
        edit.print.number = 3
        XCTAssertEqual(edit.refusal(prints), EditionWords.taken("3/7"))
        edit.print.number = 2
        XCTAssertNil(edit.refusal(prints))
        XCTAssertNil(apply(.update(edit.made, photo: row.photo, limited: true)))
        XCTAssertEqual(rows.compactMap(\.print.number).sorted(), [1, 2, 3])
        let numbered = try XCTUnwrap(rows.first { $0.print.number == 2 })
        XCTAssertEqual(EditionPrintEdit(numbered.print).numbers(EditionRegister.prints(of: numbered, in: rows)), [2, 4, 5, 6, 7],
                       "its own number stays offered")
    }

    // MARK: Returns and cancellations, with Undo

    func testMarkingReturnedFreesTheNumberKeepsItOnTheRecordAndUndoes() async throws {
        try seed((1...7).map { sale($0, order: $0 == 3 ? "MK-3" : "") })
        XCTAssertTrue(EditionRules.isSoldOut(contents.prints(for: image)))
        let row = try XCTUnwrap(EditionRegister.filtered(rows, by: EditionRegisterFilter(search: "MK-3"), name: name).first)
        let undo = undoManager()
        var reports: [String?] = []
        var expectation = XCTestExpectation(description: "undo written")
        let report: (String?) -> Void = { reports.append($0); expectation.fulfill() }

        undo.beginUndoGrouping()
        let marked = EditionPrintEdit.marked(row.print, EditionPrint.returned)
        let problem = await EditionRegisterChange.save(marked, over: row.print, photo: row.photo, action: EditionWords.markReturned,
                                                      apply: { [unowned self] in apply($0) }, undo: undo, report: report)
        XCTAssertNil(problem)
        undo.endUndoGrouping()
        let returned = try XCTUnwrap(rows.first { $0.print.id == row.print.id }?.print)
        XCTAssertEqual(returned.state, EditionPrint.returned)
        XCTAssertEqual(returned.number, 3, "keeps its number on the record")
        XCTAssertEqual(EditionRules.nextFree(EditionPrint.publicKind, in: contents.prints(for: image)), 3, "and 3 is back on sale")
        XCTAssertEqual(rows.count, 7, "nothing is removed")
        XCTAssertEqual(undo.undoActionName, EditionWords.markReturned)

        undo.undo()
        await fulfillment(of: [expectation], timeout: 5)
        XCTAssertEqual(rows.first { $0.print.id == row.print.id }?.print.state, EditionPrint.sold)
        XCTAssertTrue(EditionRules.isSoldOut(contents.prints(for: image)))

        expectation = XCTestExpectation(description: "redo written")
        undo.redo()
        await fulfillment(of: [expectation], timeout: 5)
        XCTAssertEqual(rows.first { $0.print.id == row.print.id }?.print.state, EditionPrint.returned)
        XCTAssertEqual(reports, [nil, nil])
    }

    func testUndoingACancellationIsRefusedInPlainWordsOnceItsNumberWasSoldAgain() async throws {
        try seed([sale(1)])
        let row = try XCTUnwrap(rows.first)
        let undo = undoManager()
        var reports: [String?] = []
        let expectation = XCTestExpectation(description: "undo refused")
        undo.beginUndoGrouping()
        let problem = await EditionRegisterChange.save(EditionPrintEdit.marked(row.print, EditionPrint.cancelled), over: row.print, photo: row.photo,
                                                      action: EditionWords.markCancelled, apply: { [unowned self] in apply($0) }, undo: undo,
                                                      report: { reports.append($0); expectation.fulfill() })
        XCTAssertNil(problem)
        undo.endUndoGrouping()
        try seed([sale()])
        XCTAssertEqual(contents.prints(for: image).first { $0.id != row.print.id }?.number, 1, "the freed number was sold again")
        undo.undo()
        await fulfillment(of: [expectation], timeout: 5)
        XCTAssertEqual(reports, [EditionWords.taken("1/7")])
        XCTAssertEqual(rows.first { $0.print.id == row.print.id }?.print.state, EditionPrint.cancelled)
    }

    func testAReadOnlyRegisterIsListedButNotWritten() async throws {
        try seed([sale(1)])
        let url = EditionFile.url(in: root)
        var raw = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        raw["version"] = 99
        try JSONSerialization.data(withJSONObject: raw).write(to: url)
        let read = contents
        XCTAssertFalse(read.writable)
        XCTAssertEqual(read.problem, EditionWords.newer)
        XCTAssertEqual(EditionRegister.rows(read).count, 1, "still listed")
        let before = try Data(contentsOf: url)
        let row = try XCTUnwrap(EditionRegister.rows(read).first)
        let problem = await EditionRegisterChange.save(EditionPrintEdit.marked(row.print, EditionPrint.returned), over: row.print, photo: row.photo,
                                                      action: EditionWords.markReturned, apply: { [unowned self] in apply($0) }, undo: nil, report: { _ in })
        XCTAssertNotNil(problem)
        XCTAssertEqual(try Data(contentsOf: url), before, "nothing written")
    }

    // MARK: Export for Print

    func testExportForPrintNamesOnlySoldOutEditions() throws {
        try seed((1...7).map { sale($0) })
        try seed([sale(1)], on: second)
        let files = [URL(fileURLWithPath: image.path), URL(fileURLWithPath: second.path), URL(fileURLWithPath: "/Shoots/New/IMG_2.jpg")]
        let identify: (URL) -> LicencePhoto = { [image, second] url in
            url.path == image.path ? image : url.path == second.path ? second : LicencePhoto(path: url.path)
        }
        let sold = EditionRegister.soldOut(files, contents: contents, identify: identify)
        XCTAssertEqual(sold.map(\.lastPathComponent), ["IMG_1.jpg"])
        XCTAssertEqual(EditionWords.printSoldOut(["IMG_1.jpg"]), "IMG_1.jpg's edition is sold out (7 of 7). Export for Print still goes ahead.")
        try EditionFile.apply(.update(EditionPrintEdit.marked(contents.prints(for: image)[0], EditionPrint.returned), photo: image, limited: true), in: root)
        XCTAssertEqual(EditionRegister.soldOut(files, contents: contents, identify: identify), [], "a returned print reopens the edition")
    }

    func testTheLibraryWarnsForASoldOutPrintAndStaysQuietWithoutARegister() async throws {
        let settings = root.appending(path: "Settings", directoryHint: .isDirectory)
        let library = Library(persist: false, showDemo: false, personas: PersonaRegistry(folder: settings, keys: KeyStore.memory().store),
                              places: StoragePlaces(folder: settings))
        let lone = LicencePhoto(path: Library.pathKey(URL(fileURLWithPath: "/Loose/IMG_7.jpg")))
        let none = await library.soldOutForPrint([URL(fileURLWithPath: lone.path)])
        XCTAssertNil(none)
        for number in 1...7 { _ = await library.changeEditions(.record(sale(number), photo: lone, limited: true)) }
        let line = await library.soldOutForPrint([URL(fileURLWithPath: lone.path)])
        XCTAssertEqual(line, EditionWords.printSoldOut(["IMG_7.jpg"]))
    }

    // MARK: Words

    func testTheNewWordsAvoidTheBannedOnes() {
        let words = [EditionWords.registerTitle, EditionWords.openRegister, EditionWords.openRegisterHelp, EditionWords.image, EditionWords.any,
                     EditionWords.searchPrompt, EditionWords.stateReturned, EditionWords.stateCancelled, EditionWords.markReturned,
                     EditionWords.markCancelled, EditionWords.markHelp, EditionWords.saveChanges, EditionWords.editAction, EditionWords.showAll,
                     EditionWords.empty, EditionWords.noMatch, EditionWords.chooseRow, EditionWords.backOnSale,
                     EditionWords.shown(2, of: 5), EditionWords.shown(1, of: 1), EditionWords.printSoldOut(["a.jpg"]), EditionWords.printSoldOut(["a.jpg", "b.jpg"])]
        for text in words {
            XCTAssertFalse(text.isEmpty)
            XCTAssertFalse(text.contains("\u{2014}"), text)
            for banned in ["project", "session", "import", "catalogue", "draft", "error", "warning", "!"] {
                XCTAssertFalse(text.lowercased().contains(banned), "\(text): \(banned)")
            }
            XCTAssertNil(text.range(of: #"\bshoot\b"#, options: [.regularExpression, .caseInsensitive]), text)
        }
        XCTAssertEqual(EditionWords.shown(2, of: 5), "2 of 5 prints")
    }
}
