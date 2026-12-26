//
//  AppSettingsView.swift
//  LightTable
//
//  Persona settings: each persona's name, cover, business and branding, and its own web server. Shown in LightTable ›
//  Settings (⌘,), with a menu to pick which persona, and as a sheet from the persona picker. Everything except the API
//  key is saved to personas.json as it is typed; the API key goes in the Keychain under the persona's own account.
//  "Test connection" is the only thing that touches the network, and only when pressed: one read-only SSH login,
//  never retried.
//

import SwiftUI
import UniformTypeIdentifiers

enum SettingsPane: String, CaseIterable {
    case persona = "Persona", server = "Web Server"
}

/// What a persona editor needs to change a persona and follow it when its key changes.
@MainActor
struct PersonaContext {
    let library: Library
    let navigator: Navigator
    var registry: PersonaRegistry { library.personas }

    func binding(_ id: String) -> Binding<Persona> {
        Binding(get: { registry.persona(id) ?? Persona(id: id, name: "") }, set: { registry.update($0) })
    }

    /// Changes the persona's key and rewrites the listed galleries that used the old one.
    func changeID(_ old: String, to wanted: String) -> String? {
        guard let new = registry.changeID(old, to: wanted) else { return nil }
        library.personaIDChanged(from: old, to: new)
        navigator.rename(persona: old, to: new)
        return new
    }
}

/// The Settings window (⌘,): the persona on screen, or the first one, with a menu to edit another.
struct AppSettingsView: View {
    let context: PersonaContext
    @State private var chosen: String?
    @State private var pane: SettingsPane
    @State private var adding = false
    @Bindable private var ui = UISettings.shared
    private let outcome: ConnectionTest.Outcome?

    /// `outcome` shows a test result without running one, for the snapshots.
    init(context: PersonaContext, persona: String? = nil, pane: SettingsPane = .persona, outcome: ConnectionTest.Outcome? = nil) {
        self.context = context
        _chosen = State(initialValue: persona)
        _pane = State(initialValue: pane)
        self.outcome = outcome
    }

    private var personas: [Persona] { context.library.visiblePersonas }

    private var editing: String? {
        if let chosen, context.registry.persona(chosen) != nil { return chosen }
        return context.navigator.personaID.flatMap { context.registry.persona($0)?.id } ?? personas.first?.id
    }

    var body: some View {
        VStack(spacing: 0) {
            if let id = editing {
                HStack(spacing: 10) {
                    Picker("Persona", selection: Binding(get: { id }, set: { chosen = $0 })) {
                        ForEach(personas) { persona in
                            Text(persona.name.isEmpty ? "Untitled" : persona.name).tag(persona.id)
                        }
                    }
                    .fixedSize()
                    .help("Which persona's settings to show")
                    Spacer()
                    // FBB1: an id no longer listed reads as None here and stays in the file until another is chosen.
                    Picker("Open with", selection: Binding(
                        get: { personas.contains { $0.id == ui.defaultPersona && !$0.isExample } ? ui.defaultPersona ?? "" : "" },
                        set: { ui.defaultPersona = $0 })) {
                        Text(DefaultPersona.noneLabel).tag("")
                        ForEach(personas.filter { !$0.isExample }) { persona in
                            Text(persona.name.isEmpty ? "Untitled" : persona.name).tag(persona.id)
                        }
                    }
                    .fixedSize()
                    .help(DefaultPersona.help)
                    Button("New Persona…") { adding = true }.help("Add another business identity")
                }
                .padding(.horizontal, 20)
                .padding(.top, 16)
                .padding(.bottom, 4)
                PersonaEditor(context: context, id: Binding(get: { id }, set: { chosen = $0 }), pane: $pane, outcome: outcome)
                    .id(id)
            } else if context.registry.notReady {
                // Alpha 55: personas.json is still downloading from iCloud; never "no personas" meanwhile.
                ContentUnavailableView(SettingsWords.reading, systemImage: "icloud.and.arrow.down")
            } else {
                ContentUnavailableView {
                    Label("No personas", systemImage: "person.crop.square")
                } description: {
                    Text("A persona is one of your business identities, with its own branding and web server.")
                } actions: {
                    Button("New Persona…") { adding = true }
                }
                .frame(height: 360)
            }
        }
        .frame(minWidth: 580, maxWidth: 1100)
        .tint(Theme.accent)
        .sheet(isPresented: $adding) {
            NewPersonaSheet(registry: context.registry) { chosen = $0.id }
        }
        .slimScrollers(editing ?? "")
    }
}

/// A persona's two panes, switched by a segmented control above a plain form (no tab box, so the form sits on the
/// window's own background like the gallery Settings).
struct PersonaEditor: View {
    let context: PersonaContext
    @Binding var id: String
    @Binding var pane: SettingsPane
    let outcome: ConnectionTest.Outcome?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let motion = Theme.motion(reduceMotion: reduceMotion)
        VStack(spacing: 0) {
            Picker("Section", selection: $pane) {
                ForEach(SettingsPane.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .padding(.top, 10)
            // A ZStack, so the two panes overlap while they cross-fade instead of sharing the VStack's height.
            ZStack {
                Group {
                    switch pane {
                    case .persona: PersonaPane(context: context, id: $id)
                    case .server: ServerPane(context: context, id: id, outcome: outcome)
                    }
                }
                .scrollContentBackground(.hidden)
                .transition(Theme.screenTransition(motion))
            }
        }
        .animation(Theme.animation(motion), value: pane)
        .slimScrollers(pane)
    }
}

/// The editor as a sheet over the persona picker.
struct PersonaSheet: View {
    let context: PersonaContext
    @State var id: String
    @State private var pane = SettingsPane.persona
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("Persona Settings").font(Theme.TypeScale.sheetTitle)
                Spacer()
                Text("Saved as you type").font(Theme.TypeScale.small).foregroundStyle(.tertiary)
            }
            .padding([.horizontal, .top], 20)
            PersonaEditor(context: context, id: $id, pane: $pane, outcome: nil)
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 18)
        }
        .frame(width: 580)
    }
}

/// Name and gallery key for a new persona; everything else is set after.
struct NewPersonaSheet: View {
    let registry: PersonaRegistry
    let onAdd: (Persona) -> Void
    @State private var name = ""
    @State private var key = ""
    @State private var keyEdited = false
    @Environment(\.dismiss) private var dismiss

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var shownKey: String { keyEdited ? key : Gallery.slugify(trimmed) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("New Persona").font(Theme.TypeScale.sheetTitle)
                Text("One of your business identities, with its own galleries, branding and web server.")
                    .font(Theme.TypeScale.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding([.horizontal, .top], 20)
            Form {
                TextField("Name", text: $name, prompt: Text("Studio"))
                TextField("Gallery key", text: Binding(get: { shownKey }, set: { key = $0; keyEdited = true }), prompt: Text("studio"))
                    .help("Saved in each of its galleries' gallery.json as \"persona\". Lowercase letters, digits and hyphens.")
            }
            .formStyle(.grouped)
            .frame(height: 150)
            HStack {
                Text("Galleries that already name this key join it at once.").font(Theme.TypeScale.small).foregroundStyle(.tertiary)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction).navigationTag("sheet.cancel")
                Button("Add Persona") {
                    onAdd(registry.add(name: trimmed, id: shownKey))
                    dismiss()
                }
                .glitchyButton().keyboardShortcut(.defaultAction)
                .disabled(trimmed.isEmpty)
            }
            .padding(20)
        }
        .frame(width: 460)
    }
}

private struct PersonaPane: View {
    let context: PersonaContext
    @Binding var id: String
    @State private var imageError: String?
    @State private var formError: String?
    @State private var workbenchRefusal: String?
    @State private var changingKey = false
    @State private var newKey = ""

    private var persona: Binding<Persona> { context.binding(id) }
    private var registry: PersonaRegistry { context.registry }

    var body: some View {
        Form {
            Section {
                TextField("Name", text: persona.name, prompt: Text("What you call this persona"))
                LabeledContent("Gallery key") {
                    HStack(spacing: 10) {
                        Text(id).font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
                        Button("Change…") { newKey = id; changingKey = true }
                            .help("Rename the key; the galleries listed in LightTable that use it are updated")
                    }
                }
                LabeledContent("Cover") {
                    ImageWell(url: registry.imageURL(.cover, for: persona.wrappedValue), aspect: 3 / 2, width: 120,
                              placeholder: "photo.on.rectangle", choose: { choose(.cover) },
                              remove: { registry.clearImage(.cover, for: id) })
                }
            } header: {
                Text("Persona")
            } footer: {
                Text("The name and cover are for you, on the persona picker. With no cover, the card shows a gallery's.")
                    .foregroundStyle(.secondary)
            }

            Section {
                FolderRow(title: "Clients folder", ref: persona.wrappedValue.clientsFolder, placeholder: "Asked for when you add a first client",
                          choose: { choose(folder: \.clientsFolder, kind: "Clients") }, forget: { setFolder(\.clientsFolder, nil) })
                FolderRow(title: "Templates folder", ref: persona.wrappedValue.templatesFolder, placeholder: "Optional: PDFs to start documents from",
                          choose: { choose(folder: \.templatesFolder, kind: "Templates") }, forget: { setFolder(\.templatesFolder, nil) })
                LabeledContent("Blank release form") {
                    HStack(spacing: 8) {
                        Text(registry.releaseFormURL(for: persona.wrappedValue) == nil ? "None" : "Chosen (PDF)")
                            .foregroundStyle(.secondary)
                        Button(registry.releaseFormURL(for: persona.wrappedValue) == nil ? "Choose…" : "Change…") { chooseReleaseForm() }
                        if registry.releaseFormURL(for: persona.wrappedValue) != nil {
                            Button("Remove") { registry.clearReleaseForm(for: id) }
                        }
                    }
                }
                if let formError { Text(formError).font(.caption).foregroundStyle(.red) }
            } header: {
                Text("Clients and documents")
            } footer: {
                Text("Each client gets a Finder folder inside the Clients folder, with their documents. The Templates folder's PDFs are offered by New from Template. LightTable never moves or deletes anything in either; Forget only forgets the choice. The blank release form is a PDF you supply (LightTable keeps a copy); it goes up as release-form.pdf with every gallery that requires a release, for visitors to download.")
                    .foregroundStyle(.secondary)
            }

            Section {
                FolderRow(title: "Finals folder", ref: persona.wrappedValue.finalsFolder, placeholder: "Not set",
                          choose: { choose(folder: \.finalsFolder, kind: "Finals") }, forget: { setFolder(\.finalsFolder, nil) })
                // Alpha 52: unset, it is <RAW Workbench location>/<persona name>; while neither is set, the location is offered here.
                FolderRow(title: RawWorkbench.personaRow, ref: persona.wrappedValue.photoDumpFolder,
                          placeholder: context.library.places.rawWorkbench.map { RawWorkbench.shortPath(RawWorkbench.personaFolder(persona.wrappedValue, in: $0.url)) + " (default)" } ?? "Not set",
                          choose: { choose(folder: \.photoDumpFolder, kind: RawWorkbench.name) }, forget: { setFolder(\.photoDumpFolder, nil) })
                if let workbenchRefusal { Text(workbenchRefusal).font(.caption).foregroundStyle(.orange) }
            } header: {
                Text("Photoshoots")
            } footer: {
                Text("A new photoshoot with no client gets a folder of its own in each: Finals and photoshoot.json in the Finals folder, the originals in the RAW Workbench folder. The RAW Workbench location, client photoshoots and backups are set in Settings › Photoshoots.")
                    .foregroundStyle(.secondary)
            }

            Section {
                TextField("Business name", text: persona.businessName, prompt: Text("Your studio's name"))
                TextField("Tagline", text: persona.tagline, prompt: Text("A short line under the name"))
                LabeledContent("Logo") {
                    ImageWell(url: registry.imageURL(.logo, for: persona.wrappedValue), aspect: 1, width: 56,
                              placeholder: "photo.badge.plus", choose: { choose(.logo) },
                              remove: { registry.clearImage(.logo, for: id) })
                }
                ColorPicker("Accent colour", selection: accentBinding, supportsOpacity: false)
                    .help("The colour of links and buttons on this persona's gallery pages")
                BrandPreview(persona: persona.wrappedValue, logo: registry.imageURL(.logo, for: persona.wrappedValue))
                if let imageError { Text(imageError).font(.caption).foregroundStyle(.red) }
            } header: {
                Text("Business and branding")
            } footer: {
                Text("Shown to clients on this persona's gallery pages once publishing arrives. The app keeps its own colours.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(height: 540)
        .alert("Change gallery key", isPresented: $changingKey) {
            TextField("Key", text: $newKey)
            Button("Change") { if let new = context.changeID(id, to: newKey) { id = new } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Galleries name their persona by this key in gallery.json. LightTable updates the galleries it lists; others keep the old key.")
        }
    }

    private func choose(folder key: WritableKeyPath<Persona, FolderRef?>, kind: String) {
        let name = persona.wrappedValue.name.isEmpty ? "this persona" : persona.wrappedValue.name
        let message = switch kind {
        case "Clients": "Choose the Clients folder for \(name). Each client gets a folder of their own inside it; nothing already there is moved or changed."
        case "Templates": "Choose the Templates folder for \(name). Its PDFs are offered when adding a document to a client."
        default: "Choose the \(kind) folder for \(name)'s photoshoots with no client. Each new photoshoot gets a folder of its own inside it; nothing already there is moved or changed."
        }
        guard let url = ClientsFolder.choose(message: message, prompt: "Use as \(kind) Folder", from: persona.wrappedValue[keyPath: key]?.url) else { return }
        // Review fix 5: the RAW Workbench folder is refused in iCloud, another cloud folder or on a network drive; only
        // when choosing (a folder already set is never touched).
        if key == \.photoDumpFolder, let refusal = RawWorkbench.refusal(url) { workbenchRefusal = refusal; return }
        if key == \.photoDumpFolder { workbenchRefusal = nil }
        setFolder(key, FolderRef(url))
    }

    private func setFolder(_ key: WritableKeyPath<Persona, FolderRef?>, _ ref: FolderRef?) {
        var changed = persona.wrappedValue
        changed[keyPath: key] = ref
        registry.update(changed)
        Task { await context.library.clientsFolderChanged() }
    }

    private var accentBinding: Binding<Color> {
        Binding(get: { Color(hex: persona.wrappedValue.accentHex) ?? Theme.accent },
                set: { persona.wrappedValue.accentHex = $0.hexString })
    }

    private func chooseReleaseForm() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.prompt = "Use as Release Form"
        panel.message = "A blank release form for this persona's galleries, as a PDF. LightTable keeps a copy, so the original can move."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try registry.setReleaseForm(from: url, for: id)
            formError = nil
        } catch {
            formError = "Couldn't use that release form: \(error.localizedDescription)"
        }
    }

    private func choose(_ kind: PersonaImage) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = kind == .logo ? [.png, .jpeg, .svg, .tiff, .heic] : [.jpeg, .png, .heic, .tiff, .webP]
        panel.prompt = kind == .logo ? "Use as Logo" : "Use as Cover"
        panel.message = "LightTable keeps a copy, so the original can move."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try registry.setImage(kind, from: url, for: id)
            imageError = nil
        } catch {
            imageError = "Couldn't copy the image: \(error.localizedDescription)"
        }
    }
}

/// A chosen folder's name and path, with Choose (or Change), Show in Finder and Forget.
struct FolderRow: View {
    let title: String
    let ref: FolderRef?
    let placeholder: String
    let choose: () -> Void
    let forget: () -> Void

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 10) {
                VStack(alignment: .trailing, spacing: 1) {
                    if let ref {
                        Text(ref.url.lastPathComponent).lineLimit(1)
                        Text(ref.exists ? displayPath(ref.url) : "Not found: \(displayPath(ref.url))")
                            .font(Theme.TypeScale.small).foregroundStyle(ref.exists ? Color.secondary : Color.orange)
                            .lineLimit(1).truncationMode(.head)
                    } else {
                        Text(placeholder).foregroundStyle(.tertiary).lineLimit(1)
                    }
                }
                Menu {
                    if let ref {
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([ref.url]) }.disabled(!ref.exists)
                        Divider()
                        Button("Forget This Folder", action: forget)
                    }
                } label: {
                    Text(ref == nil ? "Choose…" : "Change…")
                } primaryAction: {
                    choose()
                }
                .fixedSize()
                .help(ref == nil ? "Pick the folder" : "Pick another folder, or open the menu to show or forget this one")
            }
        }
    }

    private func displayPath(_ url: URL) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return url.path.hasPrefix(home) ? "~" + url.path.dropFirst(home.count) : url.path
    }
}

/// An image with Choose and Remove beside it.
private struct ImageWell: View {
    let url: URL?
    let aspect: CGFloat
    let width: CGFloat
    let placeholder: String
    let choose: () -> Void
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let url, let image = NSImage(contentsOf: url) {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: aspect == 1 ? .fit : .fill)
                        .padding(aspect == 1 ? 4 : 0)
                } else {
                    Image(systemName: placeholder).font(.system(size: 18, weight: .light)).foregroundStyle(.tertiary)
                }
            }
            .frame(width: width, height: width / aspect)
            .background(Theme.raised)
            .clipShape(RoundedRectangle(cornerRadius: ChromeStyle.corner, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: ChromeStyle.corner, style: .continuous).strokeBorder(Theme.hairline))
            VStack(alignment: .leading, spacing: 6) {
                Button(url == nil ? "Choose…" : "Replace…", action: choose).help("LightTable keeps its own copy")
                if url != nil { Button("Remove", action: remove) }
            }
        }
    }
}

/// How the name, tagline, logo and colour sit together, roughly as a gallery's gate would show them.
private struct BrandPreview: View {
    let persona: Persona
    let logo: URL?

    var body: some View {
        let accent = Color(hex: persona.accentHex) ?? Theme.accent
        HStack(spacing: 12) {
            if let logo, let image = NSImage(contentsOf: logo) {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit).frame(height: 30)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(persona.businessName.isEmpty ? "Your business" : persona.businessName)
                    .font(Theme.TypeScale.headline)
                    .foregroundStyle(persona.businessName.isEmpty ? .tertiary : .primary)
                    .lineLimit(1)
                if !persona.tagline.isEmpty {
                    Text(persona.tagline).font(Theme.TypeScale.small).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Text("View gallery").font(.system(size: 12, weight: .medium)).foregroundStyle(.white)
                .padding(.horizontal, 12).padding(.vertical, 6).background(accent, in: RoundedRectangle(cornerRadius: ChromeStyle.corner, style: .continuous))
        }
        .padding(12)
        .background(Theme.well, in: RoundedRectangle(cornerRadius: ChromeStyle.corner, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Preview of this persona's branding")
    }
}

private struct ServerPane: View {
    let context: PersonaContext
    let id: String
    @State private var apiKey = ""
    @State private var keyState: KeyState = .unknown
    @State private var testing = false
    @State private var outcome: ConnectionTest.Outcome?

    init(context: PersonaContext, id: String, outcome: ConnectionTest.Outcome?) {
        self.context = context
        self.id = id
        _outcome = State(initialValue: outcome)
    }

    enum KeyState: Equatable {
        case unknown, none, saved, failed(String)
    }

    private var server: Binding<WebServer> { context.binding(id).server }

    var body: some View {
        Form {
            Section {
                TextField("Host", text: server.host, prompt: Text("server.example.com"))
                TextField("SSH user", text: server.user, prompt: Text("username"))
                TextField("Port", value: server.port, format: .number.grouping(.never), prompt: Text("22"))
                LabeledContent("Private key") {
                    HStack {
                        TextField("Private key", text: server.keyPath, prompt: Text("~/.ssh/id_ed25519 (optional)"))
                            .labelsHidden()
                        Button("Choose…", action: chooseKey).help("Pick the key file. Only its path is saved; LightTable never reads it.")
                    }
                }
            } header: {
                Text("SSH")
            } footer: {
                Text("This persona's own server. Only the key's path is stored, never the key. Leave it empty to use your SSH configuration and agent.")
                    .foregroundStyle(.secondary)
            }

            Section {
                TextField("Site address", text: server.siteAddress, prompt: Text("gallery.example.com"))
                LabeledContent("API key") {
                    HStack {
                        SecureField("API key", text: $apiKey, prompt: Text(keyState == .saved ? "Saved in the Keychain" : "Optional"))
                            .labelsHidden()
                        Button(keyState == .saved && apiKey.isEmpty ? "Remove" : "Save", action: saveKey)
                            .disabled(apiKey.isEmpty && keyState != .saved)
                            .help("Kept in your Keychain for this persona only, never in a file")
                    }
                }
                if case let .failed(message) = keyState {
                    Label(message, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } header: {
                Text("Website")
            }

            Section {
                TextField("DEV folder", text: server.devPath, prompt: Text("public_html/dev/proofs"))
                TextField("DEV address", text: server.devAddress, prompt: Text("dev.gallery.example.com"))
                TextField("LIVE folder", text: server.livePath, prompt: Text("public_html/proofs"))
            } header: {
                Text("Publishing")
            } footer: {
                Text("The display engine's folder on the server for each, relative to the SSH user's home. LIVE uses the site address above and stays off until its folder is set. With no host, the DEV folder is a folder on this Mac, for trying publishing with no server.")
                    .foregroundStyle(.secondary)
            }

            Section {
                HStack(alignment: .firstTextBaseline) {
                    Button(action: test) {
                        if testing { ProgressView().controlSize(.small).padding(.horizontal, 20) } else { Text("Test Connection") }
                    }
                    .disabled(testing || ConnectionTest.problem(with: server.wrappedValue) != nil)
                    .help("Logs in once over SSH and runs nothing but `true`. Never retried.")
                    Text(ConnectionTest.problem(with: server.wrappedValue) ?? "Runs: " + ConnectionTest.commandLine(for: server.wrappedValue))
                        .font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(3).textSelection(.enabled)
                }
                if let outcome { OutcomeView(outcome: outcome) }
            } header: {
                Text("Connection")
            } footer: {
                Text("One login attempt per press. Some hosts block repeated failed logins, so check the details before trying again.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(height: 540)
        .onAppear(perform: loadKeyState)
        .onChange(of: server.wrappedValue) { outcome = nil }
    }

    private func loadKeyState() {
        guard keyState == .unknown else { return }
        switch context.registry.apiKey(for: id) {
        case let .success(key): keyState = key == nil ? .none : .saved
        case let .failure(failure): keyState = .failed(failure.message)
        }
    }

    private func saveKey() {
        switch context.registry.setAPIKey(apiKey, for: id) {
        case .success:
            keyState = apiKey.isEmpty ? .none : .saved
            apiKey = ""
        case let .failure(failure):
            // The key stays in this field for this session only; nothing is written anywhere else.
            keyState = .failed(failure.message)
        }
    }

    private func chooseKey() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.showsHiddenFiles = true
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".ssh")
        panel.prompt = "Use This Key"
        panel.message = "Choose your SSH private key. LightTable saves only its path and never opens the file."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        server.wrappedValue.keyPath = url.path.hasPrefix(home) ? "~" + url.path.dropFirst(home.count) : url.path
    }

    private func test() {
        testing = true
        outcome = nil
        let server = server.wrappedValue
        Task {
            let result = await ConnectionTest.run(server)
            outcome = result
            testing = false
        }
    }
}

private struct OutcomeView: View {
    let outcome: ConnectionTest.Outcome

    var body: some View {
        switch outcome {
        case let .success(message):
            Label(message, systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.callout)
        case let .failure(message), let .invalid(message):
            Label {
                Text(message).font(.callout.monospaced()).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
            }
        }
    }
}

extension Color {
    init?(hex: String) {
        var text = hex.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6, let value = Int(text, radix: 16) else { return nil }
        self.init(.sRGB, red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
    }

    var hexString: String {
        guard let c = NSColor(self).usingColorSpace(.sRGB) else { return "#000000" }
        return String(format: "#%02X%02X%02X", Int(round(c.redComponent * 255)), Int(round(c.greenComponent * 255)), Int(round(c.blueComponent * 255)))
    }
}
