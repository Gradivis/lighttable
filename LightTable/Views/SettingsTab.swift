//
//  SettingsTab.swift
//  LightTable
//
//  Gallery settings, each one a sidecar field from docs/CONTRACT.md section 4. Changes save on their own.
//  Alpha 30: three cards (About this gallery, Sharing, Documents) and More settings, closed until opened; a note shows
//  only when it applies (SettingsLayout). The expiry date is kept in the sidecar but not shown: nothing on the web acts
//  on it yet.
//

import SwiftUI

struct SettingsTab: View {
    @Bindable var gallery: Gallery
    let library: Library
    let navigator: Navigator
    @State private var editingClient: Client?
    @State private var newClient = false
    @State private var choosingCover = false
    @State private var addingOther = false
    @State private var customRequirement = ""
    @State private var problem: String?
    @State private var moreOpen = SettingsLayout.moreOpen
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Read (and the folder seeded, the first time) when the Add document menu appears, never on each redraw.
    @State private var templates: [ContractTemplate] = []

    private var scope: PersonaScope { library.scope(of: gallery) }
    private var clientChoices: [Client] {
        let list = library.clients(in: scope)
        guard let current = gallery.client, !list.contains(where: { $0.id == current.id }) else { return list }
        return list + [current]
    }
    /// The gallery's client as their folder has them, if they have one in this persona.
    private var folderClient: Client? { gallery.client.flatMap { library.client($0.id, in: scope) } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Changes save on their own")
                    .font(Theme.TypeScale.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                about
                sharing
                documents
                more
            }
            .padding(.horizontal, 28)
            .padding(.top, Theme.barGap)
            .padding(.bottom, 40)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .slimScrollers()
        .onChange(of: moreOpen) { SettingsLayout.moreOpen = moreOpen }
        .sheet(isPresented: $choosingCover) { CoverPicker(gallery: gallery) }
        .sheet(item: $editingClient) { client in
            ClientEditor(client: client, isNew: newClient, hasFolder: newClient ? scope != .unassigned : client.folder != nil) { saved in
                if newClient {
                    var failed = false
                    if let made = NewClient.make(saved, library: library, scope: scope, failure: { problem = $0; failed = true }) {
                        gallery.client = made
                    } else if !failed {
                        // No persona, or no Clients folder chosen: the client is kept in this gallery's sidecar only.
                        var made = saved
                        made.id = library.newClientID(for: saved.name)
                        gallery.client = made
                    }
                } else {
                    library.update(saved, in: scope)
                }
            }
        }
        .alert("Couldn't do that", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK") { problem = nil }
        } message: {
            Text(problem ?? "")
        }
    }

    // MARK: About this gallery

    private var about: some View {
        SettingsCard(title: "About this gallery") {
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    Color.clear.frame(width: 168, height: 112)
                        .overlay {
                            if let cover = gallery.cover { Thumbnail(url: cover.url, fill: true) } else {
                                Theme.raised.overlay { Text("No photos").font(Theme.TypeScale.caption).foregroundStyle(.secondary) }
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: Theme.tileCorner, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: Theme.tileCorner, style: .continuous).strokeBorder(Theme.hairline))
                        .accessibilityElement()
                        .accessibilityLabel(gallery.cover.map { "Cover, \($0.name)" } ?? "No cover")
                    Button("Choose cover…") { choosingCover = true }
                        .disabled(gallery.photos.isEmpty)
                        .help("Pick the photo shown on this gallery's card; a cover can also be set from a photo's menu")
                    if gallery.coverKey != nil {
                        Button("Use First Photo") { gallery.coverKey = nil }
                    }
                    if let missing = SettingsLayout.coverMissingNote(gallery) {
                        Text(missing).font(Theme.TypeScale.small).foregroundStyle(.orange)
                            .frame(width: 168, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                    }
                }
                VStack(alignment: .leading, spacing: 14) {
                    field("Name") { TextField("Name", text: $gallery.name).textFieldStyle(.roundedBorder).labelsHidden() }
                    field("Client") { clientRow }
                    field("Tags") { TagField(tags: $gallery.tags, known: library.tagCounts) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var clientRow: some View {
        HStack(spacing: 8) {
            Picker("Client", selection: Binding(get: { gallery.client?.id ?? "" },
                                                set: { id in gallery.client = id.isEmpty ? nil : clientChoices.first { $0.id == id } })) {
                Text("None").tag("")
                if !clientChoices.isEmpty { Divider() }
                ForEach(clientChoices) { Text($0.name).tag($0.id) }
            }
            .labelsHidden()
            .fixedSize()
            Menu {
                Button("New Client…") {
                    newClient = true
                    editingClient = Client(name: "")
                }
                .help("Add a person or organisation and make them this gallery's client")
                if let client = gallery.client {
                    Button("Edit \(client.name)…") {
                        newClient = false
                        editingClient = library.client(client.id, in: scope) ?? client
                    }
                    .help("Change this client's details, in their folder and every gallery for them")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuIndicator(.hidden)
            .fixedSize()
            .help("New client, or edit this one")
            .accessibilityLabel("Client options")
            .navigationTag("menu.clientOptions")
            if let client = gallery.client {
                Button("Client Page") { navigator.go(.client(client.id)) }
                    .help("\(client.name)'s galleries and documents")
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: Sharing

    private var sharing: some View {
        SettingsCard(title: "Sharing") {
            VStack(alignment: .leading, spacing: 8) {
                Text("What can visitors download?").font(Theme.TypeScale.caption).foregroundStyle(.secondary).accessibilityHidden(true)
                Picker("What can visitors download?", selection: $gallery.downloads) {
                    ForEach(DownloadLevel.allCases) { Text(SettingsLayout.label($0)).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Text(SettingsLayout.downloadsNote(gallery.downloads))
                    .font(Theme.TypeScale.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if SettingsLayout.showsOriginalsLink(gallery.downloads) {
                OriginalsLinkField(gallery: gallery)
            }
            Divider()
            VStack(alignment: .leading, spacing: 12) {
                Toggle(isOn: $gallery.releaseRequired) {
                    Text("Photo release required")
                    Text("Nothing downloads until a signed release is in.")
                }
                Toggle(isOn: $gallery.consent) {
                    Text("Image consent")
                    Text("Adds the Image Consent tab, where a profile ticks and signs off the photos they agree to.")
                }
                if let shared = PublishPlan.consentWarning(gallery) {
                    Text(shared).font(Theme.TypeScale.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.checkbox)
            Divider()
            field("Gallery web address") {
                HStack(spacing: 10) {
                    let address = SettingsLayout.webAddress(gallery)
                    Text(address)
                        .font(.system(size: 12).monospaced()).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.well, in: RoundedRectangle(cornerRadius: ChromeStyle.corner, style: .continuous))
                        .accessibilityLabel("Gallery web address, \(address)")
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(address, forType: .string)
                    }
                    .help("Copy the gallery's web address; change it under More settings")
                    .accessibilityLabel("Copy web address")
                }
            }
        }
    }

    // MARK: Documents

    /// Which documents the gallery needs from its client, each with how far it has got in the client's folder.
    private var documents: some View {
        let items = Dictionary(library.requirements(for: gallery).map { ($0.requirement, $0) }, uniquingKeysWith: { a, _ in a })
        let custom = gallery.requiredDocuments.filter { !Requirements.builtIn.contains($0) }
        let rows = Requirements.builtIn + custom
        return SettingsCard(title: "Documents", detail: "Shown to the client on their client page") {
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element) { index, requirement in
                    HStack(spacing: 10) {
                        Toggle(Requirements.label(requirement), isOn: required(requirement))
                            .toggleStyle(.checkbox)
                            .fixedSize()
                        Spacer(minLength: 8)
                        if let item = items[requirement] {
                            if let document = item.document, let detail = describe(document) {
                                Text(detail).font(Theme.TypeScale.small).foregroundStyle(.secondary).lineLimit(1)
                            }
                            RequirementBadge(status: item.status)
                        }
                    }
                    .padding(.vertical, 8)
                    if index < rows.count - 1 { Divider() }
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                addDocumentMenu
                if let warning = SettingsLayout.documentsWarning(gallery, clientHasFolder: folderClient?.folder != nil) {
                    Text(warning).font(Theme.TypeScale.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .alert("Add a document", isPresented: $addingOther) {
            TextField("Document", text: $customRequirement, prompt: Text("e.g. Venue permit"))
            Button("Add", action: addCustom)
            Button("Cancel", role: .cancel) { customRequirement = "" }
        } message: {
            Text("Something else this gallery needs from the client. It is met by an \u{201C}Other\u{201D} document of the same title.")
        }
    }

    /// Other… asks for a name; the templates make a contract for this gallery, listed as needed, and the gallery then
    /// needs a contract.
    private var addDocumentMenu: some View {
        let client = folderClient
        return Menu {
            Button("Other…") { addingOther = true }
            Section("New contract from a template") {
                if templates.isEmpty { Text("No templates in the Templates folder") }
                ForEach(templates) { template in
                    Button(template.name) {
                        guard let client else { return }
                        do {
                            _ = try library.newContract(from: template, for: client, galleryCode: gallery.proofCode)
                            if !gallery.requiredDocuments.contains(Requirements.contract) {
                                gallery.requires = gallery.requiredDocuments + [Requirements.contract]
                            }
                        } catch {
                            problem = error.localizedDescription
                        }
                    }
                    .disabled(client?.folder == nil)
                }
            }
            Divider()
            Button("Show Templates Folder") { NSWorkspace.shared.activateFileViewerSelecting([ContractTemplates.folder]) }
        } label: {
            Label("Add document", systemImage: "plus")
        }
        .fixedSize()
        .help(client?.folder == nil ? "Add another document this gallery needs; a contract from a template needs a client with a client folder"
              : "Add another document this gallery needs, or a contract for \(gallery.proofCode) from a template")
        .navigationTag("menu.addDocument")
        .onAppear { templates = ContractTemplates.list() }
    }

    private func required(_ requirement: String) -> Binding<Bool> {
        Binding(get: { gallery.requiredDocuments.contains(requirement) }, set: { on in
            var list = gallery.requiredDocuments.filter { $0 != requirement }
            if on { list.append(requirement) }
            gallery.requires = list
        })
    }

    private func addCustom() {
        let name = customRequirement.trimmingCharacters(in: .whitespacesAndNewlines)
        customRequirement = ""
        guard !name.isEmpty else { return }
        if !gallery.requiredDocuments.contains(where: { Tags.key($0) == Tags.key(name) }) {
            gallery.requires = gallery.requiredDocuments + [name]
        }
    }

    private func describe(_ document: ClientDocument) -> String? {
        let f = Date.FormatStyle(date: .abbreviated, time: .omitted)
        if let d = document.signed { return "\(document.title), signed \(d.formatted(f))" }
        if let d = document.sent { return "\(document.title), sent \(d.formatted(f))" }
        return document.title
    }

    // MARK: More settings

    private var more: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(Theme.animation(Theme.motion(reduceMotion: reduceMotion))) { moreOpen.toggle() }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("More settings").font(Theme.TypeScale.headline)
                    Text("Type, persona, address, folder").font(Theme.TypeScale.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Text(moreOpen ? "Hide" : "Show").font(Theme.TypeScale.caption).foregroundStyle(.secondary)
                    Image(systemName: "chevron.down").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                        .rotationEffect(.degrees(moreOpen ? 180 : 0))
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(QuietButtonStyle())
            .accessibilityLabel("More settings")
            .accessibilityValue(moreOpen ? "Shown" : "Hidden")
            .accessibilityHint("Type, persona, address, gallery code, Master PIN downloads and the Finals folder")
            .navigationTag("settings.more")
            if moreOpen {
                Divider()
                moreFields.padding(18)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.bar, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).strokeBorder(Theme.hairline))
    }

    private var moreFields: some View {
        VStack(alignment: .leading, spacing: 14) {
            Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 14) {
                GridRow {
                    field("Type") {
                        Picker("Type", selection: $gallery.type) {
                            ForEach(GalleryType.allCases) { Text($0.label).tag($0) }
                        }
                        .labelsHidden()
                    }
                    field("Persona") { personaPicker }
                }
                GridRow {
                    field("Website") {
                        TextField("Website", text: $gallery.site, prompt: Text("gallery.example.com")).textFieldStyle(.roundedBorder).labelsHidden()
                    }
                    field("Address") { TextField("Address", text: $gallery.slug).textFieldStyle(.roundedBorder).labelsHidden() }
                }
                GridRow {
                    field("Gallery code") {
                        Text(gallery.proofCode).font(.system(size: 13, weight: .medium).monospaced()).textSelection(.enabled)
                            .padding(.vertical, 3)
                            .accessibilityLabel("Gallery code, \(gallery.proofCode)")
                    }
                    field("The Master PIN can download") {
                        Picker("The Master PIN can download", selection: $gallery.masterDownloads) {
                            ForEach(DownloadLevel.allCases) { Text(SettingsLayout.label($0)).tag($0) }
                        }
                        .labelsHidden()
                    }
                }
            }
            field("Finals folder") {
                HStack(spacing: 10) {
                    Text(gallery.folder.path).font(Theme.TypeScale.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.head)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .help(gallery.folder.path)
                        .accessibilityLabel("Finals folder, \(gallery.folder.path)")
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([gallery.folder]) }
                    Button("Open gallery.json") { NSWorkspace.shared.open(gallery.sidecarURL) }
                }
            }
            // Alpha 56: always here, dimmed for an example gallery.
            field("Listing") {
                let r = Registration(kind: .gallery, path: Library.pathKey(gallery.folder), state: .listed)
                HStack(spacing: 10) {
                    Button(RegistrationWords.repoint) { library.registrationAction = .repoint(r) }
                        .disabled(gallery.isDemo)
                        .help("This gallery's folder moved: point LightTable at it, once its gallery.json is checked to have the same id")
                    Button(RegistrationWords.forgetGallery) { library.registrationAction = .forget(r) }
                        .disabled(gallery.isDemo)
                        .help("LightTable stops listing it; nothing on disk or online is touched")
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private var personaPicker: some View {
        let shown = library.shownPersona(of: gallery)
        return Picker("Persona", selection: Binding(get: { shown ?? "" }, set: { library.setPersona($0.isEmpty ? nil : $0, of: gallery) })) {
            Text("None").tag("")
            Divider()
            ForEach(library.personas.personas.filter { library.showDemo || !$0.isExample || $0.id == shown }) { persona in
                Text(persona.name.isEmpty ? "Untitled" : persona.name).tag(persona.id)
            }
            if let id = shown, library.personas.persona(id) == nil {
                Text("\u{201C}\(id)\u{201D} (no such persona)").tag(id)
            }
        }
        .labelsHidden()
        .help("Which of your business identities this gallery belongs to; it lists under that persona's Home")
    }

    /// A small label over its control. VoiceOver reads the control's own label instead, so this one is hidden from it.
    private func field(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(Theme.TypeScale.caption).foregroundStyle(.secondary).accessibilityHidden(true)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One of the Settings tab's cards: a heading, an optional note beside it, then its rows.
struct SettingsCard<Content: View>: View {
    let title: String
    var detail = ""
    @ViewBuilder var content: Content

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(title).font(Theme.TypeScale.headline).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 8)
                    if !detail.isEmpty { Text(detail).font(Theme.TypeScale.caption).foregroundStyle(.secondary) }
                }
                content
            }
        }
    }
}

/// The gallery's originals link (`originals_url`). What is typed is kept here and reaches the gallery only once it is
/// a valid Proton Drive address (or empty), so an invalid one is never saved.
private struct OriginalsLinkField: View {
    let gallery: Gallery
    @State private var text = ""

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var problem: String? { OriginalsLink.problem(trimmed) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Originals link (Proton Drive)").font(Theme.TypeScale.caption).foregroundStyle(.secondary).accessibilityHidden(true)
            TextField("Originals link (Proton Drive)", text: $text, prompt: Text("https://drive.proton.me/urls/…"))
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
                .onChange(of: text) { if problem == nil { gallery.originalsURL = trimmed } }
            if let problem {
                Text(problem + " Not saved.").font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
        }
        .task(id: gallery.id) { text = gallery.originalsURL }
    }
}

/// One image a cover picker offers: its id, its name and the picture drawn for it.
struct CoverChoice: Identifiable, Equatable {
    let id: String
    let name: String
    let url: URL
}

/// Every image to pick a cover from: a gallery's photos, or since alpha 53 a photoshoot's previews for its featured image.
struct CoverPicker: View {
    let title: String
    let subtitle: String
    let choices: [CoverChoice]
    let current: String?
    let useLabel: String
    let resetLabel: String
    let resetHelp: String
    let choose: (String) -> Void
    let reset: () -> Void
    @State private var chosen: String?
    @Environment(\.dismiss) private var dismiss

    private let columns = [GridItem(.adaptive(minimum: 120, maximum: 160), spacing: 10)]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(Theme.TypeScale.sheetTitle)
                Text(subtitle).font(Theme.TypeScale.caption).foregroundStyle(.secondary)
            }
            .padding([.horizontal, .top], 20)
            .padding(.bottom, 12)
            ScrollView {
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(choices) { choice in
                        let selected = (chosen ?? current) == choice.id
                        Button { chosen = choice.id } label: {
                            Color.clear.aspectRatio(3 / 2, contentMode: .fit)
                                .overlay { Thumbnail(url: choice.url, fill: true) }
                                .clipShape(RoundedRectangle(cornerRadius: ChromeStyle.corner, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: ChromeStyle.corner, style: .continuous)
                                    .strokeBorder(selected ? Theme.accent : Theme.hairline, lineWidth: selected ? 3 : 1))
                                // BUG-FEATURED: a filled thumbnail overflows its tile (a portrait one far above and
                                // below), and clipShape clips only the drawing: without this, once thumbnails loaded,
                                // a click could land on a neighbour's overflow and choose that photo instead.
                                .contentShape(RoundedRectangle(cornerRadius: ChromeStyle.corner, style: .continuous))
                        }
                        .buttonStyle(CardButtonStyle())
                        .help(choice.id)
                        .accessibilityLabel(choice.name)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
            }
            .frame(height: 380)
            Divider()
            HStack {
                Button(resetLabel) { reset(); dismiss() }
                    .help(resetHelp)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(useLabel) {
                    if let chosen { choose(chosen) }
                    dismiss()
                }
                .glitchyButton().keyboardShortcut(.defaultAction)
                .disabled(chosen == nil)
            }
            .padding(16)
        }
        .frame(width: 600)
        .slimScrollers()
    }
}

extension CoverPicker {
    init(gallery: Gallery) {
        self.init(title: "Choose a Cover", subtitle: "Shown on the gallery's card on Home and Clients. Nothing in the folder changes.",
                  choices: gallery.photos.map { CoverChoice(id: $0.id, name: $0.name, url: $0.url) }, current: gallery.cover?.id,
                  useLabel: "Use as Cover", resetLabel: "Use First Photo",
                  resetHelp: "Go back to the gallery's first photo, following the order on the Photos tab",
                  choose: { gallery.coverKey = $0 }, reset: { gallery.coverKey = nil })
    }

    /// Alpha 53: a photoshoot's featured image, from its previews (FeaturedImage.options), so it works offline too.
    init(featured options: [FeaturedImage.Option], choose: @escaping (FeaturedImage.Choice) -> Void, reset: @escaping () -> Void) {
        self.init(title: "Choose a Featured Image",
                  subtitle: "Shown on the photoshoot's card. Finals first, then originals selected for editing, then the other originals. Nothing in its folders changes.",
                  choices: options.map { CoverChoice(id: $0.id, name: $0.name, url: $0.preview) }, current: options.first(where: \.isCurrent)?.id,
                  useLabel: PhotoshootWords.useAsFeatured, resetLabel: PhotoshootWords.defaultFeatured,
                  resetHelp: "Show the first final, else the first original selected for editing, else the first original",
                  choose: { id in options.first { $0.id == id }.map { choose($0.choice) } }, reset: reset)
    }
}
