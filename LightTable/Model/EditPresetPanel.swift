//
//  EditPresetPanel.swift
//  LightTable
//
//  Presets slice: the testable part of the Presets group at the top of the editing panel (EditInspector): the listing,
//  read off the main thread each time the panel opens; the preset chosen and its Amount, kept while the panel stays open
//  (never on disk); the one note line; and the asks to the edit session, one at a time. While an ask is with the CLI only
//  the newest wanted Amount waits behind it, so a drag never queues a render per tick, and a gesture ends only once the
//  answer it waits for has landed, so a drag stays one undo step. Every write goes through the session.
//

import Foundation
import LightTableKit
import Observation
import os

@MainActor
@Observable
final class EditPresetPanel {
    static let amountRange = 0...200
    static let defaultAmount = 100
    /// FB1: Visual tiles are always this many across, each half the width left after the spacing, in any sidebar width.
    static let tileColumns = 2
    static let tileSpacing: Double = 8
    /// A family heading's chevron (10) and its spacing (4): where the family's name starts inside the heading.
    static let familyNameInset: Double = 14

    /// BATCH3B: a nested family sits one step in from its parent heading.
    static func familyIndent(nested: Bool) -> Double { nested ? 12 : 0 }

    /// BATCH3B: a family's presets sit under its name, further in than its heading. They had no
    /// indent at all, so they sat left of the family's name (and of a nested family's whole heading).
    static func presetIndent(nested: Bool) -> Double { familyIndent(nested: nested) + familyNameInset }
    static func tileWidth(in available: Double) -> Double { (available - tileSpacing * Double(tileColumns - 1)) / Double(tileColumns) }

    /// The Amount slider, drawn by ControlSliderRow like any develop control.
    static let amountControl = Control(id: "presets.amount", label: EditWords.presetAmount, section: "presets", min: Double(amountRange.lowerBound),
                                       max: Double(amountRange.upperBound), defaultValue: Double(defaultAmount), step: 1, decimals: 0, track: "plain")

    /// nil until the first read lands.
    private(set) var listing: EditPresetListing?
    private(set) var chosen: EditPreset?
    private(set) var amount = EditPresetPanel.defaultAmount
    /// The last apply's error words, shown once; cleared by a successful apply or a new choice.
    private(set) var failure: String?
    /// P0-FIX: the clicked preset whose apply has not landed or failed yet ("Applying…" on the Last Preset line).
    private(set) var applying: String?
    var isOpen = true
    /// Slice 2b: the hover preview over the loupe; it stands back while an ask to the session is out.
    let preview = EditPresetPreview()
    /// UI-4: the strip's small pictures of the photo with each preset on it.
    let thumbnails = EditPresetThumbnails()
    /// UI-4: the category tab shown above the strip (nil: the first, every preset). OPEN1: kept in `browse`.
    var category: String? { didSet { if category != oldValue { keepBrowse() } } }
    /// OPEN1 (6): per family tab, how far down the list was scrolled when it last came to rest; it starts there again.
    private(set) var scrollOffsets: [String: Double] = [:]
    /// The offset kept for the tab shown now.
    var scrollOffset: Double { scrollOffsets[PresetsBrowse.tabKey(category)] ?? 0 }
    /// OPEN1 (6): where the list's tab, folds and scroll are kept across photos and launches; nil keeps them in memory.
    @ObservationIgnored private let browse: UISettings?

    @ObservationIgnored private let list: @Sendable () -> EditPresetListing
    /// P0-FIX: given a closed session for the photo on screen, the session opened afresh for it (LoupeEditor sets it); nil
    /// when the photo can't be opened again. An apply is then made on that one, never dropped.
    @ObservationIgnored var reopen: ((EditSession) async -> EditSession?)?
    @ObservationIgnored private var wanted: Ask?
    @ObservationIgnored private var running: Ask?
    @ObservationIgnored private var worker: Task<Void, Never>?
    /// Bumped when the panel leaves a photo or closes: a late answer then says nothing here.
    @ObservationIgnored private var generation = 0

    private struct Ask {
        let session: EditSession
        let preset: EditPreset
        let amount: Int
        /// Apply: a new step, so the gesture before it ends first.
        var endBefore = false
        /// The gesture ends once this answer has landed (a drag let go, a typed number, Apply).
        var endAfter = false
        /// P0-FIX: a click's, told the preset's name only once its apply has landed (the Last Preset line).
        var landed: ((String) -> Void)?
        /// P0-FIX: already made again once on a reopened photo.
        var retried = false
    }

    /// LRPRESET-REMOVE: the file names of the built-in presets (never deleted) and where a delete sends a file.
    @ObservationIgnored private let builtIn: Set<String>
    @ObservationIgnored private let trash: @Sendable (URL) throws -> Void

    init(list: @escaping @Sendable () -> EditPresetListing = { EditPresetFolder.list() }, browse: UISettings? = nil,
         builtIn: Set<String> = RecordMirror.presetNames(in: EditPresetFolder.bundledPresets(in: .main)),
         trash: @escaping @Sendable (URL) throws -> Void = EditPresetRemove.moveToTrash) {
        self.list = list
        self.browse = browse
        self.builtIn = builtIn
        self.trash = trash
        // The offset first: each fold or tab set here writes all three back as they then are.
        if let kept = browse?.presetsBrowse {
            scrollOffsets = kept.offsets
            collapsedFamilies = Set(kept.collapsed)
            category = kept.category
        }
        preview.isBusy = { [weak self] in self?.isAsking ?? false }
        thumbnails.isBusy = { [weak self] in self?.isAsking ?? false }
    }

    /// UI-4: the tabs under the strip, in the list's order. The first (nil) shows every preset; the rest are the presets'
    /// own groups (the "group" in each preset file, else the folder's default group), so a folder needs no extra data.
    /// MCP-LRPRESET: a nested group ("Lightroom/B&W") is under its parent's tab, so one tab per top-level name.
    var categories: [String] {
        var seen = Set<String>()
        return groups.map(\.top).filter { seen.insert($0).inserted }
    }

    /// The presets the strip shows for the selected tab.
    var stripPresets: [EditPreset] { shownGroups.flatMap(\.presets) }

    /// PV1: the families the box shows, each under its own heading, in Visual and List alike: every family, or only the
    /// one the tab picks.
    var shownGroups: [EditPresetGroup] { Self.families(listing?.presets ?? [], filter: category) }

    /// PV1: the family headings folded shut. OPEN1: kept in `browse`.
    var collapsedFamilies: Set<String> = [] { didSet { if collapsedFamilies != oldValue { keepBrowse() } } }

    /// OPEN1 (6): the list came to rest at this offset, on the tab shown now.
    func scrolled(to offset: Double) {
        guard offset.isFinite, max(0, offset) != scrollOffset else { return }
        scrollOffsets[PresetsBrowse.tabKey(category)] = max(0, offset)
        keepBrowse()
    }

    private func keepBrowse() {
        browse?.presetsBrowse = PresetsBrowse(category: category, collapsed: collapsedFamilies.sorted(), offsets: scrollOffsets)
    }

    func toggleFamily(_ name: String) {
        if collapsedFamilies.contains(name) { collapsedFamilies.remove(name) } else { collapsedFamilies.insert(name) }
    }

    /// The presets grouped by family (`groups`), narrowed to `filter` when it names one; a filter no family has shows all.
    static func families(_ presets: [EditPreset], filter: String?) -> [EditPresetGroup] {
        let all = groups(presets)
        guard let filter, all.contains(where: { $0.top == filter }) else { return all }
        return all.filter { $0.top == filter }
    }

    /// An ask to the session is waiting or running.
    var isAsking: Bool { wanted != nil || running != nil }

    // MARK: Listing

    func refresh() async {
        let list = self.list
        let read = await Task.detached(priority: .userInitiated) { list() }.value
        // ST1d: a save, an import or a change in Finder reaches the iPhone's copy without waiting for the 10-minute pass.
        RecordMirror.current?.presetsChanged()
        if read != listing { thumbnails.reset() }
        listing = read
        if let category, !read.presets.contains(where: { EditPresetGroup.top(of: $0.group) == category }) { self.category = nil }
        if let chosen, !read.presets.contains(chosen) { self.chosen = read.presets.first { $0.id == chosen.id } }
    }

    /// RST1: the Presets box's header menu items, above the moves: Show Presets Folder (it was a button under the
    /// Profile row), which reads the listing again, then shows the folder (`reveal`: Finder's, from the view).
    /// LRPRESET-REMOVE: Delete Presets…, which lists again and opens the sheet of families to tick.
    func menu(reveal: @escaping ([URL]) -> Void) -> [DockMenuItem] {
        [DockMenuItem(title: EditWords.showPresetsFolder) { [self] in
            await refresh()
            reveal([EditPresetFolder.app.folder])
        },
         DockMenuItem(title: DeletePresetWords.menu) { [self] in
            await refresh()
            choosingDelete = true
        }]
    }

    var groups: [EditPresetGroup] { Self.groups(listing?.presets ?? []) }

    /// PN1: a Preset's name as the lists show it under its family heading, without the family in front ("Meadow - Cool"
    /// in Meadow shows "Cool"). Display only: the file, the stored name and the id keep the whole name.
    static func shownName(_ preset: EditPreset) -> String {
        let name = preset.name.trimmingCharacters(in: .whitespaces)
        guard !preset.group.isEmpty, let family = name.range(of: preset.group, options: [.anchored, .caseInsensitive]) else { return preset.name }
        let rest = name[family.upperBound...].drop(while: \.isWhitespace)
        guard let separator = rest.first, "-–—:|".contains(separator) else { return preset.name }
        let shown = rest.dropFirst().trimmingCharacters(in: .whitespaces)
        return shown.isEmpty ? preset.name : shown
    }

    /// A family; MCP-LRPRESET: "Parent/Child" is nested, shown as Child under a Parent heading (one level; the stored
    /// `group` stays the one string, so older builds and the iPhone show "Parent/Child" as a family of its own).
    struct EditPresetGroup: Equatable {
        var name: String
        var presets: [EditPreset]

        static let separator: Character = "/"
        static func top(of group: String) -> String {
            group.split(separator: separator, maxSplits: 1).first.map(String.init) ?? group
        }

        /// The tab and the outer heading: the whole name when it is not nested.
        var top: String { Self.top(of: name) }
        /// The parent heading it is under, nil when it is not nested.
        var parent: String? { name.contains(Self.separator) && top != name ? top : nil }
        /// The heading it shows under its parent (or its whole name).
        var leaf: String { parent.map { String(name.dropFirst($0.count + 1)) } ?? name }
    }

    /// MCP-LRPRESET: the presets under a parent heading, for its count.
    static func count(under parent: String, in groups: [EditPresetGroup]) -> Int {
        groups.filter { $0.parent == parent }.reduce(0) { $0 + $1.presets.count }
    }

    /// The list's sections: by group name, then preset name, whatever order they come in (Meadow, Fernhill, Examples...).
    static func groups(_ presets: [EditPreset]) -> [EditPresetGroup] {
        func before(_ a: String, _ b: String) -> Bool { a.localizedCaseInsensitiveCompare(b) == .orderedAscending }
        // A parent's nested families stay together: by top-level name first.
        let top = EditPresetGroup.top(of:)
        let sorted = presets.sorted {
            $0.group == $1.group ? before($0.name, $1.name) : top($0.group) == top($1.group) ? before($0.group, $1.group) : before(top($0.group), top($1.group))
        }
        var groups: [EditPresetGroup] = []
        for preset in sorted {
            if let last = groups.indices.last, groups[last].name == preset.group { groups[last].presets.append(preset) } else {
                groups.append(EditPresetGroup(name: preset.group, presets: [preset]))
            }
        }
        return groups
    }

    // MARK: Save Current Edit as Preset (PRE1a, SP-SAVE)

    /// The + button or Edit › Save Current Edit as Preset… asked; the editing panel shows the sheet.
    var saveAsked = false

    /// The families the sheet offers: those listed, else the folder's default one.
    var saveFamilies: [String] { groups.isEmpty ? [EditPresetLibrary.defaultGroup] : groups.map(\.name) }

    /// SP-SAVE: the file a new Preset of this name would clash with: a file of its name in `folder`, or a listed Preset
    /// of the same name in any case (one file may hold several). nil: the name is free (or empty, which Save refuses).
    func clash(_ name: String, folder: URL = EditPresetFolder.app.folder) -> URL? {
        let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wanted.isEmpty, let file = EditPresetWriter.file(named: wanted, in: folder) else { return nil }
        if let listed = listing?.presets.first(where: { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(wanted) == .orderedSame }) {
            return listed.file
        }
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }

    /// Writes the photo's settings, the ticked groups only, as a new Preset file in `folder` and lists the folder again,
    /// so it shows at once. Never writes over a Preset: a name another one has throws `EditPresetWriter.Failure.exists`
    /// with nothing written. Needs the photo's developed document (the linked-in engine).
    @discardableResult
    func save(from session: EditSession, name: String, family: String, ticked: Set<String>,
              folder: URL = EditPresetFolder.app.folder) async throws -> URL {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        await refresh()
        if let other = clash(name, folder: folder) { throw EditPresetWriter.Failure.exists(other) }
        let snapshot = try await session.copySnapshot()
        guard let document = snapshot.document else { throw RenderEngineError.other(SavePresetWords.needsEngine) }
        let groups = EditCopyGroups.groups(for: session.catalogue)
        let keys = EditCopyGroups.documentKeys(of: ticked.subtracting(snapshot.unavailable), groups: groups)
        guard let settings = EditCopyGroups.presetSettings(document, keys: keys) else {
            throw RenderEngineError.badSettings(document)
        }
        // G1c: Film Grain beside the engine's settings (`ltGrain`), with no seed: each photo keeps its own.
        let grain = ticked.contains(EditCopyGroups.grainGroup) && !snapshot.grainLocked ? snapshot.grain?.object(seed: false) : nil
        let written = try EditPresetWriter.write(name: name, group: family, settings: settings, ltGrain: grain, to: folder)
        await refresh()
        return written
    }

    // MARK: Rename (FB2)

    enum RenameTarget: Equatable {
        case preset(EditPreset)
        case family(String)

        var currentName: String {
            switch self {
            case let .preset(preset): preset.name
            case let .family(name): name
            }
        }
    }

    /// Asked from a preset's or a family heading's context menu; the Presets box shows the name field.
    var renaming: RenameTarget?

    /// Renames in the files (only the name or group: ids, file names and the rest stay), off the main thread, from a
    /// fresh listing, then lists again. The open tab and folded headings follow a renamed family. False: nothing was
    /// renamed, and the note line says why.
    @discardableResult
    func rename(_ target: RenameTarget, to name: String) async -> Bool {
        await refresh()
        guard let listing else { return false }
        do {
            switch target {
            case let .preset(preset):
                guard let current = listing.presets.first(where: { $0.id == preset.id }) else {
                    throw EditPresetRename.Failure.changedSince(preset.name)
                }
                try await Task.detached { try EditPresetRename.renamePreset(current, to: name, listing: listing) }.value
            case let .family(old):
                try await Task.detached { try EditPresetRename.renameFamily(old, to: name, listing: listing) }.value
                let new = name.trimmingCharacters(in: .whitespacesAndNewlines)
                if category == old { category = new }
                if collapsedFamilies.remove(old) != nil { collapsedFamilies.insert(new) }
            }
            failure = nil
        } catch {
            failure = RenamePresetWords.failure(error)
            await refresh()
            return false
        }
        await refresh()
        return true
    }

    // MARK: Delete (LRPRESET-REMOVE)

    /// The question the Presets box shows (one confirmed step); nil when none is asked.
    var deleting: EditPresetRemove.Plan?
    /// The panel menu's Delete Presets… sheet is open.
    var choosingDelete = false

    func isBuiltIn(_ preset: EditPreset) -> Bool { builtIn.contains(preset.file.lastPathComponent) }

    /// A family (or parent heading) has at least one preset that is not built in.
    func canDelete(family: String) -> Bool {
        listing?.presets.contains { EditPresetRemove.matches($0.group, family: family) && !isBuiltIn($0) } ?? false
    }

    /// What deleting `targets` would take, from the listing shown; nil when nothing would go (built-in ones only).
    func deletion(_ targets: [EditPresetRemove.Target]) -> EditPresetRemove.Plan? {
        listing.flatMap { EditPresetRemove.plan(targets, listing: $0, builtIn: builtIn) }
    }

    /// Asks the question for `targets` (the context menus and the sheet).
    func askDelete(_ targets: [EditPresetRemove.Target]) {
        deleting = deletion(targets)
    }

    /// Moves the plan's presets to the Trash (off the main thread), then lists again, which also tells the iCloud copy.
    /// Photos keep the edits a deleted preset made: those are in their own edits, never read back from the preset.
    /// False: nothing was deleted when the check failed, and the note line says why.
    @discardableResult
    func delete(_ plan: EditPresetRemove.Plan) async -> Bool {
        let trash = self.trash
        do {
            try await Task.detached { try EditPresetRemove.remove(plan, trash: trash) }.value
            failure = nil
        } catch {
            failure = DeletePresetWords.failure(error)
            await refresh()
            return false
        }
        await refresh()
        let left = Set(groups.map(\.name)).union(groups.compactMap(\.parent))
        collapsedFamilies = collapsedFamilies.filter { left.contains($0) }
        return true
    }

    // MARK: The note line

    struct Note: Equatable {
        var text: String
        /// The first problem in full, as a tooltip.
        var help: String?
        var warning: Bool
    }

    var note: Note? { Self.note(listing: listing, failure: failure) }

    static func note(listing: EditPresetListing?, failure: String?) -> Note? {
        if let failure { return Note(text: failure, help: failure, warning: true) }
        guard let listing else { return nil }
        if let first = listing.problems.first {
            let files = Set(listing.problems.map(\.file)).count
            return Note(text: EditWords.presetProblems(files), help: EditWords.presetProblemHelp(first.file, first.reason), warning: true)
        }
        if listing.presets.isEmpty { return Note(text: EditWords.noPresets, help: nil, warning: false) }
        return nil
    }

    // MARK: Amount

    static func clamp(_ value: Double) -> Int {
        guard value.isFinite else { return defaultAmount }
        // Held to the range as a Double first: Int(1e30) would trap.
        return Int(min(max(value.rounded(), Double(amountRange.lowerBound)), Double(amountRange.upperBound)))
    }

    /// A click, Apply and the Amount act only with a session free to change.
    func canAdjust(_ session: EditSession?) -> Bool { session.map { !$0.stepHeld } ?? false }

    // MARK: The applied mark

    /// The preset row's quiet mark: this preset at this Amount made the photo's edits as they are now.
    struct AppliedMark: Equatable {
        var presetID: String
        var amount: Int

        /// Shown beside the mark only when it is not the full preset.
        var amountText: String? { amount == EditPresetPanel.defaultAmount ? nil : "\(amount)%" }
    }

    /// Session only (no file records which preset was applied): the last apply that landed, and the session and revision
    /// it left. Any later edit, undo or redo moves the revision on, and another photo is another session, so the mark goes.
    struct Applied: Equatable {
        var mark: AppliedMark
        var session: ObjectIdentifier
        var revision: Int
    }

    private(set) var applied: Applied?

    static func appliedMark(_ applied: Applied?, session: ObjectIdentifier?, revision: Int?) -> AppliedMark? {
        guard let applied, applied.session == session, applied.revision == revision else { return nil }
        return applied.mark
    }

    func appliedMark(in session: EditSession?) -> AppliedMark? {
        Self.appliedMark(applied, session: session.map(ObjectIdentifier.init), revision: session?.revision)
    }

    /// Whether a row gets the whole-row highlight: it is the applied preset. Nothing applied, or an applied preset that
    /// is no longer in the list, highlights no row.
    static func isHighlighted(presetID: String, mark: AppliedMark?, listedIDs: [String]) -> Bool {
        guard let mark, mark.presetID == presetID else { return false }
        return listedIDs.contains(presetID)
    }

    func isHighlighted(presetID: String, in session: EditSession?) -> Bool {
        Self.isHighlighted(presetID: presetID, mark: appliedMark(in: session),
                           listedIDs: groups.flatMap { $0.presets.map(\.id) })
    }

    // MARK: Asking the session

    /// Choosing applies nothing yet: Apply or moving the Amount does.
    func choose(_ preset: EditPreset) {
        chosen = preset
        failure = nil
    }

    /// A row of the list was clicked: exactly Apply on that preset (one new undo step). The preset stays chosen, so the
    /// Amount goes on re-scaling it (one step for the drag, from the edits before it) until another row is clicked.
    /// P0-FIX: `landed` is told the preset's name once the apply has landed, never before and never for one that did not.
    func click(_ preset: EditPreset, session: EditSession?, landed: ((String) -> Void)? = nil) {
        preview.reset()
        choose(preset)
        apply(session: session, landed: landed)
    }

    /// The Amount slider moved (`dragging`) or a number was typed or reset: applies live while a preset is chosen.
    func setAmount(_ value: Double, dragging: Bool, session: EditSession?) {
        amount = Self.clamp(value)
        guard let session, let chosen, canAdjust(session) else { return }
        want(Ask(session: session, preset: chosen, amount: amount, endAfter: !dragging))
    }

    /// The Amount slider was let go: the drag's step ends once its last answer is in.
    func endDrag(session: EditSession?) {
        if wanted != nil { wanted?.endAfter = true } else if running != nil { running?.endAfter = true } else { session?.endGesture() }
    }

    /// Apply: the chosen preset at the current Amount as its own new step.
    func apply(session: EditSession?, landed: ((String) -> Void)? = nil) {
        guard let session, let chosen, canAdjust(session) else {
            if landed != nil, let name = chosen?.name { notApplied(name, session == nil ? PresetDropWords.noPhoto : PresetDropWords.held) }
            return
        }
        if session.isClosed, let reopen {
            let name = chosen.name
            if landed != nil { applying = name }
            EditFlowLog.log.notice("preset \(name, privacy: .public): the panel held a closed photo, opening it again")
            let mine = generation
            Task {
                guard mine == generation else { return }
                if let fresh = await reopen(session), mine == generation, chosen == self.chosen {
                    apply(session: fresh, landed: landed)
                } else {
                    if applying == chosen.name { applying = nil }
                    // Said only while the panel is still on that photo: never on the next one after a step.
                    if landed != nil, mine == generation { notApplied(chosen.name, PresetDropWords.closed) }
                }
            }
            return
        }
        // The preset is already on the photo from moving its Amount: Apply keeps it as it is (no second application, which
        // would double a relative preset) and the next move starts from here.
        if session.isTrying(chosen), running == nil, wanted == nil {
            session.endGesture()
            session.startPresetOver()
            landed?(chosen.name)
            return
        }
        if landed != nil { applying = chosen.name }
        want(Ask(session: session, preset: chosen, amount: amount, endBefore: true, endAfter: true, landed: landed))
    }

    /// The panel leaves this photo (`closing`: the panel itself closes, and forgets the choice too).
    func leave(_ session: EditSession?, closing: Bool) {
        generation &+= 1
        preview.reset()
        thumbnails.reset()
        wanted = nil
        failure = nil
        applied = nil
        applying = nil
        if running == nil { session?.endGesture(); session?.startPresetOver() }
        if closing { (chosen, amount) = (nil, Self.defaultAmount) }
    }

    /// Waits for every ask already made (tests).
    func settle() async { await worker?.value }

    private func want(_ ask: Ask) {
        var ask = ask
        if let replaced = wanted {
            ask.endBefore = ask.endBefore || replaced.endBefore
            // An Amount moved before a click's apply ran carries it on (same preset); another preset's click replaces it.
            if let carried = replaced.landed {
                if ask.landed == nil, replaced.preset.id == ask.preset.id {
                    ask.landed = carried
                } else {
                    let name = replaced.preset.name
                    EditFlowLog.log.notice("preset \(name, privacy: .public) not applied: \(PresetDropWords.replaced, privacy: .public)")
                }
            }
        }
        wanted = ask
        if worker == nil { worker = Task { await drain() } }
    }

    private func drain() async {
        while let ask = wanted {
            wanted = nil
            running = ask
            let mine = generation
            if ask.endBefore { ask.session.endGesture(); ask.session.startPresetOver() }
            do {
                let landed = try await ask.session.applyPreset(ask.preset, amount: ask.amount)
                if mine == generation { failure = nil }
                if landed, mine == generation {
                    applied = Applied(mark: AppliedMark(presetID: ask.preset.id, amount: ask.amount),
                                      session: ObjectIdentifier(ask.session), revision: ask.session.revision)
                }
                if landed { ask.landed?(ask.preset.name) }
                // P0-FIX: the session was closed under the panel while the engine worked: the click is made again on the
                // photo opened afresh (once), never dropped; any other reason it did not land is said on the note line.
                // Clicks only (endBefore): an Amount change scales from the old session's start, which the saved edits
                // already include, so made again it would put the preset on twice.
                if !landed, ask.endBefore, !ask.retried, ask.session.isClosed, mine == generation, let reopen,
                   let fresh = await reopen(ask.session), mine == generation, wanted == nil {
                    let name = ask.preset.name
                    EditFlowLog.log.notice("preset \(name, privacy: .public): the photo was closed under it, applying again")
                    wanted = Ask(session: fresh, preset: ask.preset, amount: ask.amount, endBefore: true, endAfter: true, landed: ask.landed, retried: true)
                    running = nil
                    continue
                } else if !landed, ask.landed != nil, mine == generation, let drop = ask.session.lastPresetDrop {
                    failure = PresetDropWords.note(ask.preset.name, drop)
                }
            } catch {
                if mine == generation { failure = Self.words(error) }
                let (name, words) = (ask.preset.name, Self.words(error))
                EditFlowLog.log.error("preset \(name, privacy: .public) not applied, the engine failed: \(words, privacy: .public)")
            }
            if ask.landed != nil, wanted?.landed == nil { applying = nil }
            let end = running?.endAfter == true || mine != generation
            running = nil
            if end { ask.session.endGesture() }
        }
        worker = nil
    }

    /// P0-FIX: a click that could not even be asked: said on the note line and logged, never silent.
    private func notApplied(_ name: String, _ reason: String) {
        failure = PresetDropWords.note(name, reason)
        EditFlowLog.log.notice("preset \(name, privacy: .public) not applied: \(reason, privacy: .public)")
    }

    static func words(_ error: Error) -> String {
        switch error {
        case let RenderEngineError.other(text), let RenderEngineError.badSettings(text): text
        case RenderEngineError.originalUnreachable: PreviewCache.offlineLine
        default: error.localizedDescription
        }
    }
}

/// ED1: the Preset last applied to a photo, as LightTable records it in picks.json (`photos.originals.<key>.preset`),
/// never in the sidecar's `lc:settings`. Kept by name as well as id, so it still reads after the Preset is renamed or
/// removed from the folder.
struct LastPreset: Equatable, Sendable {
    var id: String
    var name: String
}

/// ED1: which Preset the edits carry after an undo or redo. Each apply that landed is kept with the edits before and
/// after it; edits equal to one's "after" carry that Preset, edits equal to its "before" carry whatever was recorded
/// before it. Any other edits say nothing, so a later exposure change keeps the record. A step tried again from the
/// same edits (an Amount drag, another Preset tried) replaces the last one and keeps what was recorded before it.
struct PresetSteps<State: Equatable> {
    private struct Step {
        var before: State
        var after: State
        var preset: LastPreset
        var previous: LastPreset?
    }

    private var steps: [Step] = []

    mutating func applied(_ preset: LastPreset, before: State, after: State, previous: LastPreset?) {
        if let last = steps.last, last.before == before {
            steps[steps.count - 1].after = after
            steps[steps.count - 1].preset = preset
            return
        }
        steps.append(Step(before: before, after: after, preset: preset, previous: previous))
    }

    /// `.some(record)` when `current` is the edits just after or just before a kept apply, newest first; nil otherwise.
    func record(at current: State) -> LastPreset?? {
        for step in steps.reversed() {
            if step.after == current { return .some(step.preset) }
            if step.before == current { return .some(step.previous) }
        }
        return nil
    }
}

/// SP-SAVE: Save Current Edit as Preset's words (the menu item, the + button, the sheet). PLACEHOLDER wording.
enum SavePresetWords {
    static let menu = "Save Current Edit as Preset…"
    static let help = "Save this photo's edit as a new Preset"
    static let title = "New Preset"
    static let name = "Name"
    static func namePlaceholder(_ photo: URL) -> String { "\(photo.deletingPathExtension().lastPathComponent) Preset" }
    static let family = "Family"
    static let note = "Only the ticked groups go into the Preset; applying it leaves the rest of a photo's edits as they are."
    static let save = "Save"
    static let needsEngine = "Saving a Preset needs the linked-in engine"
    static let nameNeeded = "Give the Preset a name."
    static func nameTaken(_ name: String) -> String { "A Preset named \"\(name.trimmingCharacters(in: .whitespacesAndNewlines))\" is already in your Presets. Choose another name." }

    /// The line the sheet shows for a refused save.
    static func failure(_ failure: EditPresetWriter.Failure, name: String) -> String {
        switch failure {
        case .exists: nameTaken(name)
        case .badName: nameNeeded
        case let .cannotWrite(why): why
        }
    }
}

/// FB2: Rename Preset and Rename Family's words. PLACEHOLDER wording.
enum RenamePresetWords {
    static let renamePreset = "Rename Preset…"
    static let renameFamily = "Rename Family…"
    static let presetTitle = "Rename Preset"
    static let familyTitle = "Rename Family"
    static let rename = "Rename"
    static let cancel = "Cancel"
    static let note = "Only the name changes: photos that used it keep it."

    static func failure(_ error: Error) -> String {
        switch error as? EditPresetRename.Failure {
        case .badName: "Give it a name."
        case let .nameTaken(name): "\"\(name)\" is already taken. Choose another name."
        case let .changedSince(what): "\(what) changed since it was listed. Nothing was renamed; try again."
        case let .notDownloaded(file): "\(file) is still downloading from iCloud. Try again in a moment."
        case let .cannotWrite(why): "Could not rename: \(why)"
        case nil: error.localizedDescription
        }
    }
}

/// LRPRESET-REMOVE: Delete Preset, Delete Family and the panel menu's Delete Presets… words. PLACEHOLDER wording.
enum DeletePresetWords {
    static let deletePreset = "Delete Preset…"
    static let deleteFamily = "Delete Family…"
    static func deleteParent(_ name: String) -> String { "Delete Everything in \u{201C}\(name)\u{201D}…" }
    static let builtIn = "Built-in Presets Can't Be Deleted"
    static let menu = "Delete Presets…"
    static let sheetTitle = "Delete Presets"
    static let sheetNote = "Tick the families to delete. Built-in Presets can't be deleted and stay."
    static let next = "Delete…"
    static let confirm = "Move to Trash"
    static let cancel = "Cancel"

    static func count(_ n: Int) -> String { n == 1 ? "1 Preset" : "\(n) Presets" }

    static func title(_ plan: EditPresetRemove.Plan) -> String { "Delete \(count(plan.presets.count))?" }

    /// A family as the panel shows it: a nested one under its parent.
    static func family(_ name: String) -> String {
        let group = EditPresetPanel.EditPresetGroup(name: name, presets: [])
        return group.parent.map { "\u{201C}\(group.leaf)\u{201D} in \($0)" } ?? "\u{201C}\(name)\u{201D}"
    }

    static func message(_ plan: EditPresetRemove.Plan) -> String {
        let one = plan.presets.count == 1
        let what: String
        switch plan.targets.count == 1 ? plan.targets[0] : nil {
        case .preset? where one: what = "\u{201C}\(plan.presets[0].name)\u{201D}"
        case let .family(name)?: what = "\(family(name)), \(count(plan.presets.count)),"
        default: what = "The \(count(plan.presets.count)) chosen"
        }
        var text = "\(what) \(one ? "goes" : "go") to the Trash, where you can put \(one ? "it" : "them") back. "
            + "Photos with \(one ? "it" : "them") on keep their edits."
        if plan.keptBuiltIn > 0 {
            let n = plan.keptBuiltIn
            text += " \(n) built-in \(n == 1 ? "Preset stays" : "Presets stay"): built-in Presets can't be deleted."
        }
        return text
    }

    static func failure(_ error: Error) -> String {
        switch error as? EditPresetRemove.Failure {
        case let .changedSince(what): "\(what) changed since it was listed. Nothing was deleted; try again."
        case let .notDownloaded(file): "\(file) is still downloading from iCloud. Nothing was deleted; try again in a moment."
        case let .cannotWrite(why): "Could not delete: \(why)"
        case nil: error.localizedDescription
        }
    }
}
