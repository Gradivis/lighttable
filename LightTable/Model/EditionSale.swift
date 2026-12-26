//
//  EditionSale.swift
//  LightTable
//
//  EDN1b: recording a sale of a limited edition print by hand. The photo panel's edition line,
//  the Record Sale sheet's draft, and the record with its Undo and Redo, without SwiftUI so they are tested. Every write
//  goes through EditionFile (EDN1a); a new buyer goes to licences.json's buyers, as a licence's does.
//

import Foundation

/// What the photo panel needs from the edition register; nil for the example photoshoot.
struct PhotoEditions {
    var contents: EditionFile.Contents
    /// One change to editions.json; nil when done, else one sentence.
    var apply: (EditionFile.Change) async -> String?
    /// Whether Limited edition is ticked: a final's own; an original's, that of any final made from it.
    var limited: (URL) -> Bool
    var list: [SalesChannel]
    /// EDN1c: each channel's allocation (how many of the 7 it may sell): a final's own; an original's, the largest any
    /// final made from it gives that channel.
    var allocations: (URL) -> [String: Int] = { _ in [:] }
}

/// The customer chosen in the licence sheet and the Record Sale sheet (LIC1a's picker, shared).
enum CustomerChoice: Hashable {
    case none
    case customer(LicenceCustomer)
    /// CU1: a new customer without a folder, kept in licences.json's buyers.
    case newBuyer

    /// The customer chosen, and the buyer to add first when it is a new one (its name trimmed); nil customer for none,
    /// or for a new buyer without a name.
    func resolved(_ buyer: LicenceFile.Buyer) -> (customer: LicenceCustomer?, newBuyer: LicenceFile.Buyer?) {
        switch self {
        case .none: return (nil, nil)
        case let .customer(customer): return (customer, nil)
        case .newBuyer:
            var made = buyer
            made.name = made.name.trimmingCharacters(in: .whitespaces)
            guard !made.name.isEmpty else { return (nil, nil) }
            return (LicenceCustomer(kind: LicenceCustomer.buyer, id: made.id), made)
        }
    }
}

/// The photo panel's one edition line: nil when the photo is not a limited edition and has no prints recorded.
enum EditionLine {
    static func text(_ prints: [EditionPrint], limited: Bool) -> String? {
        guard limited || !prints.isEmpty else { return nil }
        let held = EditionRules.active(EditionPrint.publicKind, in: prints)
        let proofs = EditionRules.active(EditionPrint.apKind, in: prints).count
        var parts: [String]
        if held.count >= EditionRules.publicPrints {
            parts = [EditionWords.soldOut]
        } else {
            let sold = held.filter { $0.state == EditionPrint.sold }.count
            parts = [EditionWords.sold(sold)]
            if held.count > sold { parts.append(EditionWords.reservedOrHeld(held.count - sold)) }
        }
        if proofs > 0 { parts.append(EditionWords.proofs(proofs)) }
        return parts.joined(separator: " \u{00B7} ")
    }
}

/// A sale being recorded in the sheet: the next free public number to start with, today, the version shown.
struct EditionSaleDraft: Identifiable, Equatable {
    let id = UUID()
    var print = EditionPrint()
    var customer = CustomerChoice.none
    var newBuyer = LicenceFile.Buyer(name: "")

    init(prints: [EditionPrint], versions: LicenceVersions?, today: Date = .now) {
        print.date = LicenceFile.day(today)
        print.number = EditionRules.nextFree(print.kind, in: prints)
        // Stamped as a new licence is (VC1d): nothing while the image has only version 1.
        if let stamped = versions?.stamp(Licence(customer: LicenceCustomer(kind: "", id: ""))) {
            (print.versionID, print.versionName) = (stamped.versionID, stamped.versionName)
        }
    }

    /// A public print starts sold, an artist's proof held; the number goes to that kind's next free one.
    mutating func choose(kind: String, prints: [EditionPrint]) {
        guard kind != print.kind else { return }
        print.kind = kind
        print.state = kind == EditionPrint.apKind ? EditionPrint.held : EditionPrint.sold
        print.number = EditionRules.nextFree(kind, in: prints)
    }

    /// The numbers of the draft's kind no active print holds, while that kind has room.
    func freeNumbers(_ prints: [EditionPrint]) -> [Int] {
        guard let cap = EditionRules.cap(of: print.kind) else { return [] }
        let held = EditionRules.active(print.kind, in: prints)
        guard held.count < cap else { return [] }
        let taken = Set(held.compactMap(\.number))
        return (1...cap).filter { !taken.contains($0) }
    }

    /// The text a listing carries (Marketplace's title), for a numbered public print.
    var listingTitle: String? {
        guard print.kind == EditionPrint.publicKind, let number = print.number else { return nil }
        return EditionRules.listingTitle(number: number)
    }

    /// The print and the buyer to add first; nil while a new buyer has no name.
    func made() -> (print: EditionPrint, newBuyer: LicenceFile.Buyer?)? {
        var out = print
        for keyPath in [\EditionPrint.price, \.order, \.printSize, \.note, \.channel] {
            out[keyPath: keyPath] = out[keyPath: keyPath].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let (chosen, buyer) = customer.resolved(newBuyer)
        if customer == .newBuyer, buyer == nil { return nil }
        out.customer = chosen
        return (out, buyer)
    }

    /// Why the sale can't be saved, beside the edition's `prints`, or nil. The file checks the edition again inside the
    /// write; a channel's allocation (EDN1c) is checked here only, as picks.json holds it.
    func refusal(_ prints: [EditionPrint], limited: Bool, allocations: [String: Int] = [:], list: [SalesChannel] = []) -> String? {
        guard limited else { return EditionWords.notLimited }
        guard let made = made() else { return EditionWords.buyerName }
        if let reason = EditionRules.refusal(for: made.print, replacing: nil, in: prints, limited: limited) { return reason }
        return ChannelEdition(prints: prints).allocationRefusal(made.print, allocations: allocations, list: list)
    }
}

/// Recording the sale, with Undo (the print taken off the register) and Redo (recorded again, same id and number).
@MainActor
enum EditionSale {
    /// The undo manager's target: one that lives as long as the app, so an Undo still works once the panel has gone.
    private final class Token {}
    private static let token = Token()

    /// Checked against what is shown first, so a refused sale leaves no new buyer behind; then the new buyer goes to
    /// licences.json (`saveBuyer`) and the print through EditionFile. Nil when recorded, else one sentence.
    /// `report` hears how a later Undo or Redo went (nil when it went through).
    static func record(_ draft: EditionSaleDraft, photo: LicencePhoto, editions: PhotoEditions, limited: @escaping () -> Bool,
                       allocations: [String: Int] = [:], saveBuyer: (LicenceFile.Buyer) async -> String?, undo: UndoManager?,
                       report: @escaping (String?) -> Void) async -> String? {
        let prints = editions.contents.prints(for: photo)
        if let reason = draft.refusal(prints, limited: limited(), allocations: allocations, list: editions.list) { return reason }
        guard let made = draft.made() else { return EditionWords.buyerName }
        if let buyer = made.newBuyer, let problem = await saveBuyer(buyer) { return problem }
        if let problem = await editions.apply(.record(made.print, photo: photo, limited: limited())) { return problem }
        guard let undo else { return nil }
        registerUndo(made.print, photo: photo, apply: editions.apply, limited: limited, undo: undo, report: report)
        undo.setActionName(EditionWords.recordSaleAction)
        return nil
    }

    // The next step is registered at once, inside the handler, so it lands on the right stack; the write follows.
    private static func registerUndo(_ print: EditionPrint, photo: LicencePhoto, apply: @escaping (EditionFile.Change) async -> String?,
                                     limited: @escaping () -> Bool, undo: UndoManager, report: @escaping (String?) -> Void) {
        undo.registerUndo(withTarget: token) { _ in
            MainActor.assumeIsolated {
                registerRedo(print, photo: photo, apply: apply, limited: limited, undo: undo, report: report)
                undo.setActionName(EditionWords.recordSaleAction)
                Task { report(await apply(.remove(printID: print.id, photo: photo))) }
            }
        }
    }

    private static func registerRedo(_ print: EditionPrint, photo: LicencePhoto, apply: @escaping (EditionFile.Change) async -> String?,
                                     limited: @escaping () -> Bool, undo: UndoManager, report: @escaping (String?) -> Void) {
        undo.registerUndo(withTarget: token) { _ in
            MainActor.assumeIsolated {
                registerUndo(print, photo: photo, apply: apply, limited: limited, undo: undo, report: report)
                undo.setActionName(EditionWords.recordSaleAction)
                Task { report(await apply(.record(print, photo: photo, limited: limited()))) }
            }
        }
    }
}
