//
//  ResumePlaceTests.swift
//  LightTableTests
//
//  RESUME1: where the window was left, kept in preferences.json and put back at launch. The stored form (round trip,
//  unknown keys kept, a newer place never read or written over), the saves (coalesced a second after the last change,
//  never before the restore or in a test launch), and the restore with everything there, a photo gone, a photoshoot
//  gone, and a filter this version does not know. Model only; temporary folders; nothing is deleted.
//

import XCTest

@MainActor
final class ResumePlaceTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default
    private let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/compat", directoryHint: .isDirectory)
    private let lisbon = URL(fileURLWithPath: "/Studio/Lisbon", isDirectory: true)

    override func setUpWithError() throws {
        root = fm.testTemporaryDirectory.appending(path: "LightTableResumePlaceTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private func settings() throws -> URL {
        let folder = root.appending(path: "Settings-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private var full: ResumePlace { full(filter: .picked) }

    /// BATCH4: Finals no longer offers Final Selection, so the stored `.picked` comes back as All.
    private var restoredFull: ResumePlace { full(filter: .all) }

    private func full(filter: OriginalsFilter) -> ResumePlace {
        var place = ResumePlace(screen: "photoshoot", persona: "fx")
        place.photoshoot = "id-Lisbon"
        return place.with(ShootResume(tab: .photos, side: .finals, finalsV1: true, loupe: true, photo: "Day 1/Lisbon 7.jpg", top: "Day 1/Lisbon 4.jpg",
                                      topIndex: 3, filter: filter, marks: PhotoMarksFilter(minRating: 3, ratingMatch: .exactly, content: .flag(.nudity)),
                                      sort: .appleScore))
    }

    private func world(shoots: [String: Bool] = ["id-Lisbon": true], personas: Set<String> = ["fx"], galleries: Set<String> = [],
                       clients: Set<String> = []) -> ResumeWorld {
        ResumeWorld(personaExists: { personas.contains($0) },
                    photoshoot: { [lisbon] id in shoots[id].map { (lisbon, PersonaScope.persona("fx"), $0) } },
                    gallery: { id in galleries.contains(id) ? (URL(fileURLWithPath: "/Galleries/\(id)"), PersonaScope.persona("fx")) : nil },
                    clientExists: { id, _ in clients.contains(id) })
    }

    // MARK: The stored form

    func testAPlaceRoundTripsThroughPreferencesJsonAcrossALaunch() throws {
        let folder = try settings()
        ResumePlace.write(full, to: PreferencesStore(folder: folder))
        let again = PreferencesStore(folder: folder)
        XCTAssertFalse(again.holdsUnreadable(ResumePlace.preferencesKey), "a key with no isValid case reads as unreadable (FIX-PREFS1)")
        XCTAssertEqual(ResumePlace.read(again.object(forKey: ResumePlace.preferencesKey)), full)
        XCTAssertEqual(ResumeTracker(store: again, saves: true).stored, full)
    }

    func testTheFixtureReadsAndARewriteKeepsWhatThisVersionDoesNotKnow() throws {
        let folder = try settings()
        try fm.copyItem(at: fixtures.appending(path: "alpha-resume1/preferences.json"), to: folder.appending(path: PreferencesStore.fileName))
        let store = PreferencesStore(folder: folder)
        XCTAssertEqual(ResumePlace.read(store.object(forKey: ResumePlace.preferencesKey)), full)

        ResumePlace.write(ResumePlace(screen: "clients", persona: "fx"), to: store)
        let stored = try XCTUnwrap(JSONFile.read(folder.appending(path: PreferencesStore.fileName))?[ResumePlace.preferencesKey] as? [String: Any])
        XCTAssertEqual(stored["futureResumeKey"] as? String, "kept")
        XCTAssertEqual(stored["screen"] as? String, "clients")
        XCTAssertNil(stored["photo"], "a field this version knows and no longer has goes")
        XCTAssertEqual(ResumePlace.read(PreferencesStore(folder: folder).object(forKey: ResumePlace.preferencesKey)), ResumePlace(screen: "clients", persona: "fx"))
    }

    func testAPlaceFromANewerLightTableReadsAsNothingAndIsNeverWrittenOver() throws {
        let folder = try settings()
        let newer: [String: Any] = ["version": 1, ResumePlace.preferencesKey: ["version": 2, "screen": "somewhereNew", "photoshoot": "id-Lisbon"]]
        try JSONSerialization.data(withJSONObject: newer).write(to: folder.appending(path: PreferencesStore.fileName))
        let store = PreferencesStore(folder: folder)
        let tracker = ResumeTracker(store: store, saves: true) { place, store, _ in ResumePlace.write(place, to: store) }
        XCTAssertNil(tracker.stored)
        let navigator = Navigator(start: .personas)
        tracker.restore(in: world(), navigator: navigator)
        XCTAssertEqual(navigator.current, .personas, "nothing restored")

        tracker.navigated(to: ResumePlace(screen: "home", persona: "fx"))
        tracker.flush()
        let stored = try XCTUnwrap(JSONFile.read(folder.appending(path: PreferencesStore.fileName))?[ResumePlace.preferencesKey] as? [String: Any])
        XCTAssertEqual(stored["version"] as? Int, 2)
        XCTAssertEqual(stored["screen"] as? String, "somewhereNew")
    }

    // MARK: Saving

    func testTheDebouncerRunsOnceAfterTheLastOfManyRequests() async {
        var runs = 0
        let debouncer = Debouncer(delay: .milliseconds(20)) { runs += 1 }
        for _ in 0..<5 { debouncer.schedule() }
        await debouncer.pending?.value
        XCTAssertEqual(runs, 1)
        debouncer.schedule()
        XCTAssertTrue(debouncer.cancel())
        XCTAssertFalse(debouncer.cancel())
        XCTAssertEqual(runs, 1, "a cancelled wait runs nothing")
    }

    func testChangesAreCoalescedIntoOneSaveOfTheLatestPlaceOnlyAfterTheRestore() async {
        var writes: [ResumePlace] = []
        let tracker = ResumeTracker(store: PreferencesStore(folder: nil), saves: true, delay: .milliseconds(20)) { place, _, _ in writes.append(place) }
        tracker.navigated(to: ResumePlace(screen: "home", persona: "fx"))
        XCTAssertNil(tracker.saver.pending, "nothing is saved before the restore has run")

        tracker.restore(in: world(), navigator: Navigator(start: .personas))
        tracker.navigated(to: ResumePlace(screen: "galleries", persona: "fx"))
        var shoot = ResumePlace(screen: "photoshoot", persona: "fx")
        shoot.photoshoot = "id-Lisbon"
        tracker.navigated(to: shoot)
        tracker.photoshootChanged(ShootResume(side: .finals, photo: "1.jpg"), photoshoot: "id-Lisbon")
        tracker.anchor(photoshoot: "id-Lisbon") { ("9.jpg", 4) }
        await tracker.saver.pending?.value
        XCTAssertEqual(writes.count, 1)
        XCTAssertEqual(writes.last?.screen, "photoshoot")
        XCTAssertEqual(writes.last?.side, "finals")
        XCTAssertEqual(writes.last?.photo, "1.jpg")
        XCTAssertEqual(writes.last?.top, "9.jpg", "the top photo in view, from the grid's scroll position")
        XCTAssertEqual(writes.last?.topIndex, 4)

        tracker.navigated(to: ResumePlace(screen: "clients", persona: "fx"))
        tracker.flush()
        XCTAssertEqual(writes.map(\.screen), ["photoshoot", "clients"], "quitting writes a waiting save at once")
        XCTAssertNil(tracker.saver.pending)
        tracker.flush()
        XCTAssertEqual(writes.count, 3, "quitting always writes, even a place handed to a write that may not have landed")
        XCTAssertNil(writes.last?.side, "another screen carries no photoshoot state")
    }

    func testATestOrCheckLaunchNeverSavesOrRestores() async {
        var writes = 0
        let tracker = ResumeTracker(store: PreferencesStore(folder: nil), saves: false) { _, _, _ in writes += 1 }
        let library = Library(persist: false)
        let navigator = Navigator(start: .personas)
        await tracker.restore(library: library, navigator: navigator)
        tracker.navigated(to: ResumePlace(screen: "home"))
        tracker.flush()
        XCTAssertEqual(writes, 0)
        XCTAssertEqual(navigator.current, .personas)
        XCTAssertFalse(ResumeTracker.shared.saves, "the shared tracker in a test launch")
    }

    // MARK: Restoring

    func testEverythingThereIsPutBack() throws {
        let store = PreferencesStore(folder: nil)
        ResumePlace.write(full, to: store)
        let restoring = ResumeTracker(store: store, saves: true) { _, _, _ in }
        let navigator = Navigator(start: .personas)
        restoring.restore(in: world(), navigator: navigator)
        XCTAssertEqual(navigator.current, .photoshoot(lisbon))
        XCTAssertEqual(navigator.scope, .persona("fx"))
        XCTAssertFalse(navigator.canGoBack, "the start, never pushed")
        XCTAssertNil(restoring.take(for: URL(fileURLWithPath: "/Studio/Elsewhere")), "only for its own photoshoot")

        let state = try XCTUnwrap(restoring.take(for: lisbon))
        // BATCH4: a remembered Final Selection on Finals resumes as All.
        XCTAssertEqual(state, ShootResume(tab: .photos, side: .finals, finalsV1: true, loupe: true, photo: "Day 1/Lisbon 7.jpg", top: "Day 1/Lisbon 4.jpg",
                                          topIndex: 3, filter: .all, marks: PhotoMarksFilter(minRating: 3, ratingMatch: .exactly, content: .flag(.nudity)), sort: .appleScore))
        XCTAssertNil(restoring.take(for: lisbon), "taken once")

        let landing = state.landing(shown: ["Day 1/Lisbon 1.jpg", "Day 1/Lisbon 4.jpg", "Day 1/Lisbon 7.jpg"])
        XCTAssertEqual(landing, ShootResume.Landing(highlight: "Day 1/Lisbon 7.jpg", loupe: true, scroll: "Day 1/Lisbon 4.jpg", atTop: true),
                       "a final's loupe opens again")

        var original = state
        original.side = .originals
        let originalLanding = original.landing(shown: ["Day 1/Lisbon 1.jpg", "Day 1/Lisbon 4.jpg", "Day 1/Lisbon 7.jpg"])
        XCTAssertEqual(originalLanding.highlight, "Day 1/Lisbon 7.jpg")
        XCTAssertFalse(originalLanding.loupe, "an original's loupe (and its editor) is not opened at launch, before the engine has warmed up")
    }

    func testTheRestoredStateIsWhatIsSavedUntilItsScreenTakesIt() async {
        var writes: [ResumePlace] = []
        let store = PreferencesStore(folder: nil)
        ResumePlace.write(full, to: store)
        let tracker = ResumeTracker(store: store, saves: true, delay: .milliseconds(10)) { place, _, _ in writes.append(place) }
        tracker.restore(in: world(), navigator: Navigator(start: .personas))
        var base = ResumePlace(screen: "photoshoot", persona: "fx")
        base.photoshoot = "id-Lisbon"
        tracker.navigated(to: base)
        tracker.photoshootChanged(ShootResume(), photoshoot: "id-Lisbon")
        tracker.changed()
        await tracker.saver.pending?.value
        XCTAssertEqual(writes.last, restoredFull, "the screen's first, default state does not replace the one being put back")
    }

    func testAPhotoThatHasGoneOpensItsGridAtTheNearestPosition() {
        let state = ShootResume(side: .originals, loupe: true, photo: "IMG_0150.CR3", top: "IMG_0140.CR3")
        let keys = ["IMG_0100.CR3", "IMG_0120.CR3", "IMG_0160.CR3", "IMG_0180.CR3"]
        let landing = state.landing(shown: keys)
        XCTAssertNil(landing.highlight)
        XCTAssertFalse(landing.loupe, "no loupe on a photo that has gone")
        XCTAssertEqual(landing.scroll, "IMG_0160.CR3")
        XCTAssertTrue(landing.atTop)
        XCTAssertNotNil(landing.note)

        XCTAssertEqual(ShootResume(photo: "IMG_0999.CR3").landing(shown: keys).scroll, "IMG_0180.CR3", "past the end: the last")
        XCTAssertNil(ShootResume(photo: "IMG_0999.CR3").landing(shown: []).scroll, "an empty grid scrolls nowhere")
        XCTAssertEqual(ResumePlace.nearest("IMG_9.CR3", in: ["IMG_8.CR3", "IMG_10.CR3"]), "IMG_10.CR3", "by name as the Finder sorts, numbers whole")
    }

    func testAPhotoshootThatHasGoneOpensTheUsualStart() {
        let store = PreferencesStore(folder: nil)
        ResumePlace.write(full, to: store)
        let tracker = ResumeTracker(store: store, saves: true) { _, _, _ in }
        let navigator = Navigator(start: .personas)
        navigator.start(with: "fx")
        tracker.restore(in: world(shoots: [:]), navigator: navigator)
        XCTAssertEqual(navigator.current, .personas)
        XCTAssertEqual(navigator.personaID, "fx", "the default persona's start, untouched")
        XCTAssertNil(tracker.take(for: lisbon))
        XCTAssertTrue(tracker.restored)
        XCTAssertEqual(ResumePlace.resolve(full, in: world(shoots: [:])).notes.count, 1, "logged once")

        var gallery = ResumePlace(screen: "gallery", persona: "fx")
        gallery.gallery = "g-1"
        XCTAssertNil(ResumePlace.resolve(gallery, in: world()).target)
        XCTAssertEqual(ResumePlace.resolve(gallery, in: world(galleries: ["g-1"])).target?.screen, .gallery(URL(fileURLWithPath: "/Galleries/g-1"), .photos))
        XCTAssertNil(ResumePlace.resolve(ResumePlace(screen: "home", persona: "deleted"), in: world()).target, "a persona that has gone")
        XCTAssertEqual(ResumePlace.resolve(ResumePlace(screen: "collages"), in: world()).target, ResumeTarget(screen: .collages, scope: .unassigned))
        XCTAssertEqual(ResumePlace.resolve(ResumePlace(screen: "vault"), in: world()).target, ResumeTarget(screen: .vault, scope: .unassigned))
    }

    func testABadFilterSortOrViewFallsBackToItsDefault() {
        var place = ResumePlace(screen: "photoshoot", persona: "fx")
        place.photoshoot = "id-Lisbon"
        (place.tab, place.side, place.filter, place.sort) = ("Somewhere", "sideways", "starredByMoonlight", "byColour")
        (place.minRating, place.ratingMatch, place.content) = (9, "roughly", "glitter")
        place.finalsV1 = true
        let (target, notes) = ResumePlace.resolve(place, in: world())
        XCTAssertEqual(target?.screen, .photoshoot(lisbon), "the photoshoot still opens")
        XCTAssertEqual(target?.shoot, ShootResume())
        XCTAssertEqual(notes.count, 7)

        XCTAssertNil(ResumePlace.resolve(ResumePlace(screen: "aNewScreen"), in: world()).target, "an unknown screen: the usual start")

        XCTAssertEqual(ResumePlace.resolve(full, in: world(shoots: ["id-Lisbon": false])).target?.shoot?.finalsV1, false,
                       "V1 only where the photoshoot has V1 Finals")
    }

    func testUnderASortNotByNameAGoneTopFallsBackToItsPlaceInTheGrid() {
        let byScore = ["IMG_0300.CR3", "IMG_0100.CR3", "IMG_0250.CR3", "IMG_0120.CR3"]
        let state = ShootResume(top: "IMG_0200.CR3", topIndex: 2, sort: .appleScore)
        XCTAssertEqual(state.landing(shown: byScore), ShootResume.Landing(scroll: "IMG_0250.CR3", atTop: true))
        XCTAssertEqual(ShootResume(top: "IMG_0200.CR3", topIndex: 9, sort: .appleScore).landing(shown: byScore).scroll, "IMG_0120.CR3",
                       "past the end: the last")
        XCTAssertEqual(ShootResume(top: "IMG_0100.CR3", topIndex: 2, sort: .appleScore).landing(shown: byScore).scroll, "IMG_0100.CR3",
                       "still there: the photo itself, wherever the sort put it")
        XCTAssertEqual(ShootResume(top: "IMG_0200.CR3", topIndex: 2).landing(shown: byScore.sorted()).scroll, "IMG_0250.CR3",
                       "listed by name: the next by name")

        let top = GridTop()
        XCTAssertNil(top.anchor, "nothing scrolled yet")
        (top.key, top.index) = ("IMG_0250.CR3", 2)
        XCTAssertEqual(top.anchor?.top, "IMG_0250.CR3")
        XCTAssertEqual(top.anchor?.index, 2)
    }

    func testAPlaceThatCantBeSavedRaisesNoNoticeAndLeavesTheOtherSettingsWritable() throws {
        let refusedBefore = SaveNotice.shared.refusedFiles.count

        let newerFolder = try settings()
        try JSONSerialization.data(withJSONObject: ["version": 2]).write(to: newerFolder.appending(path: PreferencesStore.fileName))
        let newer = PreferencesStore(folder: newerFolder)
        XCTAssertFalse(newer.writable)
        ResumePlace.write(full, to: newer)

        let lockedFolder = try settings()
        let locked = PreferencesStore(folder: lockedFolder)
        let lockedFile = lockedFolder.appending(path: PreferencesStore.fileName)
        if !fm.fileExists(atPath: lockedFile.path) { try JSONSerialization.data(withJSONObject: ["version": 1]).write(to: lockedFile) }
        try fm.setAttributes([.posixPermissions: 0o444], ofItemAtPath: lockedFile.path)
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: lockedFolder.path)
        defer {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lockedFolder.path)
            try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: lockedFile.path)
        }
        ResumePlace.write(full, to: locked)
        XCTAssertNil(JSONFile.read(lockedFile)?[ResumePlace.preferencesKey], "the write failed")
        XCTAssertTrue(locked.writable, "a failed place leaves every other setting writable")

        XCTAssertEqual(SaveNotice.shared.refusedFiles.count, refusedBefore, "no Changes can't be saved alert for a place")
    }

    func testACancelledLaunchWaitRestoresNothingAndIsNotMarkedRestored() async {
        let store = PreferencesStore(folder: nil)
        ResumePlace.write(full, to: store)
        let tracker = ResumeTracker(store: store, saves: true) { _, _, _ in }
        let navigator = Navigator(start: .personas)
        let library = Library(persist: false)
        let task = Task { await tracker.restore(library: library, navigator: navigator) }
        task.cancel()
        await task.value
        XCTAssertFalse(tracker.restored)
        XCTAssertEqual(navigator.current, .personas)
    }

    func testTheNavigatorResumesOnlyBeforeAnythingHasMovedIt() {
        let navigator = Navigator(start: .personas)
        navigator.go(.home, scope: .persona("fx"))
        XCTAssertFalse(navigator.resume(at: .clients, scope: .persona("fx")))
        XCTAssertEqual(navigator.current, .home)
    }
}
