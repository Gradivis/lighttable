//
//  EditionRegisterView.swift
//  LightTable
//
//  EDN1d: the Edition Register window. Every print recorded, filtered by image, channel,
//  state and customer, or found by order reference or buyer; the chosen print's detail beside the list, where it is
//  numbered, given a customer, order reference or note, or marked returned or cancelled. The rows, filters and edit are
//  EditionRegister's (Model/EditionRegister.swift); every write is one EditionFile update, undoable from the Edit menu.
//

import SwiftUI

struct EditionRegisterView: View {
    static let windowID = "edition-register"
    let library: Library
    @State private var filter = EditionRegisterFilter()
    @State private var selection: EditionRegisterRow.ID?
    @State private var problem: String?
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        let contents = library.editions
        let all = EditionRegister.rows(contents)
        let shown = EditionRegister.filtered(all, by: filter, name: name)
        let list = SalesChannel.list()
        VStack(alignment: .leading, spacing: 0) {
            filters(all, list: list)
                .padding(12)
            if let note = contents.problem ?? problem {
                Text(note).font(Theme.TypeScale.small).foregroundStyle(Theme.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding([.horizontal, .bottom], 12)
            }
            Divider()
            HSplitView {
                table(shown, all: all, list: list)
                    .frame(minWidth: 520, maxWidth: .infinity, maxHeight: .infinity)
                detail(all, list: list, writable: contents.writable)
                    .frame(minWidth: 300, idealWidth: 340, maxWidth: 420, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 860, minHeight: 480)
        .task { await library.reloadEditions() }
    }

    private func name(_ customer: LicenceCustomer) -> String {
        let clients = library.allClients
        let aliases = CustomerEntry.aliases(clients: clients)
        return LicenceWords.customerName(aliases[customer] ?? customer, clients: clients, buyers: library.licences.buyers)
    }

    private func channelName(_ id: String, list: [SalesChannel]) -> String {
        id.isEmpty ? EditionWords.noChannel : list.first { $0.id == id }?.name ?? id
    }

    // MARK: Filters

    private func filters(_ all: [EditionRegisterRow], list: [SalesChannel]) -> some View {
        HStack(spacing: 10) {
            Picker(EditionWords.image, selection: $filter.image) {
                Text(EditionWords.any).tag(String?.none)
                ForEach(EditionRegister.images(all), id: \.key) { Text($0.name).tag(String?.some($0.key)) }
            }
            .fixedSize()
            Picker(EditionWords.channel, selection: $filter.channel) {
                Text(EditionWords.any).tag(String?.none)
                ForEach(EditionRegister.channels(all, list: list), id: \.id) { Text($0.name).tag(String?.some($0.id)) }
            }
            .fixedSize()
            Picker(EditionWords.state, selection: $filter.state) {
                Text(EditionWords.any).tag(String?.none)
                ForEach(EditionRegister.states(all), id: \.self) { Text(EditionRegister.stateName($0)).tag(String?.some($0)) }
            }
            .fixedSize()
            Picker(EditionWords.customer, selection: $filter.customer) {
                Text(EditionWords.any).tag(LicenceCustomer?.none)
                ForEach(EditionRegister.customers(all), id: \.self) { Text(name($0)).tag(LicenceCustomer?.some($0)) }
            }
            .fixedSize()
            TextField(EditionWords.searchPrompt, text: $filter.search)
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 160, maxWidth: 260)
            Button(EditionWords.showAll) { filter = EditionRegisterFilter() }
                .disabled(filter.isEmpty)
            Spacer(minLength: 0)
        }
        .controlSize(.small)
    }

    // MARK: The list

    @ViewBuilder
    private func table(_ shown: [EditionRegisterRow], all: [EditionRegisterRow], list: [SalesChannel]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Table(shown, selection: $selection) {
                TableColumn(EditionWords.image) { Text($0.image) }
                TableColumn(EditionWords.number) { Text($0.label).monospacedDigit() }.width(70)
                TableColumn(EditionWords.state) { row in
                    Text(EditionRegister.stateName(row.print.state)).foregroundStyle(row.print.isActive ? .primary : .secondary)
                }
                .width(80)
                TableColumn(EditionWords.channel) { Text(channelName($0.print.channel, list: list)) }.width(90)
                TableColumn(EditionWords.date) { Text($0.print.date).monospacedDigit() }.width(84)
                TableColumn(EditionWords.customer) { row in Text(row.print.customer.map(name) ?? "") }
                TableColumn(EditionWords.order) { Text($0.print.order) }
            }
            .overlay {
                if shown.isEmpty {
                    Text(all.isEmpty ? EditionWords.empty : EditionWords.noMatch)
                        .font(Theme.TypeScale.caption).foregroundStyle(.secondary).padding()
                }
            }
            Text(EditionWords.shown(shown.count, of: all.count))
                .font(Theme.TypeScale.small).foregroundStyle(.secondary)
                .padding(8)
        }
    }

    // MARK: The detail

    @ViewBuilder
    private func detail(_ all: [EditionRegisterRow], list: [SalesChannel], writable: Bool) -> some View {
        if let row = all.first(where: { $0.id == selection }) {
            EditionPrintDetail(row: row, prints: EditionRegister.prints(of: row, in: all), channel: channelName(row.print.channel, list: list),
                               customers: CustomerEntry.all(clients: library.allClients, buyers: library.licences.buyers),
                               name: name, writable: writable) { new, action in
                Task { problem = await save(new, over: row, action: action) }
            }
            .id(row.id + (row.print.updated.map { "\($0.timeIntervalSince1970)" } ?? ""))
        } else {
            Text(EditionWords.chooseRow).font(Theme.TypeScale.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func save(_ new: EditionPrint, over row: EditionRegisterRow, action: String) async -> String? {
        let shown = $problem
        return await EditionRegisterChange.save(new, over: row.print, photo: row.photo, action: action,
                                                apply: { [library] in await library.changeEditions($0) }, undo: undoManager,
                                                report: { shown.wrappedValue = $0 })
    }
}

/// One print: what was recorded, its number, customer, order reference and note to change, and Mark Returned or
/// Mark Cancelled while it holds a place. Read-only when the register can't be written.
private struct EditionPrintDetail: View {
    let row: EditionRegisterRow
    let prints: [EditionPrint]
    let channel: String
    let customers: [CustomerEntry]
    let name: (LicenceCustomer) -> String
    let writable: Bool
    let save: (EditionPrint, String) -> Void
    @State private var edit: EditionPrintEdit

    init(row: EditionRegisterRow, prints: [EditionPrint], channel: String, customers: [CustomerEntry], name: @escaping (LicenceCustomer) -> String,
         writable: Bool, save: @escaping (EditionPrint, String) -> Void) {
        self.row = row
        self.prints = prints
        self.channel = channel
        self.customers = customers
        self.name = name
        self.writable = writable
        self.save = save
        _edit = State(initialValue: EditionPrintEdit(row.print))
    }

    var body: some View {
        let refusal = edit.refusal(prints)
        Form {
            Section(row.image) {
                LabeledContent(EditionWords.kind, value: row.print.kind == EditionPrint.apKind ? EditionWords.artistProof : EditionWords.publicPrint)
                LabeledContent(EditionWords.state, value: EditionRegister.stateName(row.print.state))
                LabeledContent(EditionWords.channel, value: channel)
                LabeledContent(EditionWords.date, value: row.print.date)
                if !row.print.price.isEmpty { LabeledContent(EditionWords.price, value: row.print.price) }
                if !row.print.printSize.isEmpty { LabeledContent(EditionWords.printSize, value: row.print.printSize) }
                if !row.print.isActive { Text(EditionWords.backOnSale).font(Theme.TypeScale.small).foregroundStyle(.secondary) }
            }
            Section {
                Picker(EditionWords.number, selection: $edit.print.number) {
                    if edit.print.number == nil { Text(EditionWords.unnumbered).tag(Int?.none) }
                    ForEach(edit.numbers(prints), id: \.self) { Text(EditionRules.label(kind: edit.print.kind, number: $0)).tag(Int?.some($0)) }
                }
                Picker(EditionWords.customer, selection: $edit.print.customer) {
                    Text(EditionWords.noCustomer).tag(LicenceCustomer?.none)
                    ForEach(customers) { Text($0.name).tag(LicenceCustomer?.some($0.customer)) }
                    if let customer = edit.print.customer, !customers.contains(where: { $0.customer == customer }) {
                        Text(name(customer)).tag(LicenceCustomer?.some(customer))
                    }
                }
                TextField(EditionWords.order, text: $edit.print.order)
                TextField(EditionWords.note, text: $edit.print.note, axis: .vertical).lineLimit(1...5)
                if let refusal, edit.changed {
                    Text(refusal).font(Theme.TypeScale.small).foregroundStyle(Theme.warning)
                }
                HStack {
                    Spacer()
                    Button(EditionWords.saveChanges) { save(edit.made, EditionWords.editAction) }
                        .disabled(!writable || !edit.changed || refusal != nil)
                }
            }
            .disabled(!writable)
            if row.print.isActive {
                Section {
                    HStack {
                        Button(EditionWords.markReturned) { save(EditionPrintEdit.marked(row.print, EditionPrint.returned), EditionWords.markReturned) }
                        Button(EditionWords.markCancelled) { save(EditionPrintEdit.marked(row.print, EditionPrint.cancelled), EditionWords.markCancelled) }
                    }
                    .help(EditionWords.markHelp)
                    Text(EditionWords.markHelp).font(Theme.TypeScale.small).foregroundStyle(.secondary)
                }
                .disabled(!writable)
            }
        }
        .formStyle(.grouped)
    }
}
