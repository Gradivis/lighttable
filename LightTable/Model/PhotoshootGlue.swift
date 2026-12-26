//
//  PhotoshootGlue.swift
//  LightTable
//
//  TESTFIX1: the parts of PhotoshootView's SCAN1 and ARROWS1 handlers that are plain logic, kept as functions of their values
//  (a Library, an UndoManager, the key and its modifiers, the selection) so a test can drive them without a view. The view
//  calls them and does nothing else with these cases.
//

import SwiftUI

/// SCAN1: the sweep and the rating's undo registration, out of the view so a real UndoManager can drive them.
@MainActor
enum RatedForEditingGlue {
    static func sweepOnOpen(library: Library, shoot: Photoshoot, side: PhotoshootSide, keys: [String], isCopyOrOffline: Bool,
                            enabled: Bool = UISettings.shared.isOn(.selectRatedForEditing), undoManager: UndoManager?) async {
        guard side == .originals, !isCopyOrOffline, library.picksReady(shoot) else { return }
        guard let selected = await library.sweepRatedForEditing(keys: keys, in: shoot, enabled: enabled), !selected.isEmpty else { return }
        undoManager?.registerUndo(withTarget: library) { library in library.undoSweep(selected, in: shoot) }
        undoManager?.setActionName(RatedForEditing.undoName)
    }

    /// Alpha 57: quality stars or a content flag on the files, saved as picks are (a failure is kept as picksProblem).
    static func mark(_ names: Set<String>, _ change: PhotoChange, side: PhotoshootSide, shoot: Photoshoot, library: Library,
                     ratings before: [String: Int], picks: Set<String>, isCopy: Bool,
                     on: Bool = UISettings.shared.isOn(.selectRatedForEditing), undoManager: UndoManager?) {
        guard library.picksReady(shoot), !isCopy, !names.isEmpty else { return }
        // BATCH5: stars on the Originals are always one undo step (the selection SCAN1 makes with them in it).
        if side == .originals, case .rating = change {
            DecisionGlue.record(change.label, keys: names, shoot: shoot, library: library, undoManager: undoManager) {
                library.mark(names, change, side: side, in: shoot, selectRated: on)
            }
            return
        }
        let selecting = RatedForEditing.newlySelected(names, change: change, side: side, picks: picks, on: on)
        library.mark(names, change, side: side, in: shoot, selectRated: on)
        registerUndo(ratings: before, names: names, selected: selecting, side: side, shoot: shoot, library: library, undoManager: undoManager)
    }

    /// SCAN1: a rating that also selected photos is one undo step: the old ratings back and those photos off again.
    /// (A rating that selected nothing has no undo, as before.) BATCH5: stars on the Originals go by DecisionGlue.record.
    static func registerUndo(ratings before: [String: Int], names: Set<String>, selected: Set<String>, side: PhotoshootSide,
                             shoot: Photoshoot, library: Library, undoManager: UndoManager?) {
        guard !selected.isEmpty, let undoManager else { return }
        undoManager.registerUndo(withTarget: library) { library in
            library.undoRating(names, before: before, selected: selected, side: side, in: shoot)
        }
        undoManager.setActionName(RatedForEditing.undoName)
    }
}

/// BATCH5: the grid's P, U and X (keys, action bar, right-click, the editor's keys and its multi-photo ask), on the
/// Originals one undo step for every photo they changed. The guard (picks read, not a copy, a change to make) is the view's.
@MainActor
enum CheckedActionGlue {
    static func act(_ action: CheckedAction, on names: Set<String>, side: PhotoshootSide, shoot: Photoshoot, library: Library,
                    undoManager: UndoManager?) {
        guard side == .originals else {
            library.apply(action, to: names, side: side, in: shoot)
            return
        }
        DecisionGlue.record(action.label(side), keys: names, shoot: shoot, library: library, undoManager: undoManager) {
            library.apply(action, to: names, side: side, in: shoot)
        }
    }
}

/// ARROWS1: the grid's arrow branch, out of the view's key handler.
enum ArrowKeyGlue {
    static func arrow(_ key: KeyEquivalent) -> GridArrow? {
        switch key {
        case .leftArrow: .left
        case .rightArrow: .right
        case .upArrow: .up
        case .downArrow: .down
        default: nil
        }
    }

    /// ARROWFIX1: only Shift, Command, Option and Control count as modifiers. AppKit sends every arrow press with the
    /// numeric-pad and function flags set (and caps lock may be on); reading those as modifiers let the arrows fall through
    /// the grid's handler unhandled, so they beeped and did not move.
    static func isPlain(_ modifiers: EventModifiers) -> Bool {
        modifiers.isDisjoint(with: [.shift, .command, .option, .control])
    }

    /// With no modifier, the arrows move the selection by one photo (Left, Right) or one row (Up, Down). True when it was an
    /// arrow press (handled, even when nothing is shown); false leaves the key to the rest of the handler.
    static func handle(_ key: KeyEquivalent, modifiers: EventModifiers, selection: inout GridSelection, pointer: inout URL?,
                       arrowedTo: inout URL?, shown: [URL], photoSize: Double, gridWidth: CGFloat) -> Bool {
        guard isPlain(modifiers), let arrow = arrow(key) else { return false }
        let tile = GridSize.tile(photoSize, gridWidth: gridWidth)
        let columns = GridArrow.columns(width: gridWidth, minimum: tile.min, gap: GridSize.gap)
        if let url = selection.arrow(arrow, shown: shown, columns: columns) {
            pointer = nil
            arrowedTo = url
        }
        return true
    }
}
