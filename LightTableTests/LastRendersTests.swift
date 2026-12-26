//
//  LastRendersTests.swift
//  LightTableTests
//
//  PERF1: when the loupe may paint a photo's last render on the switch frame, and when that picture would be stale.
//

import LightTableKit
import XCTest

final class LastRendersTests: XCTestCase {
    private typealias Store = LastRenders<String>
    private let box = FitRenderSize.Box(square: 2048)
    private let before = Store.Stamp(modified: Date(timeIntervalSince1970: 100), size: 10, version: nil)
    private let after = Store.Stamp(modified: Date(timeIntervalSince1970: 200), size: 12, version: nil)

    private func job(_ arguments: [String], draft: Bool = false, cropTool: Bool = false) -> EditRenderQueue.Job {
        EditRenderQueue.Job(arguments: arguments, draft: draft, cropTool: cropTool, fitBox: box)
    }

    /// Left with exposure +1 on top of the sidecar `before`; the save wrote `after`.
    private func sealedStore() -> Store {
        var store = Store()
        store.landed("A at +1", cost: 1, for: "a", job: job(["exposure", "1"]), base: before)
        store.left("a", job: job(["exposure", "1"]), before: before, after: after)
        return store
    }

    func testSealedRenderPaintsBeforeTheSessionOpens() {
        XCTAssertEqual(sealedStore().picture(for: "a", session: .closed, stamp: after), "A at +1")
    }

    func testStillPaintsOnceTheReopenedSessionHoldsNoNewEdit() {
        // Reopened on the saved sidecar, the edits are in it and the session's own arguments are empty.
        XCTAssertEqual(sealedStore().picture(for: "a", session: .open(job([]), unsaved: false), stamp: after), "A at +1")
    }

    func testAnEditInTheReopenedSessionMakesItStale() {
        XCTAssertNil(sealedStore().picture(for: "a", session: .open(job(["exposure", "2"]), unsaved: true), stamp: after))
    }

    func testADraggedControlIsAnotherPicture() {
        XCTAssertNil(sealedStore().picture(for: "a", session: .open(job([], draft: true), unsaved: false), stamp: after))
    }

    func testAnotherFitBoxIsAnotherPicture() {
        var other = job([])
        other.fitBox = FitRenderSize.Box(square: 1024)
        XCTAssertNil(sealedStore().picture(for: "a", session: .open(other, unsaved: false), stamp: after))
    }

    func testNeverAPictureForAPhotoNotRendered() {
        XCTAssertNil(sealedStore().picture(for: "b", session: .closed, stamp: after))
    }

    func testNotLeftYetIsNeverPainted() {
        var store = Store()
        store.landed("A at +1", cost: 1, for: "a", job: job(["exposure", "1"]), base: before)
        XCTAssertNil(store.picture(for: "a", session: .closed, stamp: before))
    }

    func testSidecarWrittenSinceMakesItStale() {
        var later = after
        later.modified = Date(timeIntervalSince1970: 300)
        XCTAssertNil(sealedStore().picture(for: "a", session: .closed, stamp: later))
        var bigger = after
        bigger.size = 13
        XCTAssertNil(sealedStore().picture(for: "a", session: .closed, stamp: bigger))
    }

    func testAnotherVersionShownMakesItStale() {
        var other = after
        other.version = "{\"v\":2}"
        XCTAssertNil(sealedStore().picture(for: "a", session: .closed, stamp: other))
    }

    func testLeftWithEditsNewerThanTheLastRender() {
        var store = Store()
        store.landed("A at +1", cost: 1, for: "a", job: job(["exposure", "1"]), base: before)
        store.left("a", job: job(["exposure", "2"]), before: before, after: after)
        XCTAssertNil(store.picture(for: "a", session: .closed, stamp: after))
        // The leaving render lands after the save: now it is the saved picture.
        store.landed("A at +2", cost: 1, for: "a", job: job(["exposure", "2"]), base: before)
        XCTAssertEqual(store.picture(for: "a", session: .closed, stamp: after), "A at +2")
    }

    func testTheSameArgumentsOnAnOlderSidecarAreStale() {
        // Arguments are edits on top of the sidecar: [] on the sidecar before an earlier save is another picture.
        var store = Store()
        let older = Store.Stamp(modified: Date(timeIntervalSince1970: 50), size: 8, version: nil)
        store.landed("A unedited", cost: 1, for: "a", job: job([]), base: older)
        store.left("a", job: job([]), before: before, after: before)
        XCTAssertNil(store.picture(for: "a", session: .closed, stamp: before))
    }

    func testDraftsWindowsAndCropOffPicturesAreNeverKept() {
        var store = Store()
        var window = job(["exposure", "1"])
        window.region = LoupeZoom.Region(frameWidth: 6000, frameHeight: 4000, window: PixelRect(x: 0, y: 0, width: 100, height: 100))
        let jobs = ["a": job(["exposure", "1"], draft: true), "b": job(["exposure", "1"], cropTool: true), "c": window]
        for (key, kept) in jobs {
            store.landed(key, cost: 1, for: key, job: kept, base: before)
            store.left(key, job: kept, before: before, after: after)
            XCTAssertNil(store.picture(for: key, session: .closed, stamp: after), key)
        }
    }

    func testOldestGoesPastTheByteLimit() {
        var store = Store(limit: 10)
        for key in ["a", "b", "c"] {
            store.landed(key, cost: 4, for: key, job: job([]), base: before)
            store.left(key, job: job([]), before: before, after: after)
        }
        XCTAssertNil(store.picture(for: "a", session: .closed, stamp: after))
        XCTAssertEqual(store.picture(for: "b", session: .closed, stamp: after), "b")
        XCTAssertEqual(store.picture(for: "c", session: .closed, stamp: after), "c")
    }

    // MARK: PERF2: neighbours rendered ahead, one store under one limit

    func testAPictureMadeAheadPaintsWhileItsSidecarIsUnchanged() {
        var store = Store()
        store.prefetched("B saved", cost: 1, for: "b", job: job([]), stamp: before)
        XCTAssertEqual(store.picture(for: "b", session: .closed, stamp: before), "B saved")
        XCTAssertEqual(store.picture(for: "b", session: .open(job(["exposure", "1"]), unsaved: false), stamp: before), "B saved")
    }

    func testAPictureMadeAheadIsStaleAfterAnyWriteOrEdit() {
        var store = Store()
        store.prefetched("B saved", cost: 1, for: "b", job: job([]), stamp: before)
        XCTAssertNil(store.picture(for: "b", session: .closed, stamp: after))
        XCTAssertNil(store.picture(for: "b", session: .open(job(["exposure", "1"]), unsaved: true), stamp: before))
        var other = job([])
        other.fitBox = FitRenderSize.Box(square: 1024)
        XCTAssertNil(store.picture(for: "b", session: .open(other, unsaved: false), stamp: before))
    }

    func testTheLoupesOwnRenderAfterwardsWaitsForItsOwnSeal() {
        var store = Store()
        store.prefetched("B saved", cost: 1, for: "b", job: job([]), stamp: before)
        store.landed("B at +1", cost: 1, for: "b", job: job(["exposure", "1"]), base: before)
        XCTAssertNil(store.picture(for: "b", session: .closed, stamp: before))
        store.left("b", job: job(["exposure", "1"]), before: before, after: after)
        XCTAssertEqual(store.picture(for: "b", session: .closed, stamp: after), "B at +1")
    }

    func testPicturesMadeAheadShareTheLimitAndTheOldestGoesFirst() {
        var store = Store(limit: 30)
        store.landed("A", cost: 10, for: "a", job: job(["exposure", "1"]), base: before)
        store.left("a", job: job(["exposure", "1"]), before: before, after: after)
        store.prefetched("B", cost: 10, for: "b", job: job([]), stamp: before)
        store.prefetched("C", cost: 10, for: "c", job: job([]), stamp: before)
        XCTAssertEqual(store.bytes, 30)
        store.prefetched("D", cost: 10, for: "d", job: job([]), stamp: before)
        XCTAssertEqual(store.bytes, 30)
        XCTAssertNil(store.picture(for: "a", session: .closed, stamp: after))
        XCTAssertEqual(store.picture(for: "b", session: .closed, stamp: before), "B")
        XCTAssertEqual(store.picture(for: "d", session: .closed, stamp: before), "D")
        store.prefetched("E", cost: 31, for: "e", job: job([]), stamp: before)
        XCTAssertNil(store.picture(for: "e", session: .closed, stamp: before))
        XCTAssertEqual(store.bytes, 30)
    }

    func testTheMacsLimitIs256MB() {
        XCTAssertEqual(LastRenders<String>().limit, 256 << 20)
    }
}

/// PERF2: which photos are rendered ahead, in which order, and when nothing is.
final class NeighbourPrefetchTests: XCTestCase {
    func testTheNextThenThePreviousInTheLoupesOrder() {
        XCTAssertEqual(NeighbourPrefetch.neighbours(of: 3, count: 10), [4, 2])
        XCTAssertEqual(NeighbourPrefetch.neighbours(of: 0, count: 10), [1])
        XCTAssertEqual(NeighbourPrefetch.neighbours(of: 9, count: 10), [8])
        XCTAssertEqual(NeighbourPrefetch.neighbours(of: 0, count: 1), [])
    }

    func testNothingAheadInLowPowerModeOrWhileMemoryIsShort() {
        XCTAssertEqual(NeighbourPrefetch.machine(lowPower: true, memoryShort: false), .lowPower)
        XCTAssertEqual(NeighbourPrefetch.machine(lowPower: true, memoryShort: true), .lowPower)
        XCTAssertEqual(NeighbourPrefetch.machine(lowPower: false, memoryShort: true), .memoryShort)
        XCTAssertNil(NeighbourPrefetch.machine(lowPower: false, memoryShort: false))
    }

    func testOnlyAPhotoWhosePictureIsTheEnginesRenderOfItsSidecar() {
        XCTAssertNil(NeighbourPrefetch.photo(painted: false, unsaved: false, version: nil, layered: false))
        XCTAssertEqual(NeighbourPrefetch.photo(painted: true, unsaved: false, version: nil, layered: false), .painted)
        XCTAssertEqual(NeighbourPrefetch.photo(painted: false, unsaved: true, version: nil, layered: false), .unsaved)
        XCTAssertEqual(NeighbourPrefetch.photo(painted: false, unsaved: false, version: "{}", layered: false), .version)
        XCTAssertEqual(NeighbourPrefetch.photo(painted: false, unsaved: false, version: nil, layered: true), .layered)
    }

    func testNoSidecarDrawsNothingOverTheEngine() {
        XCTAssertFalse(NeighbourPrefetch.layered(nil))
    }

    func testThePictureIsKeptAsTheFitPictureWithCropOn() {
        let job = NeighbourPrefetch.job(box: FitRenderSize.Box(square: 2048))
        XCTAssertFalse(job.draft)
        XCTAssertFalse(job.cropTool)
        XCTAssertNil(job.region)
        XCTAssertNil(job.blend)
        XCTAssertNil(job.overlay)
        XCTAssertEqual(job.fitBox, FitRenderSize.Box(square: 2048))
    }

    func testTheDwellOutlastsTheEnginesHoldOff() {
        XCTAssertGreaterThan(NeighbourPrefetch.dwell, EngineSlotPolicy().holdOff)
    }
}
