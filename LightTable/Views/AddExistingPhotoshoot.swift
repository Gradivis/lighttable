//
//  AddExistingPhotoshoot.swift
//  LightTable
//
//  Alpha 40. Add an existing photoshoot, from Home's photoshoots side: one folder, chosen with the folder picker,
//  becomes a photoshoot as it is. The sheet shows exactly what Add will write before anything is written; nothing is
//  moved, renamed or copied and no folder is made (ExistingPhotoshootPlan). IMPORT-WB: except an Originals folder that is
//  not on the RAW Workbench, which is copied onto it by a verified ingest once the photoshoot is added; it is only read.
//

import AppKit
import SwiftUI

struct AddExistingPhotoshootSheet: View {
    let library: Library
    let onAdd: (Photoshoot.ID) -> Void
    /// The folder picker. The navigation check puts a fake folder of its own here, so no real picker opens in a check.
    static var choose: @MainActor (String) -> URL? = { message in
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = message
        panel.prompt = "Choose"
        return panel.runModal() == .OK ? panel.url : nil
    }

    @State private var folder: URL?
    @State private var name = ""
    @State private var nameTyped = false
    @State private var personaID: String?
    /// Whether the gallery.json that would be kept names no persona; read off the main thread when the Finals folder or
    /// the gallery choice changes, never in `plan`.
    @State private var keptNoPersona = false
    @State private var kind = GalleryType.client
    @State private var clientID: String?
    @State private var originals: URL?
    @State private var finals: URL?
    @State private var addGallery = false
    @State private var failure: String?
    /// IMPORT-WB: the Originals folder's kind of place, read off the main thread; Add waits for it.
    @State private var originalsKind: (url: URL, kind: OriginalsSource.Kind)?
    @State private var adding = false
    @Environment(\.dismiss) private var dismiss

    /// Alpha 48: shown inside New Photoshoot ("Use an existing folder"), under its title, so without a title of its own.
    let embedded: Bool

    init(library: Library, persona: String?, embedded: Bool = false, onAdd: @escaping (Photoshoot.ID) -> Void) {
        self.library = library
        self.embedded = embedded
        self.onAdd = onAdd
        let personas = library.personas.visible(showExamples: library.showDemo)
        _personaID = State(initialValue: personas.first { $0.id == persona }?.id ?? personas.first?.id)
    }

    private var persona: Persona? { library.personas.persona(personaID) }
    private var client: Client? { clientID.flatMap { id in library.allClients.first { $0.id == id } } }

    private var plan: ExistingPhotoshootPlan? {
        guard let folder, let persona else { return nil }
        let plan = ExistingPhotoshootPlan.make(folder: folder, name: name, kind: kind, persona: persona, client: client, originals: originals, finals: finals,
                                               addGallery: addGallery, registeredOffline: library.isRegisteredOffline(folder), listed: library.isListedPhotoshoot(folder))
        guard let originals else { return plan }
        guard let read = originalsKind, read.url == originals else { return nil }
        return library.withOriginalsCopy(plan, kind: read.kind)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !embedded {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "folder.badge.plus").font(.system(size: 17)).foregroundStyle(.tint)
                    .frame(width: 40, height: 40).background(Theme.accent.opacity(0.12), in: Circle())
                VStack(alignment: .leading, spacing: 3) {
                    Text("Add an existing photoshoot").font(Theme.TypeScale.sheetTitle)
                    Text("Choose one photoshoot's folder. It stays where it is: nothing in it is moved or renamed. Originals that are not on the RAW Workbench are copied onto it, and the folder they are in is never changed.")
                        .font(Theme.TypeScale.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            }

            Card { VStack(alignment: .leading, spacing: 0) {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                    GridRow {
                        Text("Folder").gridColumnAlignment(.trailing)
                        pathRow(folder, none: "Not chosen yet") {
                            Button(folder == nil ? "Choose Folder…" : "Choose Another…", action: chooseFolder)
                                .navigationTag("addExisting.choose")
                        }
                    }
                    // Alpha 48: Type labelled as in New Photoshoot; alpha 48b: on the Persona row, so the sheet fits a 960-point window.
                    GridRow {
                        Text("Persona")
                        HStack(spacing: 8) {
                            Picker("Persona", selection: $personaID) {
                                ForEach(library.visiblePersonas) { Text($0.name.isEmpty ? "Untitled" : $0.name).tag(Optional($0.id)) }
                            }
                            .labelsHidden().fixedSize()
                            Text(PhotoshootWords.typeLabel).padding(.leading, 12)
                            Picker(PhotoshootWords.typeLabel, selection: $kind) {
                                ForEach(GalleryType.allCases) { Text($0.label).tag($0) }
                            }
                            .labelsHidden().fixedSize()
                        }
                    }
                    GridRow {
                        Text("Name")
                        TextField("Name", text: Binding(get: { name }, set: { name = $0; nameTyped = true }),
                                  prompt: Text(PhotoshootWords.namePlaceholder)).labelsHidden()
                    }
                    GridRow {
                        Text("Client")
                        Picker("Client", selection: $clientID) {
                            Text("No client").tag(String?.none)
                            if !library.allClients.isEmpty { Divider() }
                            ForEach(library.allClients) { Text($0.name).tag(Optional($0.id)) }
                        }
                        .labelsHidden().fixedSize()
                    }
                    GridRow {
                        Text("Originals")
                        pathRow(originals, none: "None") {
                            Button("Choose…") {
                                originals = Self.choose("Choose this photoshoot's Originals folder. Unless it is on the RAW Workbench, its photos are copied onto it; it is never moved or changed.") ?? originals
                            }
                            Button("None") { originals = nil }.disabled(originals == nil)
                        }
                    }
                    GridRow {
                        Text("Finals")
                        pathRow(finals, none: "None") {
                            Button("Choose…") {
                                finals = Self.choose("Choose this photoshoot's Finals folder: the folder itself or a folder inside it.") ?? finals
                            }
                            Button("None") { finals = nil }.disabled(finals == nil)
                        }
                    }
                    GridRow {
                        Text("")
                        Toggle("Add Finals as a gallery", isOn: $addGallery).disabled(finals == nil)
                    }
                }
                Text("The name is the photoshoot's own; the folder keeps its name.").font(Theme.TypeScale.small).foregroundStyle(.tertiary)
                    .padding(.top, 8)
            } }

            Card {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Add will write exactly these").font(Theme.TypeScale.headline)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 3) {
                            let writes = plan?.writes ?? []
                            if plan?.relists == true {
                                Text(ExistingPhotoshootPlan.relistsNote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            } else if writes.isEmpty {
                                Text("Nothing yet: the folder and name above are not settled.").foregroundStyle(.secondary)
                            }
                            ForEach(writes, id: \.self) { url in
                                Text(url.path).lineLimit(1).truncationMode(.head).textSelection(.enabled)
                            }
                            if let line = plan?.problem == nil ? plan?.copyLine : nil {
                                Text(line).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                            }
                            if let plan, plan.problem == nil, plan.keepsGallerySidecar, let sidecar = plan.gallerySidecar {
                                Text("\(sidecar.path) is already there: kept as it is, not rewritten.")
                                    .foregroundStyle(.secondary).lineLimit(2).truncationMode(.head)
                                if keptNoPersona {
                                    Text("The existing gallery stays as it is, so it lists under Unassigned.")
                                        .foregroundStyle(.secondary).lineLimit(2)
                                }
                            }
                        }
                        .font(.system(size: 11, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    // A fixed size, so the sheet never resizes as the list changes (docs/UI-STABILITY.md).
                    .frame(height: 56)
                    .navigationTag("addExisting.writes")
                    Text("Nothing else is written now. picks.json and previews/ come later, when you pick or open the photoshoot.")
                        .font(Theme.TypeScale.small).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack {
                Text(failure ?? plan?.problem ?? (persona == nil ? "Add a persona first." : ""))
                    .font(Theme.TypeScale.small).foregroundStyle(failure == nil ? Color.secondary : Color.red)
                    .lineLimit(2).frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction).navigationTag("sheet.cancel")
                Button("Add Photoshoot", action: add)
                    .glitchyButton().keyboardShortcut(.defaultAction)
                    .disabled(plan == nil || plan?.problem != nil || adding)
            }
        }
        // Alpha 48b: inside New Photoshoot it takes that sheet's padding and width, rather than overflowing them.
        .padding(embedded ? 0 : 20)
        .frame(width: embedded ? nil : 600)
        .task(id: originals) {
            guard let url = originals else { return }
            let (roots, probe) = (library.originalsWorkbenchRoots, library.originalsProbe)
            let kind = await Task.detached(priority: .userInitiated) { OriginalsSource.kind(url, workbenchRoots: roots, probe: probe) }.value
            if !Task.isCancelled { originalsKind = (url, kind) }
        }
        .task(id: plan?.keepsGallerySidecar == true ? plan?.gallerySidecar : nil) {
            guard let sidecar = plan?.keepsGallerySidecar == true ? plan?.gallerySidecar : nil else {
                if !Task.isCancelled { keptNoPersona = false }
                return
            }
            let found = await Task.detached(priority: .utility) { ExistingPhotoshootPlan.namesNoPersona(sidecar) }.value
            // The detached read ignores cancellation, so a slower earlier one must not overwrite a newer answer.
            guard !Task.isCancelled else { return }
            keptNoPersona = found
        }
    }

    private func pathRow<Buttons: View>(_ url: URL?, none: String, @ViewBuilder buttons: () -> Buttons) -> some View {
        HStack(spacing: 8) {
            // B13: the full path on two lines (always two high, so the sheet never resizes), with its drive beside it.
            Text(url.map(\.path) ?? none).font(Theme.TypeScale.small).foregroundStyle(url == nil ? .tertiary : .secondary)
                .lineLimit(2, reservesSpace: true).truncationMode(.middle).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            FolderDriveTag(url: url)
            buttons()
        }
    }

    private func chooseFolder() {
        guard let url = Self.choose("Choose one photoshoot's folder. photoshoot.json is written in it; nothing in it is moved, renamed or changed.") else { return }
        folder = url
        failure = nil
        if !nameTyped { name = url.lastPathComponent }
        // A folder named Finals inside it is offered as the Finals folder; it can be changed or set to None.
        // FV2: V2 Finals first, for a folder that started V2.
        let inside = [FinalsVersions.v2, FinalsVersions.finals].map { url.appending(path: $0, directoryHint: .isDirectory) }
        finals = inside.first(where: PhotoshootPlan.isFolder)
    }

    /// IMPORT-WB: the copy of originals off the Workbench starts here; its progress shows on the photoshoot's screen.
    private func add() {
        guard let plan else { return }
        adding = true
        Task {
            defer { adding = false }
            do {
                _ = try await library.addExistingCopyingOriginals(plan)
                dismiss()
                onAdd(plan.folder.standardizedFileURL)
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}

/// B13: the drive a chosen folder is on, read off the main thread; an empty slot of the same width when none is chosen.
private struct FolderDriveTag: View {
    let url: URL?
    @State private var drive: FolderDrive?

    var body: some View {
        Label(drive?.label ?? "", systemImage: drive?.symbol ?? "internaldrive")
            .font(Theme.TypeScale.small)
            .foregroundStyle(drive.map { if case .offline = $0 { Color.orange } else { Color.secondary } } ?? .clear)
            .lineLimit(1).truncationMode(.tail)
            .frame(width: 120, alignment: .leading)
            .help(url.map { FolderDriveWords.help($0.path, drive: drive?.label ?? "") } ?? "")
            .task(id: url) {
                guard let url else { drive = nil; return }
                let read = await Task.detached(priority: .userInitiated) { FolderDrive.of(url) }.value
                if !Task.isCancelled { drive = read }
            }
    }
}
