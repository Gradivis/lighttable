//
//  NavigationTests.swift
//  LightTableTests
//
//  The navigation map's promises (docs/NAVIGATION.md): no dead ends, every place reachable by mouse, Back, Home and
//  Settings everywhere, Delete only ever Back, Esc closing the top layer first, nothing moving under a sheet, and the
//  document showing exactly this table. `LightTable --check-navigation` walks the same table in the running window.
//

import XCTest

final class NavigationTests: XCTestCase {
    typealias Map = NavigationMap
    typealias Place = NavigationMap.Place

    private func outcome(_ place: Place, _ input: Map.Input) -> Map.Outcome? {
        Map.edges.first { $0.from == place && $0.input == input }?.outcome
    }

    func testEachPlaceHasOneRowPerInput() {
        for place in Place.allCases {
            let inputs = Map.edges(from: place).map(\.input)
            XCTAssertEqual(inputs.count, Set(inputs).count, "\(place) lists an input twice")
        }
    }

    func testEveryPhotoshootStageAndFinalsSectionIsReachable() {
        XCTAssertEqual(Map.unreachablePhotoshootViews(), [])
    }

    func testAnUnreachablePhotoshootViewIsReported() {
        let mouseOnly = Map.reachable(from: .start) { !$0.isKey }
        XCTAssertTrue(mouseOnly.contains(.photoshoot))
        // The Photoshoot place cannot be reached: every stage and section is named.
        let noShoot = mouseOnly.subtracting([.photoshoot])
        XCTAssertEqual(Map.unreachablePhotoshootViews(places: noShoot).count, PhotoshootStages.all.count + FinalsSection.allCases.count)
        // Only the Vault page on the Finals side: the Finals sections have nowhere to show.
        let vaultOnly = PhotoshootStages.all.filter { $0.view.side == .originals || $0.id == "vault" }
        XCTAssertEqual(Map.unreachablePhotoshootViews(stages: vaultOnly), FinalsSection.allCases.map { "Finals section \($0.title)" })
        // Two stages with one id: a click cannot tell them apart.
        let twice = PhotoshootStages.all + [PhotoshootStages.all[0]]
        XCTAssertEqual(Map.unreachablePhotoshootViews(stages: twice).count, 1)
    }

    func testNoDeadEnds() {
        for place in Place.allCases {
            let exits = Map.edges(from: place).filter { $0.outcome.leaves(place) }
            XCTAssertTrue(exits.contains { !$0.input.isKey }, "\(place) cannot be left with the mouse")
            // The first picker is left by choosing a card: with the keyboard, that is Tab and Space under the system's
            // keyboard navigation, which the map does not model.
            if place != .start { XCTAssertTrue(exits.contains { $0.input.isKey }, "\(place) cannot be left with the keyboard") }
        }
    }

    func testEveryPlaceIsReachableByMouseFromTheFirstPicker() {
        XCTAssertEqual(Map.reachable(from: .start) { !$0.isKey }, Set(Place.allCases))
    }

    func testFromAGalleryTheKeyboardReachesEveryGalleryPlaceAndTheMainScreens() {
        let reached = Map.reachable(from: .photos, using: \.isKey)
        XCTAssertTrue(Set(Map.galleryPlaces).isSubset(of: reached))
        XCTAssertTrue([Place.personas, .home, .search, .clients].allSatisfy(reached.contains))
    }

    func testTheSearchAndTheSwitcherWorkFromEveryScreenWithAPersona() {
        for place in Map.barPlaces where place != .start {
            // Alpha 35: the search filters the Home it is typed on, so under Galleries it stays on Galleries.
            // FBB1: on Clients it filters the customers, so it stays there.
            let search: Map.Outcome = place == .clients ? .stays : [.galleries, .gallerySearch].contains(place) ? .to(.gallerySearch) : .to(.search)
            XCTAssertEqual(outcome(place, .searchField), search, "\(place)")
            XCTAssertEqual(outcome(place, .find), search, "\(place)")
            XCTAssertEqual(outcome(place, .switcherPersona), .to(.home), "\(place): choosing a persona shows its galleries")
        }
        for place in Map.galleryPlaces { XCTAssertEqual(outcome(place, .breadcrumb), .to(.galleries), "\(place)") }
    }

    func testTheTopBarAndTheSidebarAreOnEveryScreen() {
        for place in Map.barPlaces {
            for input in Map.topBar + Map.sidebar + [.back, .home] {
                XCTAssertNotNil(outcome(place, input), "\(place) has no \(input)")
            }
            XCTAssertEqual(outcome(place, .settingsItem), .settingsWindow)
        }
        XCTAssertEqual(Map.topBar, [.homeIcon, .backButton, .forwardButton, .searchField, .switcherPersona],
                       "Home, Back and Forward at the left, the search in the middle, the persona switcher at the far right")
        XCTAssertEqual(Map.sidebar, [.personasItem, .photoshootsItem, .galleriesItem, .clientsItem, .collagesItem, .vaultItem, .settingsItem],
                       "Collages under Customers (COL-M2), Vault under it (BATCH6), Settings last, at the foot")
    }

    func testBackGoesBackEverywhereButTheFirstPicker() {
        for place in Map.barPlaces {
            // BUG1: a photoshoot's Settings goes Back to its Photos, inside the photoshoot.
            let expected: Map.Outcome = place == .start ? .stays : place == .photoshootSettings ? .to(.photoshoot) : .back
            XCTAssertEqual(outcome(place, .backButton), expected, "\(place)")
            XCTAssertEqual(outcome(place, .back), expected, "\(place): ⌘[ does what the Back button does")
        }
    }

    func testTheKeysDoWhatTheirButtonsDo() {
        let pairs: [(Map.Input, Map.Input)] = [(.back, .backButton), (.forward, .forwardButton), (.personas, .personasItem),
                                               (.home, .homeIcon), (.home, .photoshootsItem), (.clients, .clientsItem),
                                               (.find, .searchField), (.section1, .photosTab),
                                               (.section2, .profilesTab), (.section3, .settingsTab),
                                               (.previousGallery, .previousGalleryButton), (.nextGallery, .nextGalleryButton)]
        for place in Map.barPlaces {
            for (key, button) in pairs {
                XCTAssertEqual(outcome(place, key), outcome(place, button), "\(place): \(key.rawValue) and \(button.rawValue)")
            }
        }
    }

    func testDeleteIsOnlyEverBack() {
        for edge in Map.edges where edge.input == .delete {
            XCTAssertTrue(edge.outcome == .stays || edge.outcome == outcome(edge.from, .back),
                          "\(edge.from): Delete must do what Back does, or nothing")
        }
        for place in [Place.loupe, .search, .gallerySearch, .publish, .newPersona, .start] {
            XCTAssertEqual(outcome(place, .delete), .stays, "\(place): Delete does nothing here")
        }
        for place in [Place.personas, .home, .galleries, .photoshoot, .clients, .client, .collages, .vault, .photos, .selection, .profiles, .gallerySettings] {
            XCTAssertEqual(outcome(place, .delete), .back, "\(place): Delete goes Back")
        }
    }

    func testEscClosesTheTopLayerFirst() {
        XCTAssertEqual(outcome(.loupe, .escape), .to(.selection), "the loupe closes to the grid, its photo selected")
        XCTAssertEqual(outcome(.selection, .escape), .to(.photos), "then the selection clears")
        XCTAssertEqual(outcome(.photos, .escape), .stays, "and Esc never leaves a screen")
        XCTAssertEqual(outcome(.publish, .escape), .to(.photos))
        XCTAssertEqual(outcome(.newPersona, .escape), .to(.personas))
        XCTAssertEqual(outcome(.gallerySearch, .escape), .to(.galleries))
        for place in [Place.start, .personas, .home, .galleries, .photoshoot, .clients, .client, .collages, .vault, .profiles, .gallerySettings] {
            XCTAssertEqual(outcome(place, .escape), .stays, "\(place)")
        }
    }

    func testNothingMovesUnderASheet() {
        for place in Place.allCases where place.isSheet {
            for edge in Map.edges(from: place) where ![.escape, .cancelButton].contains(edge.input) {
                XCTAssertEqual(edge.outcome, .stays, "\(place): \(edge.input.rawValue)")
            }
        }
    }

    func testTheFirstPickerOffersOnlyThePersonas() {
        for input in [Map.Input.homeIcon, .photoshootsItem, .clientsItem, .collagesItem, .vaultItem, .searchField, .switcherPersona, .home, .clients, .find,
                      .backButton, .back, .delete] {
            XCTAssertEqual(outcome(.start, input), .stays, input.rawValue)
        }
        XCTAssertEqual(Map.edges(from: .start).last?.input, .personaCard, "the row that leaves the first picker comes last")
    }

    func testTheDocumentShowsThisTable() throws {
        let doc = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "docs/NAVIGATION.md")
        let text = try String(contentsOf: doc, encoding: .utf8)
        XCTAssertTrue(text.contains(Map.markdown()), "docs/NAVIGATION.md is out of date: paste NavigationMap.markdown() between its markers")
    }

    // MARK: Navigator

    func testHomeAndClientsWaitForAPersona() {
        let nav = Navigator(start: .personas)
        XCTAssertFalse(nav.canGoHome, "the first picker has no persona yet")
        nav.choose(.persona("studio"))
        XCTAssertTrue(nav.canGoHome)
        nav.go(.personas)
        XCTAssertTrue(nav.canGoHome, "back on the picker, the chosen persona's Home is still there")
        nav.back()
        nav.back()
        XCTAssertFalse(nav.canGoHome)
    }

    func testForwardIsDroppedByGoingSomewhereNew() {
        let nav = Navigator(start: .personas)
        nav.choose(.persona("studio"))
        nav.go(.clients)
        nav.back()
        XCTAssertTrue(nav.canGoForward)
        nav.go(.personas)
        XCTAssertFalse(nav.canGoForward)
        XCTAssertEqual(nav.history, [.personas, .home, .personas])
    }

    func testGoingWhereTheWindowAlreadyIsAddsNothing() {
        let nav = Navigator(start: .personas)
        nav.choose(.persona("studio"))
        nav.go(.home)
        XCTAssertEqual(nav.history.count, 2, "Home from Home is not a step Back would have to undo")
    }

    // MARK: BUG1: Back inside a photoshoot

    private typealias Trail = PhotoshootTrail
    private func page(_ stage: String?, _ tab: PhotoshootTab = .photos, _ side: PhotoshootSide = .originals) -> Trail.Page {
        Trail.Page(stage: stage, tab: tab, side: side)
    }

    func testBackFromDecisionModeGoesToThePageItOpenedOver() {
        var trail = Trail(start: Trail.Place(page: page(nil)))
        trail.visit(Trail.Place(page: page("ingest")))
        trail.visit(Trail.Place(page: page("cull")))
        trail.visit(Trail.Place(page: page("cull"), overlay: .decision))
        XCTAssertEqual(trail.back(), Trail.Place(page: page("cull")), "Decision mode closes onto Cull, where it was started")
        XCTAssertEqual(trail.back(), Trail.Place(page: page("ingest")))
        XCTAssertEqual(trail.back(), Trail.Place(page: page(nil)))
        XCTAssertFalse(trail.canGoBack, "only now does Back leave the photoshoot")
        XCTAssertNil(trail.back())
    }

    func testDecisionModeStartedFromTheLoupeClosesBothInOnePress() {
        var trail = Trail(start: Trail.Place(page: page("cull")))
        trail.visit(Trail.Place(page: page("cull"), overlay: .loupe))
        trail.visit(Trail.Place(page: page("cull"), overlay: .decision))
        XCTAssertEqual(trail.back(), Trail.Place(page: page("cull")))
        XCTAssertFalse(trail.canGoBack)
    }

    func testClosingAnOverlayIsNotAStepOfItsOwn() {
        var trail = Trail(start: Trail.Place(page: page("ingest")))
        trail.visit(Trail.Place(page: page("cull")))
        trail.visit(Trail.Place(page: page("cull"), overlay: .loupe))
        trail.visit(Trail.Place(page: page("cull")))
        XCTAssertEqual(trail.back(), Trail.Place(page: page("ingest")), "Back after Esc does not land on the same page again")
    }

    func testBackFromEditsEditorSkipsTheEditPageItStandsIn() {
        var trail = Trail(start: Trail.Place(page: page("cull")))
        trail.visit(Trail.Place(page: page("edit")))
        trail.visit(Trail.Place(page: page("edit"), overlay: .editLanding))
        XCTAssertEqual(trail.places.count, 2)
        XCTAssertEqual(trail.destination, Trail.Place(page: page("cull")))
        XCTAssertEqual(trail.back(), Trail.Place(page: page("cull")))
    }

    func testAClosedOverlayIsNeverReopenedByBack() {
        var trail = Trail(start: Trail.Place(page: page("cull")))
        trail.visit(Trail.Place(page: page("finals", .photos, .finals), overlay: .loupe))
        trail.visit(Trail.Place(page: page("finals", .photos, .finals)))
        XCTAssertEqual(trail.back(), Trail.Place(page: page("cull")))
    }

    func testSettingsGoesBackToPhotos() {
        var trail = Trail(start: Trail.Place(page: page(nil)))
        trail.visit(Trail.Place(page: page(nil, .settings)))
        XCTAssertEqual(trail.back(), Trail.Place(page: page(nil)))
    }

    func testALoupeOpenAtTheStartClosesBeforeLeaving() {
        var trail = Trail(start: Trail.Place(page: page(nil), overlay: .loupe))
        XCTAssertTrue(trail.canGoBack)
        XCTAssertEqual(trail.back(), Trail.Place(page: page(nil)))
        XCTAssertFalse(trail.canGoBack)
    }

    func testTheNavigatorTriesThePhotoshootsBackFirst() {
        let nav = Navigator(start: .home)
        let shoot = URL(fileURLWithPath: "/tmp/shoot")
        nav.go(.photoshoot(shoot))
        var steps = 0
        nav.inner = Navigator.InnerBack(owner: UUID(), screen: .photoshoot(shoot), title: "Cull") { steps += 1 }
        XCTAssertEqual(nav.innerBackTitle, "Cull")
        nav.back()
        XCTAssertEqual(steps, 1)
        XCTAssertEqual(nav.current, .photoshoot(shoot), "still in the photoshoot")
        nav.inner = nil
        nav.back()
        XCTAssertEqual(nav.current, .home)
    }

    func testAPhotoshootsBackDoesNothingOnAnotherScreen() {
        let nav = Navigator(start: .home)
        let shoot = URL(fileURLWithPath: "/tmp/shoot")
        nav.inner = Navigator.InnerBack(owner: UUID(), screen: .photoshoot(shoot), title: "Cull") { XCTFail("not this screen's") }
        XCTAssertFalse(nav.canGoBack)
        XCTAssertNil(nav.innerBackTitle)
        nav.go(.clients)
        nav.back()
        XCTAssertEqual(nav.current, .home)
    }
}
