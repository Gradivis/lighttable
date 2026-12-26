//
//  AlphaThirtyTests.swift
//  LightTableTests
//
//  Alpha 30, the gallery Settings tab redesigned, over a throwaway Finals folder in the temporary folder: what shows only
//  when it applies (the originals link at full size, the consent warning, the cover and documents notes), More settings
//  closed by default, the expiry date kept in the sidecar though not shown, and the map's new Settings controls.
//

import XCTest

@MainActor
final class AlphaThirtyTests: XCTestCase {
    private var finals: URL!

    override func setUpWithError() throws {
        finals = FileManager.default.testTemporaryDirectory.appending(path: "LightTableAlpha30-\(UUID().uuidString)/Finals", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: finals, withIntermediateDirectories: true)
    }

    override func tearDown() {
        if let finals { try? FileManager.default.removeItem(at: finals.deletingLastPathComponent()) }
    }

    func testTheOriginalsLinkIsAskedForOnlyAtFullSize() {
        XCTAssertFalse(SettingsLayout.showsOriginalsLink(.off))
        XCTAssertFalse(SettingsLayout.showsOriginalsLink(.web))
        XCTAssertTrue(SettingsLayout.showsOriginalsLink(.full))
    }

    func testEachDownloadChoiceHasItsOwnLabelAndOneSentence() {
        XCTAssertEqual(DownloadLevel.allCases.map(SettingsLayout.label), ["No downloads", "Web size", "Full size"])
        let notes = DownloadLevel.allCases.map(SettingsLayout.downloadsNote)
        XCTAssertEqual(Set(notes).count, 3)
        XCTAssertTrue(SettingsLayout.downloadsNote(.full).contains("originals link"))
        for note in notes { XCTAssertFalse(note.contains("\u{2014}"), "no em dashes in the app's wording: \(note)") }
    }

    func testMoreSettingsIsClosedWhenTheAppStarts() {
        XCTAssertFalse(SettingsLayout.moreOpen)
    }

    func testTheConsentWarningShowsOnlyWhenConsentIsSharedByMoreThanOneVisitor() {
        let g = Gallery(folder: finals)
        g.master.enabled = false
        g.profiles = [Profile(id: "anna", name: "Anna", pin: "222222"), Profile(id: "ben", name: "Ben", pin: "333333")]
        g.consent = false
        XCTAssertNil(PublishPlan.consentWarning(g), "no consent, no warning")
        g.consent = true
        XCTAssertNotNil(PublishPlan.consentWarning(g))
        g.profiles.removeLast()
        XCTAssertNil(PublishPlan.consentWarning(g), "one visitor shares with nobody")
    }

    func testTheCoverNoteShowsOnlyWhenTheChosenCoverHasGone() {
        let g = Gallery(folder: finals)
        XCTAssertNil(SettingsLayout.coverMissingNote(g), "no cover chosen")
        g.coverKey = "IMG_0042.jpg"
        XCTAssertEqual(SettingsLayout.coverMissingNote(g)?.contains("IMG_0042.jpg"), true)
    }

    func testTheDocumentsWarningShowsOnlyWhenTheDocumentsCannotBeLookedFor() {
        let g = Gallery(folder: finals)
        g.requires = []
        XCTAssertNil(SettingsLayout.documentsWarning(g, clientHasFolder: false), "nothing needed, nothing wrong")
        g.requires = [Requirements.contract]
        XCTAssertNotNil(SettingsLayout.documentsWarning(g, clientHasFolder: false), "no client")
        g.client = Client(id: "anna", name: "Anna Ferreira")
        XCTAssertEqual(SettingsLayout.documentsWarning(g, clientHasFolder: false)?.contains("Anna Ferreira"), true, "no client folder")
        XCTAssertNil(SettingsLayout.documentsWarning(g, clientHasFolder: true))
    }

    func testTheWebAddressIsSitePathAndSlug() {
        let g = Gallery(folder: finals)
        g.site = "photos.example.org"
        g.slug = "anna-tomas"
        XCTAssertEqual(SettingsLayout.webAddress(g), "https://photos.example.org\(g.urlPath)anna-tomas/")
        g.site = ""
        XCTAssertTrue(SettingsLayout.webAddress(g).hasPrefix("https://gallery.example.com/"))
    }

    /// Expiry is hidden from Settings, not removed: a date in the sidecar is read and written back as it was.
    func testTheExpiryDateIsStillKeptInTheSidecar() throws {
        let g = Gallery(folder: finals)
        g.expires = Gallery.day.date(from: "2027-01-31")
        g.save()
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: g.sidecarURL)) as? [String: Any])
        XCTAssertEqual(raw["expires"] as? String, "2027-01-31")
        XCTAssertEqual(Gallery(folder: finals).expires, Gallery.day.date(from: "2027-01-31"))
    }

    func testTheSettingsTabsNewControlsAreInTheMap() {
        typealias Map = NavigationMap
        func outcome(_ place: Map.Place, _ input: Map.Input) -> Map.Outcome? {
            Map.edges.first { $0.from == place && $0.input == input }?.outcome
        }
        XCTAssertEqual(outcome(.gallerySettings, .moreSettings), .stays)
        XCTAssertEqual(outcome(.gallerySettings, .addDocumentMenu), .stays)
        XCTAssertEqual(outcome(.gallerySettings, .clientOptionsMenu), .stays)
        XCTAssertNil(outcome(.gallerySettings, .newContractMenu), "+ New contract's templates are in + Add document now")
        XCTAssertEqual(outcome(.client, .newContractMenu), .stays, "the client page keeps its own")
        XCTAssertFalse(Map.Input.moreSettings.opensMenu, "More settings is clicked for real")
        for input in [Map.Input.moreSettings, .addDocumentMenu, .clientOptionsMenu] {
            XCTAssertFalse(input.isKey)
            XCTAssertEqual(Map.edges.filter { $0.input == input }.map(\.from), [.gallerySettings], "\(input) is only on Gallery Settings")
        }
    }
}
