//
//  FeedbackBTests.swift
//  LightTableTests
//
//  FBB1: a default persona, the photoshoot header's catalog button and gallery link,
//  Import Gallery tucked away, and Customers listed once each with persona and category filters and a forgiving search.
//

import AppKit
import LightTableKit
import XCTest

@MainActor
final class FeedbackBTests: XCTestCase {
    private func persona(_ id: String, example: Bool = false) -> Persona {
        var p = Persona(id: id, name: id)
        p.isExample = example
        return p
    }

    private func entry(_ kind: String, _ id: String, _ name: String, _ category: CustomerCategory = .client) -> CustomerEntry {
        CustomerEntry(customer: LicenceCustomer(kind: kind, id: id), name: name, category: category)
    }

    private func source(_ path: String) throws -> String {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: repo.appending(path: path), encoding: .utf8)
    }

    // MARK: Default persona

    func testNeverChosenTakesIntrepidLibertineOnceWhenItExists() {
        let personas = [persona("dinidh"), persona("intrepid-libertine"), persona("studio", example: true)]
        XCTAssertEqual(DefaultPersona.resolve(stored: nil, personas: personas).open, "intrepid-libertine")
        XCTAssertEqual(DefaultPersona.resolve(stored: nil, personas: personas).write, "intrepid-libertine", "written once")
        XCTAssertNil(DefaultPersona.resolve(stored: nil, personas: [persona("dinidh")]).open, "no such persona: the picker as before")
        XCTAssertNil(DefaultPersona.resolve(stored: nil, personas: [persona("dinidh")]).write)
    }

    func testAChoiceIsKeptNoneSticksAndAGoneOrExamplePersonaOpensNothing() {
        let personas = [persona("dinidh"), persona("intrepid-libertine"), persona("studio", example: true)]
        XCTAssertEqual(DefaultPersona.resolve(stored: "dinidh", personas: personas).open, "dinidh")
        XCTAssertNil(DefaultPersona.resolve(stored: "dinidh", personas: personas).write)
        XCTAssertNil(DefaultPersona.resolve(stored: "", personas: personas).open, "None chosen stays none")
        XCTAssertNil(DefaultPersona.resolve(stored: "", personas: personas).write)
        XCTAssertNil(DefaultPersona.resolve(stored: "gone", personas: personas).open)
        XCTAssertNil(DefaultPersona.resolve(stored: "studio", personas: personas).open)
        XCTAssertEqual(UISettings.kinds[DefaultPersona.key].map { "\($0)" }, "text")
    }

    func testTheStartingPickerTakesTheDefaultSoTheSidebarIsClickable() {
        let navigator = Navigator(start: .personas)
        XCTAssertFalse(navigator.canGoHome)
        navigator.start(with: "intrepid-libertine")
        XCTAssertTrue(navigator.canGoHome, "Photoshoots, Galleries, Customers and Collages are enabled")
        XCTAssertEqual(navigator.current, .personas)
        XCTAssertFalse(navigator.canGoBack, "nothing pushed onto the history")
        navigator.go(.home)
        navigator.start(with: "dinidh")
        XCTAssertEqual(navigator.personaID, "intrepid-libertine", "never after the user has moved")
    }

    // MARK: Photoshoot header

    func testTheCatalogButtonIsHisSymbolWithTheInstructionAndNoPath() throws {
        XCTAssertEqual(LightroomCatalogue.symbol, "l.circle")
        XCTAssertNotNil(NSImage(systemSymbolName: LightroomCatalogue.symbol, accessibilityDescription: nil))
        XCTAssertTrue(LightroomCatalogue.help.hasPrefix("Create your Lightroom catalog here"))
        XCTAssertFalse(LightroomCatalogue.help.contains("/"), "no path")
        let view = try source("LightTable/Views/PhotoshootView.swift")
        XCTAssertFalse(view.contains("copyPath"), "Copy Path is gone")
        XCTAssertFalse(view.contains("catalogueLine"), "the line under the title is gone")
        let button = try XCTUnwrap(view.range(of: "\"photoshoot.lightroom\""))
        let finder = try XCTUnwrap(view.range(of: "\"photoshoot.finder\""))
        XCTAssertLessThan(button.lowerBound, finder.lowerBound, "left of Show in Finder")
        XCTAssertTrue(view.contains("Settings"), "linking stays in the Settings tab")
    }

    func testTheGalleryLinkSaysOpenLinkedGallery() throws {
        XCTAssertEqual(PhotoshootWords.openLinkedGallery, "Open Linked Gallery")
        let view = try source("LightTable/Views/PhotoshootView.swift")
        XCTAssertTrue(view.contains("Label(PhotoshootWords.openLinkedGallery"))
        XCTAssertFalse(view.contains("Label(gallery.name, systemImage: \"photo.on.rectangle\")"))
    }

    // MARK: Customers

    func testACustomerIsListedOnceWithItsOwnerAndTheOthersItTouches() {
        let il = PersonaScope.persona("intrepid-libertine"), dinidh = PersonaScope.persona("dinidh")
        let sona = entry(LicenceCustomer.client, "sona", "Sona Garrick")
        let testagency = entry(LicenceCustomer.buyer, "testagency", "Testagency", .exclusiveAgency)
        let list = CustomerListing.merge([(il, [sona, testagency]), (dinidh, [sona, testagency])]) { $0.id == "sona" ? dinidh : nil }
        XCTAssertEqual(list.map(\.entry.name), ["Sona Garrick", "Testagency"])
        XCTAssertEqual(list[0].primary, dinidh, "the client folder's persona owns it")
        XCTAssertEqual(list[0].others, [il])
        XCTAssertNil(list[1].primary, "a buyer has no persona")
        XCTAssertEqual(list[1].others, [])
        let named = CustomerListing.merge([(il, [sona])]) { _ in nil }
        XCTAssertEqual(named[0].primary, il, "no folder: the first persona naming it")
    }

    func testFiltersByPersonaCategoryAndSearch() {
        let il = PersonaScope.persona("intrepid-libertine"), dinidh = PersonaScope.persona("dinidh")
        let list = [CustomerListing(entry: entry(LicenceCustomer.client, "sona", "Sona Garrick"), primary: dinidh),
                    CustomerListing(entry: entry(LicenceCustomer.buyer, "testagency", "Testagency", .exclusiveAgency), primary: nil)]
        XCTAssertEqual(CustomerListing.filter(list, persona: il, category: nil, search: "").map(\.id.id), ["testagency"], "buyers under every persona")
        XCTAssertEqual(CustomerListing.filter(list, persona: nil, category: nil, search: "").count, 2, "All personas")
        XCTAssertEqual(CustomerListing.filter(list, persona: nil, category: .exclusiveAgency, search: "").map(\.id.id), ["testagency"])
        XCTAssertEqual(CustomerListing.filter(list, persona: nil, category: nil, search: "testi").map(\.id.id), ["testagency"])
    }

    func testTheSearchForgivesCaseAccentsAndOneSlip() {
        XCTAssertTrue(CustomerSearch.matches("Testagency", "testi"), "his search")
        XCTAssertTrue(CustomerSearch.matches("Testagency", "Testegency"))
        XCTAssertTrue(CustomerSearch.matches("Testagency", "TEST"))
        XCTAssertTrue(CustomerSearch.matches("Brontë Atelier", "bronte atel"))
        XCTAssertTrue(CustomerSearch.matches("Anyone", ""))
        XCTAssertFalse(CustomerSearch.matches("Testagency", "tx"), "short words are matched exactly")
        XCTAssertFalse(CustomerSearch.matches("Testagency", "marketplace"))
        XCTAssertFalse(CustomerSearch.matches("Sona Garrick", "rosalind"))
    }

    func testSameNamesAreReportedNeverMerged() {
        let list = [CustomerListing(entry: entry(LicenceCustomer.client, "pexels", "Pexels", .freeSite), primary: .persona("dinidh")),
                    CustomerListing(entry: entry(LicenceCustomer.buyer, "pexels-2", "pexels", .freeSite), primary: nil),
                    CustomerListing(entry: entry(LicenceCustomer.buyer, "agencia", "Agencia", .agency), primary: nil)]
        XCTAssertEqual(CustomerListing.sameNames(list).map { $0.map(\.id.id) }, [["pexels", "pexels-2"]])
    }

    func testTheTopBarSearchStaysOnCustomersAndHomeFindsCustomers() throws {
        let content = try source("LightTable/Views/ContentView.swift")
        XCTAssertTrue(content.contains("navigator.current != .clients { navigator.go(.home) }"))
        XCTAssertTrue(content.contains("ClientsView(library: library, navigator: navigator, search: $search)"))
        XCTAssertTrue(try source("LightTable/Views/HomeView.swift").contains("foundCustomers"))
    }
}
