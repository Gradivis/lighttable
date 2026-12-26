//
//  ClientPage.swift
//  LightTable
//
//  One client: their details, their galleries for this persona, and their documents (PDFs in the client folder's
//  documents/, listed in documents.json). Adding a PDF, by choosing or dropping it, copies it in and leaves the
//  original alone; New from Template copies a PDF from the persona's Templates folder. Removing an entry leaves its
//  file in place; the file goes to the Trash only from its own menu item, after a confirmation. A client only named
//  in galleries is offered a folder of their own, made without changing any gallery.
//  CU2: every customer opens this page, a buyer kept in licences.json too (with Make Folder),
//  sections in CustomerPageSection's order, with the customer's licensed photos (read-only) when it has any.
//

import SwiftUI
import UniformTypeIdentifiers

struct ClientPage: View {
    @Bindable var library: Library
    @Bindable var navigator: Navigator
    let clientID: String
    @State private var editing = false
    @State private var problem: String?
    @State private var publishing = false
    @State private var editingBuyer: LicenceFile.Buyer?
    @State private var reassigning: PersonaChoice?
    @State private var movingClient: PersonaChoice?

    var body: some View {
        VStack(spacing: 0) {
            // CU2: the id may be a buyer's (a customer kept in licences.json), or a buyer's since given a folder.
            if let client = library.client(clientID, in: navigator.scope) ?? library.client(fromBuyer: clientID) {
                let photos = library.licences.photos(licensedTo: client.licenceCustomers)
                page {
                    header(client)
                    ForEach(CustomerPageSection.order(isClient: true, hasFolder: client.folder != nil, hasLicences: !photos.isEmpty), id: \.self) { section in
                        switch section {
                        case .noFolder: noFolder(client)
                        case .clientPage: ClientHubSection(library: library, client: client, scope: navigator.scope, problem: $problem)
                        case .licences: licencesSection(photos)
                        case .documents:
                            DocumentsSection(library: library, client: client, scope: navigator.scope,
                                             galleries: library.galleries(in: navigator.scope).filter { $0.client?.id == client.id },
                                             problem: $problem)
                        case .galleries: galleries(client)
                        case .makeFolder: EmptyView()
                        }
                    }
                    // EXP1: the customer's export requirements, its export preset (client.json; a buyer's until set here).
                    if let folder = client.folder {
                        ExportPresetCard(name: client.name,
                                         target: client.exportTarget ?? client.fromBuyer.flatMap { library.licences.buyer($0)?.exportTarget },
                                         owner: .client(folder: folder)) { await library.saveExportTarget($0, for: .client(folder: folder)) }
                    }
                }
                .sheet(isPresented: $editing) {
                    ClientEditor(client: client, isNew: false, hasFolder: client.folder != nil,
                                 removal: client.folder == nil ? nil : CustomerRemoval(
                                     refusal: library.removalRefusal(client: client), consequence: library.removalConsequence(client: client)) {
                                         if let refused = library.remove(client: client) { problem = refused } else { navigator.go(.clients) }
                                     }) { library.update($0, in: navigator.scope) }
                }
                .sheet(isPresented: $publishing) { ClientHubSheet(library: library, client: client, scope: navigator.scope).navigationTag("sheet.clientPublish") }
            } else if let buyer = library.licences.buyer(clientID) {
                let photos = library.licences.photos(licensedTo: [LicenceCustomer(kind: LicenceCustomer.buyer, id: buyer.id)])
                page {
                    buyerHeader(buyer)
                    ForEach(CustomerPageSection.order(isClient: false, hasFolder: false, hasLicences: !photos.isEmpty), id: \.self) { section in
                        if section == .makeFolder { makeFolder(buyer) }
                        if section == .licences { licencesSection(photos) }
                    }
                    ExportPresetCard(name: buyer.name, target: buyer.exportTarget, owner: .buyer(id: buyer.id), enabled: library.licences.writable) {
                        await library.saveExportTarget($0, for: .buyer(id: buyer.id))
                    }
                }
                .sheet(item: $editingBuyer) { buyer in
                    BuyerEditor(buyer: buyer, isNew: false, removal: CustomerRemoval(
                        refusal: library.removalRefusal(buyer: buyer.id), consequence: Library.buyerRemovalConsequence) {
                            Task {
                                if let refused = await library.remove(buyer: buyer.id) { problem = refused } else { navigator.go(.clients) }
                            }
                        }) { saved in
                        Task { problem = await library.changeLicences(.saveBuyer(saved)) }
                    }
                }
            } else {
                ContentUnavailableView {
                    Label("Client not found", systemImage: "person.crop.circle.badge.questionmark")
                } description: {
                    Text("No folder in this persona's Clients folder and no gallery names this client any more.")
                } actions: {
                    Button("All Customers") { navigator.go(.clients) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Theme.well)
        .alert("Couldn't do that", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK") { problem = nil }
        } message: {
            Text(problem ?? "")
        }
    }

    /// LIC3: a licensed photo opens where a found final does (or, outside every photoshoot and gallery, in the Finder).
    private func licencesSection(_ photos: [CustomerPhoto]) -> some View {
        CustomerLicencesSection(photos: photos, shoots: library.photoshoots, clients: library.allClients) { url in
            if let place = library.opening(photo: url) { library.go(to: place, with: navigator) } else {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        }
    }

    private func page(@ViewBuilder _ content: () -> some View) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) { content() }
                .padding(.horizontal, Theme.pageInset)
                .padding(.top, Theme.pageTop)
                .padding(.bottom, 48)
                .frame(maxWidth: 980, alignment: .leading)
                .frame(maxWidth: .infinity)
        }
    }

    /// CU2: a customer kept only in licences.json (from before every customer had a folder).
    private func buyerHeader(_ buyer: LicenceFile.Buyer) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Avatar(name: buyer.name).scaleEffect(1.25).frame(width: 48, height: 48)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(buyer.name).font(Theme.TypeScale.pageTitle).lineLimit(2)
                    CategoryChip(category: buyer.category)
                }
                let contact = [buyer.email, buyer.source].filter { !$0.isEmpty }
                if !contact.isEmpty {
                    Text(contact.joined(separator: " · ")).font(Theme.TypeScale.body).foregroundStyle(.secondary).textSelection(.enabled)
                }
                if !buyer.notes.isEmpty {
                    Text(buyer.notes).font(Theme.TypeScale.body).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true).padding(.top, 2)
                }
            }
            Spacer(minLength: 12)
            personaMenu(buyer)
            Button("Edit…") { editingBuyer = buyer }
                .disabled(!library.licences.writable)
                .help("Edit \(buyer.name)'s details, kept with the licences")
        }
    }

    /// 207-C: move a customer kept in licences.json to another persona, or to none; asks first, changes only `persona`.
    private func personaMenu(_ buyer: LicenceFile.Buyer) -> some View {
        let current = buyer.persona
        return Menu {
            ForEach(library.visiblePersonas) { p in
                Button((p.name.isEmpty ? "Untitled" : p.name) + (p.id == current ? " \u{2713}" : "")) {
                    if p.id != current { reassigning = PersonaChoice(persona: p.id, name: p.name.isEmpty ? "Untitled" : p.name) }
                }
            }
            Divider()
            Button("No persona" + (current == nil ? " \u{2713}" : "")) {
                if current != nil { reassigning = PersonaChoice(persona: nil, name: "No persona") }
            }
        } label: {
            Label("Persona", systemImage: "person.crop.square")
        }
        .menuStyle(.button)
        .fixedSize()
        .disabled(!library.licences.writable)
        .help("Move \(buyer.name) to another persona")
        .confirmationDialog("Move \(buyer.name)?", isPresented: Binding(get: { reassigning != nil }, set: { if !$0 { reassigning = nil } }),
                            presenting: reassigning) { choice in
            Button(choice.persona == nil ? "Show Under Every Persona" : "Move to \(choice.name)") {
                var moved = buyer
                moved.persona = choice.persona
                Task { problem = await library.changeLicences(.saveBuyer(moved)) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { choice in
            Text(choice.persona == nil ? "\(buyer.name) will be listed under every persona. Their licences and documents stay as they are."
                                       : "\(buyer.name) will be listed under \(choice.name). Their licences and documents stay as they are.")
        }
    }

    /// CU2: a buyer is given a folder only from this button, never by itself. Its licences stay as they are: the new
    /// client.json names the buyer (`fromBuyer`), so they read as the client's.
    private func makeFolder(_ buyer: LicenceFile.Buyer) -> some View {
        Card {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "folder.badge.plus").font(.system(size: 20, weight: .light)).foregroundStyle(Theme.accent).frame(width: 28)
                VStack(alignment: .leading, spacing: 4) {
                    Text("No folder yet").font(Theme.TypeScale.headline)
                    Text(navigator.personaID == nil
                         ? "Choose a persona to make a folder for this customer in its Clients folder."
                         : "Make a folder for this customer in this persona's Clients folder, for documents, galleries and a client page. Their name, email, category and notes are copied in; their licences stay theirs.")
                        .font(Theme.TypeScale.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                Button("Make Folder") {
                    guard case let .persona(persona) = navigator.scope, let folder = ClientsFolder.ensure(for: persona, library: library) else { return }
                    do {
                        navigator.go(.client(try library.makeFolder(for: buyer, persona: persona, in: folder).id))
                    } catch {
                        problem = error.localizedDescription
                    }
                }
                .disabled(navigator.personaID == nil)
                .help("Makes a folder for this customer in the persona's Clients folder, with a client.json")
            }
        }
    }

    private func header(_ client: Client) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Avatar(name: client.name).scaleEffect(1.25).frame(width: 48, height: 48)
            VStack(alignment: .leading, spacing: 5) {
                Text(client.name).font(Theme.TypeScale.pageTitle).lineLimit(2)
                let contact = [client.email, client.phone].filter { !$0.isEmpty }
                if !contact.isEmpty {
                    Text(contact.joined(separator: " · ")).font(Theme.TypeScale.body).foregroundStyle(.secondary).textSelection(.enabled)
                }
                if !client.notes.isEmpty {
                    Text(client.notes).font(Theme.TypeScale.body).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true).padding(.top, 2)
                }
                HStack(spacing: 14) {
                    if let folder = client.folder {
                        Button { NSWorkspace.shared.activateFileViewerSelecting([folder]) } label: {
                            Label(folder.lastPathComponent, systemImage: "folder")
                        }
                        .help("Show the client's folder in Finder: \(folder.path)")
                    }
                    if !client.crmSlug.isEmpty {
                        Label("CRM: \(client.crmSlug)", systemImage: "link")
                            .help("A reference only. Nothing is read from or written to the CRM.")
                    }
                    if let created = client.created {
                        Text("Since \(created.formatted(date: .abbreviated, time: .omitted))")
                    }
                }
                .buttonStyle(.plain)
                .font(Theme.TypeScale.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 4)
            }
            Spacer(minLength: 12)
            Button("Publish Client Page…") { publishing = true }
                .disabled(client.folder == nil)
                .help(client.folder == nil ? "Create the client's folder first" : "Publish \(client.name)'s client page to DEV")
                .navigationTag("clientPage.publish")
            if client.folder != nil { movePersonaMenu(client) }
            Button("Edit…") { editing = true }.help("Edit \(client.name)'s details")
        }
    }

    /// 209-P: move the client's folder to another persona's Clients folder; asks first, naming the exact move.
    private func movePersonaMenu(_ client: Client) -> some View {
        let choice = movingClient
        let plan = choice?.persona.map { library.clientMove(client, to: $0) }
        return Menu {
            ForEach(library.visiblePersonas.filter { $0.id != client.persona }) { p in
                Button("Move to \(p.name.isEmpty ? "Untitled" : p.name)…") {
                    movingClient = PersonaChoice(persona: p.id, name: p.name.isEmpty ? "Untitled" : p.name)
                }
            }
        } label: {
            Label("Persona", systemImage: "person.crop.square")
        }
        .fixedSize()
        .help("Move \(client.name)'s folder to another persona's Clients folder")
        .navigationTag("clientPage.movePersona")
        .confirmationDialog("Move \(client.name)'s folder?", isPresented: Binding(get: { movingClient != nil }, set: { if !$0 { movingClient = nil } }),
                            presenting: choice) { choice in
            if let move = plan?.move, let persona = choice.persona {
                Button("Move Folder to \(choice.name)") {
                    Task { problem = await library.moveClient(client, move, to: persona) }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { choice in
            Text(plan?.move?.question ?? plan?.refusal ?? "")
        }
    }

    private func noFolder(_ client: Client) -> some View {
        Card {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "folder.badge.plus").font(.system(size: 20, weight: .light)).foregroundStyle(Theme.accent).frame(width: 28)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Only named in a gallery").font(Theme.TypeScale.headline)
                    Text(navigator.personaID == nil
                         ? "Give this gallery a persona with a Clients folder to keep documents for this client."
                         : "Create a client folder to keep their documents. Their name, email and notes are copied in; no gallery is changed.")
                        .font(Theme.TypeScale.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                if case let .persona(persona) = navigator.scope {
                    Button("Create Client Folder") {
                        guard let folder = ClientsFolder.ensure(for: persona, library: library) else { return }
                        do { _ = try library.createFolder(for: client, persona: persona, in: folder) } catch { problem = error.localizedDescription }
                    }
                    .help("Makes a folder for this client in the persona's Clients folder, with a client.json")
                }
            }
        }
    }

    @ViewBuilder private func galleries(_ client: Client) -> some View {
        let list = library.galleries(in: navigator.scope).filter { $0.client?.id == client.id }
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(title: "Galleries", detail: list.isEmpty ? "None yet. Choose this client in a gallery's Settings." : "\(list.count)")
            if !list.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 14) {
                        ForEach(list) { gallery in
                            GalleryThumb(gallery: gallery, items: library.requirements(for: gallery)) {
                                navigator.go(.gallery(gallery.id, .photos))
                            }
                            .navigationTag("row.clientGallery")
                        }
                    }
                    .padding(.vertical, 4)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
    }
}

struct SectionTitle: View {
    let title: String
    var detail = ""

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title).font(.system(size: 18, weight: .semibold))
            Text(detail).font(Theme.TypeScale.caption).foregroundStyle(.secondary).lineLimit(1)
        }
    }
}

/// A gallery's cover, name and document chip, small, for a client's page.
private struct GalleryThumb: View {
    let gallery: Gallery
    let items: [RequirementItem]
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 7) {
                Color.clear.frame(width: 168, height: 112)
                    .overlay { if let cover = gallery.cover { Thumbnail(url: cover.url, fill: true) } else { Theme.raised } }
                    .clipShape(RoundedRectangle(cornerRadius: Theme.tileCorner, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: Theme.tileCorner, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Theme.tileCorner, style: .continuous).strokeBorder(Theme.hairline))
                    .shadow(color: .black.opacity(hovering ? 0.14 : 0.04), radius: hovering ? ChromeStyle.hoverShadowRadius : ChromeStyle.restShadowRadius, y: hovering ? 2 : 1)
                    .offset(y: hovering ? -1 : 0)
                HStack(spacing: 6) {
                    Text(gallery.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                    Spacer(minLength: 0)
                    RequirementsChip(items: items)
                }
                .frame(width: 168)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(CardButtonStyle())
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .help("Open \(gallery.name)")
    }
}

/// A gallery's required documents in one small chip: how many are signed, coloured by the worst of them.
struct RequirementsChip: View {
    let items: [RequirementItem]

    var body: some View {
        if let summary = Requirements.summary(items) {
            let colour = Theme.colour(for: summary.worst)
            HStack(spacing: 3) {
                Image(systemName: summary.worst == .signed ? "checkmark.seal.fill" : "doc.text").font(.system(size: 9.5, weight: .semibold))
                Text("\(summary.signed)/\(summary.total)").monospacedDigit()
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(colour)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(colour.opacity(summary.worst == .needed ? 0.1 : 0.13), in: RoundedRectangle(cornerRadius: ChromeStyle.chipCorner, style: .continuous))
            .fixedSize()
            .help("Documents: " + items.map { "\($0.label) \($0.status.label.lowercased())" }.joined(separator: ", "))
            .accessibilityLabel("Documents \(summary.signed) of \(summary.total) signed")
        }
    }
}

// MARK: Documents

enum StatusFilter: Hashable {
    case all
    case only(DocumentStatus)
}

struct DocumentsSection: View {
    let library: Library
    let client: Client
    let scope: PersonaScope
    let galleries: [Gallery]
    @Binding var problem: String?
    @State private var statusFilter = StatusFilter.all
    @State private var typeFilter: DocumentType?
    @State private var editing: ClientDocument?
    @State private var isNewEntry = false
    @State private var trashing: ClientDocument?
    @State private var dropping = false

    private var documents: [ClientDocument] { library.documents(for: client) }

    private var shown: [ClientDocument] {
        documents.filter { d in
            (typeFilter.map { d.type == $0 } ?? true) && { if case let .only(s) = statusFilter { return d.status(on: .now) == s }; return true }()
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                SectionTitle(title: "Documents", detail: documents.isEmpty ? "" : "\(documents.count)")
                Spacer(minLength: 8)
                addMenu
            }
            if !documents.isEmpty { filters }
            Group {
                if documents.isEmpty {
                    empty
                } else if shown.isEmpty {
                    Text("No documents match these filters.").font(Theme.TypeScale.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity).padding(.vertical, 28)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(shown.enumerated()), id: \.element.id) { index, document in
                            DocumentRow(document: document, url: client.folder.flatMap { DocumentStore.fileURL(document, in: $0) },
                                        change: { change($0) }, edit: { isNewEntry = false; editing = document },
                                        attach: { attach(to: document) },
                                        remove: { run { try library.removeEntry(document, for: client) } },
                                        trash: { trashing = document })
                            if index < shown.count - 1 { Divider().padding(.leading, 54) }
                        }
                    }
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).strokeBorder(Theme.hairline))
                }
            }
            .overlay {
                if dropping {
                    RoundedRectangle(cornerRadius: Theme.corner, style: .continuous)
                        .strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                        .background(Theme.accent.opacity(0.06), in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
                        .allowsHitTesting(false)
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                let pdfs = urls.filter { $0.pathExtension.lowercased() == "pdf" }
                guard !pdfs.isEmpty else { return false }
                run { try library.addDocuments(from: pdfs, for: client) }
                return true
            } isTargeted: { dropping = $0 }
            Text("PDFs are copied into \(client.folder?.lastPathComponent ?? "the client")/documents; the originals stay where they are. Drop PDFs here to add them.")
                .font(Theme.TypeScale.small).foregroundStyle(.tertiary)
        }
        .sheet(item: $editing) { document in
            DocumentEditor(document: document, isNew: isNewEntry, galleries: galleries) { saved in
                run {
                    if isNewEntry { try library.addDocument(saved, for: client) } else { try library.changeDocument(saved, for: client) }
                }
            }
        }
        .confirmationDialog("Move \u{201C}\(trashing?.file ?? "")\u{201D} to the Trash?", isPresented: Binding(get: { trashing != nil }, set: { if !$0 { trashing = nil } })) {
            Button("Move to Trash", role: .destructive) {
                if let document = trashing { run { try library.trashFile(of: document, for: client) } }
                trashing = nil
            }
            Button("Cancel", role: .cancel) { trashing = nil }
        } message: {
            Text("The entry stays on the list with no file. You can put the file back from the Trash in Finder.")
        }
    }

    private var addMenu: some View {
        HStack(spacing: 8) {
            Menu {
                let templates = library.templatesFolder(for: scope).map(DocumentStore.templates(in:)) ?? []
                if templates.isEmpty {
                    Text(library.templatesFolder(for: scope) == nil ? "No Templates folder chosen" : "No PDFs in the Templates folder")
                } else {
                    ForEach(templates, id: \.self) { template in
                        Menu(DocumentStore.title(for: template.lastPathComponent)) {
                            Button("Add as Needed") { run { try library.addDocuments(from: [template], for: client, status: .needed) } }
                            Button("Add as Sent") { run { try library.addDocuments(from: [template], for: client, status: .sent) } }
                        }
                    }
                }
                Divider()
                Button(library.templatesFolder(for: scope) == nil ? "Choose Templates Folder…" : "Change Templates Folder…", action: chooseTemplates)
                    .disabled(scope == .unassigned)
            } label: {
                Label("From Template", systemImage: "doc.on.doc")
            }
            .fixedSize()
            .help("Copy a PDF from this persona's Templates folder into the client's documents")
            NewContractMenu(library: library, client: client, problem: $problem)
            Menu {
                Button("Add PDF…") { attach(to: nil) }
                Button("Add Placeholder…") {
                    isNewEntry = true
                    editing = ClientDocument(type: .contract, title: "")
                }
            } label: {
                Label("Add", systemImage: "plus")
            } primaryAction: {
                attach(to: nil)
            }
            .fixedSize()
            .help("Add a PDF (copied in), or a placeholder for something still needed")
        }
        .controlSize(.small)
    }

    private var filters: some View {
        HStack(spacing: 6) {
            TagChip(label: "All", count: documents.count, selected: statusFilter == .all) { statusFilter = .all }
            ForEach(DocumentStatus.allCases) { status in
                let n = documents.filter { $0.status(on: .now) == status }.count
                if n > 0 || statusFilter == .only(status) {
                    TagChip(label: status.label, count: n, selected: statusFilter == .only(status)) {
                        statusFilter = statusFilter == .only(status) ? .all : .only(status)
                    }
                }
            }
            Rectangle().fill(Theme.hairline).frame(width: 1, height: 16).padding(.horizontal, 4)
            Menu {
                Picker("Type", selection: $typeFilter) {
                    Text("All types").tag(DocumentType?.none)
                    Divider()
                    ForEach(DocumentType.allCases) { Text($0.label).tag(DocumentType?.some($0)) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                Label(typeFilter?.label ?? "All types", systemImage: "line.3.horizontal.decrease")
            }
            .menuStyle(.button)
            .buttonStyle(.bordered)
            .controlSize(.small)
            .tint(typeFilter == nil ? nil : Theme.accent)
            .fixedSize()
            .help("Show one type of document")
            Spacer(minLength: 0)
        }
    }

    private var empty: some View {
        VStack(spacing: 10) {
            Image(systemName: "doc.badge.plus").font(.system(size: 26, weight: .light)).foregroundStyle(.tertiary)
            Text("No documents yet").font(Theme.TypeScale.headline)
            Text("Add a contract, release or consent as a PDF, or a placeholder for one still needed.")
                .font(Theme.TypeScale.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            HStack {
                Button("Add PDF…") { attach(to: nil) }
                Button("Add Placeholder…") { isNewEntry = true; editing = ClientDocument(type: .contract, title: "") }
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 30)
        .background(Theme.card.opacity(0.6), in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous)
            .strokeBorder(Color.primary.opacity(0.14), style: StrokeStyle(lineWidth: 1.2, dash: [6, 5])))
    }

    private func run(_ action: () throws -> Void) {
        do { try action() } catch { problem = error.localizedDescription }
    }

    private func change(_ document: ClientDocument) { run { try library.changeDocument(document, for: client) } }

    /// Asks for PDFs and copies them in: as new entries, or as the file of an entry that has none.
    private func attach(to document: ClientDocument?) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = document == nil
        panel.prompt = "Add"
        panel.message = "LightTable copies the PDF into the client's documents folder. The original stays where it is."
        guard panel.runModal() == .OK, !panel.urls.isEmpty, client.folder != nil else { return }
        run {
            if let document {
                try library.attachFile(panel.urls[0], to: document, for: client)
            } else {
                try library.addDocuments(from: panel.urls, for: client)
            }
        }
    }

    private func chooseTemplates() {
        guard case let .persona(id) = scope, var persona = library.personas.persona(id),
              let url = ClientsFolder.choose(message: "Choose the Templates folder for \(persona.name): the PDFs in it are offered when adding a document.",
                                             prompt: "Use as Templates Folder", from: persona.templatesFolder?.url) else { return }
        persona.templatesFolder = FolderRef(url)
        library.personas.update(persona)
    }
}

private struct DocumentRow: View {
    let document: ClientDocument
    let url: URL?
    let change: (ClientDocument) -> Void
    let edit: () -> Void
    let attach: () -> Void
    let remove: () -> Void
    let trash: () -> Void
    @State private var hovering = false

    var body: some View {
        let status = document.status(on: .now)
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: document.type.symbol).font(.system(size: 15, weight: .regular)).foregroundStyle(.secondary)
                .frame(width: 30, height: 30).background(Theme.raised.opacity(0.7), in: RoundedRectangle(cornerRadius: ChromeStyle.corner, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(document.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    if let gallery = document.gallery {
                        Text(gallery).font(.system(size: 10, weight: .medium, design: .monospaced)).foregroundStyle(.secondary)
                            .padding(.horizontal, 5).padding(.vertical, 1).background(Theme.raised, in: RoundedRectangle(cornerRadius: ChromeStyle.chipCorner, style: .continuous))
                            .help("Applies to gallery \(gallery) only")
                    }
                }
                Text(detail).font(Theme.TypeScale.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .layoutPriority(1)
            Spacer(minLength: 8)
            Menu {
                Picker("Status", selection: Binding(get: { document.status }, set: { new in
                    var changed = document
                    changed.set(new)
                    change(changed)
                })) {
                    ForEach(DocumentStatus.allCases) { Label($0.label, systemImage: RequirementStatus($0).symbol).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                RequirementBadge(status: RequirementStatus(status))
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(status == .expired && document.status != .expired ? "Past its expiry date. Click to change the status." : "Change the status")
            Menu {
                if let url {
                    Button("Open") { NSWorkspace.shared.open(url) }
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                } else {
                    Button("Attach PDF…", action: attach)
                }
                Button("Edit Details…", action: edit)
                Divider()
                Button("Remove from List", action: remove)
                if url != nil {
                    Button("Move PDF to Trash…", role: .destructive, action: trash)
                }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 12, weight: .semibold)).frame(width: 26, height: 24)
            }
            .menuStyle(.button)
            .buttonStyle(QuietButtonStyle())
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Open, edit or remove")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(hovering ? Theme.tileHover.opacity(0.6) : .clear)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .onTapGesture(count: 2) { if let url { NSWorkspace.shared.open(url) } else { edit() } }
        .contextMenu {
            if let url { Button("Open") { NSWorkspace.shared.open(url) }; Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) } }
            Button("Edit Details…", action: edit)
            Button("Remove from List", action: remove)
        }
    }

    private var detail: String {
        var parts = [document.type.label]
        let f = Date.FormatStyle(date: .abbreviated, time: .omitted)
        if let d = document.signed { parts.append("signed \(d.formatted(f))") } else if let d = document.sent { parts.append("sent \(d.formatted(f))") }
        if let d = document.expires { parts.append((d < Calendar.current.startOfDay(for: .now) ? "expired " : "expires ") + d.formatted(f)) }
        parts.append(document.file ?? "no file yet")
        return parts.joined(separator: " · ")
    }
}

/// A document's details: title, type, status, dates and the gallery it applies to.
struct DocumentEditor: View {
    @State var document: ClientDocument
    let isNew: Bool
    let galleries: [Gallery]
    let onSave: (ClientDocument) -> Void
    @Environment(\.dismiss) private var dismiss
    private let original: ClientDocument

    init(document: ClientDocument, isNew: Bool, galleries: [Gallery], onSave: @escaping (ClientDocument) -> Void) {
        _document = State(initialValue: document)
        original = document
        self.isNew = isNew
        self.galleries = galleries
        self.onSave = onSave
    }


    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(isNew ? "New Placeholder" : "Document Details").font(Theme.TypeScale.sheetTitle)
                Text(isNew ? "Something you still need from this client, with no file yet. Attach the PDF when it comes in."
                           : document.file.map { "The PDF is \($0). Changing these details never changes the file." } ?? "No file yet.")
                    .font(Theme.TypeScale.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding([.horizontal, .top], 20)
            Form {
                TextField("Title", text: $document.title, prompt: Text(document.type.label))
                Picker("Type", selection: $document.type) {
                    ForEach(DocumentType.allCases) { Text($0.label).tag($0) }
                }
                Picker("Status", selection: Binding(get: { document.status }, set: { document.set($0) })) {
                    ForEach(DocumentStatus.allCases) { Text($0.label).tag($0) }
                }
                Picker("Applies to", selection: $document.gallery) {
                    Text("All of their galleries").tag(String?.none)
                    if !galleries.isEmpty { Divider() }
                    ForEach(galleries) { Text("\($0.name) (\($0.proofCode))").tag(String?.some($0.proofCode)) }
                    if let code = document.gallery, !galleries.contains(where: { $0.proofCode == code }) {
                        Text(code).tag(String?.some(code))
                    }
                }
                date("Sent", \.sent)
                date("Signed", \.signed)
                date("Expires", \.expires)
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isNew ? "Add Placeholder" : "Save") {
                    onSave(DocumentStore.saved(document, from: original))
                    dismiss()
                }
                .glitchyButton().keyboardShortcut(.defaultAction)
            }
            .padding(20)
        }
        .frame(width: 480)
    }

    @ViewBuilder private func date(_ label: String, _ key: WritableKeyPath<ClientDocument, Date?>) -> some View {
        let on = Binding(get: { document[keyPath: key] != nil },
                         set: { document[keyPath: key] = $0 ? Calendar.current.startOfDay(for: .now) : nil })
        HStack {
            Toggle(label, isOn: on)
            if let value = document[keyPath: key] {
                Spacer()
                DatePicker(label, selection: Binding(get: { value }, set: { document[keyPath: key] = $0 }), displayedComponents: .date)
                    .labelsHidden()
                    .fixedSize()
            }
        }
    }
}

/// 207-C: a customer moved to another persona, or to none (listed under every persona again). Asks first.
struct PersonaChoice: Identifiable {
    /// A persona id, or nil for no persona.
    let persona: String?
    let name: String
    var id: String { persona ?? "" }
}
