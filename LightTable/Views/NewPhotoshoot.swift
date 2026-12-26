//
//  NewPhotoshoot.swift
//  LightTable
//
//  Alpha 32. The New Photoshoot sheet (from Home's New Photoshoot button and File › New Photoshoot…) and the
//  Photoshoots settings tab: the Clients folders at each place and the list of backup destinations. The sheet shows
//  where each folder will go before anything is made; Create Photoshoot makes them (PhotoshootMaker) and adds the
//  Finals folder as a gallery. No card is read here.
//

import SwiftUI

struct NewPhotoshootSheet: View {
    let library: Library
    /// FIN3: the new photoshoot (no gallery is made), and whether Create and Add was chosen (its screen then opens Add
    /// from a Card or Folder).
    let onCreate: (Photoshoot.ID, Bool) -> Void
    /// Alpha 48: the photoshoot "Use an existing folder" recorded.
    let onAddExisting: (Photoshoot.ID) -> Void
    @State private var mode: NewPhotoshootMode
    @State private var personaID: String?
    @State private var personaPicked = false
    @State private var name = ""
    @State private var hasShootDate = false
    @State private var shootDate = Date()
    @State private var kind = GalleryType.client
    @State private var clientID: String?
    @State private var failure: String?
    /// Alpha 39: another folder for the photoshoot's own folder, chosen with the folder picker; nil for the default.
    @State private var location: URL?
    /// Bumped after a folder is chosen here, so the plan is worked out again.
    @State private var refresh = 0
    /// Review fix F4 (alpha 52): the backup destinations' places, worked out off the main thread.
    @State private var destinations: [PhotoshootPlan.Place]?
    @Environment(\.dismiss) private var dismiss

    init(library: Library, persona: String?, mode: NewPhotoshootMode = .newFolders, onCreate: @escaping (Photoshoot.ID, Bool) -> Void,
         onAddExisting: @escaping (Photoshoot.ID) -> Void = { _ in }) {
        self.library = library
        self.onCreate = onCreate
        self.onAddExisting = onAddExisting
        _mode = State(initialValue: mode)
        let personas = library.personas.visible(showExamples: library.showDemo)
        _personaID = State(initialValue: personas.first { $0.id == persona }?.id ?? personas.first?.id)
    }

    private var personas: [Persona] { library.visiblePersonas }
    private var persona: Persona? { library.personas.persona(personaID) }
    private var client: Client? { clientID.flatMap { id in library.allClients.first { $0.id == id } } }

    private var plan: PhotoshootPlan? {
        _ = refresh
        return persona.map { p in
            // Until the check off the main thread is back, each destination reads as not reached (no disk is read here).
            let checked = destinations ?? PhotoshootPlan.destinationPlaces(name: name, persona: p, client: client, destinations: library.places.backups,
                                                                          isFolder: { _ in false })
            return PhotoshootPlan.make(name: name, kind: kind, persona: p, client: client, places: library.places, location: location, destinations: checked)
        }
    }

    private struct DestinationKey: Hashable {
        let name: String, persona: String?, client: String?, refresh: Int, destinations: [BackupDestination]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "camera.fill").font(.system(size: 17)).foregroundStyle(.tint)
                    .frame(width: 40, height: 40).background(Theme.accent.opacity(0.12), in: Circle())
                VStack(alignment: .leading, spacing: 3) {
                    Text("New Photoshoot").font(Theme.TypeScale.sheetTitle)
                    Text(mode == .newFolders
                         ? "Makes the photoshoot's folders and a gallery for its Finals. Create and Add then copies originals in from a card or folder."
                         : "Records a photoshoot already on disk, one folder at a time. Nothing is moved, renamed or copied, and no folder is made.")
                        .font(Theme.TypeScale.caption).foregroundStyle(.secondary).lineLimit(2, reservesSpace: true)
                }
            }
            // Alpha 48: the only way a photoshoot is made or registered; the choice sits in a fixed slot under the title.
            HStack(spacing: 2) {
                HomeSwitch.half(NewPhotoshootMode.newFolders.label, symbol: "folder.badge.plus", chosen: mode == .newFolders,
                                tag: "newPhotoshoot.newFolders",
                                help: (chosen: "Making new folders for this photoshoot", other: "Make new folders for this photoshoot")) { mode = .newFolders }
                HomeSwitch.half(NewPhotoshootMode.existingFolder.label, symbol: "folder", chosen: mode == .existingFolder,
                                tag: "newPhotoshoot.existing",
                                help: (chosen: "Recording a photoshoot already on disk", other: "Record a photoshoot already on disk: its Originals and Finals folders stay where they are")) { mode = .existingFolder }
            }
            .modifier(SwitchFrame())

            switch mode {
            case .newFolders: newFolders
            case .existingFolder:
                AddExistingPhotoshootSheet(library: library, persona: personaID, embedded: true, onAdd: onAddExisting)
            }
        }
        .padding(20)
        // Alpha 65: 580, as Add from a Card or Folder: at the 960 minimum a 600-wide sheet, now 782 tall, reached over
        // the sidebar's Settings by 6 pt.
        .frame(width: 580)
        .task(id: DestinationKey(name: name, persona: personaID, client: clientID, refresh: refresh, destinations: library.places.backups)) {
            guard let persona else { destinations = nil; return }
            destinations = await PhotoshootPlan.checkDestinations(name: name, persona: persona, client: client, destinations: library.places.backups)
        }
    }

    @ViewBuilder private var newFolders: some View {
            Card { VStack(alignment: .leading, spacing: 0) {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                    GridRow {
                        Text("Persona").gridColumnAlignment(.trailing)
                        // Alpha 48: the kind is labelled Type, so it is never read as the name; alpha 48b: on the Persona row,
                        // so the sheet fits a 960-point window.
                        HStack(spacing: 8) {
                            Picker("Persona", selection: Binding(get: { personaID }, set: { personaID = $0; personaPicked = true })) {
                                ForEach(personas) { Text($0.name.isEmpty ? "Untitled" : $0.name).tag(Optional($0.id)) }
                            }
                            .labelsHidden().fixedSize()
                            Text(PhotoshootWords.typeLabel).padding(.leading, 12)
                            Picker(PhotoshootWords.typeLabel, selection: $kind) {
                                ForEach(GalleryType.allCases) { Text($0.label).tag($0) }
                            }
                            .labelsHidden().fixedSize()
                            .help("The type of photoshoot, which becomes its gallery's type")
                        }
                    }
                    GridRow {
                        Text("Name")
                        TextField("Name", text: $name, prompt: Text(PhotoshootWords.namePlaceholder)).labelsHidden()
                    }
                    GridRow {
                        Text("Photoshoot date")
                        HStack(spacing: 8) {
                            Toggle("Set", isOn: $hasShootDate).labelsHidden().toggleStyle(.checkbox)
                                .accessibilityLabel("Set the photoshoot date")
                            DatePicker("Photoshoot date",selection: $shootDate, displayedComponents: .date)
                                .labelsHidden().disabled(!hasShootDate)
                            if !hasShootDate {
                                Text("Left blank, it is read from the photos once they are imported.")
                                    .font(Theme.TypeScale.small).foregroundStyle(.tertiary)
                            }
                        }
                        .help("When the photoshoot happened. Optional: otherwise taken from the capture dates of the originals")
                    }
                    GridRow {
                        Text("Client")
                        Picker("Client", selection: Binding(get: { clientID }, set: chooseClient)) {
                            Text("No client").tag(String?.none)
                            if !library.allClients.isEmpty { Divider() }
                            ForEach(library.allClients) { Text($0.name).tag(Optional($0.id)) }
                        }
                        .labelsHidden().fixedSize()
                    }
                    GridRow {
                        Text("Location")
                        Picker("Location", selection: Binding(get: { location == nil ? "default" : "chosen" }, set: chooseLocation)) {
                            Text(client == nil ? "\(persona.map { $0.name.isEmpty ? "Untitled" : $0.name } ?? "The persona")'s Finals folder"
                                               : "The client's folder in the Finals Clients folder").tag("default")
                            if let location { Text(location.lastPathComponent).tag("chosen") }
                            Divider()
                            Text("Other Location…").tag("other")
                        }
                        .labelsHidden().fixedSize()
                        .help("Where the photoshoot's folder goes, with photoshoot.json and Finals inside it. The originals go in the RAW Workbench.")
                    }
                }
                Text("The name is the folder's name, exactly as typed.").font(Theme.TypeScale.small).foregroundStyle(.tertiary)
                    .padding(.top, 8)
            } }

            Card {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Create will make exactly these").font(Theme.TypeScale.headline)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 3) {
                            let creates = plan?.creates ?? []
                            if creates.isEmpty {
                                Text("Nothing yet: the name and places above are not settled.").foregroundStyle(.secondary)
                            }
                            ForEach(creates, id: \.self) { url in
                                Text(url.path).lineLimit(1).truncationMode(.head).textSelection(.enabled)
                            }
                        }
                        .font(.system(size: 11, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    // A fixed size, so the sheet never resizes as the list changes (docs/UI-STABILITY.md).
                    .frame(height: 72)
                }
            }

            // Alpha 52: no RAW Workbench location and no folder of the persona's own: set it here, in one row.
            if let persona, client == nil, RawWorkbench.needsSetUp(persona, places: library.places) {
                Card { RawWorkbenchLocationRow(places: library.places) }
            }
            if let plan {
                Card {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("These places will be used").font(Theme.TypeScale.headline)
                        ForEach(plan.places) { row($0, plan: plan) }
                        if plan.backups.isEmpty {
                            Text("No backup destinations are set up. They can be added in Settings › Photoshoots.")
                                .font(Theme.TypeScale.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }

            if let failure {
                Text(failure).font(Theme.TypeScale.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                if let problem = plan?.problem ?? (persona == nil ? "Add a persona first." : nil) {
                    Text(problem).font(Theme.TypeScale.small).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction).navigationTag("sheet.cancel")
                Button("Create and Add from a Card…") { create(adding: true) }
                    .help("Create the photoshoot, then choose a card or folder to copy its originals from")
                    .disabled(plan == nil || plan?.problem != nil)
                Button("Create Photoshoot") { create(adding: false) }
                    .glitchyButton().keyboardShortcut(.defaultAction)
                    .disabled(plan == nil || plan?.problem != nil)
            }
    }

    private func chooseLocation(_ choice: String) {
        switch choice {
        case "default": location = nil
        case "other":
            guard let url = ClientsFolder.choose(message: "Choose the folder this photoshoot's folder goes in. Nothing already there is moved or changed.",
                                                 prompt: "Use This Location") else { return }
            location = url
        default: break
        }
    }

    private func chooseClient(_ id: String?) {
        clientID = id
        personaID = PhotoshootPlan.persona(for: client, current: personaID, picked: personaPicked, places: library.places)
    }

    @ViewBuilder
    private func row(_ place: PhotoshootPlan.Place, plan: PhotoshootPlan) -> some View {
        let (status, colour) = Self.status(place)
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: place.refuses ? "exclamationmark.circle" : place.state == .willCreate ? "folder.badge.plus" : "folder")
                .foregroundStyle(colour).frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(place.label).font(.system(size: 13, weight: .medium))
                    Text(status).font(Theme.TypeScale.small).foregroundStyle(colour)
                }
                if let shown = place.kind == .finals ? place.folder.map { _ in plan.finalsFolder } : place.kind == .photoDump ? place.folder : place.originals {
                    Text(PhotoshootPlan.shown(shown)).font(Theme.TypeScale.small).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.head).textSelection(.enabled)
                }
            }
            Spacer(minLength: 0)
            if place.state == .notSet, canChoose(place) {
                Button("Choose…") { choose(place) }
            }
        }
    }

    /// Finals and the working copy can be chosen here; a destination's folders are set in Settings › Photoshoots.
    private func canChoose(_ place: PhotoshootPlan.Place) -> Bool { place.kind == .finals || place.kind == .photoDump }

    static func status(_ place: PhotoshootPlan.Place) -> (String, Color) {
        // A destination that is not set up here or is offline is stated plainly, never as a warning (Organising first).
        if case .backup = place.kind {
            switch place.state {
            // Alpha 51: Create makes nothing on a destination; the backup job makes the photoshoot's own folder there.
            case .notSet: return ("not set up: left out", .secondary)
            case .missingParent: return ("no \(place.blocker?.lastPathComponent ?? "persona or client") folder there: no backup until you make it", .secondary)
            case .offline: return ("offline: backed up once it is back", .secondary)
            case .willCreate: return ("backed up there by the backup job", .secondary)
            default: break
            }
        }
        return switch place.state {
        case .willCreate: ("will be created", .secondary)
        case .exists: ("already exists, refused", .red)
        case .notSet: ("not set", .orange)
        case .unreachable: ("can't be reached", .red)
        case .offline: ("offline: will be queued", .orange)
        case .missingParent: ("folder missing, refused", .red)
        }
    }

    private func choose(_ place: PhotoshootPlan.Place) {
        guard var persona else { return }
        let finals = place.kind == .finals
        let what = finals ? "Finals" : RawWorkbench.name
        if client != nil {
            guard let url = ClientsFolder.choose(message: "Choose the Clients folder for \(finals ? "Finals" : "the RAW Workbench"). Each client's photoshoots go in a folder of their own inside it.",
                                                 prompt: "Use as Clients Folder") else { return }
            if finals { library.places.finalsClientsFolder = FolderRef(url) } else { library.places.photoDumpClientsFolder = FolderRef(url) }
        } else {
            guard let url = ClientsFolder.choose(message: "Choose the \(what) folder for \(persona.name)'s photoshoots with no client.",
                                                 prompt: "Use as \(what) Folder") else { return }
            if finals { persona.finalsFolder = FolderRef(url) } else { persona.photoDumpFolder = FolderRef(url) }
            library.personas.update(persona)
        }
        refresh += 1
    }

    private func create(adding: Bool) {
        guard let plan else { return }
        do {
            _ = try library.createPhotoshoot(plan, shootDay: hasShootDate ? ShootDay.string(shootDate) : nil)
            dismiss()
            if let folder = plan.finals.folder { onCreate(folder.standardizedFileURL, adding) }
        } catch {
            failure = error.localizedDescription
            refresh += 1
        }
    }
}

/// Settings › Photoshoots: where client photoshoots go at each place, and the backup destinations.
struct PhotoshootSettingsView: View {
    @Bindable var places: StoragePlaces
    /// Alpha 59: for the line saying where the personas are kept.
    var library: Library?
    @State private var naming: URL?
    @State private var newName = ""
    /// Alpha 49: the preview cache's files and bytes, counted when Settings opens.
    @State private var previews: (files: Int, bytes: Int64)?
    @State private var confirmingClear = false
    @State private var clientsRefusal: String?
    @State private var cleared: String?

    var body: some View {
        Form {
            // Alpha 52: the RAW Workbench's location, on this Mac.
            Section {
                RawWorkbenchLocationRow(places: places)
                // Alpha 63: whether its drive is connected, and pointing every record at a new place.
                if let library { RawWorkbenchMoveRow(library: library) }
            } header: {
                Text(RawWorkbench.name)
            }
            // Slice H: the Photography Vault, the long-term backup drive.
            // Once the Vault is set it is also a backup destination: its card below carries this row, so it shows once.
            if let library, !places.backups.contains(where: { $0.id == PhotographyVault.destinationID }) {
                Section { PhotographyVaultRow(library: library) } header: { Text(PhotographyVault.name) }
            }
            Section {
                FolderRow(title: "Finals", ref: places.finalsClientsFolder, placeholder: "Not set",
                          choose: { pick("Finals") { places.finalsClientsFolder = $0 } }, forget: { places.finalsClientsFolder = nil })
                FolderRow(title: RawWorkbench.name, ref: places.photoDumpClientsFolder, placeholder: "Not set",
                          choose: { pick("the RAW Workbench") { clientsRefusal = places.setPhotoDumpClientsFolder($0.url) } },
                          forget: { places.photoDumpClientsFolder = nil; clientsRefusal = nil })
                // Review fix 5: refused like the RAW Workbench location.
                if let clientsRefusal { Text(clientsRefusal).font(Theme.TypeScale.small).foregroundStyle(.orange) }
            } header: {
                Text("Clients folders")
            } footer: {
                Text("A client photoshoot goes in the client's folder inside these, whatever the persona. Each backup destination has its own below.")
                    .foregroundStyle(.secondary)
            }

            ForEach(places.backups) { destination in
                let isVault = library != nil && destination.id == PhotographyVault.destinationID
                Section {
                    if isVault, let library {
                        PhotographyVaultRow(library: library)
                    } else {
                        TextField("Name", text: Binding(get: { destination.name }, set: { var d = destination; d.name = $0; places.updateBackup(d) }))
                    }
                    // Alpha 51: off until he switches it on; nothing is copied to it while off.
                    Toggle(BackupWords.switchLabel, isOn: Binding(get: { destination.enabled }, set: { var d = destination; d.enabled = $0; places.updateBackup(d) }))
                        .help(BackupWords.switchHelp + " The persona's folder (and a client's inside it) must already be there; LightTable makes only each photoshoot's own folder.")
                    if !isVault {
                        FolderRow(title: "Folder", ref: destination.root, placeholder: "Not set",
                                  choose: { pick(destination.name) { var d = destination; d.root = $0; places.updateBackup(d) } },
                                  forget: { var d = destination; d.root = nil; places.updateBackup(d) })
                    }
                    if let root = destination.root, !root.exists {
                        Text("Offline: nothing is backed up to it until it is back.").font(Theme.TypeScale.small).foregroundStyle(.secondary)
                    }
                    FolderRow(title: "Clients folder", ref: destination.clientsFolder, placeholder: "Not set",
                              choose: { pick("\(destination.name)'s clients") { var d = destination; d.clientsFolder = $0; places.updateBackup(d) } },
                              forget: { var d = destination; d.clientsFolder = nil; places.updateBackup(d) })
                    if !isVault {
                        Button("Remove Destination", role: .destructive) { places.removeBackup(destination.id) }
                            .help("Forget this destination. Nothing on it is touched.")
                    }
                } header: {
                    Text(destination.name.isEmpty ? "Backup destination" : destination.name)
                }
            }

            Section {
                ForEach(places.suggestedVolumes(), id: \.self) { volume in
                    LabeledContent(volume.lastPathComponent) {
                        Button("Add") { places.addBackup(name: volume.lastPathComponent, root: FolderRef(volume)) }
                    }
                }
                Button("Add Backup Destination…") {
                    pick("a new backup destination") { places.addBackup(name: "", root: $0) }
                }
            } header: {
                Text(places.backups.isEmpty ? "Backup destinations" : "Another destination")
            } footer: {
                Text("A destination's folder holds one folder per persona, named like the persona's Finals folder; LightTable makes only each photoshoot's own folder there, with Originals inside. The RAW Workbench is never a backup.")
                    .foregroundStyle(.secondary)
            }

            // Alpha 42: last in the form, so nothing above it moves.
            Section {
                TextField("LightCraft app", text: $places.lightCraft.app, prompt: Text(LightCraftSettings().app))
                TextField("lightcraft-cli", text: $places.lightCraft.cli, prompt: Text(LightCraftSettings().cli))
                TextField("Control port", value: $places.lightCraft.port, format: .number.grouping(.never), prompt: Text("7980"))
            } header: {
                Text("Edit in LightCraft")
            } footer: {
                Text("LightTable starts LightCraft with this port, on the photoshoot's own LightCraft Library, so it can add files to it later. If LightCraft was opened another way, quit it first. LightTable never quits it.")
                    .foregroundStyle(.secondary)
            }

            // Alpha 43: after LightCraft's, so nothing above it moves.
            Section {
                TextField("Lightroom Classic app", text: $places.lightCraft.lightroom, prompt: Text(Lightroom.defaultApp))
            } header: {
                Text("Edit in Lightroom Classic")
            } footer: {
                Text("A name or the app's full path. LightTable leaves the checked originals in a list for the LightTable plugin and brings Lightroom Classic forward; there, Library › Plug-in Extras › Add LightTable selection adds them. LightTable never quits Lightroom.")
                    .foregroundStyle(.secondary)
            }

            // Alpha 49: last in the form, so nothing above it moves.
            Section {
                LabeledContent("On this Mac") {
                    Text(previews.map { "\($0.files.formatted()) \($0.files == 1 ? "file" : "files"), \(ByteCountFormatter.string(fromByteCount: $0.bytes, countStyle: .file))" } ?? "Counting\u{2026}")
                        .monospacedDigit()
                }
                LabeledContent("Folder") {
                    Text(PhotoshootPlan.shown(PreviewCache.root)).lineLimit(1).truncationMode(.middle).help(PreviewCache.root.path)
                }
                HStack {
                    Text(cleared ?? "").font(Theme.TypeScale.small).foregroundStyle(.secondary).lineLimit(2)
                    Spacer()
                    Button("Clear Previews\u{2026}", role: .destructive) { confirmingClear = true }
                        .disabled((previews?.files ?? 0) == 0)
                        .help("Remove LightTable's previews from this Mac; nothing in Photography, Finals or the originals is touched")
                }
            } header: {
                Text("Previews")
            } footer: {
                Text("A preview of every original and final, kept on this Mac only, never in iCloud. A photoshoot whose drive is offline shows these. Clearing removes only these files; they are made again when each photoshoot opens.")
                    .foregroundStyle(.secondary)
            }

            SettingsPresetsSection()

            // LL-d: after Presets, so nothing above it moves.
            SettingsDenoiseRulesSection()

            // Alpha 59: last in the form, so nothing above it moves.
            if let library { SettingsLocationSection(library: library) }
        }
        .formStyle(.grouped)
        .task { await countPreviews() }
        .confirmationDialog("Clear \(previews?.files.formatted() ?? "all") previews?", isPresented: $confirmingClear) {
            Button("Clear Previews", role: .destructive) { clearPreviews() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Only the files in LightTable's Previews folder on this Mac are removed. Nothing in Photography, Finals, the originals or iCloud is touched. Until a photoshoot is opened again, its card and grid have no previews, and one whose drive is offline shows none.")
        }
        .frame(minWidth: 580, maxWidth: 1100, minHeight: 540, maxHeight: 540)
        .tint(Theme.accent)
    }

    private func countPreviews() async {
        previews = await Task.detached(priority: .utility) { PreviewCache.usage() }.value
    }

    private func clearPreviews() {
        Task {
            let outcome = await Task.detached(priority: .userInitiated) { PreviewCache.clear() }.value
            cleared = "Removed \(outcome.removed.formatted()) \(outcome.removed == 1 ? "file" : "files")."
                + (outcome.refused.isEmpty ? "" : " Left \(outcome.refused.count) that \(outcome.refused.count == 1 ? "is" : "are") not the cache's own: " + outcome.refused.map(\.name).joined(separator: ", ") + ".")
            await countPreviews()
        }
    }

    private func pick(_ what: String, set: (FolderRef) -> Void) {
        guard let url = ClientsFolder.choose(message: "Choose the folder for \(what). Nothing already there is moved or changed.",
                                             prompt: "Use This Folder") else { return }
        set(FolderRef(url))
    }
}
