//
//  Webshop.swift
//  LightTable
//
//  Slice C1a: per-final webshop licensing and sales channels, kept in picks.json beside
//  the rating and content flags, under `photos.finals["<relative path>"]` as `webshop` and `channels`. Never in
//  gallery.json, which travels with a published gallery. Data and rules only: nothing here talks to a shop or any
//  other machine. The channel list (which channels exist, which release photos free) is in preferences.json.
//

import Foundation

/// A right a final may be offered with. Commercial includes editorial (a label only, no field of its own).
enum WebshopRight: String, CaseIterable, Sendable {
    case limited, print, digital, commercial

    var label: String {
        switch self {
        case .limited: "Limited edition"
        case .print: "Print"
        case .digital: "Digital"
        case .commercial: "Commercial (includes editorial)"
        }
    }
}

struct WebshopRights: Equatable, Sendable {
    var limited = false
    var print = false
    var digital = false
    var commercial = false

    subscript(right: WebshopRight) -> Bool {
        get {
            switch right {
            case .limited: limited
            case .print: print
            case .digital: digital
            case .commercial: commercial
            }
        }
        set {
            switch right {
            case .limited: limited = newValue
            case .print: print = newValue
            case .digital: digital = newValue
            case .commercial: commercial = newValue
            }
        }
    }
}

/// The limited edition: 10 archival prints, 7 public (shared by every channel), 1 kept, 2 for exhibition. Fixed; the
/// numbers are written into the block so the file says what they were. As read: nil when a number is missing or odd.
struct WebshopEdition: Equatable, Sendable {
    static let size = 10
    static let publicPrints = 7
    static let keeper = 1
    static let exhibition = 2
    static let standard = WebshopEdition(size: size, publicPrints: publicPrints, keeper: keeper, exhibition: exhibition)
    static var json: [String: Any] { ["size": size, "public": publicPrints, "keeper": keeper, "exhibition": exhibition] }

    var size: Int?
    var publicPrints: Int?
    var keeper: Int?
    var exhibition: Int?
}

/// A final's `webshop` block, as read. No block at all means not in the shop and nothing licensed.
struct Webshop: Equatable, Sendable {
    var include = false
    var title = ""
    var rights = WebshopRights()
    /// Nil when the block has no edition, or one of another kind.
    var edition: WebshopEdition?

    /// The change in memory, as the write makes it: Limited edition on turns the other three off.
    func applying(_ change: WebshopChange) -> Webshop {
        var out = self
        switch change {
        case let .include(on): out.include = on
        case let .title(title): out.title = title
        case let .right(right, on):
            out.rights[right] = on
            if right == .limited, on { out.rights = WebshopRights(limited: true) }
        }
        return out
    }
}

enum ChannelStatus: String, CaseIterable, Sendable {
    case planned, submitted, listed, soldOut = "sold_out", withdrawn

    var label: String {
        switch self {
        case .planned: "Planned"
        case .submitted: "Submitted"
        case .listed: "Listed"
        case .soldOut: "Sold out"
        case .withdrawn: "Withdrawn"
        }
    }
}

/// One entry of a final's `channels` list, as read. Every entry gives one record, so positions match the file; one
/// that is not an object is `readable: false` and is never written.
struct ChannelRecord: Equatable, Sendable {
    var channel: String?
    var status: ChannelStatus?
    var url: String?
    var editionAllocation: Int?
    var sold: Int?
    var note: String?
    /// yyyy-MM-dd.
    var date: String?
    var readable = true

    func applying(_ field: ChannelField) -> ChannelRecord {
        var out = self
        switch field {
        case let .status(status): out.status = status
        case let .url(url): out.url = url
        case let .editionAllocation(count): out.editionAllocation = count
        case let .sold(count): out.sold = count
        case let .note(note): out.note = note
        case let .date(date): out.date = date
        }
        return out
    }
}

/// One change to a final's webshop block.
enum WebshopChange: Equatable, Sendable {
    case include(Bool)
    case title(String)
    case right(WebshopRight, Bool)

    var label: String {
        switch self {
        case let .include(on): on ? "Include in Webshop" : "Leave out of Webshop"
        case .title: "Webshop Title"
        case let .right(right, on): (on ? "Offer " : "Stop Offering ") + right.label
        }
    }
}

enum ChannelField: Equatable, Sendable {
    case status(ChannelStatus)
    case url(String)
    case editionAllocation(Int)
    case sold(Int)
    case note(String)
    case date(String)

    var key: String {
        switch self {
        case .status: "status"
        case .url: "url"
        case .editionAllocation: "edition_allocation"
        case .sold: "sold"
        case .note: "note"
        case .date: "date"
        }
    }

    var value: Any {
        switch self {
        case let .status(status): status.rawValue
        case let .url(text), let .note(text), let .date(text): text
        case let .editionAllocation(count), let .sold(count): count
        }
    }
}

/// One change to a final's channel list: a record added at the end, one field of the record at `index` (which must still
/// be for `channel`, so an entry moved by another tool since is never changed in its place), or the record at `index`
/// removed, which must still be exactly the record `shown` (so a duplicate moved up, or a record whose counts changed
/// since, is never removed unseen).
enum ChannelChange: Equatable, Sendable {
    case add(channel: String, status: ChannelStatus = .planned)
    case update(index: Int, channel: String, ChannelField)
    case remove(index: Int, shown: ChannelRecord)

    var label: String {
        switch self {
        case .add: "Add Channel"
        case .update: "Channel Change"
        case .remove: "Channel Removal"
        }
    }
}

/// What the rules say about a change: allowed (perhaps with a note to show), or refused with the reason.
enum WebshopVerdict: Equatable, Sendable {
    case allowed(note: String?)
    case refused(String)

    var reason: String? {
        if case let .refused(reason) = self { return reason }
        return nil
    }

    var note: String? {
        if case let .allowed(note) = self { return note }
        return nil
    }
}

/// What `Library.setWebshop` and `setChannels` hand back: the queued write, and the rules' note to show with the change
/// (nil when there is none). `value` waits for the write, as the task's did.
struct WebshopOutcome {
    let task: Task<Void, Error>
    let note: String?

    var value: Void { get async throws { try await task.value } }
}

/// A change the rules refused; nothing was written.
struct WebshopRefused: LocalizedError {
    let reason: String
    var errorDescription: String? { reason }
}

/// A channel from the list kept in preferences.json (`channels`), empty until the user adds one.
struct SalesChannel: Equatable, Sendable {
    var id: String
    var name: String
    /// Photos on this channel are free to use (Pexels): never offered with a digital or commercial licence.
    var releasedFree = false
    var exclusive: Bool?
    var note: String?

    static let preferencesKey = "channels"

    /// An entry with a string `id` and `name`, else nil. Other fields of another kind read as absent.
    init?(json: Any) {
        guard let entry = json as? [String: Any], let id = entry["id"] as? String, !id.isEmpty, let name = entry["name"] as? String else { return nil }
        self.init(id: id, name: name, releasedFree: WebshopJSON.bool(entry["released_free"]) ?? false,
                  exclusive: WebshopJSON.bool(entry["exclusive"]), note: entry["note"] as? String)
    }

    init(id: String, name: String, releasedFree: Bool = false, exclusive: Bool? = nil, note: String? = nil) {
        (self.id, self.name, self.releasedFree, self.exclusive, self.note) = (id, name, releasedFree, exclusive, note)
    }

    var json: [String: Any] {
        var out: [String: Any] = ["id": id, "name": name, "released_free": releasedFree]
        out["exclusive"] = exclusive
        out["note"] = note
        return out
    }

    /// The list as stored: the readable entries; empty when the key is absent or not a list.
    static func list(from value: Any?) -> [SalesChannel] {
        (value as? [Any] ?? []).compactMap(SalesChannel.init(json:))
    }

    static func list(in store: PreferencesStore = .shared) -> [SalesChannel] { list(from: store.object(forKey: preferencesKey)) }

    /// Whether photos on `id` are free to use. Pexels is, even for a record made before the channel was in the list, so
    /// such a photo is never taken for one that can be licensed exclusively.
    static func releasesFree(_ id: String, in list: [SalesChannel]) -> Bool {
        list.first { $0.id == id }?.releasedFree ?? (id == "pexels")
    }

    /// "New Channel…": `list` with a channel called `name` added, and that channel; nil for an empty name or one there already.
    static func adding(_ name: String, releasedFree: Bool, to list: [SalesChannel]) -> (list: [SalesChannel], channel: SalesChannel)? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = Gallery.slugify(name)
        guard !id.isEmpty, !list.contains(where: { $0.id == id || $0.name.caseInsensitiveCompare(name) == .orderedSame }) else { return nil }
        let channel = SalesChannel(id: id, name: name, releasedFree: releasedFree)
        return (list + [channel], channel)
    }

    static func save(_ list: [SalesChannel], in store: PreferencesStore = .shared) {
        store.set(list.map(\.json), forKey: preferencesKey)
    }

    /// What to write over `old`: each entry keeps the keys this version does not know from the old entry of the same
    /// id; an old entry this version can't read is put back after them, never dropped.
    static func encoded(_ value: Any, over old: Any?) -> Any {
        guard let entries = value as? [[String: Any]] else { return value }
        let known: Set<String> = ["id", "name", "released_free", "exclusive", "note"]
        let oldEntries = (old as? [Any] ?? []).compactMap { $0 as? [String: Any] }
        let unread = (old as? [Any] ?? []).filter { SalesChannel(json: $0) == nil }
        return entries.map { entry -> [String: Any] in
            guard let match = oldEntries.first(where: { ($0["id"] as? String) == (entry["id"] as? String) }) else { return entry }
            return match.filter { !known.contains($0.key) }.merging(entry) { $1 }
        } + unread
    }
}

/// Lenient readers: a value of another kind reads as absent.
enum WebshopJSON {
    static func bool(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    /// Counts above this read as absent (the value on disk is left alone), so no sum of counts can overflow.
    static let countCeiling = 1_000_000

    /// A whole number of zero up to `countCeiling`, never a boolean.
    static func count(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let int = Int(exactly: number.doubleValue), int >= 0, int <= countCeiling else { return nil }
        return int
    }

    /// A sum that stops at Int.max instead of trapping.
    static func saturatingSum(_ a: Int, _ b: Int) -> Int {
        let (sum, overflow) = a.addingReportingOverflow(b)
        return overflow ? Int.max : sum
    }

    // DateFormatter is documented thread-safe on current OSes.
    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    static func isDate(_ text: String) -> Bool {
        dateFormatter.date(from: text).map(dateFormatter.string) == text
    }

    static func webshop(_ value: Any?) -> Webshop? {
        guard let block = value as? [String: Any] else { return nil }
        var webshop = Webshop(include: bool(block["include"]) ?? false, title: block["title"] as? String ?? "")
        let rights = block["rights"] as? [String: Any] ?? [:]
        for right in WebshopRight.allCases { webshop.rights[right] = bool(rights[right.rawValue]) ?? false }
        if let edition = block["edition"] as? [String: Any] {
            webshop.edition = WebshopEdition(size: count(edition["size"]), publicPrints: count(edition["public"]),
                                             keeper: count(edition["keeper"]), exhibition: count(edition["exhibition"]))
        }
        return webshop
    }

    static func channels(_ value: Any?) -> [ChannelRecord]? {
        guard let list = value as? [Any] else { return nil }
        return list.map { item in
            guard let entry = item as? [String: Any] else { return ChannelRecord(readable: false) }
            return ChannelRecord(channel: (entry["channel"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                                 status: (entry["status"] as? String).flatMap(ChannelStatus.init(rawValue:)),
                                 url: entry["url"] as? String, editionAllocation: count(entry["edition_allocation"]),
                                 sold: count(entry["sold"]), note: entry["note"] as? String,
                                 date: (entry["date"] as? String).flatMap { isDate($0) ? $0 : nil })
        }
    }
}

/// The rights and edition rules, as pure functions. A change that would break one is refused with a reason in plain
/// words; nothing is ever clamped. What is already on disk is only reported, by `warnings`.
enum WebshopRules {
    /// The "Licensed photos" filter: in the webshop.
    static func isLicensed(_ webshop: Webshop?) -> Bool { webshop?.include == true }

    /// The names of the released-free channels this photo has any record on.
    static func freeChannels(_ records: [ChannelRecord], list: [SalesChannel]) -> [String] {
        let names = records.compactMap(\.channel).filter { SalesChannel.releasesFree($0, in: list) }
            .map { id in list.first { $0.id == id }?.name ?? id }
        return names.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    private static func named(_ names: [String]) -> String {
        names.count < 2 ? names.joined() : names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
    }

    static let limitedNote = "A limited edition is print only, so Print, Digital and Commercial stay off while Limited edition is on."

    static func check(_ change: WebshopChange, webshop: Webshop?, channels: [ChannelRecord], list: [SalesChannel]) -> WebshopVerdict {
        guard case let .right(right, true) = change else { return .allowed(note: nil) }
        let free = freeChannels(channels, list: list)
        if right == .limited {
            return .allowed(note: free.isEmpty ? nil
                : "This photo is released free on \(named(free)), so the image itself is freely available. A limited edition print is still possible, though some platforms may decline it.")
        }
        if webshop?.rights.limited == true { return .refused(limitedNote) }
        if right == .digital || right == .commercial, !free.isEmpty {
            return .refused("This photo is released free on \(named(free)), where anyone may already use it at no cost, so it can't be offered with a \(right == .digital ? "Digital" : "Commercial") licence.")
        }
        return .allowed(note: nil)
    }

    /// `licensed`: the photo's licences; while an exclusive agency holds the photo (EX1) no record is added.
    /// EDN1c: with `edition`, a channel's sold count is the register's, not picks.json's `sold`.
    static func check(_ change: ChannelChange, webshop: Webshop?, channels: [ChannelRecord], list: [SalesChannel],
                      licensed: Exclusivity.Licensed = .init(), edition: ChannelEdition? = nil, now: Date = .now) -> WebshopVerdict {
        let limited = webshop?.rights.limited == true
        switch change {
        case let .add(channel, _):
            guard !channel.isEmpty else { return .refused("A channel needs a name.") }
            if channels.contains(where: { $0.channel == channel }) {
                return .refused("This photo already has a record on that channel, so a second one is not added.")
            }
            let photo = Exclusivity.Photo(channels: channels, licensed: licensed, list: list)
            if let reason = Exclusivity.blocker(for: .channel(channel), in: photo, now: now) { return .refused(reason) }
            let free = list.first(where: { $0.id == channel && $0.releasedFree })
            if let free, webshop?.rights.digital == true || webshop?.rights.commercial == true {
                return .refused("\(free.name) releases photos free, so this photo can't go on it while it is offered with a Digital or Commercial licence. Turn those off first.")
            }
            if let free, limited {
                return .allowed(note: "\(free.name) releases photos free, so the image itself is freely available. A limited edition print is still possible, though some platforms may decline it.")
            }
            return .allowed(note: nil)
        case let .remove(index, shown):
            guard let channel = shown.channel, isShown(index, channel, in: channels), channels[index] == shown else {
                return .refused(removalRefused)
            }
            return .allowed(note: nil)
        case let .update(index, channel, field):
            guard isShown(index, channel, in: channels) else {
                return .refused("That channel record has changed since it was shown, so nothing was saved.")
            }
            let record = channels[index]
            switch field {
            case let .editionAllocation(count):
                guard count >= 0 else { return .refused("An edition allocation can't be less than zero.") }
                guard count <= WebshopJSON.countCeiling else { return .refused("A count can't be more than 1,000,000.") }
                if let sold = edition.map({ $0.held(on: record.channel) }) ?? record.sold, count < sold {
                    return .refused("\(sold) already sold on this channel, so its allocation can't go below that.")
                }
                let total = channels.indices.filter { $0 != index }.compactMap { channels[$0].editionAllocation }
                    .reduce(count, WebshopJSON.saturatingSum)
                if total > WebshopEdition.publicPrints, count > (record.editionAllocation ?? 0) {
                    return .refused("The \(WebshopEdition.publicPrints) public prints are shared by every channel, and this would allocate \(total).")
                }
                return .allowed(note: limited ? nil : "Edition allocations only count for a limited edition, and this photo is not one.")
            case let .sold(count):
                guard count >= 0 else { return .refused("Sold can't be less than zero.") }
                guard count <= WebshopJSON.countCeiling else { return .refused("A count can't be more than 1,000,000.") }
                if limited, count > (record.editionAllocation ?? 0) {
                    return .refused("Sold can't be more than this channel's allocation (\(record.editionAllocation ?? 0)).")
                }
                return .allowed(note: nil)
            case let .date(text):
                return isDateOK(text) ? .allowed(note: nil) : .refused("A date is written as year, month and day, like 2026-11-25.")
            case .status, .url, .note:
                return .allowed(note: nil)
            }
        }
    }

    private static func isDateOK(_ text: String) -> Bool { WebshopJSON.isDate(text) }

    private static func name(_ channel: String?, _ list: [SalesChannel]) -> String {
        guard let channel else { return "A channel" }
        return list.first { $0.id == channel }?.name ?? channel
    }

    static let removalRefused = "That channel record has changed since it was shown, so nothing was removed."

    /// The index-plus-channel stale check: the entry at `index` is still a readable record for `channel`.
    private static func isShown(_ index: Int, _ channel: String, in channels: [ChannelRecord]) -> Bool {
        channels.indices.contains(index) && channels[index].readable && channels[index].channel == channel
    }

    /// What is wrong with what was read, in plain words; never changed by reading or by another write. EDN1c: with
    /// `edition`, sold counts are the register's, and picks.json counts not imported yet are named.
    static func warnings(webshop: Webshop?, channels: [ChannelRecord], list: [SalesChannel], edition: ChannelEdition? = nil) -> [String] {
        var out: [String] = []
        let rights = webshop?.rights ?? WebshopRights()
        if rights.limited, rights.print || rights.digital || rights.commercial {
            out.append("Limited edition is on with other rights also set. " + limitedNote)
        }
        let free = freeChannels(channels, list: list)
        if !free.isEmpty, rights.digital || rights.commercial {
            out.append("This photo is released free on \(named(free)) but is offered with a Digital or Commercial licence.")
        }
        let allocated = channels.compactMap(\.editionAllocation)
        let total = allocated.reduce(0, WebshopJSON.saturatingSum)
        if total > WebshopEdition.publicPrints {
            out.append("The channels allocate \(total) prints, more than the \(WebshopEdition.publicPrints) public ones.")
        }
        if !rights.limited, !allocated.isEmpty {
            out.append("Some channels have an edition allocation, but this photo is not a limited edition.")
        }
        for record in channels where rights.limited {
            if let edition {
                // A channel without an allocation may sell any of the 7.
                let sold = edition.held(on: record.channel)
                if let cap = record.editionAllocation, sold > cap {
                    out.append(EditionWords.overAllocation(name(record.channel, list), sold: sold, cap: cap))
                }
            } else if let sold = record.sold, sold > (record.editionAllocation ?? 0) {
                out.append("\(record.channel ?? "A channel") has sold \(sold), more than its allocation of \(record.editionAllocation ?? 0).")
            }
        }
        if rights.limited, let edition {
            for (channel, count) in edition.pending(channels).sorted(by: { $0.key < $1.key }) {
                out.append(EditionWords.importPending(name(channel, list), count: count))
            }
        }
        if let edition = webshop?.edition, edition != .standard {
            out.append("The edition numbers in the file differ from \(WebshopEdition.size) prints: \(WebshopEdition.publicPrints) public, \(WebshopEdition.keeper) kept, \(WebshopEdition.exhibition) for exhibition.")
        }
        return out
    }
}

extension PhotoshootPicks {
    /// Reads each final's `webshop` and `channels` (Finals side only); called from `readMarks`.
    mutating func readWebshop(_ finals: [String: Any]) {
        for (key, value) in finals {
            guard let entry = value as? [String: Any] else { continue }
            if let block = WebshopJSON.webshop(entry["webshop"]) { webshop[key] = block }
            if let records = WebshopJSON.channels(entry["channels"]) { channels[key] = records }
        }
    }

    /// The changes in memory, as the writes make them.
    mutating func change(_ key: String, _ change: WebshopChange) {
        webshop[key] = (webshop[key] ?? Webshop(edition: .standard)).applying(change)
    }

    mutating func change(_ key: String, _ change: ChannelChange) {
        var records = channels[key] ?? []
        switch change {
        case let .add(channel, status): records.append(ChannelRecord(channel: channel, status: status))
        case let .update(index, _, field): if records.indices.contains(index) { records[index] = records[index].applying(field) }
        case let .remove(index, _): if records.indices.contains(index) { records.remove(at: index) }
        }
        channels[key] = records
    }

    /// Writes one webshop change for the final at `key` (its path in the Finals folder) by coordinated replace, after
    /// checking the rules against what the file holds now. Only the field changed is written (and the fixed edition
    /// numbers when the block has none); every other key, at every level, is kept. A block, rights or entry of another
    /// kind, or a newer picks.json, refuses the whole write, as `mark` does.
    static func setWebshop(_ change: WebshopChange, for key: String, in folder: URL, photoshoot: String,
                           list: [SalesChannel]) throws -> PhotoshootPicks? {
        try editFinal(key, in: folder, photoshoot: photoshoot) { entry in
            guard var block = entry["webshop"].map({ $0 as? [String: Any] }) ?? [:],
                  var rights = block["rights"].map({ $0 as? [String: Any] }) ?? [:] else { throw JSONFile.Unreadable(name: fileName) }
            let verdict = WebshopRules.check(change, webshop: WebshopJSON.webshop(entry["webshop"]),
                                             channels: WebshopJSON.channels(entry["channels"]) ?? [], list: list)
            if let reason = verdict.reason { throw WebshopRefused(reason: reason) }
            if entry["webshop"] == nil {
                block = ["include": false, "title": ""]
                rights = Dictionary(uniqueKeysWithValues: WebshopRight.allCases.map { ($0.rawValue, false) })
                block["rights"] = rights
            }
            switch change {
            case let .include(on): block["include"] = on
            case let .title(title): block["title"] = title
            case let .right(right, on):
                rights[right.rawValue] = on
                if right == .limited, on { for other in WebshopRight.allCases where other != .limited { rights[other.rawValue] = false } }
                block["rights"] = rights
            }
            if block["edition"] == nil { block["edition"] = WebshopEdition.json }
            entry["webshop"] = block
        }
    }

    /// Writes one channel change for the final at `key`, as `setWebshop` does. An entry of another kind at `index`, or
    /// one now for another channel, refuses the write. A removal takes out only that entry; the others keep every key.
    static func setChannels(_ change: ChannelChange, for key: String, in folder: URL, photoshoot: String,
                            list: [SalesChannel], licensed: Exclusivity.Licensed = .init(), edition: ChannelEdition? = nil,
                            now: Date = .now) throws -> PhotoshootPicks? {
        try editFinal(key, in: folder, photoshoot: photoshoot) { entry in
            guard var records = entry["channels"].map({ $0 as? [Any] }) ?? [] else { throw JSONFile.Unreadable(name: fileName) }
            let verdict = WebshopRules.check(change, webshop: WebshopJSON.webshop(entry["webshop"]),
                                             channels: WebshopJSON.channels(records) ?? [], list: list, licensed: licensed,
                                             edition: edition, now: now)
            if let reason = verdict.reason { throw WebshopRefused(reason: reason) }
            switch change {
            case let .add(channel, status): records.append(["channel": channel, "status": status.rawValue])
            case let .update(index, _, field):
                guard var record = records[index] as? [String: Any] else { throw JSONFile.Unreadable(name: fileName) }
                record[field.key] = field.value
                records[index] = record
            case let .remove(index, _):
                // The rule above already compared the record read from the file with the one shown.
                guard records[index] is [String: Any] else { throw WebshopRefused(reason: WebshopRules.removalRefused) }
                records.remove(at: index)
            }
            entry["channels"] = records
        }
    }

    private static func editFinal(_ key: String, in folder: URL, photoshoot: String,
                                  _ edit: (inout [String: Any]) throws -> Void) throws -> PhotoshootPicks? {
        gate?(.write, folder)
        let side = PhotoshootSide.finals.rawValue
        try JSONFile.write(RecordStore.url(fileName, in: folder), version: version) { old in
            var out = old
            guard let photos = old[marksKey].map({ $0 as? [String: Any] }) ?? [:],
                  var entries = photos[side].map({ $0 as? [String: Any] }) ?? [:],
                  var entry = entries[key].map({ $0 as? [String: Any] }) ?? [:] else {
                throw JSONFile.Unreadable(name: fileName)
            }
            try edit(&entry)
            entries[key] = entry
            var updated = photos
            updated[side] = entries
            out[marksKey] = updated
            out["photoshoot"] = photoshoot
            return out
        }
        return readChecked(in: folder)
    }
}
