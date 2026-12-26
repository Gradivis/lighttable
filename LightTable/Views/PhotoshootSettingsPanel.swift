//
//  PhotoshootSettingsPanel.swift
//  LightTable
//
//  Alpha 48: a photoshoot's Settings tab, in the gallery's Settings tab's place and visual language (its SettingsCard,
//  its width and margins). Everything alpha 45's Photoshoot Settings menu did (link or unlink a Lightroom catalog,
//  Adopt existing finals…), the featured image's reset, and the record read only: name, persona, type, client, the
//  folders it records, counts and its galleries. Nothing here is edited by typing: the record's own fields keep the
//  rules of docs/DATA-COMPATIBILITY.md, and only these buttons write, through the writers they always used. Alpha 58:
//  the Category and Sub-group menus, whose New… items take a typed name for the persona's list.
//

import SwiftUI

struct PhotoshootSettingsPanel: View {
    let library: Library
    let navigator: Navigator
    let shoot: Photoshoot
    let summary: PhotoshootSummary
    let linkCatalog: () -> Void
    let unlinkCatalog: () -> Void
    let adoptFinals: () -> Void
    let resetFeatured: () -> Void
    /// Alpha 53: the Choose Featured Image… picker's choice.
    let chooseFeatured: (FeaturedImage.Choice) -> Void
    @State private var featuredOptions: [FeaturedImage.Option]?
    @State private var counts: PhotoshootSettingsContent.Counts?
    @State private var featured: URL?
    @State private var looked = false
    /// Alpha 51.
    @State private var relinking = false
    @State private var notice: String?
    /// MIGRATE-WB: the dry run waiting for Copy.
    @State private var migration: OriginalsMigration?
    /// LOCAL-WB: the size report waiting for Check Out, and the two confirmations.
    @State private var checkoutPlan: CheckoutPlan?
    @State private var syncing: Photoshoot?
    @State private var askRemoveLocal = false
    /// FV2: Start V2's one confirmation is up.
    @State private var askStartV2 = false
    @State private var backupLines: [String: String] = [:]
    /// Whether Catalogue/Lightroom is there, read off the render path.
    @State private var catalogueFolderThere = true
    /// Alpha 58: the inline New Category… or New Sub-group… question, and what is typed in it.
    @State private var adding: Adding?
    @State private var typed = ""
    @State private var nameDraft = ""
    @FocusState private var nameFocused: Bool
    /// LT-RENAME-UI: the new name waiting in ShootRenameSheet.
    @State private var renameTo: String?

    private var cards: [String] { PhotoshootSettingsContent.cards }
    private var info: [String: String] {
        Dictionary(uniqueKeysWithValues: PhotoshootSettingsContent.info(shoot, summary: summary, counts: counts).map { ($0.label, $0.value) })
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if shoot.isDemo {
                    Text("The example photoshoot can't be changed")
                        .font(Theme.TypeScale.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                about
                backup
                folders
                lightroom
                finalsCard
                galleries
            }
            .padding(.horizontal, 28)
            .padding(.top, Theme.barGap)
            .padding(.bottom, 40)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .slimScrollers()
        .navigationTag("photoshootSettings.panel")
        .sheet(isPresented: $relinking) { RelinkSheet(library: library, shoot: shoot) }
        .sheet(isPresented: Binding(get: { renameTo != nil }, set: { if !$0 { renameTo = nil } })) {
            ShootRenameSheet(library: library, shoot: shoot, newName: renameTo ?? "")
        }
        .sheet(isPresented: Binding(get: { featuredOptions != nil }, set: { if !$0 { featuredOptions = nil } })) {
            CoverPicker(featured: featuredOptions ?? [], choose: chooseFeatured, reset: resetFeatured)
                .navigationTag("sheet.chooseFeatured")
        }
        .alert(notice ?? "", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) { Button("OK") { notice = nil } }
        .onAppear {
            if library.relinkRequested == shoot.id { library.relinkRequested = nil; relinking = true }
        }
        .task(id: library.backupJob(for: shoot)?.running ?? false) { await readBackupLines() }
        .task(id: notice) {
            // Alpha 52: the catalog's folder is in the RAW Workbench.
            guard let folder = LightroomCatalogue.folder(for: shoot) else { catalogueFolderThere = true; return }
            catalogueFolderThere = await Task.detached(priority: .utility) { PhotoshootPlan.isFolder(folder) }.value
        }
        .task(id: shoot.record.featured ?? "") {
            let shoot = shoot
            featured = await Task.detached(priority: .utility) { FeaturedImage.preview(of: shoot) }.value
            looked = true
        }
        .task {
            let record = shoot.record
            let (originals, finals) = await Task.detached(priority: .utility) {
                let folder = URL(fileURLWithPath: record.photoDumpPath, isDirectory: true)
                return (Originals.list(record.photoDumpPath).files.map { Originals.key($0, in: folder) }, Originals.list(record.finalsPath).files.count)
            }.value
            if !library.picksReady(shoot) { await library.reloadPicks(of: shoot) }
            // DK3: a Rejected original is counted only as rejected.
            let rejected = library.flags(of: shoot)
            counts = .init(originals: originals.filter { !rejected.contains($0) }.count,
                           editing: library.picks(.editing, of: shoot).subtracting(rejected).count, flagged: rejected.count, finals: finals)
        }
    }

    // MARK: Cards

    /// Lists the images off the main thread, then opens the picker with them.
    private func listFeaturedOptions() {
        let shoot = library.photoshoot(shoot.id) ?? shoot
        Task { featuredOptions = await Task.detached(priority: .userInitiated) { FeaturedImage.options(of: shoot) }.value }
    }

    private func readBackupLines() async {
        let (shoot, destinations) = (library.photoshoot(shoot.id) ?? shoot, library.places.backups)
        backupLines = await Task.detached(priority: .utility) {
            Dictionary(uniqueKeysWithValues: destinations.map { ($0.id, Backup.status(of: shoot, destination: $0)) })
        }.value
    }

    /// Alpha 51: each destination's state and switch, Back Up Now, and the running backup or its last result.
    private var backup: some View {
        let job = library.backupJob(for: shoot)
        return SettingsCard(title: cards[2], detail: "Originals only, from the RAW Workbench, each one checked against its recorded checksum") {
            VStack(alignment: .leading, spacing: 10) {
                if library.places.backups.isEmpty {
                    Text(BackupWords.noDestination).font(Theme.TypeScale.body).foregroundStyle(.secondary)
                }
                ForEach(library.places.backups) { d in
                    HStack(spacing: 12) {
                        Text(d.name).font(Theme.TypeScale.body.weight(.medium))
                        Text(library.destinationLine(d) ?? backupLines[d.id] ?? "").font(Theme.TypeScale.body).foregroundStyle(.secondary).lineLimit(1)
                        Spacer(minLength: 8)
                        Toggle(BackupWords.switchLabel, isOn: Binding(get: { d.enabled }, set: { var e = d; e.enabled = $0; library.places.updateBackup(e) }))
                            .toggleStyle(.switch).densityControl()
                            .help(BackupWords.switchHelp)
                    }
                }
                HStack(spacing: 8) {
                    Button(BackupWords.backUpNow) { library.startBackup(shoot) }
                        .disabled(shoot.isDemo || job?.running == true || !library.places.backups.contains(where: \.enabled))
                    Button(PreviewJob.stopLabel) { job?.stop() }.disabled(job?.running != true)
                    Text(job?.running == true ? job!.line : "").font(Theme.TypeScale.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                ForEach(job?.running == false ? job?.result?.lines ?? [] : [], id: \.self) { line in
                    Text(line).font(Theme.TypeScale.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var about: some View {
        SettingsCard(title: cards[0]) {
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    Color.clear.frame(width: 168, height: 112)
                        .overlay {
                            if let featured { Thumbnail(url: featured, fill: true) } else {
                                Theme.raised.overlay {
                                    if looked { Text("No preview yet").font(Theme.TypeScale.caption).foregroundStyle(.secondary) }
                                    else { ProgressView().controlSize(.small) }
                                }
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: Theme.tileCorner, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: Theme.tileCorner, style: .continuous).strokeBorder(Theme.hairline))
                        .accessibilityLabel(featured == nil ? "No featured image" : "Featured image")
                    // Alpha 53: as a gallery's Choose cover…, from the photoshoot's previews (so also with its drive offline).
                    Button(PhotoshootWords.chooseFeatured) { listFeaturedOptions() }
                        .disabled(shoot.isDemo)
                        .help("Pick the image shown on this photoshoot's card; \(PhotoshootWords.useAsFeatured) in a photo's menu does the same")
                    // Always here, dimmed when the default is already in use, so nothing below it moves.
                    Button(PhotoshootWords.defaultFeatured, action: resetFeatured)
                        .disabled(shoot.isDemo || shoot.record.featured == nil)
                        .help("Show the first final, else the first original selected for editing, else the first original. "
                              + "Choose another with \(PhotoshootWords.chooseFeatured) or \(PhotoshootWords.useAsFeatured) in a photo's menu.")
                }
                VStack(alignment: .leading, spacing: 12) {
                    nameRow
                    shootDayRow
                    ForEach(["Persona", "Type", "Client"], id: \.self) { row($0) }
                    categoryRow
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var folders: some View {
        SettingsCard(title: cards[1], detail: "Recorded paths; nothing is moved or renamed") {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(["Photoshoot folder", PhotoshootSettingsContent.originalsLocation, "Finals", "Counts"], id: \.self) { row($0) }
                // Alpha 51: never automatic; only after a check that every original matches.
                HStack(spacing: 8) {
                    Button(RelinkWords.button) { relinking = true }
                        .disabled(shoot.isDemo || shoot.record.photoDumpPath.isEmpty)
                    Button(RelinkWords.undo) { notice = library.undoRelink(shoot) }
                        .disabled(shoot.isDemo || !shoot.record.originalsRelinked)
                        .help(shoot.record.previousOriginals.last.map { "Back to \(PhotoshootPlan.shown(URL(fileURLWithPath: $0.path)))" } ?? "")
                    // Alpha 52: always here, dimmed when there is no RAW Workbench copy to clean up.
                    Button(CleanupWords.menuItem) { library.cleanupRequested = shoot.id }
                        .disabled(shoot.isDemo || shoot.record.photoDumpPath.isEmpty || shoot.record.originalsRelinked)
                        .help(CleanupWords.help)
                }
                Text("Relink points this photoshoot at another copy of its originals (the backup on the Photography Vault or Backup Drive), checked file by file first. No file is moved or deleted; a relinked location is only read.")
                    .font(Theme.TypeScale.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                // MIGRATE-WB: a dry run first; nothing is written until Copy.
                HStack(spacing: 8) {
                    Button(MigrateWords.button) {
                        Task {
                            do { migration = try await library.migrateOriginalsToWorkbench(shoot, dryRun: true) } catch {
                                notice = (error as? ToolError)?.message ?? error.localizedDescription
                            }
                        }
                    }
                    .disabled(shoot.isDemo || shoot.record.photoDumpPath.isEmpty || shoot.record.originalsRelinked || library.migrating.contains(shoot.id))
                    .help(MigrateWords.help)
                    Button(MigrateWords.undo) { notice = library.undoMigrateOriginals(shoot) ?? MigrateWords.undone }
                        .disabled(shoot.isDemo || shoot.record.originalsRelinked || library.migrating.contains(shoot.id))
                        .help(MigrateWords.undoHelp)
                }
                localWorkbench
                // Alpha 56: the plain "I moved the folder" tools, always here, dimmed when they don't apply.
                HStack(spacing: 8) {
                    let r = Registration(kind: .photoshoot, path: Library.pathKey(shoot.folder), state: .listed)
                    Button(RegistrationWords.relocateOriginals) { library.registrationAction = .relocate(shoot.id) }
                        .disabled(RelocateOriginals.refusal(shoot) != nil)
                        .help(RelocateOriginals.refusal(shoot) ?? "The originals folder moved: point this photoshoot at it, once its recorded originals are found there")
                    Button(RegistrationWords.repoint) { library.registrationAction = .repoint(r) }
                        .disabled(shoot.isDemo)
                        .help("This photoshoot's folder moved: point LightTable at it, once its photoshoot.json is checked to have the same id")
                    Button(RegistrationWords.forgetPhotoshoot) { library.registrationAction = .forget(r) }
                        .disabled(shoot.isDemo)
                        .help("LightTable stops listing it; its photos are not touched")
                    // Alpha 60: last in the row, so its two labels move nothing.
                    if library.isArchived(shoot) {
                        Button(ArchiveWords.unarchivePhotoshoot) { Task { notice = await library.unarchive(path: Library.pathKey(shoot.folder)) } }
                            .help("Show it on Photoshoots and Galleries again")
                    } else {
                        Button(ArchiveWords.archive) { library.registrationAction = .archive(shoot.id) }
                            .disabled(shoot.isDemo)
                            .help(ArchiveWords.help)
                    }
                }
            }
        }
    }

    /// LOCAL-WB: Check Out, Sync Back and Remove the Local Copy, each asked first.
    private var localWorkbench: some View {
        let checkout = library.checkouts[shoot.id]
        let out = checkout?.state == .out
        let busy = library.migrating.contains(shoot.id)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button(LocalWorkbenchWords.checkOut) {
                    Task {
                        do { checkoutPlan = try await library.checkOutToLocal(shoot, dryRun: true) } catch {
                            notice = (error as? ToolError)?.message ?? error.localizedDescription
                        }
                    }
                }
                .disabled(shoot.isDemo || out || busy)
                .help(LocalWorkbenchWords.checkOutHelp)
                Button(LocalWorkbenchWords.syncBack) { syncing = shoot }
                    .disabled(!out || busy)
                    .help(LocalWorkbenchWords.syncBackHelp)
                Button(LocalWorkbenchWords.removeLocal) { askRemoveLocal = true }
                    .disabled(checkout?.state != .returned || busy)
                    .help(LocalWorkbenchWords.removeHelp)
            }
            if let checkout, checkout.state != .removed {
                Text(checkout.state == .out ? "Checked out to \(PhotoshootPlan.shown(checkout.local)); it is edited on the \(LocalWorkbench.name)."
                                            : "Synced back; the copy on the \(LocalWorkbench.name) at \(PhotoshootPlan.shown(checkout.local)) stays until you remove it.")
                    .font(Theme.TypeScale.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .alert(LocalWorkbenchWords.checkOut, isPresented: Binding(get: { checkoutPlan != nil }, set: { if !$0 { checkoutPlan = nil } })) {
            Button("Check Out") {
                let shown = checkoutPlan?.local
                checkoutPlan = nil
                Task {
                    do { notice = try await library.checkOutToLocal(shoot, dryRun: false, expecting: shown).lines.joined(separator: " ") } catch {
                        notice = (error as? ToolError)?.message ?? error.localizedDescription
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(checkoutPlan?.lines.joined(separator: "\n") ?? "")
        }
        .syncBackAsk(library: library, shoot: $syncing, notice: $notice)
        .alert(LocalWorkbenchWords.removeLocal, isPresented: $askRemoveLocal) {
            Button("Move to Trash", role: .destructive) { notice = library.removeLocalCopy(shoot) ?? "The copy on the \(LocalWorkbench.name) was moved to the Trash." }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(LocalWorkbenchWords.removeHelp)
        }
    }

    private var lightroom: some View {
        let catalog = shoot.record.lightroomCatalog
        return SettingsCard(title: cards[3]) {
            VStack(alignment: .leading, spacing: 10) {
                Text(catalog ?? "No Lightroom catalog linked").font(Theme.TypeScale.body)
                    .foregroundStyle(catalog == nil ? .secondary : .primary).lineLimit(1).truncationMode(.head).textSelection(.enabled)
                HStack(spacing: 8) {
                    Button(PhotoshootSettingsContent.linkCatalog, action: linkCatalog)
                    Button(PhotoshootSettingsContent.unlinkCatalog, action: unlinkCatalog).disabled(catalog == nil)
                    Button(LightroomCatalogue.makeButton) {
                        notice = LightroomCatalogue.make(for: shoot) ?? LightroomCatalogue.folder(for: shoot).map(LightroomCatalogue.made(for:))
                    }
                        .disabled(catalogueFolderThere)
                }
                .disabled(shoot.isDemo)
                Text("Edit in Lightroom Classic works in this Lightroom catalog only. LightTable keeps its path and never opens it.")
                    .font(Theme.TypeScale.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var finalsCard: some View {
        SettingsCard(title: cards[4]) {
            VStack(alignment: .leading, spacing: 10) {
                Button(PhotoshootSettingsContent.adoptFinals, action: adoptFinals)
                    .disabled(shoot.isDemo || shoot.record.finalsPath.isEmpty || shoot.record.photoDumpPath.isEmpty)
                Text("Records finals made outside LightTable, newer than their original, so Update finals knows them. It counts them first and writes nothing until you confirm.")
                    .font(Theme.TypeScale.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                // FV2: once only; a photoshoot that has V2 shows the button off.
                Button(FinalsVersionWords.startV2) { askStartV2 = true }
                    .disabled(shoot.isDemo || FinalsVersions.isVersioned(shoot.record) || shoot.record.finalsPath.isEmpty)
                    .help(FinalsVersions.isVersioned(shoot.record) ? FinalsVersionWords.already : FinalsVersionWords.startV2Help)
            }
        }
        .alert(MigrateWords.button, isPresented: Binding(get: { migration != nil }, set: { if !$0 { migration = nil } })) {
            Button("Copy") {
                let shown = migration?.destination
                migration = nil
                Task {
                    do {
                        let done = try await library.migrateOriginalsToWorkbench(shoot, dryRun: false, expecting: shown)
                        notice = done.lines.joined(separator: " ")
                    } catch {
                        notice = (error as? ToolError)?.message ?? error.localizedDescription
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(migration?.lines.joined(separator: "\n") ?? "")
        }
        .alert(FinalsVersionWords.startV2, isPresented: $askStartV2) {
            Button("Start V2") { notice = library.startFinalsV2(shoot) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(FinalsVersionWords.question(shoot.record.name))
        }
    }

    private var galleries: some View {
        SettingsCard(title: cards[5]) {
            VStack(alignment: .leading, spacing: 8) {
                if summary.galleries.isEmpty {
                    Text("No gallery yet").font(Theme.TypeScale.body).foregroundStyle(.secondary)
                }
                ForEach(summary.galleries, id: \.id) { gallery in
                    Button {
                        if let g = library.all.first(where: { $0.id == gallery.id }) {
                            navigator.go(.gallery(g.id, .photos), scope: library.scope(of: g))
                        }
                    } label: {
                        Label(gallery.name, systemImage: "photo.on.rectangle").lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    .font(Theme.TypeScale.body.weight(.medium))
                    .foregroundStyle(Theme.accent)
                    .help("Open the gallery \(gallery.name)")
                }
            }
        }
    }

    // MARK: Alpha 58: Category and Sub-group

    private enum Adding { case category, subgroup }

    private var categoryDisabledReason: String? {
        if shoot.isDemo { return "The example photoshoot can't be changed" }
        if shoot.record.categoryOtherShape { return "photoshoot.json's category was written by another tool in another shape, so LightTable leaves it as it is" }
        return nil
    }

    /// Two menus in fixed slots under the Type, each always here (Sub-group dimmed until a category is chosen); a new
    /// one is added inline from the menu and goes into the persona's list.
    private var shootDayRow: some View {
        let day = shoot.record.shootDay
        let date = ShootDayRow.date(for: day)
        return VStack(alignment: .leading, spacing: 3) {
            Text("Photoshoot date").font(Theme.TypeScale.caption).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                if let date {
                    DatePicker("Photoshoot date", selection: Binding(get: { date }, set: { notice = library.setShootDay(ShootDayRow.picked($0), of: shoot) }),
                               displayedComponents: .date)
                        .labelsHidden().fixedSize()
                    Button(ShootDayRow.clearButton) { notice = library.setShootDay(nil, of: shoot) }
                        .help(ShootDayRow.clearHelp)
                } else {
                    Text(ShootDayRow.shown(day)).foregroundStyle(.secondary)
                    Button(ShootDayRow.setButton) { notice = library.setShootDay(ShootDayRow.picked(.now), of: shoot) }
                }
            }
            .disabled(shoot.isDemo)
        }
    }

    private var categoryRow: some View {
        let current = shoot.record.category
        let list = library.categories(for: shoot)
        let subgroups = current.flatMap { c in list.first { Tags.key($0.name) == Tags.key(c.name) } }?.subgroups ?? []
        return HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(CategoryWords.category).font(Theme.TypeScale.caption).foregroundStyle(.secondary)
                Menu {
                    Button(CategoryWords.none) { set(nil) }
                    Divider()
                    ForEach(list) { c in
                        Button {
                            set(.init(name: c.name, subgroup: Tags.key(c.name) == Tags.key(current?.name ?? "") ? current?.subgroup : nil))
                        } label: {
                            if Tags.key(c.name) == Tags.key(current?.name ?? "") { Label(c.name, systemImage: "checkmark") } else { Text(c.name) }
                        }
                    }
                    Divider()
                    Button(CategoryWords.newCategory) { typed = ""; adding = .category }
                } label: {
                    Text(current?.name ?? CategoryWords.none).lineLimit(1)
                }
                .frame(width: 180)
                .disabled(categoryDisabledReason != nil)
                .help(categoryDisabledReason ?? "This photoshoot's category, from \(summary.persona)'s list")
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(CategoryWords.subgroup).font(Theme.TypeScale.caption).foregroundStyle(.secondary)
                Menu {
                    Button(CategoryWords.noSubgroup) { set(current.map { .init(name: $0.name) }) }
                    Divider()
                    ForEach(subgroups, id: \.self) { s in
                        Button {
                            set(current.map { .init(name: $0.name, subgroup: s) })
                        } label: {
                            if Tags.key(s) == Tags.key(current?.subgroup ?? "") { Label(s, systemImage: "checkmark") } else { Text(s) }
                        }
                    }
                    Divider()
                    Button(CategoryWords.newSubgroup) { typed = ""; adding = .subgroup }
                } label: {
                    Text(current?.subgroup ?? CategoryWords.noSubgroup).lineLimit(1)
                }
                .frame(width: 180)
                .disabled(categoryDisabledReason != nil || current == nil)
                .help(categoryDisabledReason ?? (current == nil ? "Choose a category first" : "A group inside \(current!.name), such as one series"))
            }
        }
        .alert(adding == .subgroup ? CategoryWords.newSubgroup : CategoryWords.newCategory,
               isPresented: Binding(get: { adding != nil }, set: { if !$0 { adding = nil } })) {
            TextField(adding == .subgroup ? CategoryWords.subgroup : CategoryWords.category, text: $typed)
            Button(CategoryWords.add) { addTyped() }
            Button("Cancel", role: .cancel) { adding = nil }
        } message: {
            Text(adding == .subgroup ? "Added to \(current?.name ?? "the category") in \(summary.persona)'s list, and chosen for this photoshoot."
                                     : "Added to \(summary.persona)'s list of categories, and chosen for this photoshoot.")
        }
    }

    private func set(_ category: PhotoshootRecord.Category?) {
        notice = library.setCategory(category, of: shoot)
    }

    private func addTyped() {
        let kind = adding
        adding = nil
        let persona = shoot.record.persona
        switch kind {
        case .category:
            switch library.personas.addCategory(typed, to: persona) {
            case let .success(name): set(.init(name: name))
            case let .failure(refusal): notice = refusal.message
            }
        case .subgroup:
            guard let current = shoot.record.category else { return }
            switch library.personas.addSubgroup(typed, to: current.name, of: persona) {
            case let .success(name): set(.init(name: current.name, subgroup: name))
            case let .failure(refusal): notice = refusal.message
            }
        case nil: return
        }
    }

    private var nameDisabledReason: String? {
        if shoot.isDemo { return "The example photoshoot can't be changed" }
        if library.isArchived(shoot) { return "An archived photoshoot can't be renamed. Unarchive it first." }
        return nil
    }

    /// The photoshoot's record name, committed on Return only. The draft is dropped when the stored name changes, when
    /// focus leaves the field and when another photoshoot is shown, so Return never renames the wrong one. LT-RENAME-UI:
    /// Return asks first (ShootRenameSheet), then the rename job renames it everywhere.
    private var nameRow: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Name").font(Theme.TypeScale.caption).foregroundStyle(.secondary)
            TextField("Name", text: $nameDraft)
                .textFieldStyle(.roundedBorder)
                .frame(height: 24)
                .disabled(nameDisabledReason != nil)
                .focused($nameFocused)
                .onSubmit { commitName() }
                .help(nameDisabledReason ?? "Press Return to rename this photoshoot everywhere: you see what would change first, its folders and finals included.")
        }
        .onChange(of: shoot.record.name, initial: true) { _, stored in nameDraft = stored }
        .onChange(of: shoot.id) { nameDraft = shoot.record.name }
        .onChange(of: nameFocused) { _, focused in if !focused { nameDraft = shoot.record.name } }
    }

    /// LT-RENAME-UI: a new name opens the rename's confirmation (ShootRenameSheet); nothing is written until Start.
    private func commitName() {
        switch library.settingsRename(shoot, typed: nameDraft) {
        case .unchanged: break
        case let .refused(why): notice = why
        case let .confirm(name): renameTo = name
        }
        nameDraft = library.photoshoot(shoot.id)?.record.name ?? shoot.record.name
    }

    private func row(_ label: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(Theme.TypeScale.caption).foregroundStyle(.secondary)
            Text(info[label] ?? "").font(Theme.TypeScale.body).lineLimit(2).truncationMode(.head)
                .textSelection(.enabled)
        }
    }
}

/// Alpha 51: Relink Originals… Choose the folder (the backup's Originals first, when backed up), check every original
/// there off the main thread, see what matched, and relink only when everything did. Old and new paths are shown first.
struct RelinkSheet: View {
    let library: Library
    let shoot: Photoshoot
    @Environment(\.dismiss) private var dismiss
    @State private var folder: URL?
    @State private var check = RelinkCheck()
    @State private var problem: String?

    private var report: RelinkReport? { check.report.flatMap { $0.folder == folder?.standardizedFileURL ? $0 : nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Relink Originals").font(Theme.TypeScale.pageTitle)
            VStack(alignment: .leading, spacing: 4) {
                Text("Now").font(Theme.TypeScale.caption).foregroundStyle(.secondary)
                Text(PhotoshootPlan.shown(URL(fileURLWithPath: shoot.record.photoDumpPath))).lineLimit(2).truncationMode(.head).textSelection(.enabled)
                Text("New").font(Theme.TypeScale.caption).foregroundStyle(.secondary).padding(.top, 4)
                HStack {
                    Text(folder.map(PhotoshootPlan.shown) ?? "Choose the folder that holds this photoshoot's originals")
                        .lineLimit(2).truncationMode(.head).foregroundStyle(folder == nil ? .secondary : .primary)
                    Spacer()
                    Button("Choose…") { choose() }.disabled(check.running)
                }
            }
            .font(Theme.TypeScale.body)
            // One fixed area for the check's progress and its outcome, so the buttons below never move.
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    if check.running {
                        Text(check.line).monospacedDigit()
                    } else if let report {
                        ForEach(report.lines, id: \.self) { Text($0).fixedSize(horizontal: false, vertical: true) }
                        if report.everythingMatches {
                            Text(RelinkWords.lightroomNote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    } else {
                        Text("Every original this photoshoot records is checked there by its path, size and checksum. Nothing is changed until you relink.")
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    if let problem { Text(problem).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(Theme.TypeScale.caption)
            .frame(height: 150)
            HStack {
                Button(check.running ? PreviewJob.stopLabel : "Check") {
                    if check.running { check.stop() } else if let folder { problem = nil; check.start(shoot, folder: folder) }
                }
                .disabled(folder == nil)
                Spacer()
                Button("Cancel", role: .cancel) { check.stop(); dismiss() }.keyboardShortcut(.cancelAction)
                Button("Relink") {
                    guard let report else { return }
                    problem = library.relink(shoot, with: report)
                    if problem == nil { dismiss() }
                }
                .glitchyButton().keyboardShortcut(.defaultAction)
                .disabled(check.running || report?.everythingMatches != true)
            }
        }
        .padding(20)
        .frame(width: 560)
        .onAppear { folder = Relink.suggestion(for: shoot)?.standardizedFileURL }
        .onDisappear { check.stop() }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = folder
        panel.message = "Choose the folder that holds this photoshoot's originals (on the Photography Vault or Backup Drive, its Originals folder)."
        if panel.runModal() == .OK, let url = panel.url { folder = url.standardizedFileURL }
    }
}
