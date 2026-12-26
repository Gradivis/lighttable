//
//  EditionSaleEDN1bTests.swift
//  LightTableTests
//
//  EDN1b: the Record Sale sheet's draft, the photo panel's edition line, and recording a sale
//  with Undo and Redo, all through EditionFile in a temporary folder. The real settings are never opened.
//

import XCTest

@MainActor
final class EditionSaleEDN1bTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default
    private let sha = "1a2b3c4d5e6f708192a3b4c5d6e7f8091a2b3c4d5e6f708192a3b4c5d6e7f809"
    private let today = Date(timeIntervalSince1970: 1_800_000_000)
    private var limited = true
    private var buyersSaved: [LicenceFile.Buyer] = []

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableEditionSaleTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        limited = true
        buyersSaved = []
    }

    private var image: LicencePhoto { LicencePhoto(hash: sha, path: "/Shoots/Rooftops/Finals/IMG_1.jpg") }

    private var editions: PhotoEditions {
        let root = root!
        return PhotoEditions(contents: EditionFile.read(in: root), apply: { change in
            do { try EditionFile.apply(change, in: root) } catch let refused as WebshopRefused { return refused.reason } catch { return "\(error)" }
            return nil
        }, limited: { [unowned self] _ in limited }, list: SalesChannel.examples)
    }

    private var prints: [EditionPrint] { EditionFile.read(in: root).prints(for: image) }

    private func sale(_ number: Int? = nil, kind: String = EditionPrint.publicKind, state: String = EditionPrint.sold) -> EditionPrint {
        EditionPrint(kind: kind, number: number, state: state)
    }

    private func seed(_ list: [EditionPrint]) throws {
        for print in list { try EditionFile.apply(.record(print, photo: image, limited: true), in: root) }
    }

    @discardableResult
    private func record(_ draft: EditionSaleDraft, undo: UndoManager? = nil, report: @escaping (String?) -> Void = { _ in }) async -> String? {
        await EditionSale.record(draft, photo: image, editions: editions, limited: { [unowned self] in limited },
                                 saveBuyer: { [unowned self] buyer in buyersSaved.append(buyer); return nil }, undo: undo, report: report)
    }

    private func undoManager() -> UndoManager {
        let undo = UndoManager()
        undo.groupsByEvent = false
        return undo
    }

    /// Undo or Redo as the Edit menu does, waiting for its write to report.
    private func step(_ undo: UndoManager, redo: Bool, expectation: XCTestExpectation) async {
        if redo { undo.redo() } else { undo.undo() }
        await fulfillment(of: [expectation], timeout: 5)
    }

    // MARK: The draft

    func testANewDraftStartsAsTheNextFreePublicNumberSoldToday() throws {
        try seed([sale(1), sale(2), sale(4)])
        let draft = EditionSaleDraft(prints: prints, versions: nil, today: today)
        XCTAssertEqual(draft.print.kind, EditionPrint.publicKind)
        XCTAssertEqual(draft.print.number, 3, "the lowest number no sale holds, across every channel")
        XCTAssertEqual(draft.print.state, EditionPrint.sold)
        XCTAssertEqual(draft.print.date, LicenceFile.day(today))
        XCTAssertEqual(draft.freeNumbers(prints), [3, 5, 6, 7])
        XCTAssertEqual(draft.listingTitle, "Limited Edition 3 of 7")
        XCTAssertEqual(draft.customer, .none)
    }

    func testAReturnedNumberIsOfferedAgain() throws {
        try seed([sale(1), sale(2, state: EditionPrint.returned), sale(3)])
        let draft = EditionSaleDraft(prints: prints, versions: nil, today: today)
        XCTAssertEqual(draft.print.number, 2)
        XCTAssertEqual(draft.freeNumbers(prints), [2, 4, 5, 6, 7])
    }

    func testChoosingArtistsProofNumbersItAPAndHoldsIt() throws {
        try seed([sale(1, kind: EditionPrint.apKind, state: EditionPrint.held)])
        var draft = EditionSaleDraft(prints: prints, versions: nil, today: today)
        draft.choose(kind: EditionPrint.apKind, prints: prints)
        XCTAssertEqual(draft.print.number, 2)
        XCTAssertEqual(draft.print.state, EditionPrint.held)
        XCTAssertEqual(draft.freeNumbers(prints), [2, 3])
        XCTAssertNil(draft.listingTitle, "an artist's proof is not listed")
        draft.choose(kind: EditionPrint.publicKind, prints: prints)
        XCTAssertEqual(draft.print.number, 1)
        XCTAssertEqual(draft.print.state, EditionPrint.sold)
    }

    func testTheVersionShownIsStampedOnlyBeyondVersionOne() {
        let alone = LicenceVersions(image: ImageVersions(key: sha), shown: VersionFile.mainID)
        XCTAssertEqual(EditionSaleDraft(prints: [], versions: alone).print.versionID, "")
        let second = LicenceVersions(image: ImageVersions(key: sha), shown: "v-2")
        XCTAssertEqual(EditionSaleDraft(prints: [], versions: second).print.versionID, "v-2")
    }

    func testASoldOutEditionOffersNoNumberAndRefuses() throws {
        try seed((1...7).map { sale($0) })
        let draft = EditionSaleDraft(prints: prints, versions: nil, today: today)
        XCTAssertNil(draft.print.number)
        XCTAssertEqual(draft.freeNumbers(prints), [])
        XCTAssertEqual(draft.refusal(prints, limited: true), EditionWords.full(EditionPrint.publicKind))
    }

    func testANewBuyerNeedsAName() {
        var draft = EditionSaleDraft(prints: [], versions: nil, today: today)
        draft.customer = .newBuyer
        draft.newBuyer.name = "   "
        XCTAssertEqual(draft.refusal([], limited: true), EditionWords.buyerName)
        draft.newBuyer.name = " Ana Silva "
        let made = try? XCTUnwrap(draft.made())
        XCTAssertEqual(made?.newBuyer?.name, "Ana Silva")
        XCTAssertEqual(made?.print.customer, LicenceCustomer(kind: LicenceCustomer.buyer, id: draft.newBuyer.id))
    }

    // MARK: The panel line

    func testTheLineCountsSoldReservedAndProofs() {
        XCTAssertNil(EditionLine.text([], limited: false), "not a limited edition and nothing recorded: no line")
        XCTAssertEqual(EditionLine.text([], limited: true), "Edition: 0 of 7 sold")
        let list = [sale(1), sale(2), sale(3, state: EditionPrint.reserved), sale(4, state: EditionPrint.returned),
                    sale(1, kind: EditionPrint.apKind, state: EditionPrint.held)]
        XCTAssertEqual(EditionLine.text(list, limited: true), "Edition: 2 of 7 sold \u{00B7} 1 reserved or held \u{00B7} 1 of 3 AP")
        XCTAssertEqual(EditionLine.text((1...7).map { sale($0) }, limited: true), "Edition sold out (7 of 7)")
        XCTAssertNotNil(EditionLine.text([sale(1)], limited: false), "prints recorded before Limited was ticked off still show")
    }

    // MARK: Recording, Undo and Redo

    func testRecordingWritesThroughTheRegister() async throws {
        var draft = EditionSaleDraft(prints: [], versions: nil, today: today)
        draft.print.channel = "marketplace"
        draft.print.price = " 450 EUR "
        draft.print.order = "MK-1001"
        let problem = await record(draft)
        XCTAssertNil(problem)
        let saved = try XCTUnwrap(prints.first)
        XCTAssertEqual(prints.count, 1)
        XCTAssertEqual(saved.number, 1)
        XCTAssertEqual(saved.channel, "marketplace")
        XCTAssertEqual(saved.price, "450 EUR")
        XCTAssertEqual(saved.order, "MK-1001")
    }

    func testANonLimitedPhotoIsRefusedWithTheTickFirstMessageAndNothingIsWritten() async {
        limited = false
        var draft = EditionSaleDraft(prints: [], versions: nil, today: today)
        draft.customer = .newBuyer
        draft.newBuyer.name = "Ana"
        let problem = await record(draft)
        XCTAssertEqual(problem, EditionWords.notLimited)
        XCTAssertTrue(problem?.contains("Tick Limited edition first") == true)
        XCTAssertFalse(fm.fileExists(atPath: EditionFile.url(in: root).path))
        XCTAssertTrue(buyersSaved.isEmpty, "a refused sale leaves no new buyer behind")
    }

    func testATakenNumberIsRefusedBeforeTheBuyerIsSaved() async throws {
        try seed([sale(1)])
        var draft = EditionSaleDraft(prints: [], versions: nil, today: today)
        draft.print.number = 1
        draft.customer = .newBuyer
        draft.newBuyer.name = "Ana"
        let problem = await record(draft)
        XCTAssertEqual(problem, EditionWords.taken("1/7"))
        XCTAssertTrue(buyersSaved.isEmpty)
        XCTAssertEqual(prints.count, 1)
    }

    func testANewBuyerIsSavedFirstAndNamedOnThePrint() async throws {
        var draft = EditionSaleDraft(prints: [], versions: nil, today: today)
        draft.customer = .newBuyer
        draft.newBuyer.name = "Ana"
        let recorded = await record(draft); XCTAssertNil(recorded)
        XCTAssertEqual(buyersSaved.map(\.name), ["Ana"])
        XCTAssertEqual(prints.first?.customer, LicenceCustomer(kind: LicenceCustomer.buyer, id: buyersSaved[0].id))
    }

    func testUndoTakesTheSaleOffAndRedoRecordsItAgainWithItsNumber() async throws {
        try seed([sale(1)])
        let undo = undoManager()
        var reports: [String?] = []
        var expectation = XCTestExpectation(description: "undo written")
        let report: (String?) -> Void = { reports.append($0); expectation.fulfill() }
        undo.beginUndoGrouping()
        let draft = EditionSaleDraft(prints: prints, versions: nil, today: today)
        let problem = await record(draft, undo: undo, report: report); XCTAssertNil(problem)
        undo.endUndoGrouping()
        let recorded = try XCTUnwrap(prints.first { $0.number == 2 })
        XCTAssertEqual(undo.undoActionName, EditionWords.recordSaleAction)

        await step(undo, redo: false, expectation: expectation)
        XCTAssertEqual(prints.map(\.number), [1], "Undo takes the recorded print off; the earlier sale stays")
        XCTAssertTrue(undo.canRedo)
        XCTAssertEqual(undo.redoActionName, EditionWords.recordSaleAction)

        expectation = XCTestExpectation(description: "redo written")
        await step(undo, redo: true, expectation: expectation)
        let again = try XCTUnwrap(prints.first { $0.number == 2 })
        XCTAssertEqual(again.id, recorded.id, "Redo records the same print, same id and number")
        XCTAssertTrue(undo.canUndo)

        expectation = XCTestExpectation(description: "undo again")
        await step(undo, redo: false, expectation: expectation)
        XCTAssertEqual(prints.map(\.number), [1])
        XCTAssertEqual(reports, [nil, nil, nil])
    }

    func testRedoIsRefusedInPlainWordsWhenTheNumberWasTakenMeanwhile() async throws {
        let undo = undoManager()
        var reports: [String?] = []
        var expectation = XCTestExpectation(description: "undo written")
        let report: (String?) -> Void = { reports.append($0); expectation.fulfill() }
        undo.beginUndoGrouping()
        let recorded = await record(EditionSaleDraft(prints: [], versions: nil, today: today), undo: undo, report: report); XCTAssertNil(recorded)
        undo.endUndoGrouping()
        await step(undo, redo: false, expectation: expectation)
        try seed([sale(1)])
        expectation = XCTestExpectation(description: "redo refused")
        await step(undo, redo: true, expectation: expectation)
        XCTAssertEqual(reports.last, EditionWords.taken("1/7"))
        XCTAssertEqual(prints.count, 1)
    }

    func testWithoutAnUndoManagerTheSaleIsStillRecorded() async {
        let recorded = await record(EditionSaleDraft(prints: [], versions: nil, today: today), undo: nil); XCTAssertNil(recorded)
        XCTAssertEqual(prints.count, 1)
    }

    // MARK: The shared customer choice

    func testCustomerChoiceResolvesAsTheLicenceSheetDid() {
        let ana = LicenceCustomer(kind: LicenceCustomer.client, id: "c-1")
        XCTAssertNil(CustomerChoice.none.resolved(LicenceFile.Buyer(name: "x")).customer)
        XCTAssertEqual(CustomerChoice.customer(ana).resolved(LicenceFile.Buyer(name: "x")).customer, ana)
        XCTAssertNil(CustomerChoice.newBuyer.resolved(LicenceFile.Buyer(name: " ")).newBuyer)
        let made = CustomerChoice.newBuyer.resolved(LicenceFile.Buyer(name: " Bo "))
        XCTAssertEqual(made.newBuyer?.name, "Bo")
        XCTAssertEqual(made.customer?.kind, LicenceCustomer.buyer)
    }

    // MARK: The library

    func testTheLibraryReadsAndChangesTheRegisterBesideLicences() async throws {
        let settings = root.appending(path: "Settings", directoryHint: .isDirectory)
        let library = Library(persist: false, showDemo: false, personas: PersonaRegistry(folder: settings, keys: KeyStore.memory().store),
                              places: StoragePlaces(folder: settings))
        await library.reloadEditions()
        XCTAssertTrue(library.editions.editions.isEmpty)
        let first = await library.changeEditions(.record(sale(), photo: image, limited: true))
        XCTAssertNil(first)
        XCTAssertEqual(library.editions.prints(for: image).map(\.number), [1])
        XCTAssertTrue(fm.fileExists(atPath: EditionFile.url(in: library.personas.folder).path), "beside licences.json, in the settings folder")
        let refused = await library.changeEditions(.record(sale(), photo: image, limited: false))
        XCTAssertEqual(refused, EditionWords.notLimited)
    }
}
