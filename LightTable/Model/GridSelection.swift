//
//  GridSelection.swift
//  LightTable
//
//  The click model of a photoshoot's grid: one click highlights a
//  photo (and its info shows), Select Photos starts a multi-selection, a double-click opens the loupe. Pure rules, no
//  views, so every decision is tested. `CheckedSet` stays what it was: the batch selection.
//

import Foundation

/// What one click on a tile does.
enum TileClick: Equatable {
    /// Outside Select mode: the photo becomes the highlighted one, nothing is checked.
    case highlight
    /// In Select mode: checks or unchecks the photo.
    case toggle
    /// In Select mode with ⇧: checks the range from the last one clicked.
    case extend
    /// A double-click: opens the loupe on the photo (an original, or a final's own JPEG).
    case open

    /// `clickCount` is the event's.
    /// Outside Select mode, ⌘ toggles the photo and ⇧ extends a range, so no mode switch is needed to pick several.
    static func resolve(clickCount: Int, selecting: Bool, shift: Bool, command: Bool = false) -> TileClick {
        if clickCount >= 2 { return .open }
        if selecting { return shift ? .extend : .toggle }
        if command { return .toggle }
        return shift ? .extend : .highlight
    }
}

/// ARROWS1: an arrow key in the grid.
enum GridArrow: Equatable {
    case left, right, up, down

    /// The index the arrow lands on, no wrap: at an edge it stays. Nothing selected lands on the first photo.
    static func target(from index: Int?, _ arrow: GridArrow, columns: Int, count: Int) -> Int? {
        guard count > 0 else { return nil }
        guard let index, (0..<count).contains(index) else { return 0 }
        let across = max(columns, 1)
        switch arrow {
        case .left: return max(index - 1, 0)
        case .right: return min(index + 1, count - 1)
        case .up: return index - across >= 0 ? index - across : index
        case .down: return index + across < count ? index + across : index
        }
    }

    /// How many columns SwiftUI's adaptive grid of tiles at least `minimum` wide makes in `width`.
    static func columns(width: CGFloat, minimum: CGFloat, gap: CGFloat) -> Int {
        guard width > 0 else { return 1 }
        return max(Int(((width + gap) / (minimum + gap)).rounded(.down)), 1)
    }
}

struct GridSelection: Equatable {
    /// Select Photos is on: tiles show their check circles and a click toggles.
    private(set) var selecting = false
    /// The current photo: what the info panel describes and what the loupe opens on by default.
    private(set) var highlighted: URL?
    private(set) var checked = CheckedSet()

    /// Applies a click's rule. `.open` changes nothing here (the view opens the loupe) except that the photo becomes the
    /// highlighted one, and in Select mode it is not toggled by the second click of the double-click.
    mutating func apply(_ click: TileClick, on url: URL, shown: [URL]) {
        switch click {
        case .highlight, .open:
            highlighted = url
        case .toggle:
            selecting = true
            checked.click(url, extending: false, shown: shown)
            highlighted = url
        case .extend:
            selecting = true
            checked.click(url, extending: true, shown: shown)
            highlighted = url
        }
    }

    /// FILTER1: a click or arrow on the edit screen's filmstrip (the checked set is the strip's selection); several checked
    /// start Select mode, so the grid shows them checked too.
    mutating func stripClick(_ click: StripClick, on url: URL, shown: [URL], current: URL) {
        checked.stripClick(click, on: url, shown: shown, current: current)
        if !checked.isEmpty { selecting = true }
    }

    /// FILTER1: the strip's filter changed: photos it no longer shows are no longer checked.
    mutating func keepChecked(visible: [URL]) { checked.keep(visible) }

    /// An arrow key: the selection collapses to the one photo it lands on (as in Finder), moving from the highlighted photo,
    /// else the last checked one in the grid's order. Returns that photo, nil when nothing is shown.
    mutating func arrow(_ move: GridArrow, shown: [URL], columns: Int) -> URL? {
        let from = highlighted.flatMap { shown.firstIndex(of: $0) } ?? shown.lastIndex { checked.files.contains($0) }
        guard let at = GridArrow.target(from: from, move, columns: columns, count: shown.count) else { return nil }
        checked.clear()
        highlighted = shown[at]
        return shown[at]
    }

    mutating func startSelecting() { selecting = true }

    /// Done, or Esc: leaves Select mode and unchecks everything. The highlight stays.
    mutating func finishSelecting() {
        selecting = false
        checked.clear()
    }

    /// ⌘A: checks every file shown, which also starts Select mode.
    mutating func checkAll(_ shown: [URL]) {
        selecting = true
        checked.checkAll(shown)
    }

    mutating func clearChecks() { checked.clear() }

    /// A side switch: the other side shows other files, so nothing stays highlighted or checked.
    mutating func reset() {
        selecting = false
        highlighted = nil
        checked.clear()
    }

    /// After the folder is listed again: files that have gone are neither checked nor highlighted.
    mutating func keep(_ present: [URL]) {
        checked.keep(present)
        if let highlighted, !present.contains(highlighted) { self.highlighted = nil }
    }

    /// The info panel, and the loupe's default photo: the highlighted one; in Select mode the last clicked, which is the same.
    var inspected: URL? { highlighted }

    /// The action bar (Select for Editing, Remove from Editing, Reject, Un-reject, Edit in): the checked files, else the highlighted photo.
    var actionTargets: Set<URL> { checked.isEmpty ? Set([highlighted].compactMap { $0 }) : checked.files }

    /// Delete to the Trash: the checked files only. A lone highlight never reaches it.
    var deleteTargets: Set<URL> { checked.files }

    /// P, U, X and 0 to 5 in the grid: the checked files, else the one under the pointer, else the highlighted photo.
    func keyTargets(pointer: URL?) -> Set<URL> {
        if !checked.isEmpty { return checked.files }
        return Set([pointer, highlighted].lazy.compactMap { $0 }.prefix(1))
    }

    /// SM1, Space in the grid (originals and Finals): the selected photo, else the one under the pointer. The selected
    /// photo is the highlighted one while it is shown (and checked, when anything is), else the first checked one shown.
    func spaceTarget(pointer: URL?, shown: [URL]) -> URL? {
        if let highlighted, shown.contains(highlighted), checked.isEmpty || checked.files.contains(highlighted) { return highlighted }
        if let first = shown.first(where: checked.files.contains) { return first }
        return pointer.flatMap { shown.contains($0) ? $0 : nil }
    }

    /// Update finals' scope: the checked finals only; none means every final, as before.
    var updateScope: Set<URL>? { checked.isEmpty ? nil : checked.files }
}

/// B11: each side's selection, per photoshoot, so switching Originals and Finals, or leaving a photoshoot and coming
/// back, restores what was selected there. In memory while the app runs, never on disk; a relisting still drops files
/// that have gone (GridSelection.keep).
struct SelectionMemory {
    private struct Key: Hashable {
        let shoot: URL
        let side: PhotoshootSide
    }

    private var kept: [Key: GridSelection] = [:]

    @MainActor static var app = SelectionMemory()

    var isEmpty: Bool { kept.isEmpty }

    mutating func remember(_ selection: GridSelection, shoot: URL, side: PhotoshootSide) {
        kept[Key(shoot: shoot, side: side)] = selection == GridSelection() ? nil : selection
    }

    func recall(shoot: URL, side: PhotoshootSide) -> GridSelection { kept[Key(shoot: shoot, side: side)] ?? GridSelection() }

    /// Keeps `current` for the side being left and gives back the selection of the side shown next.
    mutating func switchSide(_ current: GridSelection, shoot: URL, from: PhotoshootSide, to: PhotoshootSide) -> GridSelection {
        remember(current, shoot: shoot, side: from)
        return recall(shoot: shoot, side: to)
    }
}

/// S4: the width of the photoshoot screen's info column, which the user drags (local to the window, never saved in
/// preferences.json). The least is the old fixed width, so the fixed slots inside the column always fit.
enum InfoColumnWidth {
    static let standard: CGFloat = 240
    static let least: CGFloat = 240
    static let most: CGFloat = 360
    /// One VoiceOver or keyboard adjustment.
    static let keyStep: CGFloat = 20

    static func clamped(_ width: CGFloat) -> CGFloat { min(max(width, least), most) }

    /// The column sits at the right edge, so dragging its divider left (a negative translation) widens it.
    static func dragged(from start: CGFloat, translation: CGFloat) -> CGFloat { clamped(start - translation) }

    /// The widest a side panel may be in a window of this width: half of it, but never under `least`.
    static func most(inWindow width: CGFloat) -> CGFloat { max(least, width / 2) }

    /// A width held between `least` and half the window.
    static func clamped(_ width: CGFloat, window: CGFloat) -> CGFloat { min(max(width, least), most(inWindow: window)) }

    /// A drag of a right-edge panel's inner edge, held to the window-aware range.
    static func dragged(from start: CGFloat, translation: CGFloat, window: CGFloat) -> CGFloat {
        clamped(start - translation, window: window)
    }
}
