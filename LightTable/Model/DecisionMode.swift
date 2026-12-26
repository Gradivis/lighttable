//
//  DecisionMode.swift
//  LightTable
//
//  Decision mode (the user's seven picks): one original at a time in the loupe, a progress
//  line through the photoshoot's Originals, and a resume point. DK1/DK2: the keys are X, 0 to 5 and
//  P, one model with the stars shown. X rejects (`flags.deletion`); 0 sets no stars (undecided again); 1 and 2 are Decide
//  Later; 3 to 5 also select for editing, and 0 to 2 take that selection off; P picks the original for final selection
//  (raised to 3 stars if lower, and its matched finals selected as final). Every action is one undo step and moves on.
//  No stars and no flag is undecided.
//

import Foundation
import LightTableKit

/// One action in Decision mode: a key, or a click on the rating control's stars or X. 0 means no stars here, as it does
/// everywhere else.
enum DecisionAction: Equatable, Sendable {
    case reject
    case stars(Int)
    case pick
    /// BATCH3A: the footer's select-for-editing
    /// box and U, the same change as outside decision mode (PICK3's stars with it), but undoable. Not a decision: it stays.
    case selectForEditing(Bool)

    static func forKey(_ characters: String) -> DecisionAction? {
        switch characters.lowercased() {
        case "x": return .reject
        case "p": return .pick
        case LoupeShortcut.unpick.key: return .selectForEditing(false)
        default:
            guard characters.count == 1, let stars = Int(characters), (0...5).contains(stars) else { return nil }
            return .stars(stars)
        }
    }

    /// The rating control's clicks (bottom bar and Photo panel), a star or X, and the select-for-editing box. Nil for
    /// every other mark.
    init?(_ command: OriginalLoupeModel.Command) {
        switch command {
        case let .rate(stars): self = .stars(stars)
        case .apply(.flag), .apply(.unflag): self = .reject
        case .apply(.pick): self = .selectForEditing(true)
        case .apply(.unpick): self = .selectForEditing(false)
        default: return nil
        }
    }

    /// DK1: a decision moves on; the select-for-editing box and U stay on the photo, as the box always did.
    var movesOn: Bool {
        if case .selectForEditing = self { return false }
        return true
    }

    /// `state` after the action; `finals` are the photo's matched finals (P selects them as final).
    func outcome(from state: DecisionState, finals: Set<String> = []) -> DecisionState {
        var out = state
        switch self {
        case .reject:
            out.marks = .flaggedForDeletion
        case let .stars(stars):
            out.marks = .rated(stars)
            out.editing = DecisionMode.editingStars.contains(stars)
        case .pick:
            out.marks = .rated(PickRating.afterPick(state.marks.stars))
            out.editing = true
            out.picked = true
            out.finals.formUnion(finals)
        case let .selectForEditing(on):
            out.editing = on
            // 212-P1: U takes the P mark off too, as Unpick does outside decision mode; the finals P selected stay.
            if !on { out.picked = false }
            // PICK3 as Library.apply does it: a Rejected photo keeps its stars.
            if !state.marks.flagged {
                out.marks = .rated(on ? PickRating.afterPick(state.marks.stars) : PickRating.afterUnpick(state.marks.stars))
            }
        }
        return out
    }

    // PLACEHOLDER WORDING: The user to change.
    /// The undo step's name.
    var label: String {
        switch self {
        case .reject: "Reject"
        case .stars(0): "No Stars"
        case let .stars(stars) where DecisionMode.decideLaterStars.contains(stars): DecisionMode.decideLater
        case let .stars(stars): "\(stars) Stars"
        case .pick: "Pick"
        case .selectForEditing(true): "Select for Editing"
        case .selectForEditing(false): "Unpick"
        }
    }
}

/// Everything one action can change on an original, so its undo puts all of it back.
struct DecisionState: Equatable, Sendable {
    var marks = DecisionMarks()
    /// Stage 1, selected for editing.
    var editing = false
    /// Picked for final selection (P), on the original.
    var picked = false
    /// Of the photo's matched finals, those selected as final (stage 2).
    var finals: Set<String> = []
}

/// An original's stars and its Rejected mark, as the rating control, the keys and decision mode read and write them.
struct DecisionMarks: Equatable, Sendable {
    var stars = 0
    var flagged = false

    /// No stars and no flag is undecided (a fresh ingest is).
    var isDecided: Bool { stars > 0 || flagged }
    /// CULL1: a culled original (a pick with no stars, say) is decided too.
    func isDecided(picked: Bool) -> Bool { isDecided || Keepers.isCulled(stars: stars, picked: picked, rejected: flagged) }
    /// 3, 4 or 5 stars: a keeper, one to take on to the finals. 1 and 2 are not keepers.
    var isKeeper: Bool { Keepers.stars.contains(stars) }

    /// One rule wherever stars or the flag are set: stars take the flag off; the flag takes the stars off.
    static func rated(_ stars: Int) -> DecisionMarks { DecisionMarks(stars: stars, flagged: false) }
    static let flaggedForDeletion = DecisionMarks(stars: 0, flagged: true)
}

/// 3 stars and above: a keeper. The Culled Photoshoot tab (DK3) shows the culled ones; nothing is
/// exported by it.
enum Keepers {
    static let stars = 3...5
    static let filterLabel = "Culled Photoshoot"

    /// CULL1: "Culled means picks or 3+ stars", everywhere. `picked` is the P mark (Final Selection).
    /// A Rejected original is never culled.
    static func isCulled(stars: Int, picked: Bool, rejected: Bool = false) -> Bool {
        !rejected && (picked || Self.stars.contains(stars))
    }
}

/// PICK3: picking an original raises it to 3 stars ("if a photo is picked it should be auto-raised
/// to 3 stars"); un-picking a 3 to 5 star original lowers it to 2, Decide Later ("anything I unpick
/// will go to a 'decide later' status"). Rejected ones keep their stars. Applies only when a pick is toggled, never as a
/// sweep over existing picks.
enum PickRating {
    static func afterPick(_ stars: Int) -> Int { max(stars, Keepers.stars.lowerBound) }
    static func afterUnpick(_ stars: Int) -> Int { Keepers.stars.contains(stars) ? DecisionMode.decideLaterStars.upperBound : stars }

    /// The new stars of `names` being picked (or un-picked), only those that change, Rejected ones left out.
    static func changes(_ names: Set<String>, picked: Bool, ratings: [String: Int], rejected: Set<String>) -> [String: Int] {
        names.subtracting(rejected).reduce(into: [:]) { out, name in
            let stars = ratings[name] ?? 0
            let after = picked ? afterPick(stars) : afterUnpick(stars)
            if after != stars { out[name] = after }
        }
    }
}

enum DecisionMode {
    /// 1 and 2 stars: Decide Later (CULL1: unless picked, which makes it culled). 3 to 5: selected for editing (in decision mode; 0 to 2 there take it off).
    static let decideLaterStars = 1...2
    static let editingStars = 3...5
    // PLACEHOLDER WORDING: The user to change.
    static let decideLater = "Decide Later"

    struct Progress: Equatable {
        var decided: Int
        var total: Int

        var fraction: Double { total == 0 ? 0 : Double(decided) / Double(total) }
        // PLACEHOLDER WORDING: The user to change.
        var text: String { "\(decided) of \(total) decided" }
    }

    /// `picked`: the P mark, so a culled pick counts as decided (CULL1).
    static func progress(_ keys: [String], marks: (String) -> DecisionMarks, picked: (String) -> Bool = { _ in false }) -> Progress {
        Progress(decided: keys.count { marks($0).isDecided(picked: picked($0)) }, total: keys.count)
    }

    /// Where decision mode opens: where it was last (while that photo is still listed), else the first undecided photo,
    /// else the first. Nil with nothing listed.
    static func start(_ keys: [String], last: String?, marks: (String) -> DecisionMarks,
                      picked: (String) -> Bool = { _ in false }) -> String? {
        if let last, keys.contains(last) { return last }
        return keys.first { !marks($0).isDecided(picked: picked($0)) } ?? keys.first
    }

    /// After a decision: the next undecided photo after `current` in the list, else (DK1) the next photo after it that is
    /// `shown`, never stuck; nil only at the end of the list (stay). A `current` no longer listed looks from the start.
    static func next(after current: String, in keys: [String], marks: (String) -> DecisionMarks,
                     picked: (String) -> Bool = { _ in false }, shown: (String) -> Bool = { _ in true }) -> String? {
        let from = keys.firstIndex(of: current).map { $0 + 1 } ?? 0
        let after = keys[from...].lazy.filter { $0 != current }
        return after.first { !marks($0).isDecided(picked: picked($0)) } ?? after.first(where: shown)
    }

    /// BATCH3A: with two or more
    /// photos checked in the filmstrip, the photo on screen among them, an action takes all of them in the list's order;
    /// else the photo on screen alone (MULTI-FLAG's rule, without its ask: one undo puts them all back).
    static func targets(current: String, checked: [String]) -> [String] {
        checked.count >= 2 && checked.contains(current) ? checked : [current]
    }

    /// 212-P1: the targets a decision takes: those still in the photoshoot (`photoshoot`, its files and gone picks, and
    /// the Rejected), never only the grid's filtered list, which a decision can take a photo out of.
    static func taken(_ targets: [String], photoshoot: Set<String>) -> [String] { targets.filter(photoshoot.contains) }

    // PLACEHOLDER WORDING: The user to change.
    static let menuItem = "Decision Mode"
    /// ⇧⌘D, from the Go menu; no other command uses D.
    static let shortcut: Character = "d"
    static let title = "Decision mode"
    /// BATCH2: the Cull stage's primary button.
    static let launchButton = "Launch Decision Mode"
    static let allDecided = "All decided"
    /// BATCH3A: the filmstrip filter's toggle in decision mode.
    static let undecidedFilter = "Undecided only"
    static let hints: [OriginalLoupeModel.Hint] = [
        .init(key: "X", words: "reject"), .init(key: "0", words: "no stars"), .init(key: "1 2", words: "decide later"),
        .init(key: "3-5", words: "select for editing"), .init(key: "P", words: "pick for finals, 3 stars"), .init(key: "U", words: "unpick"),
        .init(key: "⌘Z", words: "undo"), .init(key: "← →", words: "move"), .init(key: "Esc", words: "leave"),
    ]
}

extension Library {
    /// The Originals' stars and Rejected marks, from memory, as the grid reads them.
    func decisionMarks(_ key: String, of shoot: Photoshoot) -> DecisionMarks {
        DecisionMarks(stars: ratings(.originals, of: shoot)[key] ?? 0, flagged: flags(of: shoot).contains(key))
    }

    /// One original's marks, selections and pick as decision mode changes them; `finals` are its matched finals.
    func decisionState(_ key: String, of shoot: Photoshoot, finals: Set<String> = []) -> DecisionState {
        DecisionState(marks: decisionMarks(key, of: shoot), editing: picks(.editing, of: shoot).contains(key),
                      picked: picks(.picked, of: shoot).contains(key), finals: picks(.finals, of: shoot).intersection(finals))
    }

    /// Writes `state` for one original through the grid's own calls, changing only what differs. Never selects for
    /// editing by the SCAN1 setting: decision mode sets the selection itself.
    @discardableResult
    func setDecisionState(_ state: DecisionState, for key: String, in shoot: Photoshoot, finals: Set<String> = []) -> [Task<Void, Error>] {
        let now = decisionState(key, of: shoot, finals: finals)
        var tasks: [Task<Void, Error>] = []
        if state.marks.stars != now.marks.stars {
            tasks.append(mark([key], .rating(state.marks.stars), side: .originals, in: shoot, selectRated: false, exclusive: false))
        }
        if state.marks.flagged != now.marks.flagged { tasks.append(queueFlagged([key], state.marks.flagged, in: shoot, exclusive: false)) }
        if state.editing != now.editing { tasks.append(queuePicked([key], state.editing, stage: .editing, in: shoot, taste: false)) }
        if state.picked != now.picked { tasks.append(queuePicked([key], state.picked, stage: .picked, in: shoot, taste: false)) }
        let (added, removed) = (state.finals.subtracting(now.finals), now.finals.subtracting(state.finals))
        if !added.isEmpty { tasks.append(queuePicked(added, true, stage: .finals, in: shoot, taste: false)) }
        if !removed.isEmpty { tasks.append(queuePicked(removed, false, stage: .finals, in: shoot, taste: false)) }
        return tasks
    }

    /// The resume point, in picks.json beside photoshoot.json, by the same queue as the marks. Unchanged: nothing written.
    @discardableResult
    func setDecisionPosition(_ key: String, in shoot: Photoshoot) -> Task<Void, Error> {
        guard picksReady(shoot), decisionPosition(of: shoot) != key, refusedPicksWrite(DecisionMode.title, in: shoot) == nil else { return Task {} }
        let (folder, id) = (shoot.folder, shoot.record.id)
        return queuePicksChange([key], in: shoot) { $0.decisionLast = key } write: {
            try PhotoshootPicks.setDecisionPosition(key, in: folder, photoshoot: id)
        }
    }
}

/// Decision mode's undo, out of the view so a test can drive it with a real UndoManager.
@MainActor
enum DecisionGlue {
    /// One action on one original: everything it changes written, and one undo step that puts it all back (and redo).
    /// An action that changes nothing registers nothing. `finals` are the original's matched finals.
    static func decide(_ action: DecisionAction, key: String, shoot: Photoshoot, library: Library, undoManager: UndoManager?,
                       finals: Set<String> = []) {
        decide(action, keys: [key], shoot: shoot, library: library, undoManager: undoManager, finals: [key: finals])
    }

    /// BATCH3A: one action on several originals (the checked ones), one undo step that puts every one of them back.
    /// `finals` are each original's matched finals.
    static func decide(_ action: DecisionAction, keys: [String], shoot: Photoshoot, library: Library, undoManager: UndoManager?,
                       finals: [String: Set<String>] = [:]) {
        guard library.picksReady(shoot), !shoot.isDemo else { return }
        var before: [String: DecisionState] = [:]
        var after: [String: DecisionState] = [:]
        for key in Set(keys) {
            let now = library.decisionState(key, of: shoot, finals: finals[key] ?? [])
            let next = action.outcome(from: now, finals: finals[key] ?? [])
            guard next != now else { continue }
            before[key] = now
            after[key] = next
        }
        guard !after.isEmpty else { return }
        set(after, undo: before, name: action.label, finals: finals, shoot: shoot, library: library, undoManager: undoManager)
    }

    /// BATCH5: a mark on the
    /// Originals made outside decision mode by the grid's or the plain loupe's own call (`change`: stars, P, U, X), on one
    /// photo or every checked one, as one undo step that puts each original's marks and selections back, and redo.
    /// The change itself is the grid's, unchanged; only what it changed is recorded. Nothing changed: nothing registered.
    static func record(_ name: String, keys: Set<String>, shoot: Photoshoot, library: Library, undoManager: UndoManager?,
                       change: () -> Void) {
        let recorded = library.picksReady(shoot) && !shoot.isDemo
        let before = recorded ? Dictionary(uniqueKeysWithValues: keys.map { ($0, library.decisionState($0, of: shoot)) }) : [:]
        change()
        guard recorded else { return }
        let after = before.reduce(into: [String: DecisionState]()) { out, entry in
            let now = library.decisionState(entry.key, of: shoot)
            if now != entry.value { out[entry.key] = now }
        }
        guard !after.isEmpty else { return }
        register(after, undo: before.filter { after[$0.key] != nil }, name: name, finals: [:], shoot: shoot, library: library,
                 undoManager: undoManager)
    }

    private static func set(_ states: [String: DecisionState], undo: [String: DecisionState], name: String, finals: [String: Set<String>],
                            shoot: Photoshoot, library: Library, undoManager: UndoManager?) {
        for (key, state) in states {
            library.setDecisionState(state, for: key, in: shoot, finals: finals[key] ?? [])
        }
        register(states, undo: undo, name: name, finals: finals, shoot: shoot, library: library, undoManager: undoManager)
    }

    private static func register(_ states: [String: DecisionState], undo: [String: DecisionState], name: String, finals: [String: Set<String>],
                                 shoot: Photoshoot, library: Library, undoManager: UndoManager?) {
        undoManager?.registerUndo(withTarget: library) { library in
            set(undo, undo: states, name: name, finals: finals, shoot: shoot, library: library, undoManager: undoManager)
        }
        undoManager?.setActionName(name)
    }
}

/// BATCH3A: ⌘Z in decision mode with the editing panel open. The panel puts its own history on the window's undo path
/// (CRASH-UNDO), which left the decisions, kept on the window's undo manager, out of reach. This undoes the edits on
/// screen first, then the decisions, so both stay reachable. BATCH5: the plain loupe's too, for its marks (DecisionGlue.record).
@MainActor
final class DecisionUndoHistory: EditorHistory {
    private weak var edits: EditSession?
    private weak var decisions: UndoManager?

    init(edits: EditSession?, decisions: UndoManager?) {
        self.edits = edits
        self.decisions = decisions
    }

    var canUndo: Bool { edits?.canUndo == true || decisions?.canUndo == true }
    var canRedo: Bool { edits?.canRedo == true || decisions?.canRedo == true }

    @discardableResult
    func undo() -> Bool {
        if let edits, edits.canUndo { return edits.undo() }
        guard let decisions, decisions.canUndo else { return false }
        decisions.undo()
        return true
    }

    @discardableResult
    func redo() -> Bool {
        if let edits, edits.canRedo { return edits.redo() }
        guard let decisions, decisions.canRedo else { return false }
        decisions.redo()
        return true
    }
}

enum DecisionWords {
    // PLACEHOLDER WORDING: The user to change.
    static func state(_ marks: DecisionMarks, picked: Bool = false) -> String {
        if marks.flagged { return PhotoshootPicks.rejectedLabel }
        if picked { return "Picked (\(marks.stars)★)" }
        if DecisionMode.decideLaterStars.contains(marks.stars) { return "\(DecisionMode.decideLater) (\(marks.stars)★)" }
        return marks.stars > 0 ? "\(marks.stars)★" : "Undecided"
    }
}
