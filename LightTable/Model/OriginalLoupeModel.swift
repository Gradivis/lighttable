//
//  OriginalLoupeModel.swift
//  LightTable
//
//  S1c: one original at a time, filling the photoshoot screen, to judge frames without zooming.
//  The testable part of OriginalLoupe: which original it opens on, the list it steps through (the Originals grid's
//  shown list as it was when it opened), what the keys do, which picture applies, and that a picture which lands late
//  is never drawn over another original. Marks go through the grid's own calls; nothing here writes a file.
//

import AppKit
import LightTableKit
import Observation

@MainActor
@Observable
final class OriginalLoupeModel {
    /// What a key does to the original on screen, through the grid's own calls.
    enum Command: Equatable {
        case rate(Int)
        case apply(CheckedAction)
        case content(ContentFlag, Bool)
        /// ED1: the editor's last Preset changed (an apply, or an undo or redo across one).
        case preset(LastPreset?)
        /// SP2: the print layer changed (a print slider let go, or Reset Print Layer).
        case print(PrintLayer?)
    }

    /// The picture that applies to an original, in the order it is looked for.
    enum Source: Equatable {
        /// Its developed preview is in the cache.
        case developed(URL)
        /// It has edits whose developed preview is still to render (or failed): its own preview stands in.
        case developing(URL)
        /// No edits: the file's large preview, as the gallery loupe shows.
        case original
        /// The drive with the originals is offline: the cache's tile preview only, the file is never read.
        case offline
        /// Picked or flagged but no longer in the RAW Workbench.
        case missing
    }

    /// What the loupe draws.
    enum Look: Equatable {
        /// The editor's own render through the engine.
        case engineRender
        /// The engine render is still coming: the tile preview or a placeholder, never the file's own decode.
        case standIn
        /// The picture for the source, as before the editor existed.
        case source
    }

    /// The engine render that failed for good, for one photo: it falls back to the source's picture only until the next
    /// render is asked for. A failed draft is not final: the full render follows when the control stops.
    struct RenderFailure: Equatable {
        private var key: String?

        mutating func failed(for key: String, draft: Bool) { self.key = draft ? nil : key }
        mutating func submitted() { key = nil }
        var pending: Bool { key != nil }
        mutating func reset() { key = nil }
        func applies(to key: String) -> Bool { self.key == key }
    }

    struct Picture {
        var image: NSImage?
        /// False when the file could not be read (an offline drive, a missing file): the wording says so.
        var reached: Bool
    }

    struct Marks: Equatable {
        var picked = false
        var flagged = false
        var quality = 0
        var content: Set<String> = []
        var edited: EditApp?
        /// ED1: the Preset last applied, as picks.json records it.
        var preset: LastPreset?
        /// SP2: the photo's print layer, as picks.json records it.
        var print: PrintLayer?
    }

    /// One always-visible hint: the key (drawn as a keycap) and what it does.
    struct Hint: Equatable {
        let key: String
        let words: String
    }

    static let hints: [Hint] = [
        Hint(key: "← →", words: "move"), Hint(key: "0-5", words: "Quality"),
        Hint(key: "P", words: "select for editing"), Hint(key: "U", words: "remove from editing"),
        Hint(key: "X", words: "reject"), Hint(key: "E", words: "editing panel"),
        Hint(key: "L", words: "magnifier"), Hint(key: "Space", words: "zoom"),
        Hint(key: "F", words: "full screen"), Hint(key: "Esc", words: "back"),
    ]
    /// On Finals: no editing panel, P and U select as final, rejecting is unavailable, Esc returns to the Finals grid.
    static let finalsHints: [Hint] = [
        Hint(key: "← →", words: "move"), Hint(key: "0-5", words: "Quality"),
        Hint(key: "P", words: "select as final"), Hint(key: "U", words: "remove from selection"),
        Hint(key: "L", words: "magnifier"), Hint(key: "Space", words: "zoom"),
        Hint(key: "F", words: "full screen"), Hint(key: "Esc", words: "back"),
    ]
    static func hints(on side: PhotoshootSide) -> [Hint] { side == .finals ? finalsHints : hints }
    static var help: String { text(of: hints) }
    static var finalsHelp: String { text(of: finalsHints) }
    static func help(on side: PhotoshootSide) -> String { side == .finals ? finalsHelp : help }
    private static func text(of hints: [Hint]) -> String { hints.map { "\($0.key) \($0.words)" }.joined(separator: " · ") }

    enum KeyAction: Equatable {
        case zoomIn, zoomOut, closeLoupe, toggleMagnifier, toggleFullScreen
    }

    /// What Space, L, F and Esc do in the open photo. Space only ever zooms (as a click does) and never leaves the photo;
    /// Esc is the way back to the grid.
    static func keyAction(_ key: LoupeShortcut?, space: Bool = false, escape: Bool = false, zoomed: Bool) -> KeyAction? {
        if escape { return .closeLoupe }
        if space { return zoomed ? .zoomOut : .zoomIn }
        switch key {
        case .magnifier: return .toggleMagnifier
        case .fullScreen: return .toggleFullScreen
        default: return nil
        }
    }
    // PLACEHOLDER WORDING: "Pick Photo" is the user's; the help is not.
    static let pickPhoto = "Pick Photo"
    static let pickPhotoHelp = "Pick this photo for editing (P), raising it to 3 stars if lower. Untick to clear it (U); 3 to 5 stars go down to 2"
    static let missingLine = "Not in the RAW Workbench now."

    enum EscapeAction: Equatable {
        /// A number being typed in the editing panel is let go; nothing else happens.
        case stopTyping
        /// The loupe closes; the editing panel's shown or hidden preference is left as it is.
        case closeLoupe
    }

    /// Esc in the loupe. The docked editing panel is never closed by Esc: only the slider button or E hide it.
    static func escape(typing: Bool, panelShown: Bool) -> EscapeAction {
        typing ? .stopTyping : .closeLoupe
    }

    enum ReturnAction: Equatable {
        /// An open crop was applied; the photo stays open.
        case cropApplied
        /// S5: Return is Done for the heal tool: it closes and the photo stays open in the loupe and editor.
        case closeHealTool
        case closeLoupe
    }

    /// What Return does, in order: an open crop is applied, else an open heal tool (RET-d: or a Dodge or Burn brush
    /// chosen in Retouch) closes, as Done, else the loupe closes.
    static func returnAction(cropApplied: Bool, healToolOpen: Bool, brushOpen: Bool = false) -> ReturnAction {
        if cropApplied { return .cropApplied }
        return healToolOpen || brushOpen ? .closeHealTool : .closeLoupe
    }

    enum DeleteKeyAction: Equatable {
        /// A number is being typed: Backspace edits it.
        case leaveToTyping
        /// The heal tool's selected spot or neural stroke goes.
        case deleteHealSelection
        /// Masks step 2C: the mask chosen in the open Masks panel goes.
        case deleteMask
        /// Taken and dropped, so it neither closes the loupe nor goes Back from under it.
        case swallow
    }

    static func deleteKey(typing: Bool, healToolShown: Bool, masksShown: Bool = false) -> DeleteKeyAction {
        if typing { return .leaveToTyping }
        if healToolShown { return .deleteHealSelection }
        return masksShown ? .deleteMask : .swallow
    }

    /// S5: selecting a spot or a neural stroke on the picture ends any number being typed and gives the loupe its keys
    /// back, so Delete reaches the heal tool. A press on the picture never took focus, so a field typed into earlier
    /// kept Backspace and the selected (yellow) stroke stayed (right-click Delete, which needs no key, worked).
    static func healSelectionTakesKeys(selectedSpot: Int?, selectedStroke: String?) -> Bool {
        selectedSpot != nil || selectedStroke != nil
    }

    let files: [URL]
    let keys: [String]
    private(set) var index: Int
    /// REJ-2: the listed originals Rejected since the loupe opened: out of the strip, the steps, the position and the
    /// pictures made ahead at once; Un-reject or an undo puts them back. The list itself stays as it was opened.
    private(set) var hidden: Set<String> = []
    /// The hidden photo on screen that leaving was last tried from (`takeLeave`).
    @ObservationIgnored private var leaveTried: String?
    private var landed: (key: String, picture: Picture)?

    private init(files: [URL], keys: [String], index: Int) {
        self.files = files
        self.keys = keys
        self.index = index
    }

    /// On the photo under the pointer, else the last one clicked; nil with neither in the grid. On the Finals side the
    /// files are the exported JPEGs themselves: with no developed preview or edits, `source` gives `.original`, which
    /// decodes the file directly.
    static func open(shown: [URL], pointer: URL?, inspected: URL?, folder: URL) -> OriginalLoupeModel? {
        let index = [pointer, inspected].lazy.compactMap { $0 }.compactMap { shown.firstIndex(of: $0) }.first
        guard let index else { return nil }
        return OriginalLoupeModel(files: shown, keys: shown.map { Originals.key($0, in: folder) }, index: index)
    }

    var current: URL { files[index] }
    var currentKey: String { keys[index] }

    /// Export Photo… takes originals; a final is already the export.
    static func offersExport(on side: PhotoshootSide) -> Bool { side == .originals }

    /// File › Export Photo… acts on the loupe's photo while it is open, else on the selection; never on a final.
    static func exportTargets(loupe: URL?, side: PhotoshootSide, selected: Set<URL>) -> Set<URL> {
        guard offersExport(on: side) else { return [] }
        guard let loupe else { return selected }
        // Several selected including the open photo: the whole selection (the open photo exports with its saved edits).
        return selected.count > 1 && selected.contains(loupe) ? selected : [loupe]
    }

    /// FILTER1: the files an Export acts on, in the order the list shows them (the strip's order), so one export run takes
    /// them as they read on screen.
    static func exportFiles(loupe: URL?, side: PhotoshootSide, selected: Set<URL>, shown: [URL]) -> [URL] {
        let targets = exportTargets(loupe: loupe, side: side, selected: selected)
        return shown.filter(targets.contains)
    }

    /// The picture for `key`: finals have no developed previews (their file is the picture), but the side's own offline
    /// and missing state applies to them as to originals.
    static func source(on side: PhotoshootSide, key: String, offline: Bool, missing: Bool, developed: DevelopedOriginals?) -> Source {
        source(key: key, offline: offline, missing: missing, developed: side == .originals ? developed : nil)
    }

    /// The footer's pick box says what P does on the side on screen: on Finals it selects the final (picks.json's finals stage).
    static func pickLabel(on side: PhotoshootSide) -> String { side == .finals ? CheckedAction.pick.label(side) : pickPhoto }
    static func pickHelp(on side: PhotoshootSide) -> String {
        side == .finals ? "Select this final (P). Untick to clear it (U)" : pickPhotoHelp
    }

    /// Rejecting is for originals; on Finals the trash button stays in place, greyed, and says so.
    static func canFlag(on side: PhotoshootSide) -> Bool { side == .originals }
    static func flagHelp(on side: PhotoshootSide, flagged: Bool) -> String {
        canFlag(on: side) ? (flagged ? PhotoshootPicks.rejectedLabel : "Not rejected") : CheckedAction.finalsCannotFlag
    }

    func canStep(_ by: Int) -> Bool { files.indices.contains(index + by) && !hidden.contains(keys[index + by]) }

    /// REJ-2: hides exactly the listed ones of `rejected`, showing again any listed one that is not.
    func sync(rejected: Set<String>) {
        let now = rejected.intersection(keys)
        if now != hidden { hidden = now }
        if let tried = leaveTried, !now.contains(tried) { leaveTried = nil }
    }

    /// REJ-2: whether to leave the photo on screen now: it is hidden and leaving it was not tried yet. Once per photo, so a
    /// step held by an edit conflict never retries in a loop; showing it again (or another photo on screen) resets it.
    func takeLeave() -> Bool {
        guard hidden.contains(currentKey), leaveTried != currentKey else { return false }
        leaveTried = currentKey
        return true
    }

    /// The list's indices not hidden, in order.
    var shownIndices: [Int] { hidden.isEmpty ? Array(files.indices) : files.indices.filter { !hidden.contains(keys[$0]) } }

    /// The bar's "3 of 40", counted over the photos not hidden.
    var shownPosition: (index: Int, count: Int) {
        let shown = shownIndices
        return (shown.firstIndex(of: index) ?? index, shown.count)
    }

    /// REJ-2: the step to the photo that takes the place of the one on screen once it is hidden: the next shown photo that
    /// passes `matching` (the strip's filter), else the previous; nil when there is none.
    func stepAway(matching: Set<String>? = nil) -> Int? {
        FilmstripFilter.offset(from: index, direction: 1, matching: matching, keys: keys, hidden: hidden)
            ?? FilmstripFilter.offset(from: index, direction: -1, matching: matching, keys: keys, hidden: hidden)
    }

    /// PERF2's neighbours (the next, then the previous), passing over hidden ones.
    var neighbours: [Int] { NeighbourPrefetch.neighbours(of: index, count: files.count) { hidden.contains(keys[$0]) } }

    @discardableResult
    func step(_ by: Int) -> Bool {
        guard canStep(by) else { return false }
        index += by
        return true
    }

    /// The neighbours made ready ahead, as the gallery loupe does: the next, the previous, the one after next.
    /// REJ-2: counted over the photos not hidden; none while the one on screen is hidden (it is about to be left).
    var ahead: [(file: URL, key: String)] {
        let shown = shownIndices
        guard let at = shown.firstIndex(of: index) else { return [] }
        return [1, -1, 2].map { at + $0 }.filter(shown.indices.contains).map { (files[shown[$0]], keys[shown[$0]]) }
    }

    /// The picture for `key` lands only while `key` is the original on screen.
    func show(_ picture: Picture, for key: String) {
        guard key == currentKey else { return }
        landed = (key, picture)
    }

    var picture: Picture? { landed?.key == currentKey ? landed?.picture : nil }

    /// The Pick Photo box: ticking does what P does, unticking what U does.
    static func pickCommand(_ on: Bool) -> Command { on ? .apply(.pick) : .apply(.unpick) }

    static func command(_ characters: String) -> Command? {
        let key = characters.lowercased()
        if key.count == 1, let digit = Int(key), (0...5).contains(digit) { return .rate(digit) }
        return switch LoupeShortcut.inLoupe(key, cropToolOpen: false) {
        case .pick: .apply(.pick)
        case .unpick: .apply(.unpick)
        case .flag: .apply(.flag)
        default: nil
        }
    }

    /// BUG-EDITOR-FLAG: a key takes a mark while its file is still in the photoshoot (`listed`: the keys of every file and
    /// missing mark, whatever the filter). The grid's filtered list was checked before, so in Culled Photoshoot a reject or
    /// a rating under 3 took the photo out of it and every later key on that photo was dropped.
    static func acceptsMark(key: String, listed: Set<String>) -> Bool { listed.contains(key) }

    /// MULTI-FLAG: what a key in the editor marks.
    enum MarkTargets: Equatable {
        /// The photo on screen only, as before.
        case current
        /// Every checked photo, after asking first.
        case ask(Set<String>)
        /// Every checked photo, without asking (Don't ask again was ticked for this photoshoot).
        case all(Set<String>)
    }

    /// MULTI-FLAG: with several photos checked, P, U and X act on all of them, asked first unless
    /// `noAsk` (this photoshoot's Don't ask again). BATCH5: the star keys (0 to 5) too, on either side.
    /// Content flags and the rest stay on the photo on screen, and so does every key with one photo or none checked, or
    /// when the photo on screen is not among the checked ones. A final can't be rejected, so X on Finals stays the one on
    /// screen's refusal, as before.
    static func markTargets(_ command: Command, current: String, checked: Set<String>, noAsk: Bool,
                            side: PhotoshootSide = .originals) -> MarkTargets {
        guard checked.count >= 2, checked.contains(current) else { return .current }
        switch command {
        case .rate: break
        case let .apply(action) where [.pick, .unpick].contains(action) || (action == .flag && side == .originals): break
        default: return .current
        }
        return noAsk ? .all(checked) : .ask(checked)
    }

    static func source(key: String, offline: Bool, missing: Bool, developed: DevelopedOriginals?) -> Source {
        if offline { return .offline }
        if missing { return .missing }
        if let url = developed?.images[key] { return .developed(url) }
        if let url = developed?.wanted[key] { return .developing(url) }
        return .original
    }

    /// With the editing panel open the picture is always the engine's render, edits or none, so the first touch never
    /// changes the look. Until it lands only the tile stands in (ImageIO's decode is a different, more vivid look); if the
    /// render fails, or editing is not offered here, the picture is the source's, as before.
    static func look(source: Source, panelOpen: Bool, phase: LoupeEditor.Phase, rendered: Bool, renderFailed: Bool) -> Look {
        guard panelOpen, source != .offline, source != .missing else { return .source }
        switch phase {
        case .declined, .failed: return .source
        case .opening, .editing: break
        }
        if rendered { return .engineRender }
        if renderFailed { return .source }
        if case .developed = source { return .source }
        return .standIn
    }

    /// HEAL-FIX: whether a tool's drag counts in the key of the edits' render. Only over the crop-off picture (crop, Red Eye,
    /// the Lens Blur brushes), which is held still while dragged. The heal tool draws on the loupe's own picture since
    /// HEAL-UX-e, and counting its press restarted the render: on a photo with no edits yet that took the picture off
    /// screen mid-click, the heal overlay with it, so the release never arrived and no spot was added.
    static func cropDragging(cropTool: Bool, toolDragging: Bool) -> Bool { cropTool && toolDragging }

    /// A failed or timed-out render leaves the last good picture of the same photo on screen; only another photo's goes.
    static func keepsLastPicture(renderFailed: Bool, sameOriginal: Bool) -> Bool { renderFailed && sameOriginal }

    /// Decoded off the main thread (Thumbnails). Whatever fails, the cache's tile preview stands in: never a blank.
    /// `box` (Q1b): the loupe's own pixels, so the decode fills them at fit and is drawn 1:1.
    static func picture(for source: Source, file: URL, preview: URL?,
                        box: FitRenderSize.Box = Thumbnails.loupeBox) async -> Picture {
        func standIn() async -> NSImage? {
            guard let preview else { return nil }
            if let hit = Thumbnails.cached(preview) { return hit }
            return await Thumbnails.large(for: preview)
        }
        switch source {
        case .offline, .missing:
            return Picture(image: await standIn(), reached: false)
        case let .developed(url):
            if let image = await Thumbnails.large(for: url, box: box) { return Picture(image: image, reached: true) }
        case .developing, .original:
            break
        }
        if let image = await Thumbnails.large(for: file, box: box) { return Picture(image: image, reached: true) }
        let reached = await Task.detached(priority: .userInitiated) { FileManager.default.fileExists(atPath: file.path) }.value
        return Picture(image: await standIn(), reached: reached)
    }

    /// The line under the picture: the existing offline wording when the file can't be read, nil otherwise.
    static func note(for source: Source, reached: Bool) -> String? {
        if source == .missing { return missingLine }
        if source == .offline || !reached { return PreviewCache.offlineLine }
        return nil
    }
}

extension LoupeZoom {
    /// Which picture a zoom can reach for this source: the cached preview only, offline, missing or unreadable.
    static func tier(source: OriginalLoupeModel.Source, reached: Bool) -> Tier {
        source == .offline || source == .missing || !reached ? .preview : .full
    }
}

/// MULTI-FLAG: the editor's ask before P, U or X marks several checked photos, and the photoshoots where the user ticked
/// Don't ask again. Kept in preferences.json's `ui` map as `multiFlagNoAsk`: a JSON list of photoshoot record ids, as
/// text (the shape of PhotoshootPins), so it lasts across launches and updates.
enum MultiFlag {
    static let key = "multiFlagNoAsk"
    // PLACEHOLDER WORDING: The user to change.
    static let dontAsk = "Don't ask again for this photoshoot"
    static let cancel = "Cancel"

    static func title(count: Int) -> String { "Apply to \(count) Checked Photos?" }

    /// BATCH5: the asked mark's own words, its button and `message`'s label: the action's (CheckedAction.label) for P, U
    /// and X, the rating's (PhotoChange.label) for the stars.
    static func label(_ command: OriginalLoupeModel.Command, side: PhotoshootSide) -> String {
        switch command {
        case let .apply(action): action.label(side)
        case let .rate(stars): PhotoChange.rating(stars).label
        case .content, .preset, .print: ""
        }
    }

    /// `label`: the action's own words (CheckedAction.label), e.g. Reject.
    static func message(label: String, count: Int) -> String {
        "\(label) applies to all \(count) checked photos, not only the one on screen."
    }

    /// The ids with `id` added once.
    static func remembering(_ id: String, in ids: [String]) -> [String] { ids.contains(id) ? ids : ids + [id] }
}
