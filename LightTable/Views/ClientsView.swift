//
//  ClientsView.swift
//  LightTable
//
//  The Customers page (CU1; the Clients page before): the persona's clients (those with a folder
//  in its Clients folder, and those only named by its galleries) and every buyer in licences.json, in one list, each
//  with its category. A client's row shows its galleries and documents and opens its page; a buyer's row opens its edit
//  sheet. Add Customer makes a client folder (asking for the Clients folder the first time) or a buyer with no folder.
//

import SwiftUI

struct ClientsView: View {
    @Bindable var library: Library
    @Bindable var navigator: Navigator
    /// FBB1: the top bar's search field, which filters this page as it does Home.
    @Binding var search: String
    @State private var creating: Client?
    @State private var problem: String?
    /// FBB1: whose customers, and which category.
    @State private var persona = PersonaFilter.all
    @State private var category: CustomerCategory?
    @Environment(\.controlDensity) private var density

    private var personaScope: PersonaScope? {
        switch persona {
        case .onScreen: navigator.scope
        case .all: nil
        case let .only(scope): scope
        }
    }

    private var narrows: Bool { persona != .all || category != nil || !search.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            let everyone = library.customerListings()
            let shown = CustomerListing.filter(everyone, persona: personaScope, category: category, search: search)
            if everyone.isEmpty && !narrows {
                ContentUnavailableView {
                    Label("No customers yet", systemImage: "person.crop.rectangle.stack")
                } description: {
                    Text(navigator.personaID == nil
                         ? "A customer is a client a gallery is for, or a buyer, agency or free site a photo is licensed to. Galleries with no persona can still name a client in their Settings."
                         : "A customer is a client a gallery is for, or a buyer, agency or free site a photo is licensed to. Each gets a Finder folder in this persona's Clients folder, with their documents inside.")
                } actions: {
                    addMenu
                    Button("Back to Galleries") { navigator.go(.galleries) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        header(count: shown.count)
                        filterRow
                        if shown.isEmpty {
                            Text(search.isEmpty ? "No customer matches these filters." : "No customer matches \u{201C}\(search)\u{201D} with these filters. The search looks at customers' names.")
                                .font(Theme.TypeScale.body).foregroundStyle(.secondary)
                            Button("Clear Filters") { clearFilters() }
                        }
                        ForEach(shown) { item in
                            row(item)
                        }
                    }
                    .padding(.horizontal, Theme.pageInset)
                    .padding(.top, Theme.pageTop)
                    .padding(.bottom, 48)
                    .frame(maxWidth: 980, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .background(Theme.well)
        .onChange(of: navigator.scope) { persona = .all }
        .sheet(item: $creating) { client in
            ClientEditor(client: client, isNew: true, hasFolder: true) { saved in
                if let made = NewClient.make(saved, library: library, scope: navigator.scope, failure: { problem = $0 }) {
                    navigator.go(.client(made.id))
                }
            }
        }
        .alert("Couldn't save the customer", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK") { problem = nil }
        } message: {
            Text(problem ?? "")
        }
    }

    private func clearFilters() {
        persona = .all
        category = nil
        search = ""
    }

    /// A client opens under the persona that owns it (its page reads it there); a buyer under the persona on screen.
    @ViewBuilder private func row(_ item: CustomerListing) -> some View {
        let personas = personaLine(item)
        if !item.isBuyer, let client = library.allClients.first(where: { $0.id == item.entry.customer.id }) {
            ClientRow(client: client, galleries: library.galleries(of: client), documents: library.documents(for: client), personas: personas) {
                navigator.go(.client(client.id), scope: item.primary ?? navigator.scope)
            }
            .navigationTag("row.client")
        } else if let buyer = library.licences.buyer(item.entry.customer.id) {
            BuyerRow(buyer: buyer, licences: library.licences.uses(ofBuyer: buyer.id), personas: personas) { navigator.go(.client(buyer.id)) }
        }
    }

    /// "Intrepid Libertine · also Dinidh O'Brien Photography": the owner first; nil for a buyer (no persona).
    private func personaLine(_ item: CustomerListing) -> String? {
        guard let primary = item.primary else { return nil }
        let others = item.others.map(name)
        return ([name(primary)] + (others.isEmpty ? [] : ["also " + others.joined(separator: ", ")])).joined(separator: " · ")
    }

    private func name(_ scope: PersonaScope) -> String {
        guard case let .persona(id) = scope else { return "Unassigned" }
        return library.personas.persona(id).map { $0.name.isEmpty ? "Untitled" : $0.name } ?? "Unassigned"
    }

    private var personaLabel: String {
        switch persona {
        case .onScreen: name(navigator.scope)
        case .all: "All personas"
        case let .only(scope): name(scope)
        }
    }

    /// FBB1: Persona (with All personas) and Category; the top bar's search does the rest.
    private var filterRow: some View {
        HStack(spacing: density.filterSpacing) {
            filterMenu(personaLabel, systemImage: "person.crop.square", active: persona != .all,
                       help: "Show this persona's customers, another persona's, or every persona's (each customer once)") {
                Picker("Persona", selection: $persona) {
                    Text("All personas").tag(PersonaFilter.all)
                    Divider()
                    ForEach(library.visiblePersonas) { p in
                        let scope = PersonaScope.persona(p.id)
                        Text(p.name.isEmpty ? "Untitled" : p.name).tag(scope == navigator.scope ? PersonaFilter.onScreen : .only(scope))
                    }
                    if navigator.scope == .unassigned { Text("Unassigned").tag(PersonaFilter.onScreen) }
                }
            }
            filterMenu(category?.label ?? "All categories", systemImage: "square.grid.2x2", active: category != nil,
                       help: "Show only clients, buyers, agencies or free sites") {
                Picker("Category", selection: $category) {
                    Text("All categories").tag(CustomerCategory?.none)
                    Divider()
                    ForEach(CustomerCategory.allCases) { Text($0.label).tag(CustomerCategory?.some($0)) }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.bottom, 6)
    }

    private func filterMenu(_ title: String, systemImage: String, active: Bool, help: String,
                            @ViewBuilder content: () -> some View) -> some View {
        Menu {
            content().pickerStyle(.inline).labelsHidden()
        } label: {
            Label(title, systemImage: systemImage)
        }
        .menuStyle(.button)
        .buttonStyle(.bordered)
        .densityControl()
        .tint(active ? Theme.accent : nil)
        .fixedSize()
        .help(help)
    }

    /// Add Customer (CU2): every category gets a folder of its own in this persona's Clients folder.
    private var addMenu: some View {
        Menu {
            ForEach(CustomerCategory.allCases) { category in
                Button("\(category.label)\u{2026}") {
                    var client = Client(name: "")
                    client.category = category
                    creating = client
                }
            }
        } label: {
            Label("Add Customer", systemImage: "plus").padding(.horizontal, 2)
        }
        .fixedSize()
        .glitchyButton()
        .disabled(navigator.personaID == nil)
        .help(navigator.personaID == nil ? "Choose a persona to add a customer to its Clients folder"
                                         : "Add a customer, with a folder of their own in this persona's Clients folder")
    }

    private func header(count: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("Customers").font(Theme.TypeScale.pageTitle)
                Text(count == 1 ? "1 customer" : "\(count) customers").font(Theme.TypeScale.body).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                if let folder = library.clientsFolder(for: navigator.scope) {
                    Button { NSWorkspace.shared.activateFileViewerSelecting([folder]) } label: {
                        Label(folder.lastPathComponent, systemImage: "folder").lineLimit(1)
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary).font(Theme.TypeScale.caption)
                    .help("Show this persona's Clients folder in Finder: \(folder.path)")
                }
                addMenu
            }
            Text("Every customer has a Finder folder, with their documents inside. Clients only named in a gallery show here too, as do customers from before folders (kept with the licences) until they are given one.")
                .font(Theme.TypeScale.caption).foregroundStyle(.secondary)
            if let note = library.licences.problem {
                Text(note).font(Theme.TypeScale.caption).foregroundStyle(Theme.warning)
            }
            // Alpha 55: a client folder whose client.json hasn't come down from iCloud yet, named, never left out silently.
            ForEach(library.downloadingClients, id: \.self) { folder in
                Text("\(folder.lastPathComponent): downloading from iCloud\u{2026}")
                    .font(Theme.TypeScale.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.bottom, 12)
    }
}

/// Making a client folder from a sheet: asks for the persona's Clients folder the first time.
@MainActor
enum NewClient {
    /// The made client, or nil when the user cancelled or something failed (then `failure` gets the message).
    static func make(_ client: Client, library: Library, scope: PersonaScope, failure: (String) -> Void = { _ in }) -> Client? {
        guard case let .persona(persona) = scope, let folder = ClientsFolder.ensure(for: persona, library: library) else { return nil }
        var record = client
        record.id = library.newClientID(for: client.name)
        do {
            return try library.createClient(record, persona: persona, in: folder)
        } catch {
            failure(error.localizedDescription)
            return nil
        }
    }
}

/// Choosing a persona's Clients and Templates folders. Only the choice is saved; nothing in the folder is changed.
@MainActor
enum ClientsFolder {
    static func choose(message: String, prompt: String, from start: URL? = nil) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = start
        panel.prompt = prompt
        panel.message = message
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// The persona's Clients folder, asking for one when none is set (or it has gone) and saving the answer.
    static func ensure(for persona: String, library: Library) -> URL? {
        guard var record = library.personas.persona(persona) else { return nil }
        if let ref = record.clientsFolder, ref.exists { return ref.url }
        let name = record.name.isEmpty ? "this persona" : record.name
        guard let url = choose(message: "Choose the Clients folder for \(name). Each client gets a folder of their own inside it; nothing already there is moved or changed.",
                               prompt: "Use as Clients Folder") else { return nil }
        record.clientsFolder = FolderRef(url)
        library.personas.update(record)
        Task { await library.clientsFolderChanged() }
        return url
    }
}

private struct ClientRow: View {
    let client: Client
    let galleries: [Gallery]
    let documents: [ClientDocument]
    /// FBB1: the persona that owns it, then the others it touches.
    var personas: String?
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: open) {
            HStack(alignment: .center, spacing: 14) {
                Avatar(name: client.name)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(client.name).font(Theme.TypeScale.headline).lineLimit(1)
                        CategoryChip(category: client.category)
                        if client.folder == nil {
                            Text("No folder").font(.system(size: 10.5, weight: .medium)).foregroundStyle(.secondary)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Theme.raised, in: RoundedRectangle(cornerRadius: ChromeStyle.chipCorner, style: .continuous))
                                .help("Only named in a gallery's settings. Open to create a client folder.")
                        }
                    }
                    Text(detail).font(Theme.TypeScale.caption).foregroundStyle(.secondary).lineLimit(1)
                    if let personas {
                        Label(personas, systemImage: "person.crop.square").font(Theme.TypeScale.caption).foregroundStyle(.tertiary).lineLimit(1)
                    }
                }
                .layoutPriority(1)
                Spacer(minLength: 12)
                DocumentSummary(documents: documents, hasFolder: client.folder != nil)
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(hovering ? Theme.tileHover : Theme.card, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).strokeBorder(Theme.hairline))
            .contentShape(Rectangle())
        }
        .buttonStyle(CardButtonStyle())
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .help("Open \(client.name)")
    }

    private var detail: String {
        let count = galleries.isEmpty ? "no galleries yet" : galleries.count == 1 ? "1 gallery" : "\(galleries.count) galleries"
        return ([client.email] .filter { !$0.isEmpty } + [count]).joined(separator: " · ")
    }
}

/// How a client's documents stand, as a few coloured counts: "1 signed · 2 sent".
struct DocumentSummary: View {
    let documents: [ClientDocument]
    let hasFolder: Bool

    var body: some View {
        let counts = DocumentStatus.allCases.compactMap { status -> (DocumentStatus, Int)? in
            let n = documents.filter { $0.status(on: .now) == status }.count
            return n > 0 ? (status, n) : nil
        }
        HStack(spacing: 10) {
            if counts.isEmpty {
                Text(hasFolder ? "No documents" : "").font(Theme.TypeScale.caption).foregroundStyle(.tertiary)
            }
            ForEach(counts, id: \.0) { status, n in
                Label { Text("\(n) \(status.label.lowercased())").monospacedDigit() } icon: {
                    Image(systemName: RequirementStatus(status).symbol)
                }
                .font(Theme.TypeScale.caption)
                .foregroundStyle(Theme.colour(for: RequirementStatus(status)))
                .labelStyle(.titleAndIcon)
            }
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

/// A client's details, new or edited. Phone and CRM slug live only in client.json, so they show for clients with a
/// folder (or about to have one).
struct ClientEditor: View {
    @State var client: Client
    let isNew: Bool
    var hasFolder = false
    /// LIC3: Remove… for a client with a folder.
    var removal: CustomerRemoval?
    let onSave: (Client) -> Void
    @Environment(\.dismiss) private var dismiss

    private var trimmedName: String { client.name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(isNew ? "New Client" : "Edit Client").font(Theme.TypeScale.sheetTitle)
                Text(subtitle).font(Theme.TypeScale.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding([.horizontal, .top], 20)
            Form {
                TextField("Name", text: $client.name, prompt: Text("Anna Ferreira, or a company"))
                TextField("Email", text: $client.email, prompt: Text("Optional"))
                if hasFolder {
                    TextField("Phone", text: $client.phone, prompt: Text("Optional"))
                }
                TextField("Notes", text: $client.notes, prompt: Text("Optional, for you only"), axis: .vertical)
                    .lineLimit(3...6)
                if hasFolder {
                    TextField("CRM slug", text: $client.crmSlug, prompt: Text("Optional, e.g. anna-ferreira"))
                        .help("A reference to this person in your CRM. Nothing is read from or written to it.")
                    CategoryPicker(category: $client.category, choices: CustomerCategory.allCases)
                    RoyaltyFreeToggle(category: client.category, isOn: $client.rfExcludesFreeSites)
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            HStack {
                if let removal { RemoveCustomerButton(name: client.name, removal: removal) { dismiss() } } else {
                    Text(hasFolder ? "Saved in the client's client.json." : "Not linked to any other address book.")
                        .font(Theme.TypeScale.small).foregroundStyle(.tertiary)
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isNew ? "Add Client" : "Save") {
                    var saved = client
                    saved.name = trimmedName
                    saved.email = saved.email.trimmingCharacters(in: .whitespacesAndNewlines)
                    saved.phone = saved.phone.trimmingCharacters(in: .whitespacesAndNewlines)
                    saved.notes = saved.notes.trimmingCharacters(in: .whitespacesAndNewlines)
                    saved.crmSlug = Gallery.slugify(saved.crmSlug)
                    onSave(saved)
                    dismiss()
                }
                .glitchyButton().keyboardShortcut(.defaultAction)
                .disabled(trimmedName.isEmpty)
            }
            .padding(20)
        }
        .frame(width: 460)
    }

    private var subtitle: String {
        switch (isNew, hasFolder) {
        case (true, true): "Gets a folder of their own in this persona's Clients folder, for their documents."
        case (true, false): "The person or organisation this gallery is for."
        case (false, true): "Saved in their folder and in every gallery for this client."
        case (false, false): "Saved into every gallery for this client."
        }
    }
}

/// CU1: a customer's category, as a quiet chip beside its name.
struct CategoryChip: View {
    let category: CustomerCategory

    var body: some View {
        Text(category.label).font(.system(size: 10.5, weight: .medium)).foregroundStyle(.secondary)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: ChromeStyle.chipCorner, style: .continuous))
    }
}

/// CU1: the one category picker, in the client, buyer and licence sheets (it replaced EX1's Exclusive agency switch).
struct CategoryPicker: View {
    @Binding var category: CustomerCategory
    let choices: [CustomerCategory]

    var body: some View {
        Picker("Category", selection: $category) {
            ForEach(choices.contains(category) ? choices : choices + [category]) { Text($0.label).tag($0) }
        }
        .help(help)
    }

    private var help: String {
        switch category {
        case .exclusiveAgency: LicenceWords.exclusiveAgencyHelp
        case .freeSite: "A site that gives photos away for good (Pexels, say): once a photo is licensed to it, it can never be licensed to an exclusive agency."
        default: "What kind of customer this is."
        }
    }
}

/// AG1: `rfExcludesFreeSites` as a switch, for agencies (and wherever it is already on). FU1: also in the licence sheet's New Customer.
struct RoyaltyFreeToggle: View {
    let category: CustomerCategory
    @Binding var isOn: Bool

    var body: some View {
        if isOn || category == .agency || category == .exclusiveAgency {
            Toggle(LicenceWords.rfExcludesFreeSites, isOn: $isOn).help(LicenceWords.rfExcludesFreeSitesHelp)
        }
    }
}

private struct BuyerRow: View {
    let buyer: LicenceFile.Buyer
    let licences: Int
    /// FBB1: the persona that owns it, then the others it touches.
    var personas: String?
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: open) {
            HStack(alignment: .center, spacing: 14) {
                Avatar(name: buyer.name)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(buyer.name).font(Theme.TypeScale.headline).lineLimit(1)
                        CategoryChip(category: buyer.category)
                    }
                    Text(detail).font(Theme.TypeScale.caption).foregroundStyle(.secondary).lineLimit(1)
                    if let personas {
                        Label(personas, systemImage: "person.crop.square").font(Theme.TypeScale.caption).foregroundStyle(.tertiary).lineLimit(1)
                    }
                }
                .layoutPriority(1)
                Spacer(minLength: 12)
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(hovering ? Theme.tileHover : Theme.card, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).strokeBorder(Theme.hairline))
            .contentShape(Rectangle())
        }
        .buttonStyle(CardButtonStyle())
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .help("Open \(buyer.name)")
    }

    private var detail: String {
        let count = licences == 0 ? "no licences yet" : licences == 1 ? "1 licence" : "\(licences) licences"
        return ([buyer.email, buyer.source].filter { !$0.isEmpty } + [count]).joined(separator: " · ")
    }
}

/// CU1: a customer with no folder (a buyer in licences.json), new or edited.
struct BuyerEditor: View {
    @State var buyer: LicenceFile.Buyer
    let isNew: Bool
    /// LIC3: Remove… for a customer kept only in licences.json.
    var removal: CustomerRemoval?
    let onSave: (LicenceFile.Buyer) -> Void
    @Environment(\.dismiss) private var dismiss

    private var trimmedName: String { buyer.name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(isNew ? "New Customer" : "Edit Customer").font(Theme.TypeScale.sheetTitle)
                Text("Kept with the licences (licences.json), with no folder.").font(Theme.TypeScale.caption).foregroundStyle(.secondary)
            }
            .padding([.horizontal, .top], 20)
            Form {
                TextField("Name", text: $buyer.name, prompt: Text("A person, an agency or a site"))
                CategoryPicker(category: $buyer.category, choices: CustomerCategory.withoutFolder)
                RoyaltyFreeToggle(category: buyer.category, isOn: $buyer.rfExcludesFreeSites)
                TextField("Email", text: $buyer.email, prompt: Text("Optional"))
                TextField("Where from", text: $buyer.source, prompt: Text("Optional: a shop or channel"))
                TextField("Notes", text: $buyer.notes, prompt: Text("Optional, for you only"), axis: .vertical)
                    .lineLimit(3...6)
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            HStack {
                if let removal { RemoveCustomerButton(name: buyer.name, removal: removal) { dismiss() } }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isNew ? "Add Customer" : "Save") {
                    var saved = buyer
                    for field in [\LicenceFile.Buyer.name, \.email, \.source, \.notes] {
                        saved[keyPath: field] = saved[keyPath: field].trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    onSave(saved)
                    dismiss()
                }
                .glitchyButton().keyboardShortcut(.defaultAction)
                .disabled(trimmedName.isEmpty)
            }
            .padding(20)
        }
        .frame(width: 460)
    }
}

/// LIC3: what Remove… on a customer's Edit sheet does: refused with a plain reason while something names the
/// customer, else confirmed, naming what happens, before `perform`.
struct CustomerRemoval {
    var refusal: String?
    var consequence: String
    var perform: () -> Void
}

struct RemoveCustomerButton: View {
    let name: String
    let removal: CustomerRemoval
    let done: () -> Void
    @State private var confirming = false
    @State private var refused = false

    var body: some View {
        Button("Remove…", role: .destructive) { if removal.refusal == nil { confirming = true } else { refused = true } }
            .help("Remove \(name) from your customers")
            .confirmationDialog("Remove \(name)?", isPresented: $confirming) {
                Button("Remove", role: .destructive) {
                    removal.perform()
                    done()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(removal.consequence)
            }
            .alert("\(name) can't be removed", isPresented: $refused) {
                Button("OK") {}
            } message: {
                Text(removal.refusal ?? "")
            }
    }
}
