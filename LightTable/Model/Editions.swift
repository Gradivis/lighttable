//
//  Editions.swift
//  LightTable
//
//  EDN1a : the edition register. One limited
//  edition per image (the original's content hash, as licences are keyed), shared by every channel, size and VC1
//  version: 7 numbered public prints plus 3 artist's proofs (the keeper and the 2 exhibition prints, AP 1 to 3).
//  editions.json sits beside licences.json in the settings folder. Model only: no UI, no channel wiring (EDN1b/c).
//

import Foundation

/// One numbered print of an edition: sold, reserved or held, or returned (its number then free to sell again).
struct EditionPrint: Identifiable, Equatable, Sendable {
    static let publicKind = "public"
    static let apKind = "ap"

    static let sold = "sold"
    static let reserved = "reserved"
    static let held = "held"
    static let returned = "returned"
    static let cancelled = "cancelled"
    /// A returned or cancelled print keeps its number on its record, and that number goes back on sale.
    static let freeingStates: Set<String> = [returned, cancelled]

    var id = UUID().uuidString.lowercased()
    /// `public` (1 to 7) or `ap` (AP 1 to 3); another tool's kind is kept as it was read.
    var kind = publicKind
    /// Nil: not numbered (an imported count, EDN1c); it still counts towards the edition.
    var number: Int?
    /// Another tool's state is kept as read and counts as holding its number.
    var state = sold
    /// A SalesChannel id.
    var channel = ""
    /// yyyy-MM-dd.
    var date = ""
    var customer: LicenceCustomer?
    var price = ""
    var order = ""
    var printSize = ""
    var note = ""
    /// VC1: the version printed and its name then; empty for version 1 or not said. Every version shares the edition.
    var versionID = ""
    var versionName = ""
    var created = Date.now
    var updated: Date?

    var isActive: Bool { !Self.freeingStates.contains(state) }
}

/// The edition's caps and numbering, in plain words. Pure: no files.
enum EditionRules {
    static let publicPrints = WebshopEdition.publicPrints
    /// The keeper and the exhibition prints, all labelled AP.
    static let artistProofs = WebshopEdition.keeper + WebshopEdition.exhibition

    static func cap(of kind: String) -> Int? {
        switch kind {
        case EditionPrint.publicKind: publicPrints
        case EditionPrint.apKind: artistProofs
        default: nil
        }
    }

    /// The prints of `kind` holding a place in the edition (returned and cancelled ones don't).
    static func active(_ kind: String, in prints: [EditionPrint]) -> [EditionPrint] {
        prints.filter { $0.kind == kind && $0.isActive }
    }

    /// The lowest number of `kind` no active print holds, while the edition has room; nil when it has none.
    static func nextFree(_ kind: String, in prints: [EditionPrint]) -> Int? {
        guard let cap = cap(of: kind) else { return nil }
        let held = active(kind, in: prints)
        guard held.count < cap else { return nil }
        let taken = Set(held.compactMap(\.number))
        return (1...cap).first { !taken.contains($0) }
    }

    static func isSoldOut(_ prints: [EditionPrint]) -> Bool { nextFree(EditionPrint.publicKind, in: prints) == nil }

    /// Why `print` can't be saved over `old` (nil: a new print) beside the edition's `prints`, or nil when it can.
    /// `limited`: the photo has Limited edition ticked. Only a print that newly takes a place (new, back from returned,
    /// or a changed kind or number) is checked, so a note on a print already counted is never refused.
    static func refusal(for print: EditionPrint, replacing old: EditionPrint?, in prints: [EditionPrint], limited: Bool) -> String? {
        guard print.isActive else { return nil }
        if let old, old.isActive, old.kind == print.kind, old.number == print.number { return nil }
        guard limited else { return EditionWords.notLimited }
        guard let cap = cap(of: print.kind) else { return EditionWords.unknownKind }
        let others = active(print.kind, in: prints.filter { $0.id != print.id })
        if let number = print.number {
            guard (1...cap).contains(number) else { return EditionWords.outOfRange(print.kind) }
            if others.contains(where: { $0.number == number }) { return EditionWords.taken(label(kind: print.kind, number: number)) }
        }
        guard others.count < cap else { return EditionWords.full(print.kind) }
        return nil
    }

    /// What is wrong with what was read, in plain words; never changed by reading or by a write. A sale recorded while
    /// the image was only known by another path may share a number once the two records meet under the hash: it is
    /// kept as recorded (it may be on a certificate already) and named here.
    static func warnings(_ prints: [EditionPrint]) -> [String] {
        var out: [String] = []
        for kind in [EditionPrint.publicKind, EditionPrint.apKind] {
            let held = active(kind, in: prints)
            if let cap = cap(of: kind), held.count > cap { out.append(EditionWords.over(kind, count: held.count)) }
            let numbers = held.compactMap(\.number)
            for number in Set(numbers).sorted() where numbers.filter({ $0 == number }).count > 1 {
                out.append(EditionWords.twice(label(kind: kind, number: number)))
            }
        }
        return out
    }

    /// "3/7" or "AP 2"; "Unnumbered" without a number.
    static func label(kind: String, number: Int?) -> String {
        guard let number else { return EditionWords.unnumbered }
        return kind == EditionPrint.apKind ? "AP \(number)" : "\(number)/\(publicPrints)"
    }

    static func label(_ print: EditionPrint) -> String { label(kind: print.kind, number: print.number) }

    /// The line a listing carries for a public print (Marketplace's title).
    static func listingTitle(number: Int) -> String { "Limited Edition \(number) of \(publicPrints)" }

    /// What a listing says the edition is.
    static var editionSize: String { "Edition of \(publicPrints) + \(artistProofs) AP" }
}

/// editions.json: `{"version": 1, "editions": {<hash or path:…>: {"paths": [...], "prints": [...]}}}`.
enum EditionFile {
    static let fileName = "editions.json"
    static let version = 1

    struct Edition: Equatable, Sendable {
        var paths: [String] = []
        var prints: [EditionPrint] = []
        /// EDN1c: channel id to the day its picks.json `sold` count was imported; an imported channel is never again.
        var importedSold: [String: String] = [:]
    }

    struct Contents: Equatable, Sendable {
        var editions: [String: Edition] = [:]
        /// Why editions.json can't be read or changed (whatever could be read is here), or nil.
        var problem: String?
        /// False for a newer, unknown-version, unreadable or still-downloading file: shown, never written.
        var writable = true

        /// The image's prints: its own record's, and a provisional record's for its path not yet moved under the hash.
        func prints(for photo: LicencePhoto) -> [EditionPrint] {
            var out: [EditionPrint] = []
            // LNK2: and those under its linked files' older keys, as licences are read.
            for key in photo.keys { out += (editions[key]?.prints ?? []).filter { print in !out.contains { $0.id == print.id } } }
            return out
        }

        /// EDN1c: the channels whose picks.json `sold` count is already in the register, the provisional record's too.
        func importedSold(for photo: LicencePhoto) -> Set<String> {
            photo.keys.reduce(into: Set<String>()) { out, key in out.formUnion(editions[key].map { Array($0.importedSold.keys) } ?? []) }
        }

        /// Whether seeing the photo has something to record: a provisional record to move, or a path not first.
        func seenChanges(_ photo: LicencePhoto) -> Bool {
            guard writable, photo.hash != nil else { return false }
            if editions[photo.provisionalKey] != nil { return true }
            guard let record = editions[photo.key] else { return false }
            return record.paths.first != photo.path
        }
    }

    enum Change: Sendable {
        /// A new print, numbered with the next free number when it has none; checked by `EditionRules` against the
        /// file inside the write. `limited`: the photo has Limited edition ticked.
        case record(EditionPrint, photo: LicencePhoto, limited: Bool)
        /// The print with its id replaced (fields this version doesn't know kept), checked as `record` is.
        case update(EditionPrint, photo: LicencePhoto, limited: Bool)
        /// For undoing a print recorded by mistake; a return is an `update` to `returned`, which keeps the record.
        case remove(printID: String, photo: LicencePhoto)
        /// The photo was shown: its provisional record moves under its hash, and its path is noted first.
        case seen(LicencePhoto)
        /// EDN1c: picks.json `sold` counts (channel id to count) taken into the register once per channel, as unnumbered
        /// sold public prints marked `"imported": "picks.json"`. Only the shortfall is added: prints the register already
        /// holds on that channel count towards the number. `date` (yyyy-MM-dd) is noted as the import's, never a sale's.
        case importSold([String: Int], photo: LicencePhoto, date: String)
    }

    static func url(in settings: URL) -> URL { settings.appending(path: fileName) }

    // MARK: Reading

    /// Off the main thread. Missing reads as no editions; a newer one is read as well as this version can and never
    /// written.
    static func read(in settings: URL) -> Contents {
        let url = url(in: settings)
        guard let object = readCoordinated(url) else {
            if JSONFile.stillDownloading(url) { return Contents(problem: EditionWords.downloading, writable: false) }
            return JSONFile.isBlank(url) ? Contents() : Contents(problem: EditionWords.unreadable, writable: false)
        }
        var contents = Contents()
        if JSONFile.refusal(object, name: fileName, current: version) != nil {
            contents.writable = false
            contents.problem = EditionWords.newer
        }
        if let editions = object["editions"] {
            if let editions = editions as? [String: Any] {
                contents.editions = editions.reduce(into: [:]) { out, item in
                    guard let entry = item.value as? [String: Any] else { return }
                    out[item.key] = Edition(paths: (entry["paths"] as? [Any])?.compactMap { $0 as? String } ?? [],
                                            prints: (entry["prints"] as? [Any])?.compactMap { ($0 as? [String: Any]).flatMap(Self.print) } ?? [],
                                            importedSold: (entry[importedKey] as? [String: Any])?.compactMapValues { $0 as? String } ?? [:])
                }
            } else {
                contents.writable = false
                contents.problem = contents.problem ?? EditionWords.otherShape
            }
        }
        return contents
    }

    private static func readCoordinated(_ url: URL) -> [String: Any]? {
        var object: [String: Any]?
        var error: NSError?
        if JSONFile.stillDownloading(url) { return nil }
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { object = JSONFile.read($0) }
        return object
    }

    /// A print needs an id; a missing kind or state reads as a sold public print, so it is never left out of the count.
    static func print(_ o: [String: Any]) -> EditionPrint? {
        guard let id = o["id"] as? String, !id.isEmpty else { return nil }
        func text(_ key: String, in object: [String: Any]? = nil) -> String { (object ?? o)[key] as? String ?? "" }
        var print = EditionPrint(id: id)
        print.kind = (o["kind"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? EditionPrint.publicKind
        print.number = WebshopJSON.count(o["number"])
        print.state = (o["state"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? EditionPrint.sold
        print.channel = text("channel")
        print.date = text("date")
        if let c = o["customer"] as? [String: Any], let kind = c["kind"] as? String, let customerID = c["id"] as? String {
            print.customer = LicenceCustomer(kind: kind, id: customerID)
        }
        print.price = text("price")
        print.order = text("order")
        print.printSize = text("printSize")
        print.note = text("note")
        print.versionID = (o["version"] as? [String: Any]).map { text("id", in: $0) } ?? ""
        print.versionName = (o["version"] as? [String: Any]).map { text("name", in: $0) } ?? ""
        print.created = (o["created"] as? String).flatMap(LicenceFile.dates.date) ?? .distantPast
        print.updated = (o["updated"] as? String).flatMap(LicenceFile.dates.date)
        return print
    }

    // MARK: Writing

    /// Applies one change by coordinated, atomic replace (JSONFile.write, as licences.json); every other edition, print
    /// and key is kept as it was. Returns false when there was nothing to write (the file is then left byte for byte).
    /// A refusal by `EditionRules` throws `WebshopRefused` and writes nothing.
    @discardableResult
    static func apply(_ change: Change, in settings: URL, now: Date = .now) throws -> Bool {
        switch change {
        case .record, .importSold: try FileManager.default.createDirectory(at: settings, withIntermediateDirectories: true)
        case .update, .remove, .seen: if JSONFile.isBlank(url(in: settings)) { return false }
        }
        do {
            try JSONFile.write(url(in: settings), version: version) { old in try changed(old, by: change, now: now) }
            return true
        } catch is JSONFile.Unchanged {
            return false
        }
    }

    static func changed(_ old: [String: Any], by change: Change, now: Date) throws -> [String: Any] {
        var out = old
        var editions = try map(old["editions"])
        switch change {
        case let .record(print, photo, limited):
            _ = try upgrade(&editions, photo)
            var entry = try map(editions[photo.key])
            var list = try prints(entry)
            // LNK2: numbered across the whole group's prints.
            var held: [EditionPrint] = []
            for key in photo.keys where editions[key] != nil {
                held += try prints(map(editions[key])).compactMap { ($0 as? [String: Any]).flatMap(Self.print) }.filter { p in !held.contains { $0.id == p.id } }
            }
            if held.contains(where: { $0.id == print.id }) { throw WebshopRefused(reason: EditionWords.changed) }
            var stamped = print
            if stamped.number == nil, stamped.isActive, let next = EditionRules.nextFree(stamped.kind, in: held) { stamped.number = next }
            if let reason = EditionRules.refusal(for: stamped, replacing: nil, in: held, limited: limited) { throw WebshopRefused(reason: reason) }
            stamped.created = now
            stamped.updated = nil
            list.append(json(stamped, over: [:]))
            notePath(&entry, photo.path)
            entry["prints"] = list
            editions[photo.key] = entry
        case let .update(print, photo, limited):
            _ = try upgrade(&editions, photo)
            var entry = try map(editions[photo.key])
            var list = try prints(entry)
            let held = list.compactMap { ($0 as? [String: Any]).flatMap(Self.print) }
            guard let at = list.firstIndex(where: { ($0 as? [String: Any])?["id"] as? String == print.id }),
                  let base = list[at] as? [String: Any], let old = Self.print(base) else {
                throw WebshopRefused(reason: EditionWords.changed)
            }
            if let reason = EditionRules.refusal(for: print, replacing: old, in: held, limited: limited) { throw WebshopRefused(reason: reason) }
            var stamped = print
            // Saved with nothing changed: written as it was, its `updated` too.
            if old != print { stamped.updated = now }
            list[at] = json(stamped, over: base)
            entry["prints"] = list
            editions[photo.key] = entry
        case let .remove(id, photo):
            var removed = false
            for key in photo.keys where !removed {
                guard editions[key] != nil else { continue }
                var entry = try map(editions[key])
                let list = try prints(entry)
                let kept = list.filter { ($0 as? [String: Any])?["id"] as? String != id }
                guard kept.count < list.count else { continue }
                removed = true
                entry["prints"] = kept
                // A record left with nothing but its paths goes; one with keys this version doesn't know stays.
                if kept.isEmpty, Set(entry.keys).isSubset(of: ["paths", "prints"]) { editions[key] = nil } else { editions[key] = entry }
            }
            guard removed else { throw JSONFile.Unchanged() }
        case let .seen(photo):
            guard photo.hash != nil else { throw JSONFile.Unchanged() }
            var changed = try upgrade(&editions, photo)
            if editions[photo.key] != nil {
                var entry = try map(editions[photo.key])
                if (entry["paths"] as? [Any])?.first as? String != photo.path {
                    notePath(&entry, photo.path)
                    editions[photo.key] = entry
                    changed = true
                }
            }
            guard changed else { throw JSONFile.Unchanged() }
        case let .importSold(counts, photo, date):
            let upgraded = try upgrade(&editions, photo)
            var entry = try map(editions[photo.key])
            var list = try prints(entry)
            var marker = try map(entry[importedKey])
            let held = list.compactMap { ($0 as? [String: Any]).flatMap(Self.print) }
            var imported = false
            for (channel, count) in counts.sorted(by: { $0.key < $1.key }) where count > 0 && marker[channel] == nil {
                let already = held.filter { $0.channel == channel && $0.kind == EditionPrint.publicKind && $0.isActive }.count
                for _ in 0..<max(0, count - already) {
                    var print = EditionPrint(state: EditionPrint.sold, channel: channel, note: EditionWords.importedNote)
                    print.created = now
                    list.append(json(print, over: ["imported": importedSource]))
                }
                marker[channel] = date
                imported = true
            }
            guard imported else {
                if upgraded { break }
                throw JSONFile.Unchanged()
            }
            notePath(&entry, photo.path)
            entry["prints"] = list
            entry[importedKey] = marker
            editions[photo.key] = entry
        }
        if !editions.isEmpty || old["editions"] != nil { out["editions"] = editions }
        return out
    }

    /// EDN1c: on an edition, the channels imported from picks.json; on an imported print, where it came from.
    static let importedKey = "importedSold"
    static let importedSource = "picks.json"

    private static func map(_ value: Any?) throws -> [String: Any] {
        guard let value else { return [:] }
        guard let map = value as? [String: Any] else { throw LicenceFile.OtherShape() }
        return map
    }

    private static func prints(_ entry: [String: Any]) throws -> [Any] {
        guard let list = entry["prints"] else { return [] }
        guard let list = list as? [Any] else { throw LicenceFile.OtherShape() }
        return list
    }

    /// The path first in the record's `paths`, the rest after it, at most `LicenceFile.pathsKept`; another tool's
    /// `paths` that is not a list of text is left as it is.
    private static func notePath(_ entry: inout [String: Any], _ path: String) {
        let list = entry["paths"] as? [Any] ?? []
        guard entry["paths"] == nil || (entry["paths"] is [Any] && list.allSatisfy { $0 is String }) else { return }
        let paths = [path] + list.compactMap { $0 as? String }.filter { $0 != path }
        entry["paths"] = Array(paths.prefix(LicenceFile.pathsKept))
    }

    /// Moves the provisional record for the photo's path under its hash: its prints not already there are added, its
    /// paths after the hash record's, its other keys kept where the hash record has none. True when it moved.
    private static func upgrade(_ editions: inout [String: Any], _ photo: LicencePhoto) throws -> Bool {
        guard photo.hash != nil, let provisional = editions[photo.provisionalKey] else { return false }
        let from = try map(provisional)
        var into = try map(editions[photo.key])
        var list = try prints(into)
        let ids = Set(list.compactMap { ($0 as? [String: Any])?["id"] as? String })
        list += try prints(from).filter { item in ((item as? [String: Any])?["id"] as? String).map { !ids.contains($0) } ?? true }
        for (key, value) in from where into[key] == nil { into[key] = value }
        if let mine = into[importedKey] as? [String: Any], let theirs = from[importedKey] as? [String: Any] {
            into[importedKey] = mine.merging(theirs) { kept, _ in kept }
        }
        if !list.isEmpty { into["prints"] = list }
        let paths = ((into["paths"] as? [Any] ?? []) + (from["paths"] as? [Any] ?? [])).compactMap { $0 as? String }
        var unique: [String] = []
        for path in paths where !unique.contains(path) { unique.append(path) }
        into["paths"] = Array(unique.prefix(LicenceFile.pathsKept))
        editions[photo.key] = into
        editions[photo.provisionalKey] = nil
        return true
    }

    /// The print's fields written over `base`; keys this version doesn't know (at every level) are kept. An empty field
    /// is taken off, and an object left empty with it.
    static func json(_ print: EditionPrint, over base: [String: Any]) -> [String: Any] {
        var out = base
        func set(_ key: String, _ value: String, in object: inout [String: Any]) { object[key] = value.isEmpty ? nil : value }
        out["id"] = print.id
        out["kind"] = print.kind
        out["number"] = print.number
        out["state"] = print.state
        for (key, value) in [("channel", print.channel), ("date", print.date), ("price", print.price), ("order", print.order),
                             ("printSize", print.printSize), ("note", print.note)] {
            set(key, value, in: &out)
        }
        func nested(_ key: String, _ fill: (inout [String: Any]) -> Void) {
            guard base[key] == nil || base[key] is [String: Any] else { return }
            var object = base[key] as? [String: Any] ?? [:]
            fill(&object)
            out[key] = object.isEmpty ? nil : object
        }
        nested("customer") { object in
            set("kind", print.customer?.kind ?? "", in: &object)
            set("id", print.customer?.id ?? "", in: &object)
        }
        nested("version") { set("id", print.versionID, in: &$0); set("name", print.versionName, in: &$0) }
        out["created"] = base["created"] ?? LicenceFile.dates.string(from: print.created)
        if let updated = print.updated { out["updated"] = LicenceFile.dates.string(from: updated) }
        return out
    }
}

/// EDN1a: the edition register's words, in the LicenceWords style. EDN1b's sheet and panel words, below, are placeholders.
enum EditionWords {
    static let unreadable = "LightTable's edition register (editions.json) can't be read, so editions can't be shown or changed until it can."
    static let downloading = "LightTable's edition register (editions.json) is still being downloaded from iCloud, so editions can't be changed for a moment."
    static let newer = "LightTable's edition register (editions.json) was written by a newer LightTable, so editions are shown and can't be changed here."
    static let otherShape = "LightTable's edition register (editions.json) holds something written by another tool, so editions can't be changed here."
    static let notLimited = "This photo is not a limited edition, so no edition print can be recorded. Tick Limited edition first."
    static let unknownKind = "LightTable doesn't know that kind of edition print, so it was not recorded."
    static let changed = "That print has changed since it was shown, so nothing was saved."
    static let unnumbered = "Unnumbered"

    static func full(_ kind: String) -> String {
        kind == EditionPrint.apKind
            ? "All \(EditionRules.artistProofs) artist's proofs (AP 1 to AP \(EditionRules.artistProofs)) are recorded, so no more can be added."
            : "The edition is sold out (\(EditionRules.publicPrints) of \(EditionRules.publicPrints)), so no more prints can be recorded. A returned print frees its number."
    }

    static func outOfRange(_ kind: String) -> String {
        kind == EditionPrint.apKind
            ? "An artist's proof is numbered AP 1 to AP \(EditionRules.artistProofs)."
            : "A public print is numbered 1 to \(EditionRules.publicPrints)."
    }

    static func over(_ kind: String, count: Int) -> String {
        kind == EditionPrint.apKind
            ? "\(count) artist's proofs are recorded, more than the edition's \(EditionRules.artistProofs)."
            : "\(count) public prints are recorded, more than the edition's \(EditionRules.publicPrints)."
    }

    static func twice(_ label: String) -> String { "\(label) is recorded more than once for this photo." }

    static func taken(_ label: String) -> String { "\(label) is already recorded for this photo, so it can't be used twice." }

    // MARK: EDN1b: the Record Sale sheet and the photo panel's edition line. PLACEHOLDER wording for the user to confirm.

    static let recordSale = "Record Sale\u{2026}"
    static let recordSaleHelp = "Record a print of this photo's limited edition: its number, customer, channel and price"
    static let recordSaleAction = "Record Sale"
    static let sheetTitle = "Record Sale"
    static let kind = "Kind"
    static let publicPrint = "Public print"
    static let artistProof = "Artist's proof"
    static let number = "Number"
    static let state = "State"
    static let stateSold = "Sold"
    static let stateReserved = "Reserved"
    static let stateHeld = "Held"
    static let channel = "Channel"
    static let noChannel = "None"
    static let date = "Date"
    static let customer = "Customer"
    static let noCustomer = "None"
    static let price = "Price"
    static let order = "Order reference"
    static let printSize = "Print size"
    static let note = "Note"
    static let listing = "Listing title"
    static let copy = "Copy"
    static let copyHelp = "Copy the listing title, to paste into the listing"
    static let save = "Record"
    static let cancel = "Cancel"
    static let buyerName = "Give the new customer a name first."
    static let soldOut = "Edition sold out (\(EditionRules.publicPrints) of \(EditionRules.publicPrints))"

    static func couldNot(_ error: Error) -> String { "The edition print couldn't be saved: \(error.localizedDescription). Nothing was changed." }
    static func sold(_ count: Int) -> String { "Edition: \(count) of \(EditionRules.publicPrints) sold" }
    static func reservedOrHeld(_ count: Int) -> String { "\(count) reserved or held" }
    static func proofs(_ count: Int) -> String { "\(count) of \(EditionRules.artistProofs) AP" }

    // MARK: EDN1c: channels read the register; the one-time picks.json import. PLACEHOLDER wording for the user to confirm.

    static let importedNote = "Imported from the channel's sold count in picks.json; number and sale details not known."
    static let importSold = "Add Earlier Sold Counts"
    static let importSoldHelp = "Copy the sold counts typed on channels before the edition register into it, once. picks.json is left as it is."

    static func channelSold(_ count: Int) -> String { "Sold: \(count)" }
    static func imported(_ count: Int) -> String {
        count == 1 ? "1 print imported into the edition register." : "\(count) prints imported into the edition register."
    }
    static func importPending(_ channel: String, count: Int) -> String {
        "picks.json says \(count) sold on \(channel) from before the edition register. Add Earlier Sold Counts (Channels, under the Finals) adds them once."
    }
    static func overAllocation(_ channel: String, sold: Int, cap: Int) -> String {
        "\(channel) has \(sold) edition prints recorded, more than its allocation of \(cap)."
    }
    static func allocationUsed(_ channel: String, cap: Int) -> String {
        "\(channel)'s allocation of \(cap) is used up, so no more prints can be recorded on it. Raise its allocation first."
    }

    // MARK: EDN1d: the Edition Register window and Export for Print's sold-out line. PLACEHOLDER wording for the user to confirm.

    static let registerTitle = "Edition Register"
    static let openRegister = "Edition Register\u{2026}"
    static let openRegisterHelp = "Every edition print recorded, with its number, state, channel and customer"
    static let image = "Image"
    static let any = "Any"
    static let searchPrompt = "Order reference or customer"
    static let stateReturned = "Returned"
    static let stateCancelled = "Cancelled"
    static let markReturned = "Mark Returned"
    static let markCancelled = "Mark Cancelled"
    static let markHelp = "Its number goes back on sale and stays on this record."
    static let saveChanges = "Save Changes"
    static let editAction = "Edit Print"
    static let showAll = "Show All"
    static let empty = "No edition prints are recorded yet. Record Sale, in a photo's Licensing section, adds one."
    static let noMatch = "No print matches these filters."
    static let chooseRow = "Choose a print to see it here."
    static let backOnSale = "This number is back on sale; the record keeps it."

    static func shown(_ count: Int, of total: Int) -> String {
        count == total ? (total == 1 ? "1 print" : "\(total) prints") : "\(count) of \(total) prints"
    }
    static func printSoldOut(_ names: [String]) -> String {
        names.count == 1
            ? "\(names[0])'s edition is sold out (\(EditionRules.publicPrints) of \(EditionRules.publicPrints)). Export for Print still goes ahead."
            : "The editions of \(names.joined(separator: ", ")) are sold out (\(EditionRules.publicPrints) of \(EditionRules.publicPrints)). Export for Print still goes ahead."
    }
}
