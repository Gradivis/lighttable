//
//  EditionRegister.swift
//  LightTable
//
//  EDN1d: the Edition Register window's list, filters and print detail, and Export for Print's
//  sold-out warning, without SwiftUI so they are tested. Every write goes through EditionFile (EDN1a) as one `.update`;
//  a print is never removed here. A returned or cancelled print keeps its number on its record and frees it for resale.
//

import Foundation

/// One print in the register, with the image it belongs to.
struct EditionRegisterRow: Identifiable, Equatable, Sendable {
    /// The edition's key in editions.json (the original's hash, or `path:` until it is known).
    var key: String
    var paths: [String]
    var print: EditionPrint

    var id: String { key + "/" + print.id }
    var image: String { EditionRegister.imageName(key: key, paths: paths) }
    var label: String { EditionRules.label(print) }

    /// The photo `EditionFile` writes this print under: its record's key, so the change lands where it was read.
    var photo: LicencePhoto {
        if key.hasPrefix(LicencePhoto.provisionalPrefix) { return LicencePhoto(path: String(key.dropFirst(LicencePhoto.provisionalPrefix.count))) }
        return LicencePhoto(hash: key, path: paths.first ?? "")
    }
}

/// The register's filters; nil or empty is "any".
struct EditionRegisterFilter: Equatable, Sendable {
    var image: String?
    var channel: String?
    var state: String?
    var customer: LicenceCustomer?
    /// Matched against the order reference and the customer's name.
    var search = ""

    var isEmpty: Bool { self == EditionRegisterFilter() }
}

enum EditionRegister {
    static func imageName(key: String, paths: [String]) -> String {
        if let path = paths.first { return URL(fileURLWithPath: path).lastPathComponent }
        if key.hasPrefix(LicencePhoto.provisionalPrefix) { return URL(fileURLWithPath: String(key.dropFirst(LicencePhoto.provisionalPrefix.count))).lastPathComponent }
        return String(key.prefix(12))
    }

    /// Every print, newest sale first. A provisional record whose path a hashed record also lists is the same image, as
    /// `Contents.prints(for:)` reads it, so its prints are listed once, under the hash.
    static func rows(_ contents: EditionFile.Contents) -> [EditionRegisterRow] {
        var out: [EditionRegisterRow] = []
        var seen: Set<String> = []
        let hashed = contents.editions.filter { !$0.key.hasPrefix(LicencePhoto.provisionalPrefix) }
        for (key, edition) in contents.editions.sorted(by: { $0.key < $1.key }) {
            var into = key, paths = edition.paths
            if key.hasPrefix(LicencePhoto.provisionalPrefix) {
                let path = String(key.dropFirst(LicencePhoto.provisionalPrefix.count))
                if let owner = hashed.first(where: { $0.value.paths.contains(path) }) { (into, paths) = (owner.key, owner.value.paths) }
            }
            for print in edition.prints where seen.insert(into + "/" + print.id).inserted {
                out.append(EditionRegisterRow(key: into, paths: paths, print: print))
            }
        }
        return out.sorted { a, b in
            if a.print.date != b.print.date { return a.print.date > b.print.date }
            if a.image != b.image { return a.image.localizedStandardCompare(b.image) == .orderedAscending }
            if a.print.kind != b.print.kind { return a.print.kind == EditionPrint.publicKind }
            return (a.print.number ?? .max) < (b.print.number ?? .max)
        }
    }

    static func filtered(_ rows: [EditionRegisterRow], by filter: EditionRegisterFilter,
                         name: (LicenceCustomer) -> String) -> [EditionRegisterRow] {
        let search = filter.search.trimmingCharacters(in: .whitespacesAndNewlines)
        return rows.filter { row in
            if let image = filter.image, row.key != image { return false }
            if let channel = filter.channel, row.print.channel != channel { return false }
            if let state = filter.state, row.print.state != state { return false }
            if let customer = filter.customer, row.print.customer != customer { return false }
            guard !search.isEmpty else { return true }
            if row.print.order.localizedCaseInsensitiveContains(search) { return true }
            return row.print.customer.map { name($0).localizedCaseInsensitiveContains(search) } ?? false
        }
    }

    /// The images the register holds, by name, for the image filter.
    static func images(_ rows: [EditionRegisterRow]) -> [(key: String, name: String)] {
        var out: [String: String] = [:]
        for row in rows { out[row.key] = row.image }
        return out.map { (key: $0.key, name: $0.value) }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The states the state filter offers: LightTable's five, then any other tool's state found.
    static func states(_ rows: [EditionRegisterRow]) -> [String] {
        let known = [EditionPrint.sold, EditionPrint.reserved, EditionPrint.held, EditionPrint.returned, EditionPrint.cancelled]
        return known + Set(rows.map(\.print.state)).subtracting(known).sorted()
    }

    /// The channels the channel filter offers: the list kept in preferences, then any other channel id found.
    static func channels(_ rows: [EditionRegisterRow], list: [SalesChannel]) -> [(id: String, name: String)] {
        let listed = list.map { (id: $0.id, name: $0.name) }
        let others = Set(rows.map(\.print.channel)).subtracting(list.map(\.id)).subtracting([""]).sorted()
        return listed + others.map { (id: $0, name: $0) }
    }

    /// The customers the customer filter offers: those the register names.
    static func customers(_ rows: [EditionRegisterRow]) -> [LicenceCustomer] {
        Array(Set(rows.compactMap(\.print.customer))).sorted { ($0.kind, $0.id) < ($1.kind, $1.id) }
    }

    /// The prints of the row's image, as the rules check them.
    static func prints(of row: EditionRegisterRow, in rows: [EditionRegisterRow]) -> [EditionPrint] {
        rows.filter { $0.key == row.key }.map(\.print)
    }

    static func stateName(_ state: String) -> String {
        switch state {
        case EditionPrint.sold: EditionWords.stateSold
        case EditionPrint.reserved: EditionWords.stateReserved
        case EditionPrint.held: EditionWords.stateHeld
        case EditionPrint.returned: EditionWords.stateReturned
        case EditionPrint.cancelled: EditionWords.stateCancelled
        default: state
        }
    }

    // MARK: Export for Print

    /// The files whose image's edition is sold out (7 of 7 public prints hold a place). `identify` runs off the main
    /// thread in the app. Export for Print only warns: it is never refused.
    static func soldOut(_ files: [URL], contents: EditionFile.Contents, identify: (URL) -> LicencePhoto) -> [URL] {
        files.filter { file in
            let prints = contents.prints(for: identify(file))
            return !prints.isEmpty && EditionRules.isSoldOut(prints)
        }
    }
}

/// The print detail's edit: number (an unnumbered or wrongly numbered print), customer, order reference and note.
struct EditionPrintEdit: Equatable {
    let original: EditionPrint
    var print: EditionPrint

    init(_ print: EditionPrint) {
        original = print
        self.print = print
    }

    /// The numbers the picker offers: the print's own, and those of its kind no other active print holds.
    func numbers(_ prints: [EditionPrint]) -> [Int] {
        guard let cap = EditionRules.cap(of: print.kind) else { return print.number.map { [$0] } ?? [] }
        let taken = Set(EditionRules.active(print.kind, in: prints.filter { $0.id != print.id }).compactMap(\.number))
        return (1...cap).filter { !taken.contains($0) || $0 == original.number }
    }

    /// Trimmed, as Record Sale saves.
    var made: EditionPrint {
        var out = print
        for keyPath in [\EditionPrint.order, \.note] {
            out[keyPath: keyPath] = out[keyPath: keyPath].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return out
    }

    var changed: Bool { made != original }

    /// Why it can't be saved beside the image's `prints`, or nil. The register holds limited editions only, so the
    /// Limited edition tick is not asked again here; a changed number is still checked against the edition.
    func refusal(_ prints: [EditionPrint]) -> String? {
        EditionRules.refusal(for: made, replacing: original, in: prints, limited: true)
    }

    /// The print marked returned or cancelled: its number stays on the record and goes back on sale.
    static func marked(_ print: EditionPrint, _ state: String) -> EditionPrint {
        var out = print
        out.state = state
        return out
    }
}

/// A change made in the register, with Undo (the print as it was) and Redo (as it was saved), as Record Sale's.
@MainActor
enum EditionRegisterChange {
    private final class Token {}
    private static let token = Token()

    /// Writes `new` over `old` (one `.update`); nil when done, else one sentence. `report` hears how a later Undo or
    /// Redo went. Undoing a return puts the print back on its number, refused in plain words if it was sold meanwhile.
    static func save(_ new: EditionPrint, over old: EditionPrint, photo: LicencePhoto, action: String,
                     apply: @escaping (EditionFile.Change) async -> String?, undo: UndoManager?,
                     report: @escaping (String?) -> Void) async -> String? {
        if let problem = await apply(.update(new, photo: photo, limited: true)) { return problem }
        guard let undo else { return nil }
        register(old, then: new, photo: photo, action: action, apply: apply, undo: undo, report: report)
        undo.setActionName(action)
        return nil
    }

    // The next step is registered at once, inside the handler, so it lands on the right stack; the write follows.
    private static func register(_ back: EditionPrint, then forward: EditionPrint, photo: LicencePhoto, action: String,
                                 apply: @escaping (EditionFile.Change) async -> String?, undo: UndoManager,
                                 report: @escaping (String?) -> Void) {
        undo.registerUndo(withTarget: token) { _ in
            MainActor.assumeIsolated {
                register(forward, then: back, photo: photo, action: action, apply: apply, undo: undo, report: report)
                undo.setActionName(action)
                Task { report(await apply(.update(back, photo: photo, limited: true))) }
            }
        }
    }
}

extension Library {
    /// Export for Print's sold-out line for these files, or nil. A warning only; nothing is refused.
    func soldOutForPrint(_ files: [URL]) async -> String? {
        guard !editions.editions.isEmpty else { return nil }
        let (shoots, contents) = (deliveryShoots, editions)
        let found = await Task.detached(priority: .utility) {
            EditionRegister.soldOut(files, contents: contents) { Library.deliveredPhoto($0, shoots: shoots) }
        }.value
        return found.isEmpty ? nil : EditionWords.printSoldOut(found.map(\.lastPathComponent))
    }
}
