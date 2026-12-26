import AppKit
import SwiftUI
import XCTest

@MainActor
final class PhotoOnlyModelTests: XCTestCase {
    private let photo = URL(fileURLWithPath: "/shoot/A.CR3")
    private let other = URL(fileURLWithPath: "/shoot/B.CR3")

    func testPlainFIsTheKeyButNotWithOtherModifiersOrWhileTyping() {
        XCTAssertTrue(PhotoOnlyModel.isTheKey("f", otherModifiers: false, typing: false))
        XCTAssertTrue(PhotoOnlyModel.isTheKey("F", otherModifiers: false, typing: false), "shift is tolerated")
        XCTAssertFalse(PhotoOnlyModel.isTheKey("f", otherModifiers: true, typing: false), "command, option, control: not ours")
        XCTAssertFalse(PhotoOnlyModel.isTheKey("f", otherModifiers: false, typing: true), "a field has the keys")
        XCTAssertFalse(PhotoOnlyModel.isTheKey("l", otherModifiers: false, typing: false))
    }

    func testFCyclesTheWindowTheWholeDisplayAndBack() {
        var model = PhotoOnlyModel()
        XCTAssertFalse(model.isShown)
        XCTAssertNil(model.toggle(photo, windowFullScreen: false), "first F: the photo alone in the window")
        XCTAssertEqual(model.shown, photo)
        XCTAssertEqual(model.toggle(other, windowFullScreen: false), .enterFullScreen, "second F: the whole display")
        XCTAssertEqual(model.shown, photo, "the same photo, whatever else is passed")
        XCTAssertTrue(model.fillsDisplay)
        XCTAssertEqual(model.toggle(other, windowFullScreen: true), .leaveFullScreen, "third F: back as it was")
        XCTAssertNil(model.shown)
        XCTAssertFalse(model.fillsDisplay)
    }

    func testOnlyThePhotoShowsAtTheLastStageOrInAFullScreenWindow() {
        var model = PhotoOnlyModel()
        model.toggle(photo, windowFullScreen: false)
        XCTAssertFalse(model.bare, "first F: the button stays")
        model.toggle(photo, windowFullScreen: false)
        XCTAssertTrue(model.bare)
        model.leave()
        XCTAssertFalse(model.bare)
        model.toggle(photo, windowFullScreen: true)
        XCTAssertTrue(model.bare, "the window already fills the display")
        model.toggle(photo, windowFullScreen: true)
        XCTAssertFalse(model.bare)
    }

    func testABarePhotoHasNoBeforeAndAfterButtonDrawnOverIt() throws {
        XCTAssertTrue(try drawsSomethingBottomLeft(bare: false))
        XCTAssertFalse(try drawsSomethingBottomLeft(bare: true))
    }

    /// Whether anything but black is drawn where the button sits, over a photo that never loads.
    private func drawsSomethingBottomLeft(bare: Bool) throws -> Bool {
        let view = PhotoOnlyView(file: photo, stand: nil, compare: .constant(BeforeAfterModel()), zoomAsks: 0, bare: bare)
        let host = NSHostingView(rootView: view.frame(width: 320, height: 240))
        host.frame = CGRect(x: 0, y: 0, width: 320, height: 240)
        host.layoutSubtreeIfNeeded()
        let picture = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: picture)
        let side = picture.pixelsWide / 320
        return (16 * side..<48 * side).contains { x in
            (picture.pixelsHigh - 48 * side..<picture.pixelsHigh - 16 * side).contains { y in
                (picture.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)?.redComponent ?? 0) > 0.2
            }
        }
    }

    func testAWindowAlreadyInFullScreenHasNoThirdStageAndIsLeftThere() {
        var model = PhotoOnlyModel()
        model.toggle(photo, windowFullScreen: true)
        XCTAssertNil(model.toggle(photo, windowFullScreen: true), "F again leaves; the window stays in the full screen it was in")
        XCTAssertNil(model.shown)
    }

    func testEscLeavesTheFullScreenFPutTheWindowIn() {
        var model = PhotoOnlyModel()
        model.toggle(photo, windowFullScreen: false)
        XCTAssertNil(model.leave(), "only the window's own view: nothing for the window")
        model.toggle(photo, windowFullScreen: false)
        model.toggle(photo, windowFullScreen: false)
        XCTAssertEqual(model.leave(), .leaveFullScreen)
        XCTAssertNil(model.shown)
    }

    func testAWindowTakenOutOfFullScreenBringsTheBarsBackAndKeepsThePhoto() {
        var model = PhotoOnlyModel()
        model.toggle(photo, windowFullScreen: true)
        XCTAssertNil(model.windowLeftFullScreen(), "macOS has already dealt with the window")
        XCTAssertFalse(model.bare)
        XCTAssertEqual(model.shown, photo, "alone in the window, as after the first F")
        XCTAssertEqual(model.toggle(photo, windowFullScreen: false), .enterFullScreen, "and F fills the display as usual")

        XCTAssertEqual(model.windowLeftFullScreen(), .leaveFullScreen, "a display F filled is let go")
        XCTAssertFalse(model.bare)
        XCTAssertFalse(model.fillsDisplay)
        XCTAssertEqual(model.shown, photo)
        XCTAssertNil(model.windowLeftFullScreen(), "nothing more to do")
        XCTAssertNil(model.leave())
    }

    /// The real bars bring the whole app with them, so plain red ones stand in; what is tested is `steppedAside`.
    /// Two bars to a Group, as the window has them, over red, so a gap one left behind would show too.
    func testBarsThatStepAsideLeaveOnlyBlackRoundThePhoto() throws {
        XCTAssertTrue(try drawsRed(barsHost(aside: false)))
        XCTAssertFalse(try drawsRed(barsHost(aside: true)))
    }

    /// Even inside an animation, the first picture after the change has no bar on its way over the photo.
    func testBarsStepAsideAtOnceEvenInsideAnAnimation() throws {
        let bars = Bars()
        let host = barsHost(bars)
        XCTAssertTrue(try drawsRed(host))
        withAnimation(.linear(duration: 5)) { bars.aside = true }
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertFalse(try drawsRed(host))
    }

    @Observable
    final class Bars { var aside = false }

    private struct BarsRoundAPhoto: View {
        let bars: Bars

        var body: some View {
            VStack(spacing: 0) {
                Group {
                    Color.red.frame(height: 30)
                    Color.red.frame(height: 1)
                }
                .steppedAside(bars.aside, past: .top)
                HStack(spacing: 0) {
                    Group {
                        Color.red.frame(width: 40)
                        Color.red.frame(width: 1)
                    }
                    .steppedAside(bars.aside, past: .leading)
                    PhotoOnlyView(file: URL(fileURLWithPath: "/shoot/A.CR3"), stand: nil, compare: .constant(BeforeAfterModel()), zoomAsks: 0, bare: true)
                    Color.red.frame(width: 40).steppedAside(bars.aside, past: .trailing)
                }
            }
            .animation(nil, value: bars.aside)
            .frame(width: 320, height: 240)
            .background(Color.red)
        }
    }

    private func barsHost(aside: Bool) -> NSView {
        let bars = Bars()
        bars.aside = aside
        return barsHost(bars)
    }

    private func barsHost(_ bars: Bars) -> NSView {
        let host = NSHostingView(rootView: BarsRoundAPhoto(bars: bars))
        host.frame = CGRect(x: 0, y: 0, width: 320, height: 240)
        return host
    }

    private func drawsRed(_ host: NSView) throws -> Bool {
        host.layoutSubtreeIfNeeded()
        let picture = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: picture)
        return stride(from: 0, to: picture.pixelsWide, by: 1).contains { x in
            stride(from: 0, to: picture.pixelsHigh, by: 1).contains { y in
                (picture.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)?.redComponent ?? 0) > 0.2
            }
        }
    }

    func testNothingSelectedShowsNothing() {
        var model = PhotoOnlyModel()
        model.toggle(nil, windowFullScreen: false)
        XCTAssertFalse(model.isShown)
    }

    func testEscLeavesAndEveryOtherKeyIsSwallowedWhileShown() {
        var model = PhotoOnlyModel()
        model.toggle(photo, windowFullScreen: false)
        XCTAssertEqual(model.key("", escape: true, otherModifiers: false, typing: false), .leave)
        XCTAssertEqual(model.key("f", otherModifiers: false, typing: false), .togglePhoto)
        XCTAssertEqual(model.key("q", otherModifiers: false, typing: false), .swallow)
        XCTAssertEqual(model.key("f", otherModifiers: true, typing: false), .swallow)
        // 212-P1: the marking keys still mark the photo on show.
        for key in ["p", "P", "u", "x", "0", "3", "5"] { XCTAssertEqual(model.key(key, otherModifiers: false, typing: false), .mark, key) }
        XCTAssertEqual(model.key("p", otherModifiers: true, typing: false), .swallow)
        XCTAssertEqual(model.key("6", otherModifiers: false, typing: false), .swallow)
        model.leave()
        XCTAssertNil(model.shown)
    }

    func testSpaceZoomsAndLIsTheMagnifierWhileShown() {
        var model = PhotoOnlyModel()
        XCTAssertNil(model.key(" ", otherModifiers: false, typing: false), "hidden: Space belongs to the view underneath")
        XCTAssertNil(model.key("l", otherModifiers: false, typing: false))
        model.toggle(photo, windowFullScreen: false)
        XCTAssertEqual(model.key(" ", otherModifiers: false, typing: false), .zoom)
        XCTAssertEqual(model.key("l", otherModifiers: false, typing: false), .magnifier)
        XCTAssertEqual(model.key("L", otherModifiers: false, typing: false), .magnifier)
        XCTAssertEqual(model.key(" ", otherModifiers: true, typing: false), .swallow)
        XCTAssertEqual(model.key("l", otherModifiers: true, typing: false), .swallow)
        XCTAssertEqual(model.key("", escape: true, otherModifiers: false, typing: false), .leave, "zoomed or not, Esc leaves")
        let asks = model.zoomAsks
        model.askZoom()
        XCTAssertEqual(model.zoomAsks, asks + 1)
        XCTAssertEqual(model.shown, photo, "zooming stays in full screen")
    }

    func testZoomedShowsTheSharpPictureButNeverOverTheOriginalAskedFor() {
        XCTAssertEqual(PhotoOnlyModel.zoomPicture(sharp: "sharp", onScreen: "fit", original: false), "sharp")
        XCTAssertEqual(PhotoOnlyModel.zoomPicture(sharp: nil, onScreen: "fit", original: false), "fit")
        XCTAssertEqual(PhotoOnlyModel.zoomPicture(sharp: "sharp", onScreen: "original", original: true), "original")
    }

    func testWhileHiddenOnlyPlainFIsTaken() {
        let model = PhotoOnlyModel()
        XCTAssertEqual(model.key("f", otherModifiers: false, typing: false), .togglePhoto)
        XCTAssertNil(model.key("p", otherModifiers: false, typing: false))
        XCTAssertNil(model.key("", escape: true, otherModifiers: false, typing: false))
        XCTAssertNil(model.key("f", otherModifiers: false, typing: true))
        XCTAssertNil(model.key("f", otherModifiers: true, typing: false))
    }

    func testTheHintStaysOneFullScreenHint() {
        XCTAssertEqual(PhotoOnlyModel.hint, "full screen")
        for side in [PhotoshootSide.originals, .finals] {
            let hints = OriginalLoupeModel.hints(on: side).filter { $0.key.contains("F") }
            XCTAssertEqual(hints, [OriginalLoupeModel.Hint(key: "F", words: PhotoOnlyModel.hint)])
        }
    }

    /// 208-E4: the last stage covers the screen in the window's own Space and puts everything back.
    @MainActor
    func testTheLastStageFillsTheScreenWithoutMacOSFullScreenAndRestoresTheWindow() throws {
        let screen = try XCTUnwrap(NSScreen.screens.first) // the main display, where the window is; NSScreen.main is the one with keyboard focus
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 800, height: 600), styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: true)
        let before = window.frame
        var applied: [NSApplication.PresentationOptions] = []
        let fill = DisplayFill()
        fill.currentPresentation = { [] }
        fill.setPresentation = { applied.append($0) }

        fill.enter(window)
        XCTAssertTrue(fill.isActive)
        XCTAssertEqual(window.frame, screen.frame, "the whole screen, menu bar included")
        XCTAssertFalse(window.styleMask.contains(.fullScreen), "never macOS full screen, which is a Space of its own")
        XCTAssertEqual(applied, [[.hideDock, .hideMenuBar]])
        XCTAssertEqual(window.standardWindowButton(.closeButton)?.isHidden, true)

        fill.enter(window)
        XCTAssertEqual(applied.count, 1, "entering twice changes nothing more")

        fill.leave()
        XCTAssertFalse(fill.isActive)
        XCTAssertEqual(window.frame, before)
        XCTAssertEqual(applied.last, [])
        XCTAssertEqual(window.standardWindowButton(.closeButton)?.isHidden, false)
        fill.leave()
        XCTAssertEqual(applied.count, 2, "leaving twice changes nothing more")
    }

    /// AppKit's own answer for a window over the menu bar's strip, on the Mac the test runs on, notch or none.
    func testAWindowKeptBelowTheNotchStillFillsTheDisplay() throws {
        final class Kept: NSWindow {
            var strip: CGFloat = 0
            override func setFrame(_ frame: NSRect, display: Bool) {
                var frame = constrainFrameRect(frame, to: screen)
                frame.size.height -= strip
                super.setFrame(frame, display: display)
            }
        }
        let screen = try XCTUnwrap(NSScreen.screens.first)
        for strip in [0, 38, 60] as [CGFloat] {
            let window = Kept(contentRect: NSRect(x: 100, y: 100, width: 800, height: 600), styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: true)
            window.strip = strip
            print("notch \(screen.safeAreaInsets.top), screen \(screen.frame), kept \(window.constrainFrameRect(screen.frame, to: screen)), less \(strip)")
            let fill = DisplayFill()
            fill.currentPresentation = { [] }
            fill.setPresentation = { _ in }
            fill.enter(window)
            // AppKit settling the window again a moment later.
            window.setFrame(screen.frame, display: false)
            NotificationCenter.default.post(name: NSWindow.didMoveNotification, object: window)
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            XCTAssertTrue(fill.isActive, "strip \(strip)")
            fill.leave()
        }
    }

    func testAWindowTiledAwayFromTheFilledDisplayGetsItsMenuBarAndLightsBackWhereItIs() throws {
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 800, height: 600), styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: true)
        var applied: [NSApplication.PresentationOptions] = []
        let fill = DisplayFill()
        fill.currentPresentation = { [] }
        fill.setPresentation = { applied.append($0) }
        var half = screen.frame
        half.size.width /= 2

        fill.enter(window)
        window.setFrame(screen.frame.insetBy(dx: 5, dy: 5), display: false)
        XCTAssertTrue(fill.isActive, "a nudge is not leaving")
        window.setFrame(half, display: false)
        XCTAssertFalse(fill.isActive)
        XCTAssertEqual(window.frame, half, "left where it was put")
        XCTAssertEqual(applied.last, [])
        XCTAssertEqual(window.standardWindowButton(.closeButton)?.isHidden, false)

        fill.enter(window)
        NotificationCenter.default.post(name: NSWindow.willEnterFullScreenNotification, object: window)
        window.setFrame(screen.frame.insetBy(dx: 100, dy: 100), display: false)
        XCTAssertTrue(fill.isActive, "macOS full screen's own frames are not leaving")
        fill.leave()
        XCTAssertEqual(window.frame, half)
    }
}
