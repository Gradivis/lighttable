import XCTest

final class FinalsLicensingStateTests: XCTestCase {
    private let list = SalesChannel.examples

    private func make(_ webshop: Webshop?, _ channels: [ChannelRecord] = []) -> FinalsLicensingState {
        FinalsLicensingState.make(webshop: webshop, channels: channels, list: list)
    }

    func testNoWebshopBlockMeansEverythingOffAndNothingIncluded() {
        let state = make(nil)
        XCTAssertFalse(state.include)
        XCTAssertEqual(state.title, "")
        XCTAssertEqual(state.controls.map(\.right), WebshopRight.allCases)
        XCTAssertTrue(state.controls.allSatisfy { !$0.isOn && $0.isEnabled })
        XCTAssertTrue(state.warnings.isEmpty)
        XCTAssertEqual(state.channelCount, 0)
    }

    func testLimitedEditionOnLocksPrintDigitalAndCommercial() {
        let state = make(Webshop(include: true, title: "Halo", rights: WebshopRights(limited: true)))
        XCTAssertTrue(state.control(.limited).isOn)
        XCTAssertTrue(state.control(.limited).isEnabled)
        for right in [WebshopRight.print, .digital, .commercial] {
            XCTAssertFalse(state.control(right).isOn)
            XCTAssertFalse(state.control(right).isEnabled)
            XCTAssertNotNil(state.control(right).explanation)
        }
        XCTAssertEqual(state.title, "Halo")
    }

    func testLimitedEditionOffAllowsAnyCombination() {
        let state = make(Webshop(include: true, rights: WebshopRights(print: true, digital: true, commercial: true)))
        XCTAssertTrue(state.controls.allSatisfy { $0.isEnabled })
        XCTAssertTrue(state.control(.print).isOn && state.control(.digital).isOn && state.control(.commercial).isOn)
        XCTAssertFalse(state.control(.limited).isOn)
    }

    func testReleasedFreeDisablesDigitalAndCommercialWithAnExplanation() {
        let state = make(Webshop(include: true), [ChannelRecord(channel: "pexels", status: .listed)])
        for right in [WebshopRight.digital, .commercial] {
            XCTAssertFalse(state.control(right).isEnabled)
            XCTAssertTrue(state.control(right).explanation?.contains("Pexels") == true)
        }
        XCTAssertTrue(state.control(.print).isEnabled)
        XCTAssertTrue(state.control(.limited).isEnabled)
        XCTAssertEqual(state.channelCount, 1)
    }

    func testCommercialAlwaysSaysItIncludesEditorial() {
        XCTAssertEqual(make(Webshop(include: true)).control(.commercial).explanation, FinalsLicensingState.commercialCaption)
    }

    func testAMildNoteShowsOnLimitedWhenReleasedFree() {
        let state = make(Webshop(include: true), [ChannelRecord(channel: "pexels")])
        let words = state.control(.limited).explanation ?? ""
        XCTAssertTrue(words.contains("freely available"))
        XCTAssertTrue(words.contains("limited edition"))
    }

    func testDigitalOnWithAReleasedFreeChannelStaysEnabledAndExplained() {
        let state = make(Webshop(include: true, rights: WebshopRights(digital: true)), [ChannelRecord(channel: "pexels")])
        XCTAssertTrue(state.control(.digital).isOn)
        XCTAssertTrue(state.control(.digital).isEnabled)
        XCTAssertTrue(state.control(.digital).explanation?.contains("Pexels") == true)
    }

    func testReleasedFreeTogetherWithLimitedOn() {
        let state = make(Webshop(include: true, rights: WebshopRights(limited: true)), [ChannelRecord(channel: "pexels")])
        XCTAssertTrue(state.control(.limited).isEnabled)
        XCTAssertTrue(state.control(.limited).explanation?.contains("freely available") == true)
        XCTAssertFalse(state.control(.digital).isEnabled)
        XCTAssertEqual(state.control(.digital).explanation, WebshopRules.limitedNote)
    }

    func testLimitedSentenceIsOneSentenceInBothPlaces() {
        let state = make(Webshop(include: true, rights: WebshopRights(limited: true)))
        XCTAssertEqual(state.control(.limited).explanation, WebshopRules.limitedNote)
        XCTAssertEqual(state.control(.print).explanation, WebshopRules.limitedNote)
        XCTAssertEqual(state.explanations, [WebshopRules.limitedNote])
    }

    func testRightsOnWithIncludeOffStayVisibleAndCanBeTurnedOff() {
        let state = make(Webshop(include: false, rights: WebshopRights(print: true)))
        XCTAssertTrue(state.showsRights)
        XCTAssertTrue(state.isInteractive(state.control(.print)))
        XCTAssertFalse(state.isInteractive(state.control(.digital)))
        XCTAssertFalse(make(Webshop(include: false)).showsRights)
        XCTAssertFalse(make(nil).showsRights)
    }

    func testExplanationsAreSortedAndStable() {
        let state = make(Webshop(include: true), [ChannelRecord(channel: "pexels")])
        XCTAssertEqual(state.explanations, state.explanations.sorted())
        XCTAssertEqual(state.explanations, make(Webshop(include: true), [ChannelRecord(channel: "pexels")]).explanations)
        XCTAssertEqual(Set(state.explanations).count, state.explanations.count)
    }

    func testNormalisedTitle() {
        XCTAssertEqual(FinalsLicensingState.normalisedTitle("  Halo \n"), "Halo")
        XCTAssertEqual(FinalsLicensingState.normalisedTitle(" \n\t "), "")
        XCTAssertEqual(FinalsLicensingState.normalisedTitle("One\nTwo"), "One Two")
        XCTAssertEqual(FinalsLicensingState.normalisedTitle(String(repeating: "a", count: 121)).count, 120)
        let emoji = String(repeating: "é😀", count: 70)
        let capped = FinalsLicensingState.normalisedTitle(emoji)
        XCTAssertEqual(capped.count, 120)
        XCTAssertEqual(capped, String(emoji.prefix(120)))
    }

    func testTitleToCommit() {
        XCTAssertNil(FinalsLicensingState.titleToCommit(draft: "X", edited: false, saved: "Y"))
        XCTAssertNil(FinalsLicensingState.titleToCommit(draft: "", edited: false, saved: "X"), "picks loaded late")
        XCTAssertEqual(FinalsLicensingState.titleToCommit(draft: " New ", edited: true, saved: "Old"), "New")
        XCTAssertNil(FinalsLicensingState.titleToCommit(draft: "Same", edited: true, saved: "Same"), "saved changed underneath to the draft")
        XCTAssertNil(FinalsLicensingState.titleToCommit(draft: "  ", edited: true, saved: nil))
        XCTAssertEqual(FinalsLicensingState.titleToCommit(draft: "Halo", edited: true, saved: nil), "Halo")
    }

    func testWarningsShowWhenTheFileBreaksACap() {
        let broken = Webshop(include: true, rights: WebshopRights(limited: true, print: true))
        let state = make(broken, [ChannelRecord(channel: "marketplace", editionAllocation: 5), ChannelRecord(channel: "own-shop", editionAllocation: 5)])
        XCTAssertGreaterThanOrEqual(state.warnings.count, 2)
        XCTAssertTrue(state.control(.print).isOn, "what is on disk is shown as it is")
        XCTAssertTrue(state.control(.print).isEnabled, "and can be turned off")
    }

    func testTheSyncControlIsInertAndTheViewDoesNoNetworkWork() throws {
        XCTAssertTrue(FinalsLicensingSync.syncIsInert)
        XCTAssertEqual(FinalsLicensingSync.help, "Syncing with the shop comes later")
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "LightTable/Views/FinalsLicensingPanel.swift")
        let text = try String(contentsOf: source, encoding: .utf8)
        for symbol in ["URLSession", "Process", "NWConnection", "ssh", "FileManager", "NSWorkspace"] {
            XCTAssertFalse(text.contains(symbol), "\(symbol) must not appear in the licensing panel")
        }
    }

    func testTheLicensedFilter() {
        XCTAssertTrue(PhotoMarksFilter.Content.all.contains(.licensed))
        XCTAssertEqual(PhotoMarksFilter.Content.licensed.label, "Licensed photos")
        for licensed in [true, false] {
            XCTAssertTrue(PhotoMarksFilter(content: .any).passes(rating: 0, content: [], licensed: licensed))
            XCTAssertEqual(PhotoMarksFilter(content: .unflagged).passes(rating: 0, content: [], licensed: licensed), true)
            XCTAssertFalse(PhotoMarksFilter(content: .unflagged).passes(rating: 0, content: ["nudity"], licensed: licensed))
            XCTAssertEqual(PhotoMarksFilter(content: .flag(.nudity)).passes(rating: 0, content: ["nudity"], licensed: licensed), true)
            XCTAssertFalse(PhotoMarksFilter(content: .flag(.sexual)).passes(rating: 0, content: ["nudity"], licensed: licensed))
            XCTAssertEqual(PhotoMarksFilter(content: .licensed).passes(rating: 0, content: [], licensed: licensed), licensed)
        }
    }

    func testARatingNeverHidesAPhotoUnderAnyContentExceptByTheMinimumTheUserSet() {
        let anything = PhotoMarksFilter(minRating: 0, content: .any)
        XCTAssertTrue(anything.passes(rating: 0, content: [], licensed: false), "unrated still shows with no minimum")
        XCTAssertTrue(anything.passes(rating: 1, content: ["explicit"], licensed: true))
    }
}
