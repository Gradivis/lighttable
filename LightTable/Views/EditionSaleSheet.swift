//
//  EditionSaleSheet.swift
//  LightTable
//
//  EDN1b: the photo panel's edition line with Record Sale, and the Record Sale sheet. The
//  choices and the write are EditionSaleDraft's and EditionSale's (Model/EditionSale.swift); words in EditionWords.
//

import AppKit
import SwiftUI

/// In the Licensing section, above the licences: "Edition: 3 of 7 sold · 1 of 3 AP" and Record Sale.
struct EditionLineView: View {
    let editions: PhotoEditions
    let licensing: PhotoLicensing
    let photo: LicencePhoto
    let url: URL
    let versions: LicenceVersions?
    @Binding var problem: String?
    @State private var draft: EditionSaleDraft?
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        let prints = editions.contents.prints(for: photo)
        let limited = editions.limited(url)
        VStack(alignment: .leading, spacing: 2) {
            if let line = EditionLine.text(prints, limited: limited) {
                Text(line).font(.system(size: 11)).foregroundStyle(.white.opacity(0.85)).lineLimit(1).truncationMode(.tail)
                    .help(EditionRules.editionSize)
            }
            ForEach(EditionRules.warnings(prints), id: \.self) { warning in
                Text(warning).font(.system(size: 10)).foregroundStyle(Theme.warning.opacity(0.9))
                    .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
            }
            Button {
                // Refused before the sheet opens, so the reason is the first thing seen.
                if limited { draft = EditionSaleDraft(prints: prints, versions: versions) } else { problem = EditionWords.notLimited }
            } label: {
                Label(EditionWords.recordSale, systemImage: "number").font(.system(size: 11))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white.opacity(0.7))
            .disabled(!editions.contents.writable)
            .hoverMessage(EditionWords.recordSaleHelp)
        }
        .padding(.bottom, 4)
        .sheet(item: $draft) { start in
            EditionSaleSheet(draft: start, prints: prints, editions: editions, allocations: editions.allocations(url), licensing: licensing) { result in
                draft = nil
                guard let result else { return }
                Task { problem = await record(result) }
            }
        }
    }

    private func record(_ draft: EditionSaleDraft) async -> String? {
        let (editions, url) = (editions, url)
        let shown = $problem
        let report: (String?) -> Void = { shown.wrappedValue = $0 }
        return await EditionSale.record(draft, photo: photo, editions: editions, limited: { editions.limited(url) },
                                        allocations: editions.allocations(url), saveBuyer: { await licensing.change(.saveBuyer($0)) }, undo: undoManager, report: report)
    }
}

/// Record Sale: kind, number (the next free one, or any other free one), state, channel, date and customer; price,
/// order, print size and note; and, for a public print, the listing title to paste.
struct EditionSaleSheet: View {
    let prints: [EditionPrint]
    let editions: PhotoEditions
    let allocations: [String: Int]
    let licensing: PhotoLicensing
    let done: (EditionSaleDraft?) -> Void
    @State private var draft: EditionSaleDraft

    init(draft: EditionSaleDraft, prints: [EditionPrint], editions: PhotoEditions, allocations: [String: Int], licensing: PhotoLicensing,
         done: @escaping (EditionSaleDraft?) -> Void) {
        self.prints = prints
        self.editions = editions
        self.allocations = allocations
        self.licensing = licensing
        self.done = done
        _draft = State(initialValue: draft)
    }

    /// Every limit but Limited edition (checked before the sheet opens) shows here as it is met.
    private var refusal: String? { draft.refusal(prints, limited: true, allocations: allocations, list: editions.list) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(EditionWords.sheetTitle).font(Theme.TypeScale.sheetTitle)
                .padding([.top, .horizontal], 20)
            Form {
                Section {
                    Picker(EditionWords.kind, selection: Binding(get: { draft.print.kind }, set: { draft.choose(kind: $0, prints: prints) })) {
                        Text(EditionWords.publicPrint).tag(EditionPrint.publicKind)
                        Text(EditionWords.artistProof).tag(EditionPrint.apKind)
                    }
                    Picker(EditionWords.number, selection: $draft.print.number) {
                        if draft.print.number == nil { Text(EditionWords.unnumbered).tag(Int?.none) }
                        ForEach(draft.freeNumbers(prints), id: \.self) { number in
                            Text(EditionRules.label(kind: draft.print.kind, number: number)).tag(Int?.some(number))
                        }
                    }
                    Picker(EditionWords.state, selection: $draft.print.state) {
                        Text(EditionWords.stateSold).tag(EditionPrint.sold)
                        Text(EditionWords.stateReserved).tag(EditionPrint.reserved)
                        Text(EditionWords.stateHeld).tag(EditionPrint.held)
                    }
                    Picker(EditionWords.channel, selection: $draft.print.channel) {
                        Text(EditionWords.noChannel).tag("")
                        ForEach(editions.list, id: \.id) { channel in Text(channel.name).tag(channel.id) }
                    }
                    DatePicker(EditionWords.date, selection: Binding(get: { LicenceFile.day(draft.print.date) ?? .now },
                                                                     set: { draft.print.date = LicenceFile.day($0) }),
                               displayedComponents: .date)
                        .datePickerStyle(.compact)
                    CustomerPicker(choice: $draft.customer, buyer: $draft.newBuyer, licensing: licensing, none: EditionWords.noCustomer)
                }
                Section {
                    TextField(EditionWords.price, text: $draft.print.price)
                    TextField(EditionWords.order, text: $draft.print.order)
                    TextField(EditionWords.printSize, text: $draft.print.printSize)
                    TextField(EditionWords.note, text: $draft.print.note, axis: .vertical).lineLimit(1...4)
                }
                if let title = draft.listingTitle {
                    Section {
                        HStack {
                            Text(EditionWords.listing)
                            Spacer()
                            Text(title).textSelection(.enabled).foregroundStyle(.secondary)
                            Button(EditionWords.copy) {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(title, forType: .string)
                            }
                            .help(EditionWords.copyHelp)
                        }
                        Text(EditionRules.editionSize).font(Theme.TypeScale.small).foregroundStyle(.secondary)
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                if let note = editions.contents.writable ? refusal : editions.contents.problem {
                    Text(note).font(Theme.TypeScale.small).foregroundStyle(Theme.warning)
                        .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button(EditionWords.cancel, role: .cancel) { done(nil) }.keyboardShortcut(.cancelAction)
                Button(EditionWords.save) { done(draft) }.glitchyButton().keyboardShortcut(.defaultAction)
                    .disabled(!editions.contents.writable || refusal != nil)
            }
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: 440)
        .frame(minHeight: 480)
    }
}
