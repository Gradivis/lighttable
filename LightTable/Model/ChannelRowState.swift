//
//  ChannelRowState.swift
//  LightTable
//
//  Slice C1c: what one channel record shows in the Finals panel, and which typed value (if any) a field commits.
//  Pure; the rules stay in WebshopRules.
//

import Foundation

struct ChannelRowState: Equatable {
    let channelID: String
    let name: String
    let releasedFree: Bool
    let status: ChannelStatus?
    let statusLabel: String
    let url: String
    let editionAllocation: Int?
    /// EDN1c: the register's public prints on this channel; picks.json's `sold` only while the image is not known.
    let sold: Int?
    let date: String
    let note: String

    static let releasedFreeTag = "Released free"

    /// Nil for an entry that cannot be edited (not readable, or without a channel id).
    static func make(record: ChannelRecord, list: [SalesChannel], edition: ChannelEdition? = nil) -> ChannelRowState? {
        guard record.readable, let id = record.channel else { return nil }
        let known = list.first { $0.id == id }
        return ChannelRowState(channelID: id, name: known?.name ?? id, releasedFree: SalesChannel.releasesFree(id, in: list),
                               status: record.status, statusLabel: record.status?.label ?? "No status",
                               url: record.url ?? "", editionAllocation: record.editionAllocation,
                               sold: edition.map { $0.held(on: id) } ?? record.sold,
                               date: record.date ?? "", note: record.note ?? "")
    }

    /// Channels from the list the photo has no record on yet.
    static func addable(records: [ChannelRecord], list: [SalesChannel]) -> [SalesChannel] {
        let used = Set(records.compactMap(\.channel))
        return list.filter { !used.contains($0.id) }
    }
}

/// Slice S3: the X on a channel record only asks, in the panel's note slot, about the record exactly as it was shown.
/// Only the confirming Remove sends `change`, which is refused if the record at `index` is no longer that record.
struct ChannelRemovalConfirm: Equatable {
    let index: Int
    let shown: ChannelRecord
    let name: String
    /// Tells this question from a later one about the same record, so one Remove answers it once.
    let token = UUID()

    var change: ChannelChange { .remove(index: index, shown: shown) }

    var question: String {
        let counts = [shown.editionAllocation.map { "\($0) allocated" }, shown.sold.map { "\($0) sold" }].compactMap { $0 }
        let what = counts.isEmpty ? "" : " (\(counts.joined(separator: ", ")))"
        return "Remove the \(name) record\(what)? This can't be undone; Withdrawn keeps it."
    }
}

/// The one removal the panel can be asking about. Keep, Escape, another final or another X drops it with nothing sent.
struct ChannelRemovalAsk: Equatable {
    private(set) var pending: ChannelRemovalConfirm?

    var isAsking: Bool { pending != nil }

    mutating func ask(index: Int, shown: ChannelRecord, name: String) {
        pending = ChannelRemovalConfirm(index: index, shown: shown, name: name)
    }

    /// Asks about the record now at `index` in `records`, read once any typing has committed, so the question names what
    /// is saved. Asks nothing, and drops any earlier question, when that is no longer a readable record on `channel`.
    mutating func ask(index: Int, channel: String, in records: [ChannelRecord], name: String) {
        guard records.indices.contains(index), records[index].readable, records[index].channel == channel else {
            pending = nil
            return
        }
        ask(index: index, shown: records[index], name: name)
    }

    /// A draft typed in the record being asked about that commits after the question was asked: asks again about that
    /// record as it is now, so the question never names counts from before the draft, whichever runs first.
    mutating func refresh(after change: ChannelChange, in records: [ChannelRecord]) {
        guard case let .update(index, channel, _) = change, let asked = pending, asked.index == index,
              asked.shown.channel == channel else { return }
        ask(index: index, channel: channel, in: records, name: asked.name)
    }

    mutating func keep() { pending = nil }

    /// The change for a Remove pressed on `confirm`, given once: nil when that question was kept, replaced or already
    /// answered (a double click), so nothing is sent twice.
    mutating func remove(_ confirm: ChannelRemovalConfirm) -> ChannelChange? {
        guard pending?.token == confirm.token else { return nil }
        pending = nil
        return confirm.change
    }
}

enum ChannelFieldCommit {
    /// Edited means the focused draft differs from what is saved; a reseed to the saved value never counts.
    static func isEdited(draft: String, saved: String, focused: Bool) -> Bool { focused && draft != saved }

    /// The text to write, or nil for no write: only what the user typed, and only when it differs from what is saved.
    static func valueToCommit(draft: String, edited: Bool, saved: String?) -> String? {
        guard edited else { return nil }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        return text == (saved ?? "") ? nil : text
    }

    /// The number to write, or nil for no write. A draft that is not a whole number gives nil (the field reverts to
    /// what is saved); a negative number is passed on as typed so the rules refuse it with their reason.
    static func valueToCommit(draft: String, edited: Bool, saved: Int?) -> Int? {
        guard edited, let number = Int(draft.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        return number == saved ? nil : number
    }
}
