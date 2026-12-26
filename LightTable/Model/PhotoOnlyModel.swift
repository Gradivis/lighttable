import Foundation
import LightTableKit

/// F shows just the selected photo, edge to edge, over everything else; F again fills the whole display, and F once more
/// or Esc puts the view back as it was.
/// Only the photo on show lives here: the selection, the zoom and the rest belong to the view underneath, which stays
/// in place behind the overlay and so comes back exactly as it was.
struct PhotoOnlyModel: Equatable {
    static let hint = "full screen"

    private(set) var shown: URL?
    /// Space presses while shown: the view, which has the geometry, answers each (the zoom itself is the view's own,
    /// so it goes when full screen is left and never touches the view underneath).
    private(set) var zoomAsks = 0

    var isShown: Bool { shown != nil }

    enum Key: Equatable {
        /// Plain F: this photo and nothing else.
        case togglePhoto
        /// Esc while the photo is shown.
        case leave
        /// Space while shown: in or out, as in the loupe.
        case zoom
        /// L while shown.
        case magnifier
        /// Anything else while the photo is shown: the photo is all there is, so no key reaches the view behind it.
        case swallow
        /// 212-P1: P, U, X or 0 to 5 while shown: marks the photo on show, as everywhere else.
        case mark
    }

    /// 212-P1: the marking keys, which full screen never takes away.
    static func isMarkKey(_ characters: String) -> Bool {
        [LoupeShortcut.pick.key, LoupeShortcut.unpick.key, LoupeShortcut.flag.key, "0", "1", "2", "3", "4", "5"].contains(characters.lowercased())
    }

    /// Plain F (shift tolerated, as the other letter shortcuts) and never while a number or field is being typed.
    /// Command, option and control with F belong to the menus and the system, so they are left alone.
    static func isTheKey(_ characters: String, otherModifiers: Bool, typing: Bool) -> Bool {
        !typing && !otherModifiers && characters.lowercased() == LoupeShortcut.fullScreen.key
    }

    /// What a key press does given whether the photo is on show; nil leaves the press to the view underneath.
    func key(_ characters: String, escape: Bool = false, otherModifiers: Bool, typing: Bool) -> Key? {
        if isShown {
            if escape { return .leave }
            if Self.isTheKey(characters, otherModifiers: otherModifiers, typing: typing) { return .togglePhoto }
            guard !typing, !otherModifiers else { return .swallow }
            if characters == " " { return .zoom }
            if Self.isMarkKey(characters) { return .mark }
            return characters.lowercased() == LoupeShortcut.magnifier.key ? .magnifier : .swallow
        }
        return Self.isTheKey(characters, otherModifiers: otherModifiers, typing: typing) ? .togglePhoto : nil
    }

    /// FB-F3: F cycles normal, the photo alone in the window, the photo alone across the whole
    /// display (the window's own macOS full screen), then normal. A window already in macOS full screen has no third stage.
    /// Whether F put the window into full screen, so leaving takes it out again (and only then).
    private(set) var fillsDisplay = false

    /// Only black and the photo: the last stage, or any stage over a window already in macOS full screen.
    private(set) var bare = false

    /// What the window itself has to do for a press.
    enum WindowChange: Equatable { case enterFullScreen, leaveFullScreen }

    /// F on `url`: shows it; F again also fills the display; F once more leaves both. With no photo nothing happens.
    /// `windowFullScreen`: whether the window is in macOS full screen now.
    @discardableResult
    mutating func toggle(_ url: URL?, windowFullScreen: Bool) -> WindowChange? {
        guard isShown else {
            shown = url
            bare = url != nil && windowFullScreen
            return nil
        }
        if !fillsDisplay, !windowFullScreen {
            fillsDisplay = true
            bare = true
            return .enterFullScreen
        }
        return leave()
    }

    /// Esc, or F's last stage: the photo goes, and the window leaves the full screen F put it in.
    @discardableResult
    mutating func leave() -> WindowChange? {
        shown = nil
        bare = false
        defer { fillsDisplay = false }
        return fillsDisplay ? .leaveFullScreen : nil
    }

    /// The window left full screen some other way (the green button, a menu, tiling): the photo stays, alone in the window
    /// as after the first F. A display F filled is let go too.
    @discardableResult
    mutating func windowLeftFullScreen() -> WindowChange? {
        guard bare else { return nil }
        bare = false
        defer { fillsDisplay = false }
        return fillsDisplay ? .leaveFullScreen : nil
    }

    mutating func askZoom() { zoomAsks += 1 }

    /// Zoomed: the full-size picture once it lands, else the one on screen. Before and after zooms the original's own
    /// decode, as the loupe does, never the edits' sharp picture.
    static func zoomPicture<Image>(sharp: Image?, onScreen: Image, original: Bool) -> Image {
        original ? onScreen : sharp ?? onScreen
    }

    /// What is drawn: the picture that landed for the screen, else (only for a photo without edits, whose file is what
    /// it looks like) the original already decoded large, else the caller's stand-in. An edited photo never shows its
    /// unedited original, unless before and after asks for the `original` (BA2): then only that decode, never the edits.
    static func picture<Image>(landed: Image?, decodedOriginal: Image?, stand: Image?, edits: Bool, original: Bool = false) -> Image? {
        if edits && original { return decodedOriginal }
        return landed ?? (edits ? nil : decodedOriginal) ?? stand
    }
}

import AppKit
import Observation

/// A picture and the photo it is of, for a view whose photo changes while it is shown.
struct FilePicture {
    let file: URL
    let image: NSImage

    /// The picture held after a decode for `file` ends: dropped when the view has moved on (`cancelled`); with none made,
    /// another photo's goes and this one's stays.
    static func landed(_ image: NSImage?, for file: URL, over held: FilePicture?, cancelled: Bool) -> FilePicture? {
        if cancelled { return held }
        return image.map { FilePicture(file: file, image: $0) } ?? (held?.file == file ? held : nil)
    }
}

extension FilePicture? {
    func image(of file: URL) -> NSImage? { self?.file == file ? self?.image : nil }
}

extension PhotoOnlyModel {
    /// Whether the key window (the one F was pressed in) is in macOS full screen now.
    @MainActor static var windowFullScreen: Bool { NSApp.keyWindow?.styleMask.contains(.fullScreen) ?? false }
}

extension PhotoOnlyModel.WindowChange {
    /// 208-E4: entered by the key window, and never through macOS full screen (that is a Space of its own).
    @MainActor func apply() {
        switch self {
        case .enterFullScreen: if let window = NSApp.keyWindow { DisplayFill.shared.enter(window) }
        case .leaveFullScreen: DisplayFill.shared.leave()
        }
    }
}

/// 208-E4: F's last stage fills the display in the Space the window is already in, over the menu bar
/// and the Dock, with the window's own traffic lights hidden. It is not macOS full screen, which moves to a Space of
/// its own. Everything it changes is put back by `leave`.
@MainActor
@Observable
final class DisplayFill {
    static let shared = DisplayFill()

    /// The app's presentation options; a test replaces it so the machine's own Dock and menu bar are left alone.
    var setPresentation: (NSApplication.PresentationOptions) -> Void = { NSApp.presentationOptions = $0 }
    var currentPresentation: () -> NSApplication.PresentationOptions = { NSApp.presentationOptions }

    /// The menu bar and the Dock go together (AppKit refuses a hidden menu bar with a showing Dock).
    static let hiding: NSApplication.PresentationOptions = [.hideDock, .hideMenuBar]

    private struct Saved {
        weak var window: NSWindow?
        var frame: NSRect
        var screen: NSRect
        var options: NSApplication.PresentationOptions
        var lights: [NSWindow.ButtonType: Bool]
    }

    private var saved: Saved?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    /// The window went on into macOS full screen, whose frames are its own; PhotoOnlyFollowsWindow answers its end.
    @ObservationIgnored private var inOwnSpace = false
    var isActive: Bool { saved != nil }

    private static let lightButtons: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]

    func enter(_ window: NSWindow) {
        guard saved == nil, let screen = window.screen ?? NSScreen.main else { return }
        saved = Saved(window: window, frame: window.frame, screen: screen.frame, options: currentPresentation(),
                      lights: Dictionary(uniqueKeysWithValues: Self.lightButtons.compactMap { type in
                          window.standardWindowButton(type).map { (type, $0.isHidden) }
                      }))
        setPresentation(Self.hiding)
        for type in Self.lightButtons { window.standardWindowButton(type)?.isHidden = true }
        window.setFrame(screen.frame, display: true)
        watch(window)
    }

    func leave() { end(restoringFrame: true) }

    /// Whether the window still covers the screen, give or take a tenth at each side: AppKit may keep it below the notch's
    /// strip or nudge it for a sheet, while the smallest tiling takes far more.
    static func stillFills(_ frame: NSRect, _ screen: NSRect) -> Bool {
        frame.contains(screen.insetBy(dx: screen.width / 10, dy: screen.height / 10))
    }

    /// Tiled, or moved to another display: everything but the frame, which was just chosen, is put back.
    private func windowChanged() {
        guard let saved, let window = saved.window, !inOwnSpace, !window.styleMask.contains(.fullScreen),
              !Self.stillFills(window.frame, saved.screen) else { return }
        end(restoringFrame: false)
    }

    private func watch(_ window: NSWindow) {
        func on(_ name: Notification.Name, _ act: @escaping @MainActor (DisplayFill) -> Void) {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { if let self { act(self) } }
            })
        }
        on(NSWindow.didResizeNotification) { $0.windowChanged() }
        on(NSWindow.didMoveNotification) { $0.windowChanged() }
        on(NSWindow.willEnterFullScreenNotification) { $0.inOwnSpace = true }
    }

    private func end(restoringFrame: Bool) {
        guard let was = saved else { return }
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        inOwnSpace = false
        saved = nil
        if let window = was.window {
            for (type, hidden) in was.lights { window.standardWindowButton(type)?.isHidden = hidden }
            if restoringFrame { window.setFrame(was.frame, display: true) }
        }
        setPresentation(was.options)
    }
}
