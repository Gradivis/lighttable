import LightTableKit
import XCTest

@MainActor
final class BeforeAfterModelTests: XCTestCase {
    func testClickLatchesOnAndOff() {
        var model = BeforeAfterModel()
        XCTAssertFalse(model.showsOriginal)
        model.toggle()
        XCTAssertTrue(model.showsOriginal)
        model.toggle()
        XCTAssertFalse(model.showsOriginal)
    }

    func testHoldShowsTheOriginalOnlyWhileHeld() {
        var model = BeforeAfterModel()
        model.hold(true)
        XCTAssertTrue(model.showsOriginal)
        model.hold(false)
        XCTAssertFalse(model.showsOriginal)
    }

    func testAHoldOverALatchLeavesItLatched() {
        var model = BeforeAfterModel()
        model.toggle()
        model.hold(true)
        model.hold(false)
        XCTAssertTrue(model.showsOriginal)
    }

    func testBackslashIsTheKeyButNotWithOtherModifiersOrWhileTyping() {
        XCTAssertTrue(BeforeAfterModel.isTheKey("\\", otherModifiers: false, typing: false))
        XCTAssertFalse(BeforeAfterModel.isTheKey("\\", otherModifiers: true, typing: false))
        XCTAssertFalse(BeforeAfterModel.isTheKey("\\", otherModifiers: false, typing: true))
        XCTAssertFalse(BeforeAfterModel.isTheKey("|", otherModifiers: false, typing: false))
        XCTAssertFalse(BeforeAfterModel.isTheKey("f", otherModifiers: false, typing: false))
    }

    func testBackslashIsNotALoupeShortcut() {
        XCTAssertNil(LoupeShortcut.inLoupe("\\", cropToolOpen: false))
        XCTAssertNil(OriginalLoupeModel.command("\\"))
    }

    func testAnotherPhotoTurnsItOff() {
        var model = BeforeAfterModel()
        model.observe(photo: "A", revision: 3)
        model.toggle()
        model.observe(photo: "A", revision: 3)
        XCTAssertTrue(model.showsOriginal, "the same photo and edits: still on")
        model.observe(photo: "B", revision: nil)
        XCTAssertFalse(model.showsOriginal)
    }

    func testAnEditTurnsItOff() {
        var model = BeforeAfterModel()
        model.observe(photo: "A", revision: 3)
        model.toggle()
        model.hold(true)
        model.observe(photo: "A", revision: 4)
        XCTAssertFalse(model.showsOriginal)
        XCTAssertFalse(model.held)
    }

    func testTheEditorOpeningOrClosingIsNotAnEdit() {
        var model = BeforeAfterModel()
        model.observe(photo: "A", revision: nil)
        model.toggle()
        model.observe(photo: "A", revision: 0)
        XCTAssertTrue(model.showsOriginal, "a session opening on the same photo")
        model.observe(photo: "A", revision: nil)
        XCTAssertTrue(model.showsOriginal, "the session closing")
    }

    func testTheFirstLookNeverTurnsItOff() {
        var model = BeforeAfterModel()
        model.toggle()
        model.observe(photo: "A", revision: 7)
        XCTAssertTrue(model.showsOriginal)
    }

    /// The loupe hands full screen the very value it keeps: a latch made either side is the other's too.
    func testALatchCarriesInAndOutOfFullScreen() {
        var loupe = BeforeAfterModel()
        var photoOnly = PhotoOnlyModel()
        loupe.toggle()
        photoOnly.toggle(URL(fileURLWithPath: "/shoot/A.CR3"), windowFullScreen: false)
        XCTAssertTrue(loupe.showsOriginal, "entering full screen keeps it")
        loupe.toggle()
        photoOnly.leave()
        XCTAssertFalse(loupe.showsOriginal, "turned off in full screen, off back in the loupe")
        loupe.toggle()
        photoOnly.toggle(URL(fileURLWithPath: "/shoot/A.CR3"), windowFullScreen: false)
        photoOnly.leave()
        XCTAssertTrue(loupe.showsOriginal, "leaving full screen keeps it")
    }

    func testFullScreenShowsTheDecodedOriginalOfAnEditedPhotoWhenAsked() {
        XCTAssertEqual(PhotoOnlyModel.picture(landed: "edited", decodedOriginal: "original", stand: "stand", edits: true, original: true), "original")
        XCTAssertNil(PhotoOnlyModel.picture(landed: "edited", decodedOriginal: nil, stand: "stand", edits: true, original: true),
                     "never the edited picture or a stand-in under the ORIGINAL label")
        XCTAssertEqual(PhotoOnlyModel.picture(landed: "edited", decodedOriginal: "original", stand: "stand", edits: true), "edited")
        XCTAssertEqual(PhotoOnlyModel.picture(landed: "landed", decodedOriginal: "original", stand: "stand", edits: false, original: true), "landed",
                       "a photo without edits is its original")
    }
}
