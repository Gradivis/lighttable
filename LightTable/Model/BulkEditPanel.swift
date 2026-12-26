//
//  BulkEditPanel.swift
//  LightTable
//
//  BE2 (slice 6): the photoshoot's Info panel as a bulk editor while 2 or more photos are
//  checked in Select Photos. Everything it writes goes through BE1's BulkEditSession (changed fields only,
//  compare-and-set), so stars and content flags take exactly the single photo's path (Library.mark, picks.json).
//  One save is one undo step; after a save, one line names the photos skipped. Suggestions are answered per field
//  across the selection, writing only photos with one pending in that field.
//

import Foundation

@MainActor
@Observable
final class BulkEditPanel {
    static let mixed = "Mixed"
    static let undoName = "Bulk Edit"

    private let open: () -> BulkEditSession
    private(set) var session: BulkEditSession
    /// The description as typed; it becomes an edit on Return, on leaving the field, or on Save.
    var captionDraft = ""
    var keywordDraft = ""
    /// One line after a save, an undo or a bulk answer: photos skipped and why, or what failed. Nil when all went.
    private(set) var note: String?
    /// Photos with a suggestion pending in each field, by key, as read when the panel (re)opened.
    private(set) var pending: [BulkSuggestionField: Set<String>] = [:]
    /// The save, undo or answer in progress, the last one queued (tests await it).
    private(set) var running: Task<Void, Never>?
    private var inFlight = 0
    /// The panel on screen (BulkEditView sets it): an Undo of an earlier panel's Save runs and reports there.
    static weak var shown: BulkEditPanel?

    init(open: @escaping () -> BulkEditSession) {
        self.open = open
        session = open()
        reopened()
    }

    var editor: BulkEditor { session.editor }
    var count: Int { session.files.count }
    /// Finals only: description, keywords and their suggestions.
    var editsCaptions: Bool { session.analysis != nil }
    var hasChanges: Bool { editor.hasChanges || captionEdit != nil }
    var busy: Bool { running != nil }

    // MARK: Shown

    /// What the description field's placeholder says: Mixed when the photos differ.
    var captionPlaceholder: String { editor.shownCaption == .mixed ? Self.mixed : "No description yet" }

    /// Nil while the photos' stars differ.
    var stars: Int? {
        if case let .agreed(stars) = editor.shownRating { return stars }
        return nil
    }

    /// Nil while some photos have the flag and some don't.
    func flag(_ flag: ContentFlag) -> Bool? {
        if case let .agreed(on) = editor.shownContent(flag) { return on }
        return nil
    }

    var keywords: [BulkKeyword] { editor.shownKeywords }

    func pendingCount(_ field: BulkSuggestionField) -> Int { pending[field]?.count ?? 0 }

    // MARK: Edits

    func commitCaption() {
        guard let text = captionEdit else { return }
        session.editor.setCaption(text)
    }

    /// The typed description when it differs from what is shown; a Mixed field left empty is no edit.
    private var captionEdit: String? {
        let text = captionDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        switch editor.shownCaption {
        case nil: return nil
        case .mixed: return text.isEmpty ? nil : text
        case let .agreed(value): return text == value ? nil : text
        }
    }

    func setStars(_ stars: Int) { session.editor.setRating(stars) }

    /// A Mixed or clear flag goes on for every photo; one on every photo comes off.
    func toggle(_ flag: ContentFlag) { session.editor.setContent(flag, self.flag(flag) != true) }

    func addKeywords() {
        let words = keywordDraft.split(separator: ",").map(String.init)
        keywordDraft = ""
        session.editor.addKeywords(words)
    }

    /// A partial keyword's +: onto every photo.
    func addKeyword(_ word: String) { session.editor.addKeywords([word]) }

    func removeKeyword(_ word: String) { session.editor.removeKeywords([word]) }

    /// Drops every edit not saved and reads the photos again.
    func revert() {
        guard running == nil else { return }
        note = nil
        reopen()
    }

    /// Reads the photos again after a change from elsewhere (a star key, another Mac), unless an edit is waiting.
    func refreshIfIdle() {
        guard running == nil, !hasChanges else { return }
        reopen()
    }

    // MARK: Save and undo

    func save(undo manager: UndoManager?) {
        commitCaption()
        guard editor.hasChanges else { return }
        let session = session
        enqueue {
            let report = await session.save()
            if let undo = report.undo, let manager {
                // Its own group, so one save is one step even where nothing groups by event.
                manager.beginUndoGrouping()
                self.register(undo, session: session, manager: manager)
                manager.endUndoGrouping()
            }
            self.finish(report, session: session)
        }
    }

    /// Runs after whatever is in flight on this panel, so a Save, an answer and an Undo never overlap; `busy` until the
    /// last one ends.
    private func enqueue(_ work: @escaping @MainActor () async -> Void) {
        let previous = running
        inFlight += 1
        running = Task {
            await previous?.value
            await work()
            inFlight -= 1
            if inFlight == 0 { running = nil }
        }
    }

    /// The undo manager's target: one that lives as long as the app. CRASH-UNDO: the manager does not retain its target,
    /// and the view makes a new panel whenever the checked photos change (`.id(files)`), so with the panel as target an
    /// Edit › Undo after that reached a freed object and crashed. The step keeps its panel alive instead, and runs on the
    /// panel on screen when that one shows any of its photos, so its note shows there and a Save there queues behind it.
    private final class Token {}
    private static let token = Token()

    /// The undo puts every photo back; registering its reverse at once makes that the redo.
    private func register(_ step: BulkUndo, session: BulkEditSession, manager: UndoManager) {
        manager.registerUndo(withTarget: Self.token) { [self, weak manager] _ in
            MainActor.assumeIsolated {
                guard let manager else { return }
                let panel = Self.shown.flatMap { $0.shows(session) ? $0 : nil } ?? self
                panel.register(BulkUndo(changes: step.changes.mapValues(\.reversed)), session: session, manager: manager)
                panel.enqueue { panel.finishUndo(await session.undo(step), session: session) }
            }
        }
        manager.setActionName(Self.undoName)
    }

    private func finish(_ report: BulkReport, session: BulkEditSession) {
        note = Self.note(report, unreadable: session.unreadable, files: session.files)
        reopen()
    }

    /// An Undo leaves edits not saved yet alone: with none the photos are read again, else only those it wrote, so a
    /// later Save is not refused as changed since the edit opened.
    private func finishUndo(_ report: BulkReport, session undone: BulkEditSession) {
        note = Self.note(report, unreadable: undone.unreadable, files: undone.files)
        guard hasChanges else { reopen(); return }
        let written = Set(report.written.compactMap { undone.files[$0] })
        session.refresh(Set(session.files.filter { written.contains($0.value) }.keys))
    }

    private func shows(_ other: BulkEditSession) -> Bool {
        !Set(session.files.values).isDisjoint(with: other.files.values)
    }

    /// One line: the photos left as they were and why, then any write that failed. Nil when every photo was written.
    static func note(_ report: BulkReport, unreadable: Set<String>, files: [String: URL]) -> String? {
        func names(_ keys: Set<String>) -> String {
            keys.map { files[$0]?.lastPathComponent ?? $0 }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                .joined(separator: ", ")
        }
        var parts: [String] = []
        if !report.changedUnderneath.isEmpty {
            parts.append("Skipped \(names(report.changedUnderneath)): changed since this edit opened")
        }
        if !unreadable.isEmpty { parts.append("Skipped \(names(unreadable)): analysis.json couldn't be read") }
        parts += report.failures.map { $0.hasSuffix(".") ? String($0.dropLast()) : $0 }
        return parts.isEmpty ? nil : parts.joined(separator: ". ") + "."
    }

    // MARK: Suggestions

    /// Accepts or dismisses the field's pending suggestion on every selected photo that has one, and on no other. Off
    /// while edits wait to be saved (reading the photos again afterwards would drop them).
    func answer(_ field: BulkSuggestionField, accept: Bool) {
        guard running == nil, !hasChanges, let analysis = session.analysis else { return }
        let session = session
        enqueue {
            var report = BulkReport()
            let waiting = analysis.pending(Array(session.files.values))[field] ?? []
            for key in session.files.keys.sorted() {
                guard let url = session.files[key], waiting.contains(url) else { continue }
                do {
                    try analysis.answer(url, field, accept: accept)
                    report.written.insert(key)
                } catch {
                    report.failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
                }
            }
            self.finish(report, session: session)
        }
    }

    // MARK: Open

    private func reopen() {
        session = open()
        reopened()
    }

    private func reopened() {
        if case let .agreed(text) = editor.shownCaption { captionDraft = text } else { captionDraft = "" }
        keywordDraft = ""
        pending = [:]
        guard let analysis = session.analysis else { return }
        let waiting = analysis.pending(Array(session.files.values))
        for field in BulkSuggestionField.allCases {
            let urls = waiting[field] ?? []
            pending[field] = Set(session.files.filter { urls.contains($0.value) }.keys)
        }
    }
}
