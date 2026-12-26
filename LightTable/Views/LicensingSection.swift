//
//  LicensingSection.swift
//  LightTable
//
//  LIC1a: the photo panel's Licensing section. It says only who the photo is licensed
//  to (the licence type as a quiet suffix); terms, paid status and where it was published are kept in licences.json and
//  edited in the licence sheet. The webshop's rights and channels (picks.json) are separate and untouched.
//

import SwiftUI

/// What the photo panel needs for licensing, and nothing more of the library.
struct PhotoLicensing {
    var contents: LicenceFile.Contents
    var clients: [Client]
    /// Off the main thread: the photo's identity (its original's content hash, when known).
    var identify: (URL) async -> LicencePhoto
    /// One change to licences.json; nil when done, else one sentence. A save is checked for exclusivity (EX1) when the
    /// photo's records are given.
    var apply: (LicenceFile.Change, Exclusivity.Photo?) async -> String?
    /// EX1: the channel records of the photo at a URL; LNK2: those of every final of its linked group.
    var channels: (URL, LicencePhoto) -> [ChannelRecord]
    var list: [SalesChannel]
    /// LIC4: a client's documents, offered as a licence's release.
    var documents: (Client) -> [ClientDocument] = { _ in [] }
    /// VC1d: off the main thread, the image's versions and the one the file shows; nil where versions aren't kept.
    var versions: @Sendable (URL, LicencePhoto) -> LicenceVersions? = { _, _ in nil }
    /// EDN1b: the edition register, for the edition line and Record Sale.
    var editions: PhotoEditions?
    /// LNK4: the photoshoot the photo is in, for its linked files and the file each licence was granted on; nil where
    /// the photo is known by `identify` alone.
    var links: LicenceLinks?

    func change(_ change: LicenceFile.Change) async -> String? { await apply(change, nil) }

    func name(_ customer: LicenceCustomer) -> String {
        LicenceWords.customerName(aliases[customer] ?? customer, clients: clients, buyers: contents.buyers)
    }

    /// CU2: each buyer given a folder, as the client it became.
    var aliases: [LicenceCustomer: LicenceCustomer] { CustomerEntry.aliases(clients: clients) }

    /// LIC4: the folder a licence's release reference is relative to.
    func releaseFolder(_ customer: LicenceCustomer) -> URL? { ReleaseLink.folder(for: customer, clients: clients) }

    /// EX1: what exclusivity reads about the photo, with a name for each customer it may name.
    func exclusivity(_ url: URL, photo: LicencePhoto, also: [LicenceCustomer: String] = [:]) -> Exclusivity.Photo {
        let licences = contents.licences(for: photo)
        let names = Dictionary(licences.map { ($0.customer, name($0.customer)) }, uniquingKeysWith: { a, _ in a })
            .merging(also) { $1 }
        var licensed = Exclusivity.Licensed(licences: licences, names: names, agencies: customers(.exclusiveAgency),
                                            freeSites: customers(.freeSite), aliases: aliases)
        licensed.rfExcludesFreeSites = Set(CustomerEntry.all(clients: clients, buyers: contents.buyers).filter(\.rfExcludesFreeSites).map(\.customer))
        return Exclusivity.Photo(channels: channels(url, photo), licensed: licensed, list: list)
    }

    /// CU1: the clients and buyers in a category.
    func customers(_ category: CustomerCategory) -> Set<LicenceCustomer> {
        Set(CustomerEntry.all(clients: clients, buyers: contents.buyers).filter { $0.category == category }.map(\.customer))
    }
}

/// The section's body in the photo panel.
struct LicensingSection: View {
    let licensing: PhotoLicensing?
    let url: URL
    /// VC1d: the loupe's versions of the photo as last read (the strip's), so a change of version or name reads again.
    var versionsSeen: ImageVersions?
    /// LNK4: off where another panel beside it says who holds the photo (the Finals webshop panel).
    var showsHolder = true
    @State private var photo: LicencePhoto?
    /// LNK4: the photo's linked files, when the photoshoot is known.
    @State private var group: LicenceLink.Group?
    /// LNK4: each licence's granted-on file as it is now, by licence id.
    @State private var granted: [String: GrantedOn.Now] = [:]
    @State private var versions: LicenceVersions?
    @State private var editing: LicenceDraft?
    @State private var removing: Licence?
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let licensing {
                content(licensing)
            } else {
                quiet(LicenceWords.example)
            }
        }
        .task(id: LicensingAsk(url: url, versions: versionsSeen)) {
            if photo?.path != Library.pathKey(url) { photo = nil; versions = nil; group = nil }
            problem = nil
            guard let licensing else { return }
            let found: LicencePhoto
            if let links = licensing.links {
                // LNK4: the linked group, which the identity is part of.
                let url = url
                let linked = await Task.detached(priority: .utility) { links.group(url) }.value
                guard !Task.isCancelled else { return }
                group = linked
                // LNK6: a final linked by hand reads as its original.
                found = licensing.contents.linked(linked.photo)
            } else {
                found = await licensing.identify(url)
            }
            let read = licensing.versions
            let url = url
            let shown = await Task.detached(priority: .utility) { read(url, found) }.value
            guard !Task.isCancelled else { return }
            photo = found
            versions = shown
            if licensing.contents.seenChanges(found) { _ = await licensing.change(.seen(found)) }
            if let editions = licensing.editions, editions.contents.seenChanges(found) { _ = await editions.apply(.seen(found)) }
        }
        .task(id: GrantedAsk(photo: photo, granted: photo.map { p in licensing?.contents.licences(for: p).map(\.grantedOn) ?? [] } ?? [])) {
            // LNK4: whether each licence's file is still as granted on, by its size, off the main thread; never hashed.
            guard let licensing, let links = licensing.links, let photo else { granted = [:]; return }
            let list = licensing.contents.licences(for: photo)
            let now = await Task.detached(priority: .utility) { links.now(list) }.value
            guard !Task.isCancelled else { return }
            granted = now
        }
        .sheet(item: $editing) { draft in
            if let licensing, let photo {
                LicenceEditor(draft: draft, licensing: licensing, held: licensing.contents.licences(for: photo)) { result in
                    editing = nil
                    guard let result else { return }
                    Task { problem = await save(result, photo: photo, licensing: licensing) }
                }
            }
        }
        .confirmationDialog("Remove this licence?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            presenting: removing) { licence in
            Button("Remove Licence", role: .destructive) {
                guard let licensing, let photo else { return }
                Task { problem = await licensing.change(.remove(licenceID: licence.id, photo: photo)) }
            }
        } message: { licence in
            Text("The licence to \(licensing?.name(licence.customer) ?? "this customer") is taken off the record. The photo and its files are not touched.")
        }
    }

    @ViewBuilder
    private func content(_ licensing: PhotoLicensing) -> some View {
        if let photo {
            let list = licensing.contents.licences(for: photo).sorted { $0.created < $1.created }
            if let group { links(group, licensing: licensing) }
            if showsHolder, let holder = Exclusivity.holder(of: licensing.exclusivity(url, photo: photo)) {
                Text(Exclusivity.line(holder)).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1).truncationMode(.tail)
            }
            if let editions = licensing.editions {
                EditionLineView(editions: editions, licensing: licensing, photo: photo, url: url, versions: versions, problem: $problem)
            }
            if list.isEmpty { quiet(LicenceWords.none) }
            ForEach(list) { licence in row(licence, licensing: licensing) }
            Button { editing = LicenceDraft(licence: nil, blank: versions.map { $0.stamp(LicenceDraft.empty) } ?? LicenceDraft.empty) } label: {
                Label(LicenceWords.add, systemImage: "plus").font(.system(size: 11))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white.opacity(0.7))
            .padding(.top, 4)
            .disabled(!licensing.contents.writable)
            .hoverMessage("Record a licence of this photo to a client or buyer")
        } else {
            quiet(LicenceWords.reading)
        }
        if let note = problem ?? licensing.contents.problem {
            Text(note).font(.system(size: 10)).foregroundStyle(Theme.warning.opacity(0.9))
                .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
        }
    }

    /// LNK4: the files the licences cover, or the Unlinked badge for a final with no original.
    @ViewBuilder
    private func links(_ group: LicenceLink.Group, licensing: PhotoLicensing) -> some View {
        if !group.isLinked, licensing.contents.linkedKeys[group.photo.path] != nil {
            Text(LicenceLinkWords.linkedByHand).font(.system(size: 10)).foregroundStyle(.white.opacity(0.5))
                .help(LicenceLinkWords.linkedByHandHelp)
        } else if group.isLinked {
            if let covers = LicenceLinkWords.covers(group), let links = licensing.links {
                Text(covers).font(.system(size: 10)).foregroundStyle(.white.opacity(0.5)).lineLimit(2).truncationMode(.tail)
                    .help(LicenceLinkWords.coversHelp(group, shoot: links.shoot))
            }
        } else {
            HStack(spacing: 6) {
                Text(LicenceLinkWords.unlinked).font(.system(size: 10, weight: .semibold))
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Capsule().fill(Theme.warning.opacity(0.25)))
                    .foregroundStyle(.white.opacity(0.85))
                    .help([LicenceLinkWords.unlinkedHelp, group.reason].compactMap { $0 }.joined(separator: " "))
                linkButton(group, licensing: licensing)
            }
        }
    }

    /// LNK6: Link to Original…: the original is chosen in the RAW Workbench; the final's licences move under it.
    @ViewBuilder
    private func linkButton(_ group: LicenceLink.Group, licensing: PhotoLicensing) -> some View {
        if let links = licensing.links, links.shoot.workingCopy != nil {
            Button(LicenceLinkWords.linkToOriginal) { Task { problem = await link(group, links: links, licensing: licensing) } }
                .buttonStyle(.plain).font(.system(size: 10)).foregroundStyle(.white.opacity(0.7))
                .disabled(!licensing.contents.writable)
                .hoverMessage(LicenceLinkWords.linkToOriginalHelp)
        }
    }

    private func link(_ group: LicenceLink.Group, links: LicenceLinks, licensing: PhotoLicensing) async -> String? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = links.shoot.workingCopy
        panel.prompt = "Link"
        panel.message = LicenceLinkWords.linkPanelMessage
        guard panel.runModal() == .OK, let chosen = panel.url else { return nil }
        let original = await Task.detached(priority: .userInitiated) { () -> LicenceLink.Group? in
            let resolver = LicenceLink.Resolver(links.shoot, index: links.index)
            return resolver.isOriginal(chosen) ? resolver.group(chosen) : nil
        }.value
        guard let original else { return LicenceLinkWords.notAnOriginal }
        guard original.photo.hash != nil else { return LicenceLinkWords.noHash }
        let exclusivity = licensing.exclusivity(chosen, photo: original.photo)
        return await licensing.apply(.link(group.photo, to: original.photo), exclusivity)
    }

    private func row(_ licence: Licence, licensing: PhotoLicensing) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            header(licence, licensing: licensing)
            // LNK4: the file it was granted on, and whether it is still so.
            if let on = licence.grantedOn {
                Text(LicenceLinkWords.grantedOn(on, now: granted[licence.id])).font(.system(size: 10)).foregroundStyle(.white.opacity(0.5))
                    .lineLimit(1).truncationMode(.middle)
                    .help(on.sha256.map { "sha256 \($0)" } ?? on.path)
            }
            // LIC4: the newest delivery and the linked release, under the licence.
            if let delivered = DeliveryWords.newest(licence) {
                Text(delivered).font(.system(size: 10)).foregroundStyle(.white.opacity(0.5)).lineLimit(1).truncationMode(.tail)
                    .help(licence.published.filter(\.delivered).map { [DeliveryWords.line($0), $0.url].filter { !$0.isEmpty }.joined(separator: "\n") }
                        .joined(separator: "\n"))
            }
            ReleaseLine(state: ReleaseLink.state(of: licence, folder: licensing.releaseFolder(licence.customer)), size: 10)
                .foregroundStyle(.white.opacity(0.5))
        }
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.panelRule()).frame(height: 0.5) }
    }

    private func header(_ licence: Licence, licensing: PhotoLicensing) -> some View {
        Button { editing = LicenceDraft(licence: licence) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(LicenceWords.licensedTo(licensing.name(licence.customer)))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1).truncationMode(.tail)
                if !licence.type.isEmpty {
                    Text(licence.type).foregroundStyle(.white.opacity(0.4)).lineLimit(1)
                }
                if let name = versions?.name(of: licence) {
                    Text(LicenceWords.version(name)).foregroundStyle(.white.opacity(0.4)).lineLimit(1).truncationMode(.tail)
                }
                Spacer(minLength: 0)
            }
            .font(.system(size: 11))
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverMessage("Open this licence's terms, paid status and where it was published")
        .contextMenu {
            Button("Edit Licence\u{2026}") { editing = LicenceDraft(licence: licence) }
            Button("Remove Licence\u{2026}", role: .destructive) { removing = licence }
                .disabled(!licensing.contents.writable)
        }
    }

    private func quiet(_ text: String) -> some View {
        Text(text).font(.system(size: 11)).foregroundStyle(.white.opacity(0.55))
            .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
    }

    private func save(_ result: LicenceEditor.Result, photo: LicencePhoto, licensing: PhotoLicensing) async -> String? {
        let named = [result.licence.customer: result.newBuyer?.name ?? licensing.name(result.licence.customer)]
        var exclusivity = licensing.exclusivity(url, photo: photo, also: named)
        if let buyer = result.newBuyer { exclusivity.licensed.include(newBuyer: buyer, as: result.licence.customer) }
        // Checked before a new buyer is saved, so a refused licence leaves no buyer behind.
        if let reason = Exclusivity.blocker(for: .licence(result.licence), in: exclusivity) { return reason }
        var licence = result.licence
        // LNK3: a new licence records the file it is granted on, a final hashed once, here, off the main thread.
        if let links = licensing.links, licence.grantedOn == nil, !licensing.contents.licences(for: photo).contains(where: { $0.id == licence.id }) {
            let url = url
            licence.grantedOn = await Task.detached(priority: .userInitiated) { links.grantedOn(url) }.value
        }
        if let buyer = result.newBuyer, let problem = await licensing.change(.saveBuyer(buyer)) { return problem }
        return await licensing.apply(.save(licence, photo: photo), exclusivity)
    }
}

/// A licence being added (nil) or edited.
struct LicenceDraft: Identifiable {
    static let empty = Licence(customer: LicenceCustomer(kind: "", id: ""))

    let id = UUID()
    let licence: Licence?
    /// VC1d: what a new licence starts as (the version shown, stamped).
    var blank = LicenceDraft.empty
}

/// VC1d: the licensing section reads its photo again for another file or another state of its versions.
private struct LicensingAsk: Equatable {
    var url: URL
    var versions: ImageVersions?
}

/// LNK4: the granted-on files are looked at again when the photo or its licences' records change.
private struct GrantedAsk: Equatable {
    var photo: LicencePhoto?
    var granted: [GrantedOn?]
}

/// The licence sheet: customer, type, dates and paid; the rest in a small disclosure.
struct LicenceEditor: View {
    struct Result {
        var licence: Licence
        var newBuyer: LicenceFile.Buyer?
    }

    let draft: LicenceDraft
    let licensing: PhotoLicensing
    /// The photo's licences, for what a new one renews.
    let held: [Licence]
    let done: (Result?) -> Void
    @State private var licence: Licence
    @State private var choice: CustomerChoice
    @State private var buyer = LicenceFile.Buyer(name: "")
    @State private var more: Bool

    init(draft: LicenceDraft, licensing: PhotoLicensing, held: [Licence], done: @escaping (Result?) -> Void) {
        self.draft = draft
        self.licensing = licensing
        self.held = held
        self.done = done
        let licence = draft.licence ?? draft.blank
        _licence = State(initialValue: licence)
        _choice = State(initialValue: licence.customer.id.isEmpty ? .none : .customer(licence.customer))
        _more = State(initialValue: [licence.fee, licence.invoice, licence.territory, licence.exclusivity, licence.release, licence.releaseFile, licence.note]
            .contains { !$0.isEmpty } || !licence.published.isEmpty)
    }

    private var canSave: Bool {
        licensing.contents.writable && choice.resolved(buyer).customer != nil
    }

    /// LIC-RENEW: the ended licence a new one renews, with the customer, type and start chosen so far.
    private var renewed: Licence? {
        guard draft.licence == nil, let customer = choice.resolved(buyer).customer else { return nil }
        var new = licence
        new.customer = customer
        return new.renewed(in: held, today: Exclusivity.today(), aliases: licensing.aliases)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(draft.licence == nil ? "Add Licence" : "Licence").font(Theme.TypeScale.sheetTitle)
                .padding([.top, .horizontal], 20)
            Form {
                Section {
                    CustomerPicker(choice: $choice, buyer: $buyer, licensing: licensing, none: "Choose\u{2026}")
                    HStack {
                        TextField("Licence type", text: $licence.type)
                        Menu {
                            ForEach(LicenceWords.types, id: \.self) { type in Button(type) { licence.type = type } }
                        } label: { Image(systemName: "chevron.down") }
                            .menuStyle(.borderlessButton).fixedSize()
                            .help(LicenceWords.typePickerHelp)
                    }
                    OptionalDay(title: "Starts", day: $licence.startDate)
                    OptionalDay(title: "Ends", day: $licence.endDate)
                    Toggle("Paid", isOn: Binding(get: { licence.isPaid }, set: { paid in
                        licence.paidStatus = paid ? "paid" : "unpaid"
                        licence.paidDate = paid ? (licence.paidDate.isEmpty ? LicenceFile.day(.now) : licence.paidDate) : ""
                    }))
                    if licence.isPaid { OptionalDay(title: "Paid on", day: $licence.paidDate) }
                    if let renewed, let note = LicenceWords.renews(renewed, as: licence) {
                        Text(note).font(Theme.TypeScale.small).foregroundStyle(.secondary).lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Section {
                    DisclosureGroup("Fee, invoice, terms and where published", isExpanded: $more) {
                        TextField("Fee", text: $licence.fee)
                        TextField("Invoice", text: $licence.invoice)
                        TextField("Territory", text: $licence.territory)
                        Picker("Exclusivity", selection: $licence.exclusivity) {
                            Text("Not said").tag("")
                            Text("Non-exclusive").tag(Licence.nonExclusive)
                            Text("Exclusive").tag(Licence.exclusive)
                            if ![String](["", Licence.nonExclusive, Licence.exclusive]).contains(licence.exclusivity) {
                                Text(licence.exclusivity).tag(licence.exclusivity)
                            }
                        }
                        ForEach($licence.published) { $place in
                            HStack {
                                TextField("Where", text: $place.channel)
                                TextField("Link", text: $place.url)
                                Button { licence.published.removeAll { $0.id == place.id } } label: { Image(systemName: "minus.circle") }
                                    .buttonStyle(.borderless)
                                    .help("Take this place off")
                            }
                        }
                        Button("Add Where Published") { licence.published.append(Licence.Published()) }
                            .buttonStyle(.borderless)
                        TextField("Release or consent (link or document)", text: $licence.release)
                        releaseRow
                        TextField("Note", text: $licence.note, axis: .vertical).lineLimit(1...4)
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                if !licensing.contents.writable, let note = licensing.contents.problem {
                    Text(note).font(Theme.TypeScale.small).foregroundStyle(Theme.warning)
                        .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button("Cancel", role: .cancel) { done(nil) }.keyboardShortcut(.cancelAction)
                Button("Save") { save() }.glitchyButton().keyboardShortcut(.defaultAction).disabled(!canSave)
            }
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: 440)
        .frame(minHeight: 420)
    }

    /// LIC4: the release document linked to the licence: one of the customer's documents, or any file.
    private var releaseFolder: URL? {
        if case let .customer(customer) = choice { return licensing.releaseFolder(customer) }
        return nil
    }

    private var releaseRow: some View {
        let folder = releaseFolder
        let client = folder.flatMap { folder in licensing.clients.first { $0.folder == folder } }
        let choices = ReleaseLink.choices(client.map(licensing.documents) ?? [], folder: folder)
        let state = ReleaseLink.state(of: licence, folder: folder)
        return HStack {
            Text("Release document")
            Spacer()
            Menu {
                ForEach(choices, id: \.url) { choice in
                    Button(choice.title) { licence.releaseFile = ReleaseLink.reference(to: choice.url, folder: folder) }
                }
                if !choices.isEmpty { Divider() }
                Button("Choose File\u{2026}") { chooseRelease(folder: folder) }
                if !licence.releaseFile.isEmpty { Button("None") { licence.releaseFile = "" } }
            } label: {
                switch state {
                case .none: Text("None")
                case let .found(url): Text(url.lastPathComponent)
                case .missing: Text(DeliveryWords.releaseMissing)
                }
            }
            .fixedSize()
        }
    }

    private func chooseRelease(folder: URL?) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = folder.map(DocumentStore.filesFolder)
        panel.prompt = "Link"
        panel.message = "Choose the release or consent for this licence. It is linked, never copied."
        if panel.runModal() == .OK, let url = panel.url { licence.releaseFile = ReleaseLink.reference(to: url, folder: folder) }
    }

    private func save() {
        var result = licence
        result.published = result.published.filter { !$0.channel.isEmpty || !$0.url.isEmpty || $0.id.hasPrefix("index:") }
        let (customer, newBuyer) = choice.resolved(buyer)
        guard let customer else { return }
        result = result.carrying(from: renewed)
        result.customer = customer
        done(Result(licence: result, newBuyer: newBuyer))
    }
}

/// LIC1a's customer picker, shared with EDN1b's Record Sale sheet: every client and buyer, or a new buyer (with its
/// name, category and royalty-free switch below the picker).
struct CustomerPicker: View {
    @Binding var choice: CustomerChoice
    @Binding var buyer: LicenceFile.Buyer
    let licensing: PhotoLicensing
    /// The first row's words: "Choose…" where a customer is needed, "None" where one is optional.
    let none: String

    var body: some View {
        Picker("Customer", selection: $choice) {
            Text(none).tag(CustomerChoice.none)
            ForEach(CustomerEntry.all(clients: licensing.clients, buyers: licensing.contents.buyers)) { entry in
                Text("\(entry.name) (\(entry.category.label))").tag(CustomerChoice.customer(entry.customer))
            }
            // A customer not in the list (a client whose folder can't be read now) stays chosen.
            if case let .customer(customer) = choice, !known(customer) {
                Text(licensing.name(customer)).tag(choice)
            }
            Divider()
            Text("New Customer\u{2026}").tag(CustomerChoice.newBuyer)
        }
        if choice == .newBuyer {
            TextField("Customer's name", text: $buyer.name)
            CategoryPicker(category: $buyer.category, choices: CustomerCategory.withoutFolder)
            RoyaltyFreeToggle(category: buyer.category, isOn: $buyer.rfExcludesFreeSites)
        }
    }

    private func known(_ customer: LicenceCustomer) -> Bool {
        switch customer.kind {
        case LicenceCustomer.client: licensing.clients.contains { $0.id == customer.id }
        case LicenceCustomer.buyer: licensing.contents.buyer(customer.id) != nil
        default: false
        }
    }
}

/// A yyyy-MM-dd day that may be unset: a switch, and the date once on.
private struct OptionalDay: View {
    let title: String
    @Binding var day: String

    var body: some View {
        HStack {
            Toggle(title, isOn: Binding(get: { !day.isEmpty }, set: { day = $0 ? LicenceFile.day(.now) : "" }))
            if !day.isEmpty {
                Spacer()
                DatePicker(title, selection: Binding(get: { LicenceFile.day(day) ?? .now }, set: { day = LicenceFile.day($0) }),
                           displayedComponents: .date)
                    .labelsHidden()
                    .datePickerStyle(.compact)
            }
        }
    }
}

/// LIC4: "Release: <name>" with Reveal in Finder, or a quiet "Release not found"; nothing when none is linked.
struct ReleaseLine: View {
    let state: ReleaseLink.State
    var size: CGFloat = 11

    var body: some View {
        switch state {
        case .none: EmptyView()
        case let .found(url):
            HStack(spacing: 4) {
                Text(DeliveryWords.release(url.lastPathComponent)).lineLimit(1).truncationMode(.middle)
                Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: { Image(systemName: "magnifyingglass.circle") }
                    .buttonStyle(.borderless)
                    .help("Reveal in Finder")
            }
            .font(.system(size: size))
            .contextMenu { Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) } }
        case let .missing(name):
            Text(DeliveryWords.releaseMissing).font(.system(size: size)).lineLimit(1).help(name)
        }
    }
}
