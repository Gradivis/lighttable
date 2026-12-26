//
//  BatchPaste.swift
//  LightTable
//
//  PRE1a: Paste Settings onto every selected photo. Each photo is opened as an edit session of its
//  own (EditSessions, so the one in the loupe is its kept session), given the copied groups by EditSession.paste, and
//  saved and let go by EditSessions.leave, the loupe's own save path (SidecarWriter: `.bak`, stamp check, `lt:` marker).
//  Undo: each photo's undo stack is its own session's and dies with it, so a batch keeps, per photo, a snapshot of the
//  same groups as they were and the sidecar's stamp after the paste; Undo Paste lays the snapshot back over each photo
//  whose sidecar is still exactly as the paste left it.
//

import Foundation
import LightTableKit
import Observation

@MainActor
@Observable
final class BatchPaste {
    static let shared = BatchPaste()

    /// MATCH1: `match` is Match to This Frame's run, a paste with its own words.
    enum Kind: Equatable { case paste, undo, match }

    struct Skip: Equatable {
        var file: URL
        var reason: String
    }

    /// One photo the paste changed: its groups as they were (a clipboard of the same groups) and its sidecar's stamp once saved.
    struct Pasted: Equatable {
        var file: URL
        var before: EditClipboard
        var stamp: Cleanup.Stamp?
        /// VC1c: the version pasted onto (nil: version 1, the sidecar) and its revision once saved, for the undo's check.
        var version: VersionTarget? = nil
        var revision: Int? = nil
    }

    struct Run: Equatable {
        var kind: Kind
        var total: Int
        var done = 0
        var changed: [URL] = []
        /// ALT-PASTE-TARGET: which version of each changed photo took it.
        var versions = VersionTally()
        var skipped: [Skip] = []
        var finished = false
        var stopped = false
        /// 207-A: the file name of the frame a match is matching to, nil for a paste.
        var frame: String?
    }

    private(set) var run: Run?
    /// The last batch paste, while it can still be undone.
    private(set) var undoable: [Pasted] = []
    @ObservationIgnored private var undoContext: LoupeEditor.Context?
    @ObservationIgnored private var undoSessions: EditSessions?
    @ObservationIgnored private var stopAsked = false

    var isRunning: Bool { run.map { !$0.finished } ?? false }
    var canUndo: Bool { !undoable.isEmpty && !isRunning }

    func stop() { stopAsked = true }

    /// The finished run's summary is dismissed; the batch stays undoable.
    func dismiss() { if !isRunning { run = nil } }

    /// The copied groups onto each of `files` in turn (only those), saving each. A file that can't be opened (offline,
    /// unreadable, the Lightroom question declined) is skipped and listed with why. The Lightroom question is asked once.
    /// MATCH1: `adjust` gives each photo its own copy of the clipboard (Match to This Frame's exposure); the undo keeps
    /// the same groups either way.
    func paste(_ clip: EditClipboard, to files: [URL], context: LoupeEditor.Context, sessions: EditSessions = .shared,
               kind: Kind = .paste, frame: String? = nil, adjust: ((URL, EditClipboard) async -> EditClipboard)? = nil,
               saved: (() async -> Void)? = nil) async {
        guard !isRunning, !files.isEmpty else { return }
        stopAsked = false
        run = Run(kind: kind, total: files.count, frame: frame)
        var record: [Pasted] = []
        let confirm = Self.askingOnce(context.confirmLightroom)
        let catalogue: ControlCatalogue
        do { catalogue = try await context.catalogue() } catch {
            finish(skipping: files, reason: Self.words(error))
            return
        }
        for file in files {
            if stopAsked { run?.stopped = true; break }
            // VC1c: each photo's current version takes the paste.
            let target = await context.version?(file)
            let id = LoupeEditor.versionID(target)
            do {
                guard let session = try await sessions.open(file, catalogue: catalogue, environment: context.environment(catalogue),
                                                            engine: context.engine, version: target, confirmLightroom: confirm)
                else { skip(file, EditWords.batchPasteDeclined); continue }
                var before = try await session.copySnapshot()
                before.groups = clip.groups
                before.unavailable = clip.unavailable
                before.classicDenoise = clip.classicDenoise
                let given = await adjust?(file, clip) ?? clip
                let changed = try await session.paste(given)
                let drop = session.lastPasteDrop
                PasteLog.record(changed ? .applied : drop.map(PasteLog.Outcome.dropped) ?? .unchanged, target: file.lastPathComponent, groups: clip.groups, batch: true)
                let free = await sessions.leave(file, version: id)
                if let drop { skip(file, drop) } else if !free { skip(file, EditWords.batchPasteNotSaved) } else if changed {
                    let version = id == nil ? nil : target
                    record.append(Pasted(file: file, before: before, stamp: Self.stamp(of: file), version: version,
                                         revision: await Self.revision(of: version)))
                    run?.changed.append(file)
                    run?.versions.add(await VersionTally.name(of: target))
                }
            } catch {
                await sessions.leave(file, version: id)
                skip(file, Self.words(error))
            }
            run?.done += 1
        }
        undoable = record
        undoContext = context
        undoSessions = sessions
        run?.finished = true
        await saved?()
    }

    /// Puts back the groups the last batch pasted, on each photo whose sidecar is as the paste left it (a photo edited
    /// since, or holding edits not yet saved, is skipped and listed). One go: the batch is then no longer undoable.
    func undo(saved: (() async -> Void)? = nil) async {
        guard canUndo, let context = undoContext, let sessions = undoSessions else { return }
        let record = undoable
        undoable = []
        stopAsked = false
        run = Run(kind: .undo, total: record.count)
        let catalogue: ControlCatalogue
        do { catalogue = try await context.catalogue() } catch {
            finish(skipping: record.map(\.file), reason: Self.words(error))
            return
        }
        for item in record {
            defer { run?.done += 1 }
            let id = item.version?.id
            let moved = item.version == nil ? Self.stamp(of: item.file) != item.stamp : await Self.revision(of: item.version) != item.revision
            if sessions.session(for: item.file, version: id)?.hasUnsavedEdits == true || moved {
                skip(item.file, EditWords.batchPasteChangedSince)
                continue
            }
            do {
                guard let session = try await sessions.open(item.file, catalogue: catalogue, environment: context.environment(catalogue),
                                                            engine: context.engine, version: item.version, confirmLightroom: { true })
                else { skip(item.file, EditWords.batchPasteDeclined); continue }
                let changed = try await session.paste(item.before)
                if !(await sessions.leave(item.file, version: id)) { skip(item.file, EditWords.batchPasteNotSaved) } else if changed {
                    run?.changed.append(item.file)
                    run?.versions.add(await VersionTally.name(of: item.version))
                }
            } catch {
                await sessions.leave(item.file, version: id)
                skip(item.file, Self.words(error))
            }
        }
        run?.finished = true
        await saved?()
    }

    private func skip(_ file: URL, _ reason: String) {
        if run?.kind != .undo, !reason.isEmpty { PasteLog.log.notice("batch paste onto \(file.lastPathComponent, privacy: .public): skipped, \(reason, privacy: .public)") }
        run?.skipped.append(Skip(file: file, reason: reason))
    }

    private func finish(skipping files: [URL], reason: String) {
        for file in files { skip(file, reason) }
        run?.done = run?.total ?? 0
        run?.finished = true
    }

    private static func stamp(of file: URL) -> Cleanup.Stamp? { LightCraft.sidecar(of: file).flatMap(Cleanup.stamp) }

    private static func revision(of version: VersionTarget?) async -> Int? {
        guard let version else { return nil }
        return try? await version.read().revision
    }

    /// The first photo that needs it asks; the answer stands for the rest of the batch.
    static func askingOnce(_ ask: @escaping () async -> Bool) -> () async -> Bool {
        var answer: Bool?
        return {
            if let answer { return answer }
            let given = await ask()
            answer = given
            return given
        }
    }

    static func words(_ error: Error) -> String {
        switch error {
        case RenderEngineError.originalUnreachable: EditWords.batchPasteOffline
        case let RenderEngineError.other(text): text
        default: String(describing: error)
        }
    }
}

/// ALT-PASTE-TARGET (2026-12-18): Paste Settings to Selection, Reset to Original and Apply Denoise Rule each land on
/// every photo's current version, which can be an alternate. Their reports say which version took the change, by count
/// ("Main 60, BW 5"), so a change on the wrong version is seen at once and can be undone.
struct VersionTally: Equatable {
    private(set) var counts: [String: Int] = [:]
    /// The names in the order first met (the grid's order).
    private(set) var names: [String] = []

    var isEmpty: Bool { names.isEmpty }

    mutating func add(_ name: String) {
        if counts[name] == nil { names.append(name) }
        counts[name, default: 0] += 1
    }

    var text: String { names.map { "\($0) \(counts[$0] ?? 0)" }.joined(separator: ", ") }

    /// `lead` and the tally, ending in a full stop: "Settings pasted onto 65 photos: Main 65."
    func sentence(_ lead: String) -> String { isEmpty ? lead + "." : "\(lead): \(text)." }

    /// The version's name as the photo has it (main's own name too); nil, where versions can't be kept, is main.
    static func name(of target: VersionTarget?) async -> String {
        guard let target else { return VersionFile.defaultMainName }
        let found = await Task.detached(priority: .userInitiated) { target.store.image(target.photo).name(of: target.id) }.value
        return found ?? VersionFile.defaultMainName
    }
}
