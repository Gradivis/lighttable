//
//  HomeView.swift
//  LightTable
//
//  One persona's Home (alpha 35): its photoshoots as the main screen (alpha 48: cards like a gallery's, each with its
//  featured image), and Galleries (alpha 48: its own page in the sidebar, no longer a switch here), every gallery as cover
//  cards (with or without a photoshoot), the user's own first, then the examples, sorted by name, date, client or photo
//  count, each naming its persona under All personas. Both share a filter row (persona, which can cross the whole library, client, backup state once a destination is
//  set up, with or without a gallery, and tag chips) and a search box. There are no folders of galleries: tags do that
//  job. Opening a Finals folder (Import Gallery on Galleries, ⌘O, or dropping folders anywhere on the window) adds it as a gallery,
//  given this persona when it has none yet. Removing one only forgets it.
//

import PhotoSense
import SwiftUI

struct HomeView: View {
    @Bindable var library: Library
    @Bindable var navigator: Navigator
    @State private var dropping = false
    /// Review fix 4: the downloading photoshoot Forget asks about, and why it wasn't forgotten.
    @State private var forgetting: URL?
    @State private var forgetProblem: String?
    /// Alpha 60: why an Unarchive didn't happen.
    @State private var unarchiveProblem: String?
    /// SG2: ⌘F's Photos also find what only a pending suggestion says, marked as such.
    @State private var includeSuggestions = true
    /// V4: ⌘F's people filter.
    @State private var people = PeopleFilter.any
    @State private var filter: HomeFilter
    /// Alpha 58: the chosen category's photoshoots grouped by sub-group.
    @State private var bySubgroup = false
    @State private var filterRowWidth: CGFloat = 0
    @Environment(\.controlDensity) private var density
    /// SET1: both orders kept in preferences.json (UISettings).
    @Bindable private var ui = UISettings.shared
    private var sort: GallerySort { ui.gallerySort }
    private var shootSort: PhotoshootSort { ui.photoshootSort }
    /// When each photoshoot.json last changed, read off the main thread; its created date until then.
    @State private var shootUpdated: [URL: Date] = [:]
    /// FX1: counts drives mounted and unmounted while Home is open, so every card looks for its image again.
    @State private var volumes = 0

    private func ordered(_ shoots: [Photoshoot]) -> [Photoshoot] {
        PhotoshootPins.ordered(shootSort.sorted(shoots) { shootUpdated[$0.id] ?? $0.record.created }, pins: ui.pinnedPhotoshoots)
    }
    /// PIN1: why a pin was refused (four are pinned already).
    @State private var pinProblem: String?
    /// LOCAL-WB-UI: the photoshoot whose Sync Back is being asked about, and how it went.
    @State private var syncing: Photoshoot?
    @State private var syncNotice: String?

    private func syncBackBanner(_ shoot: Photoshoot) -> some View {
        let blocked = library.syncBackBlocked(shoot)
        return HStack(alignment: .center, spacing: 10) {
            Image(systemName: "lock.fill").foregroundStyle(.orange)
            Text(LocalWorkbenchWords.syncBackWaiting(shoot.record.name)).font(Theme.TypeScale.caption).fontWeight(.semibold)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button(LocalWorkbenchWords.syncBackButton) { syncing = shoot }
                .disabled(blocked != nil)
                .help(blocked ?? LocalWorkbenchWords.syncBackHelp)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
    }

    private func pin(_ shoot: Photoshoot) {
        let listed = Set(library.allPhotoshoots.map(\.record.id))
        guard let pins = PhotoshootPins.pinning(shoot.record.id, to: ui.pinnedPhotoshoots, listed: listed) else { pinProblem = PhotoshootPins.full; return }
        ui.pinnedPhotoshoots = pins
    }
    /// The top bar's search field's text (alpha 27): the field is the window's, this screen filters by it.
    @Binding var search: String

    init(library: Library, navigator: Navigator, search: Binding<String>, filter: HomeFilter = .init()) {
        self.library = library
        self.navigator = navigator
        _search = search
        var filter = filter
        filter.search = search.wrappedValue
        _filter = State(initialValue: filter)
    }

    /// Under the gallery's own persona, which with the persona filter crossing personas need not be the one on screen.
    private func open(_ gallery: Gallery) { navigator.go(.gallery(gallery.id, .photos), scope: library.scope(of: gallery)) }

    private func open(_ id: Gallery.ID) {
        if let gallery = library.all.first(where: { $0.id == id }) { open(gallery) }
    }

    private var persona: Persona? { library.personas.persona(navigator.personaID) }
    private var showsGalleries: Bool { navigator.current == .galleries }
    /// Everything the persona filter lets in, before the other filters.
    private var pool: Library.HomeItems { library.home(HomeFilter(persona: filter.persona), onScreen: navigator.scope) }
    private var poolFacts: [GalleryFacts] { library.homeFacts(filter, onScreen: navigator.scope) }
    private var clientsInScope: [Client] {
        let ids = Set(poolFacts.compactMap { $0.client?.id })
        return library.allClients.filter { ids.contains($0.id) }
    }

    private var clientLabel: String {
        switch filter.client {
        case .all: "All clients"
        case .none: "No client"
        case let .client(id): library.allClients.first { $0.id == id }?.name ?? "All clients"
        }
    }

    private func personaName(_ scope: PersonaScope) -> String {
        guard case let .persona(id) = scope else { return "Unassigned" }
        return library.personas.persona(id).map { $0.name.isEmpty ? "Untitled" : $0.name } ?? "Unassigned"
    }

    private var personaLabel: String {
        switch filter.persona {
        case .onScreen: personaName(navigator.scope)
        case .all: "All personas"
        case let .only(scope): personaName(scope)
        }
    }

    private var backupLabel: String {
        switch filter.backup {
        case .all: "Any backup state"
        case .backedUp: "Backed up"
        case .notYet: "No backup copy yet"
        }
    }

    private var galleryLabel: String {
        switch filter.gallery {
        case .all: "With or without a gallery"
        case .with: "With a gallery"
        case .without: "Without a gallery"
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.sectionGap) {
                    if library.galleries.isEmpty, library.photoshoots.isEmpty, !filter.isActive, navigator.scope == .unassigned { welcome }
                    let shown = library.home(filter, onScreen: navigator.scope)
                    // Alpha 48: tried outside the scroll view, so the primary button could not shift with an always-shown
                    // scroller; the header's ideal width then sized the window (stopped by the harness guard), so it stays.
                    VStack(alignment: .leading, spacing: 18) {
                        header
                        // LOCAL-WB: a quiet line, never a warning, while the card is in (`volumes` re-reads it).
                        if !showsGalleries, volumes >= 0, library.localWorkbenchInserted {
                            Text(LocalWorkbenchWords.notice).font(Theme.TypeScale.caption).foregroundStyle(.secondary)
                        }
                        // LOCAL-WB-UI: each checked-out photoshoot whose RAW Workbench is plugged in again, with its Sync Back.
                        if !showsGalleries, volumes >= 0 {
                            ForEach(library.syncBackWaiting) { syncBackBanner($0) }
                        }
                        if !library.all.isEmpty || !library.allPhotoshoots.isEmpty { filterRow }
                    }
                    .alert(pinProblem ?? "", isPresented: Binding(get: { pinProblem != nil }, set: { if !$0 { pinProblem = nil } })) {
                        Button("OK", role: .cancel) { pinProblem = nil }
                    }
                    .syncBackAsk(library: library, shoot: $syncing, notice: $syncNotice)
                    .alert(syncNotice ?? "", isPresented: Binding(get: { syncNotice != nil }, set: { if !$0 { syncNotice = nil } })) {
                        Button("OK", role: .cancel) { syncNotice = nil }
                    }
                    foundCustomers
                    foundPhotos
                    let sorted = sort.sorted(shown.galleries)
                    let shownMine = sorted.filter { !$0.isDemo }
                    let shownDemos = sorted.filter(\.isDemo)
                    if !showsGalleries {
                        if filter.narrows, shown.photoshoots.isEmpty {
                            noMatch
                        } else if shown.photoshoots.isEmpty, library.downloadingPhotoshoots.isEmpty {
                            Text(library.launching ? PhotoshootWords.readingPhotoshoots
                                 : "No photoshoots yet. New Photoshoot makes one; every gallery is under Galleries.")
                                .font(Theme.TypeScale.body).foregroundStyle(.secondary)
                        } else if groupsBySubgroup {
                            ForEach(PhotoshootCategories.grouped(ordered(shown.photoshoots), order: subgroupOrder), id: \.title) { group in
                                section(title: group.title, subtitle: group.shoots.count == 1 ? "1 photoshoot" : "\(group.shoots.count) photoshoots") {
                                    EmptyView()
                                } content: {
                                    photoshootGrid(group.shoots)
                                }
                            }
                        } else {
                            photoshootGrid(ordered(shown.photoshoots))
                        }
                        // Alpha 55: listed by folder until photoshoot.json has come down, never shown as removed.
                        if !filter.narrows {
                            Group {
                                ForEach(library.downloadingPhotoshoots, id: \.self) { folder in
                                    Text("\(folder.lastPathComponent): \(PhotoshootWords.photoshootDownloading)")
                                        .font(Theme.TypeScale.caption).foregroundStyle(.secondary)
                                        .contextMenu {
                                            Button(RegistrationWords.forgetPhotoshoot) { forgetting = folder }
                                                .help("LightTable stops looking for it; nothing on disk is touched")
                                        }
                                }
                                // Alpha 56: photoshoots and galleries that can't be found now, each forgettable and re-pointable.
                                ForEach(library.missingRegistrations) { r in
                                    Text("\(r.name) (\(r.kind == .photoshoot ? "photoshoot" : "gallery")): \(RegistrationWords.state(r))")
                                        .font(Theme.TypeScale.caption).foregroundStyle(.secondary)
                                        .help(r.path)
                                        .contextMenu {
                                            Button(RegistrationWords.repoint) { library.registrationAction = .repoint(r) }
                                            Button(r.kind == .photoshoot ? RegistrationWords.forgetPhotoshoot : RegistrationWords.forgetGallery) {
                                                library.registrationAction = .forget(r)
                                            }
                                        }
                                }
                            }
                            .confirmationDialog(forgetting.map(Library.forgetQuestion) ?? "",
                                                isPresented: Binding(get: { forgetting != nil }, set: { if !$0 { forgetting = nil } })) {
                                Button("Remove") {
                                    if let folder = forgetting { forgetProblem = library.forgetDownloading(folder) }
                                    forgetting = nil
                                }
                                Button("Cancel", role: .cancel) { forgetting = nil }
                            }
                            .alert(forgetProblem ?? "", isPresented: Binding(get: { forgetProblem != nil }, set: { if !$0 { forgetProblem = nil } })) {
                                Button("OK", role: .cancel) { forgetProblem = nil }
                            }
                        }
                        archivedList
                    } else if filter.narrows, shown.galleries.isEmpty {
                        noMatch
                    } else {
                        if !shownMine.isEmpty || !filter.narrows {
                            if shownDemos.isEmpty {
                                grid(shownMine, addCard: !filter.narrows && shownMine.isEmpty)
                            } else {
                                section(title: shownDemos.isEmpty ? "Galleries" : "Your galleries",
                                        subtitle: shownMine.isEmpty ? "None yet for this persona." : "") {
                                    EmptyView()
                                } content: {
                                    grid(shownMine, addCard: !filter.narrows && shownMine.isEmpty)
                                }
                            }
                        }
                        if !shownDemos.isEmpty {
                            section(title: "Examples", subtitle: "Made-up galleries to try things on. They live in LightTable's own folder.") {
                                Button("Hide Examples") { library.showDemo = false }
                                    .buttonStyle(.plain).foregroundStyle(Theme.accent).font(.system(size: 12, weight: .medium))
                                    .help("Hide the example galleries and personas (View › Show Example Galleries brings them back)")
                            } content: {
                                grid(shownDemos, addCard: false)
                            }
                        }
                    }
                }
                .padding(.horizontal, Theme.pageInset)
                .padding(.top, Theme.pageTop)
                .padding(.bottom, 48)
                .frame(maxWidth: Theme.pageMaxWidth, alignment: .leading)
                .frame(maxWidth: .infinity)
                .animation(Theme.quick, value: filter)
            }
            // Each side of the switch starts at its top: one scroll position shared by both would leave the other
            // side's cards scrolled out of sight.
            .id(showsGalleries)
        }
        .background(Theme.well)
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: Theme.corner, style: .continuous)
                    .strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                    .background(Theme.accent.opacity(0.06), in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
                    .padding(14)
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let gallery = library.add(urls, persona: navigator.personaID) else { return false }
            open(gallery)
            return true
        } isTargeted: { dropping = $0 }
        .onChange(of: navigator.scope) { filter = HomeFilter() }
        // "With or without a gallery" is a photoshoot filter, offered only there; Galleries never inherits it.
        .onChange(of: showsGalleries) { if showsGalleries { filter.gallery = .all; filter.category = .all } }
        .onChange(of: search) { filter.search = search }
        .onChange(of: filter.search) { search = filter.search }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in volumesChanged() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in volumesChanged() }
    }

    private func volumesChanged() {
        volumes += 1
        Task { await library.refreshAll() }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(persona.map { $0.name.isEmpty ? "Untitled" : $0.name } ?? "Unassigned").font(Theme.TypeScale.pageTitle).lineLimit(1)
            Text(subtitle).font(Theme.TypeScale.body).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 0)
            // Alpha 48: each page's action is in the same slot: New Photoshoot on Photoshoots (the only way a photoshoot
            // is made or registered, in the accent). FBB1: a photoshoot makes its gallery itself, so Import Gallery is
            // tucked into a quiet menu of the same width on Galleries, never removed (⌘O and dropping a folder still work).
            if showsGalleries {
                Menu {
                    Button("\(PhotoshootWords.importGallery)\u{2026}", action: openFolder)
                } label: {
                    Label(PhotoshootWords.galleryActions, systemImage: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .foregroundStyle(.secondary)
                .frame(width: Self.primaryWidth + 2 * density.buttonPadding, height: density.controlHeight)
                .help("Point LightTable at a gallery folder that already exists\(persona.map { " for \($0.name)" } ?? ""); nothing in it is moved (⌘O)")
                .navigationTag("importGallery")
            } else {
                Button { library.newPhotoshootAsked = true } label: {
                    Label("New Photoshoot", systemImage: "camera").frame(width: Self.primaryWidth)
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(persona == nil)
                .help(persona == nil ? "Choose a persona first" : "Make a new photoshoot, or register one already on disk (File › New Photoshoot…)")
                .navigationTag("newPhotoshoot")
            }
        }
    }

    /// Both pages' primary buttons share one width, so the slot holds still between them (docs/UI-STABILITY.md).
    private static let primaryWidth: CGFloat = 132

    /// Alpha 65: the row's fixed controls (alpha 58 added Category and its switch) are wider than the page at the
    /// window's 960 minimum, which widened the whole window content and pushed the sidebar off its left edge. The row
    /// now scrolls sideways when it does not fit, filling the page when it does, so no control moves or shrinks.
    private var filterRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            filterControls.frame(minWidth: filterRowWidth, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { filterRowWidth = $0 }
    }

    /// Room kept for the tag chips (or their hint) when the row scrolls, so they stay reachable.
    private static let chipsMinWidth: CGFloat = 160

    /// Persona, client, backup state, with or without a gallery, tag chips (with how many items each would show) and,
    /// once two are chosen, any or all.
    private var filterControls: some View {
        let chips = HomeFilter.chipCounts(poolFacts, filter: filter, onScreen: navigator.scope)
        // A chosen chip stays even when the search leaves it with no galleries, so it can be turned off.
        let shownKeys = Set(chips.map { Tags.key($0.tag) })
        let stranded = filter.tags.subtracting(shownKeys).sorted()
        return HStack(alignment: .center, spacing: density.filterSpacing) {
            filterMenu(personaLabel, systemImage: "person.crop.square", active: filter.persona != .onScreen,
                       help: "Show this persona's photoshoots and galleries, another persona's, or every persona's") {
                Picker("Persona", selection: $filter.persona) {
                    Text("All personas").tag(PersonaFilter.all)
                    Divider()
                    ForEach(library.visiblePersonas) { p in
                        let scope = PersonaScope.persona(p.id)
                        Text(p.name.isEmpty ? "Untitled" : p.name).tag(scope == navigator.scope ? PersonaFilter.onScreen : .only(scope))
                    }
                    if library.showsUnassigned || navigator.scope == .unassigned {
                        Text("Unassigned").tag(navigator.scope == .unassigned ? PersonaFilter.onScreen : .only(.unassigned))
                    }
                }
            }
            Menu {
                Picker("Client", selection: $filter.client) {
                    Text("All clients").tag(ClientFilter.all)
                    Text("No client").tag(ClientFilter.none)
                    if !clientsInScope.isEmpty { Divider() }
                    ForEach(clientsInScope) { Text($0.name).tag(ClientFilter.client($0.id)) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                Label(clientLabel, systemImage: "person")
            }
            .menuStyle(.button)
            .buttonStyle(.bordered)
            .densityControl()
            .tint(filter.client == .all ? nil : Theme.accent)
            .fixedSize()
            .help("Show only the photoshoots and galleries for one client")
            categoryControls
            if library.offersBackupFilter {
                filterMenu(backupLabel, systemImage: "externaldrive", active: filter.backup != .all,
                           help: "Show photoshoots by whether a backup copy of their originals is verified") {
                    Picker("Backup", selection: $filter.backup) {
                        Text("Any backup state").tag(BackupFilter.all)
                        Text("Backed up").tag(BackupFilter.backedUp)
                        Text("No backup copy yet").tag(BackupFilter.notYet)
                    }
                }
            }
            if showsGalleries {
                filterMenu("Sort: " + sort.label, systemImage: "arrow.up.arrow.down", active: false,
                           help: "Order the galleries by name, date (newest first), client or photo count") {
                    Picker("Sort", selection: $ui.gallerySort) {
                        ForEach(GallerySort.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                }
            } else if !pool.photoshoots.isEmpty || filter.gallery != .all {
                filterMenu("Sort: " + shootSort.label, systemImage: "arrow.up.arrow.down", active: false,
                           help: "Order the photoshoots by latest update, name or photoshoot date") {
                    Picker("Sort", selection: $ui.photoshootSort) {
                        ForEach(PhotoshootSort.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                }
                filterMenu(galleryLabel, systemImage: "rectangle.stack", active: filter.gallery != .all,
                           help: "Show photoshoots with a gallery, or those with none") {
                    Picker("Galleries", selection: $filter.gallery) {
                        Text("With or without a gallery").tag(GalleryPresence.all)
                        Text("With a gallery").tag(GalleryPresence.with)
                        Text("Without a gallery").tag(GalleryPresence.without)
                    }
                }
            }
            if !chips.isEmpty || !stranded.isEmpty {
                Rectangle().fill(Theme.hairline).frame(width: 1, height: 16)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: density.chipSpacing) {
                        ForEach(chips, id: \.tag) { chip in
                            TagChip(label: chip.tag, count: chip.count, selected: filter.tags.contains(Tags.key(chip.tag))) { toggle(chip.tag) }
                        }
                        ForEach(stranded, id: \.self) { key in
                            TagChip(label: key, count: 0, selected: true) { filter.tags.remove(key) }
                        }
                    }
                    .padding(.vertical, 2)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(minWidth: Self.chipsMinWidth)
            } else {
                Label("Tags", systemImage: "tag")
                    .font(Theme.TypeScale.caption).foregroundStyle(.tertiary).lineLimit(1)
                    .frame(minWidth: Self.chipsMinWidth, alignment: .leading)
                    .help("Add tags in a gallery's Settings to filter by kind of photoshoot.")
                    .accessibilityLabel("Tags: add tags in a gallery's Settings to filter by kind of photoshoot")
            }
            Spacer(minLength: 0)
            if filter.tags.count > 1 {
                Picker("Match", selection: $filter.matchAll) {
                    Text("Any").tag(false)
                    Text("All").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .densityControl()
                .fixedSize()
                .help("Any: galleries with at least one chosen tag. All: galleries with every chosen tag.")
            }
            if filter.isActive {
                Button("Clear") { filter = HomeFilter() }
                    .buttonStyle(.plain).foregroundStyle(Theme.accent).font(.system(size: 12, weight: .medium))
                    .help("Show everything for the persona on screen")
            }
        }
    }

    private var homeCategories: [PersonaCategory] { library.homeCategories(filter, onScreen: navigator.scope) }

    private var categoryLabel: String {
        switch filter.category {
        case .all: CategoryWords.all
        case .none: CategoryWords.none
        case let .named(key): homeCategories.first { Tags.key($0.name) == key }?.name ?? CategoryWords.all
        }
    }

    /// The chosen category's sub-groups, in its list's order.
    private var subgroupOrder: [String] {
        guard case let .named(key) = filter.category else { return [] }
        return homeCategories.first { Tags.key($0.name) == key }?.subgroups ?? []
    }

    private var groupsBySubgroup: Bool {
        guard bySubgroup, !showsGalleries, case .named = filter.category else { return false }
        return true
    }

    /// Alpha 58: the Category menu and the All Photoshoots | By Sub-group switch, in fixed slots on both pages (dimmed
    /// on Galleries, and the switch until a category is chosen), so nothing beside them moves (docs/UI-STABILITY.md).
    private var categoryControls: some View {
        HStack(spacing: density.filterSpacing) {
            Menu {
                Picker(CategoryWords.category, selection: $filter.category) {
                    Text(CategoryWords.all).tag(CategoryFilter.all)
                    Text(CategoryWords.none).tag(CategoryFilter.none)
                    if !homeCategories.isEmpty { Divider() }
                    ForEach(homeCategories) { Text($0.name).tag(CategoryFilter.named(Tags.key($0.name))) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                Label(categoryLabel, systemImage: "square.grid.2x2").lineLimit(1).truncationMode(.tail)
            }
            .menuStyle(.button)
            .buttonStyle(.bordered)
            .densityControl()
            .tint(filter.category == .all ? nil : Theme.accent)
            .frame(width: density.width(CategoryWords.menuWidth))
            .disabled(showsGalleries)
            .help(showsGalleries ? CategoryWords.photoshootsOnly : "Show the photoshoots of one category, or those with none")
            Picker(CategoryWords.view, selection: $bySubgroup) {
                Text(CategoryWords.allPhotoshoots).tag(false)
                Text(CategoryWords.bySubgroup).tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .densityControl()
            .fixedSize()
            .disabled(showsGalleries || subgroupOrderUnavailable)
            .help(showsGalleries ? CategoryWords.photoshootsOnly
                  : subgroupOrderUnavailable ? "Choose a category first, then see its photoshoots grouped by sub-group"
                  : "See this category's photoshoots all together, or grouped by sub-group")
        }
    }

    private var subgroupOrderUnavailable: Bool {
        if case .named = filter.category { return false }
        return true
    }

    private func filterMenu(_ label: String, systemImage: String, active: Bool, help: String,
                            @ViewBuilder picker: () -> some View) -> some View {
        Menu {
            picker().pickerStyle(.inline).labelsHidden()
        } label: {
            Label(label, systemImage: systemImage)
        }
        .menuStyle(.button)
        .buttonStyle(.bordered)
        .densityControl()
        .tint(active ? Theme.accent : nil)
        .fixedSize()
        .help(help)
    }

    private func toggle(_ tag: String) {
        let key = Tags.key(tag)
        if filter.tags.contains(key) { filter.tags.remove(key) } else { filter.tags.insert(key) }
    }

    private var noMatch: some View {
        ContentUnavailableView {
            Label("Nothing matches", systemImage: "line.3.horizontal.decrease.circle")
        } description: {
            Text(filter.search.isEmpty ? "No \(showsGalleries ? "gallery" : "photoshoot") passes these filters." : "Nothing matches \u{201C}\(filter.search)\u{201D} with these filters. The search looks at names, clients and tags, and at the captions and keywords of finals.")
        } actions: {
            Button("Clear Filters") { filter = HomeFilter() }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 24)
    }

    /// Shown until the first gallery is opened.
    private var welcome: some View {
        HStack(spacing: 22) {
            LogoMark().frame(width: 76, height: 76).shadow(color: .black.opacity(0.12), radius: 6, y: 3)
            VStack(alignment: .leading, spacing: 6) {
                Text("LightTable").font(.system(size: 30, weight: .semibold))
                Text("Client galleries from ordinary Finder folders. Your photos stay where they are; LightTable only reads them.")
                    .font(Theme.TypeScale.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var subtitle: String {
        let pool = pool
        if filter.narrows {
            let shown = library.home(filter, onScreen: navigator.scope)
            return showsGalleries ? "\(shown.galleries.count) of \(pool.galleries.count)" : "\(shown.photoshoots.count) of \(pool.photoshoots.count)"
        }
        let galleries = pool.galleries.count == 1 ? "1 gallery" : "\(pool.galleries.count) galleries"
        switch (pool.photoshoots.count, pool.galleries.count) {
        // Review fix 6: while launch is still reading, not "none yet".
        case (0, 0) where library.launching: return PhotoshootWords.readingPhotoshoots
        case (0, 0) where library.personas.notReady || library.places.notReady: return SettingsWords.reading
        case (0, 0): return persona == nil ? "\(PhotoshootWords.importGallery) or New Photoshoot to start. Your photos stay exactly where they are."
                                           : "No galleries yet. \(PhotoshootWords.importGallery) adds one, or choose this persona in a gallery's Settings."
        case (0, _): return galleries
        case (1, _): return "1 photoshoot · " + galleries
        case let (n, _): return "\(n) photoshoots · " + galleries
        }
    }

    private func openFolder() {
        if let gallery = library.pickAndAdd(persona: navigator.personaID) { open(gallery) }
    }

    private func section(title: String, subtitle: String, @ViewBuilder accessory: () -> some View,
                         @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(title).font(.system(size: 18, weight: .semibold))
                Text(subtitle).font(Theme.TypeScale.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 8)
                accessory()
            }
            content()
        }
    }

    /// FBB1: customers whose name matches the search, across every persona, each once; a click opens their page (under
    /// the persona that owns them). The photoshoots and galleries below are still filtered by clients' names too.
    @ViewBuilder private var foundCustomers: some View {
        let query = filter.search.trimmingCharacters(in: .whitespaces)
        let found = query.isEmpty ? [] : CustomerListing.filter(library.customerListings(), persona: nil, category: nil, search: query)
        if !found.isEmpty {
            section(title: "Customers", subtitle: found.count == 1 ? "1 customer whose name matches" : "\(found.count) customers whose names match") {
                EmptyView()
            } content: {
                FlowLayout(spacing: 8) {
                    ForEach(found.prefix(24)) { item in
                        Button {
                            navigator.go(.client(item.entry.customer.id), scope: item.primary ?? navigator.scope)
                        } label: {
                            Label(item.entry.name, systemImage: "person.crop.circle").lineLimit(1)
                        }
                        .buttonStyle(.bordered)
                        .densityControl()
                        .help("Open \(item.entry.name) (\(item.entry.category.label))")
                        .navigationTag("found.customer")
                    }
                }
            }
        }
    }

    /// AN1: finals whose analysis (description or keywords) holds every word searched for, across every persona, above
    /// the photoshoots or galleries the search also filters. A click opens the photoshoot (or gallery) holding it.
    /// SG2: a hit only a pending suggestion makes is marked; Include suggestions leaves those out.
    /// V4: Vision's labels and the text in the photo are searched too (facts, whatever Include suggestions says) and their
    /// hits marked Scene or Text; the people filter, left of the switch so the switch never moves, keeps those with or
    /// without people.
    @ViewBuilder private var foundPhotos: some View {
        let query = filter.search.trimmingCharacters(in: .whitespaces)
        let found = query.isEmpty || ArtemisBridge.isHarnessLaunch ? SuggestionSearch(shown: [], hiddenSuggested: 0)
            : SuggestionSearch.run(query, includeSuggestions: includeSuggestions, people: people, in: FinalsCaptions.shared.index)
        if !found.isEmpty {
            section(title: "Photos", subtitle: Self.foundSubtitle(found)) {
                Picker("People", selection: $people) {
                    Text("Anyone").tag(PeopleFilter.any)
                    Text("With people").tag(PeopleFilter.with)
                    Text("No people").tag(PeopleFilter.without)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .densityControl()
                .fixedSize()
                .help("Keep finals Apple Vision counted people in, or none in; finals it has not read yet show only under Anyone")
                Toggle("Include suggestions", isOn: $includeSuggestions)
                    .toggleStyle(.checkbox)
                    .font(Theme.TypeScale.caption)
                    .help("Also find finals by analysis suggestions you have not answered yet; those are marked Suggested")
            } content: {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 120, maximum: 170), spacing: 10)], alignment: .leading, spacing: 10) {
                    ForEach(found.shown.prefix(120), id: \.path) { hit in
                        Button {
                            if let place = library.opening(final: hit.url) { library.go(to: place, with: navigator) }
                        } label: {
                            Thumbnail(url: hit.url, fill: true)
                                .frame(height: 110).frame(maxWidth: .infinity)
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .overlay(alignment: .bottomLeading) {
                                    if let badge = Self.foundBadge(hit) {
                                        Text(badge).font(.system(size: 9.5, weight: .medium)).foregroundStyle(.white.opacity(0.9))
                                            .padding(.horizontal, 5).padding(.vertical, 2)
                                            .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                                            .padding(5)
                                    }
                                }
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .hoverMessage(Self.foundHover(hit))
                    }
                }
            }
        }
    }

    private static func foundSubtitle(_ found: SuggestionSearch) -> String {
        var line = found.shown.count == 1 ? "1 final whose analysis matches" : "\(found.shown.count) finals whose analysis matches"
        if found.hiddenSuggested > 0 { line += " · \(found.hiddenSuggested) more by suggestions" }
        if found.hiddenByPeople > 0 { line += " · \(found.hiddenByPeople) left out by the people filter" }
        return line
    }

    /// SG2, V4: what made a hit beyond his own words, in the corner of its thumbnail.
    private static func foundBadge(_ hit: CaptionHit) -> String? {
        if hit.suggested { return "Suggested" }
        switch hit.found {
        case .scene: return "Scene"
        case .text: return "Text"
        case nil: return nil
        }
    }

    private static func foundHover(_ hit: CaptionHit) -> String {
        let caption = FinalsCaptions.shared.caption(for: hit.url)
        let words = hit.suggested ? caption.suggested?.pendingDescription ?? caption.description : caption.description
        let text = words.isEmpty ? hit.url.lastPathComponent : words
        if hit.suggested { return "Found by a suggestion, not yet answered: " + text }
        switch hit.found {
        case .scene: return "Found by what Apple Vision sees: " + (caption.vision?.labels ?? []).joined(separator: ", ")
        case .text: return "Found by text in the photo: " + (caption.vision?.text ?? "").replacingOccurrences(of: "\n", with: " ")
        case nil: return text
        }
    }

    /// Alpha 60: the archived photoshoots of the personas shown, last on the page so nothing above it moves; each line
    /// has Unarchive. Archived photoshoots are hidden from the cards above and from Galleries.
    @ViewBuilder private var archivedList: some View {
        let entries = library.archivedShown(filter, onScreen: navigator.scope)
        if !entries.isEmpty || library.archiveProblem != nil {
            section(title: ArchiveWords.listTitle, subtitle: ArchiveWords.listNote) {
                EmptyView()
            } content: {
                VStack(alignment: .leading, spacing: 8) {
                    if let problem = library.archiveProblem {
                        Text(problem).font(Theme.TypeScale.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(entries) { entry in
                        HStack(spacing: 10) {
                            Button(ArchiveWords.unarchive) {
                                Task { unarchiveProblem = await library.unarchive(path: entry.folder) }
                            }
                            .help("Show \(RegistrationWords.quoted(entry.name)) on Photoshoots and Galleries again")
                            Text(entry.name).font(Theme.TypeScale.body).lineLimit(1)
                            Text(ArchiveWords.archivedOn(entry.archived)).font(Theme.TypeScale.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .help(entry.folder)
                    }
                }
            }
            .alert(unarchiveProblem ?? "", isPresented: Binding(get: { unarchiveProblem != nil }, set: { if !$0 { unarchiveProblem = nil } })) {
                Button("OK", role: .cancel) { unarchiveProblem = nil }
            }
        }
    }

    private func photoshootGrid(_ shoots: [Photoshoot]) -> some View {
        let folders = shoots.map(\.folder)
        return LazyVGrid(columns: Theme.cardColumns, alignment: .leading, spacing: 32) {
            ForEach(shoots) { shoot in
                PhotoshootCard(shoot: shoot, summary: library.summary(of: shoot), volumes: volumes, ask: { library.registrationAction = $0 },
                               show: { navigator.go(.photoshoot(shoot.id), scope: library.scope(of: shoot)) },
                               pinned: ui.pinnedPhotoshoots.contains(shoot.record.id),
                               togglePin: { ui.pinnedPhotoshoots.contains(shoot.record.id) ? ui.pinnedPhotoshoots.removeAll { $0 == shoot.record.id } : pin(shoot) },
                               open: { open($0) }, onCard: library.originalsOnCard(shoot))
            }
        }
        .task(id: shoots.map { "\($0.id.path)|\($0.record.shootDay ?? "")" }) {
            let read = await Task.detached(priority: .utility) {
                var out: [URL: Date] = [:]
                for folder in folders {
                    let file = RecordStore.url(PhotoshootRecord.fileName, in: folder)
                    if let date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate {
                        out[folder.standardizedFileURL] = date
                    }
                }
                return out
            }.value
            shootUpdated.merge(read) { _, new in new }
        }
    }

    private func grid(_ galleries: [Gallery], addCard: Bool) -> some View {
        LazyVGrid(columns: Theme.cardColumns, alignment: .leading, spacing: 32) {
            ForEach(galleries) { gallery in
                CoverCard(gallery: gallery, items: library.requirements(for: gallery), volumes: volumes,
                          persona: filter.showsPersonaOnCards ? library.personaName(of: gallery) : nil) { open(gallery) }
                    .navigationTag("card.gallery")
                    .contextMenu { menu(for: gallery) }
            }
            if addCard { AddCard(action: openFolder) }
        }
    }

    @ViewBuilder private func menu(for gallery: Gallery) -> some View {
        Button("Open") { open(gallery) }
        Button("Gallery Settings") { navigator.go(.gallery(gallery.id, .settings)) }
        Menu("Persona") {
            Picker("Persona", selection: Binding(get: { library.personas.persona(library.shownPersona(of: gallery))?.id ?? "" },
                                                 set: { library.setPersona($0.isEmpty ? nil : $0, of: gallery) })) {
                Text("None").tag("")
                ForEach(library.visiblePersonas) { Text($0.name.isEmpty ? "Untitled" : $0.name).tag($0.id) }
            }
            .pickerStyle(.inline)
        }
        if let client = gallery.client {
            Button("Show Galleries for \(client.name)") { filter.client = .client(client.id) }
        }
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([gallery.folder]) }
        Divider()
        if gallery.isDemo {
            Button("Hide Examples") { library.remove(gallery) }
        } else {
            // Alpha 56: asks first, in the window's sheet; only the listing is forgotten.
            let r = Registration(kind: .gallery, path: Library.pathKey(gallery.folder), state: .listed)
            Button(RegistrationWords.repoint) { library.registrationAction = .repoint(r) }
            Button(RegistrationWords.forgetGallery) { library.registrationAction = .forget(r) }
        }
    }
}

/// The search box in Home's top bar (⌘F): matches gallery names, clients and tags.
struct SearchField: View {
    @Binding var text: String
    var focused: FocusState<Bool>.Binding
    @Environment(\.controlDensity) private var density

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: density.corner, style: .continuous)
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            TextField("Search photoshoots, galleries, clients, tags", text: $text)
                .textFieldStyle(.plain)
                .font(Theme.TypeScale.body)
                .focused(focused)
                .onExitCommand { text = ""; focused.wrappedValue = false }
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help("Clear the search")
            }
        }
        .padding(.horizontal, density.isRoomy ? 12 : 10)
        .frame(maxWidth: 560)
        .frame(height: density.fieldHeight)
        .background(Theme.raised.opacity(0.7), in: shape)
        .overlay(shape
            .strokeBorder(focused.wrappedValue ? Theme.accent.opacity(0.7) : Theme.hairline, lineWidth: focused.wrappedValue ? 1.5 : 1))
        .animation(Theme.quick, value: focused.wrappedValue)
        .help("Search this persona's photoshoots and galleries by name, client or tag (⌘F)")
    }
}

/// A tag in Home's filter row, with how many galleries carry it.
struct TagChip: View {
    let label: String
    let count: Int
    let selected: Bool
    let action: () -> Void
    @Environment(\.controlDensity) private var density

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(label)
                Text("\(count)").monospacedDigit().foregroundStyle(selected ? Theme.accent.opacity(0.8) : Color.secondary.opacity(0.7))
            }
            .font(.system(size: 12, weight: selected ? .semibold : .regular))
            .foregroundStyle(selected ? Theme.accent : Color.primary.opacity(0.75))
            .padding(.horizontal, density.chipPadding)
            .frame(height: density.chipHeight)
            .background {
                let shape = RoundedRectangle(cornerRadius: density.tagChipCorner, style: .continuous)
                shape.fill(selected ? Theme.accent.opacity(0.13) : .clear)
                shape.strokeBorder(selected ? Theme.accent.opacity(0.45) : Color.primary.opacity(0.12))
            }
        }
        .buttonStyle(QuietButtonStyle(corner: density.tagChipCorner))
        .help(selected ? "Stop filtering by \(label)" : "Show \(label) galleries")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct CoverCard: View {
    let gallery: Gallery
    let items: [RequirementItem]
    /// FX1: bumped when a drive comes or goes.
    let volumes: Int
    /// Its persona's name, shown only under All personas (alpha 35).
    let persona: String?
    let action: () -> Void
    @State private var hovering = false
    /// FX1: the cover while it can be read, else the snapshot kept on this Mac (FeaturedSnapshot).
    @State private var shown: URL?
    @State private var looked = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 12) {
                Color.clear
                    .aspectRatio(3 / 2, contentMode: .fit)
                    .overlay {
                        if let cover = looked ? shown : gallery.cover?.url {
                            Thumbnail(url: cover, fill: true)
                        } else {
                            ZStack {
                                Theme.raised
                                if gallery.scanned {
                                    Image(systemName: "photo").font(.system(size: 28, weight: .light)).foregroundStyle(.tertiary)
                                } else {
                                    ProgressView().controlSize(.small)
                                }
                            }
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).strokeBorder(Theme.hairline))
                    .shadow(color: .black.opacity(hovering ? 0.16 : 0.06), radius: hovering ? ChromeStyle.hoverShadowRadius : ChromeStyle.restShadowRadius, y: hovering ? 3 : 1)
                    .offset(y: hovering ? -2 : 0)

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        Text(gallery.name).font(Theme.TypeScale.headline).lineLimit(1)
                        Spacer(minLength: 4)
                        RequirementsChip(items: items)
                        GalleryStatusLabel(state: gallery.state).fixedSize()
                    }
                    .frame(minHeight: 20)
                    if let persona {
                        Label(persona, systemImage: "person.crop.square").font(Theme.TypeScale.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    if gallery.client != nil || !gallery.tags.isEmpty {
                        HStack(spacing: 8) {
                            if let client = gallery.client {
                                Label(client.name, systemImage: "person").lineLimit(1)
                            }
                            if !gallery.tags.isEmpty {
                                Text(gallery.tags.joined(separator: " · ")).foregroundStyle(.tertiary).lineLimit(1)
                                    .layoutPriority(-1)
                            }
                        }
                        .font(Theme.TypeScale.caption)
                        .foregroundStyle(.secondary)
                    }
                    Text(meta).font(Theme.TypeScale.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                }
                .padding(.horizontal, 2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(CardButtonStyle())
        .animation(Theme.quick, value: hovering)
        .onHover { hovering = $0 }
        .help(gallery.folder.path)
        .accessibilityLabel("\(gallery.name). \(meta)")
        .task(id: "\(gallery.cover?.url.path ?? "")|\(volumes)") {
            let (cover, folder) = (gallery.cover?.url, gallery.folder)
            shown = await Task.detached(priority: .utility) { FeaturedSnapshot.cover(cover, of: folder) }.value
            looked = true
        }
    }

    private var meta: String {
        guard gallery.scanned else { return "Reading folder…" }
        let photos = gallery.photos.count == 1 ? "1 photo" : "\(gallery.photos.count) photos"
        let sets = gallery.sets.filter { $0.key != nil }.count
        let picks = gallery.marks.values.filter { $0.flag == .pick }.count
        var parts = [photos]
        if sets > 0 { parts.append(sets == 1 ? "1 set" : "\(sets) sets") }
        if picks > 0 { parts.append("\(picks) picked") }
        return parts.joined(separator: " · ")
    }
}

/// A photoshoot on Home (alpha 34; alpha 48 drawn like a gallery's card): its featured image, its name, persona, kind
/// and client, its galleries (each opens), and a backup fact once a destination is set up. Only facts: no gallery, no
/// publication and no backup yet are all normal states.
private struct PhotoshootCard: View {
    let shoot: Photoshoot
    let summary: PhotoshootSummary
    /// FX1: bumped when a drive comes or goes, so the image is looked for again.
    let volumes: Int
    /// Alpha 56: Forget and Re-point, asked of the window's sheet.
    let ask: (Library.RegistrationAction) -> Void
    /// Opens the photoshoot's own screen (alpha 35).
    let show: () -> Void
    /// PIN1: whether it is pinned to the top, and pinning or unpinning it.
    let pinned: Bool
    let togglePin: () -> Void
    let open: (Gallery.ID) -> Void
    /// LOCAL-WB: its originals are on the Local RAW Workbench card (a USB mark beside its name).
    var onCard = false
    /// The featured image's preview (FeaturedImage), worked out off the main thread; nil for the placeholder.
    @State private var featured: URL?
    @State private var looked = false
    @State private var hovering = false

    private var folder: URL? { shoot.isDemo ? nil : shoot.folder }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // The image, name and details open the photoshoot; the gallery links under them open their gallery.
            Button(action: show) {
                VStack(alignment: .leading, spacing: 12) {
                    Color.clear
                        .aspectRatio(3 / 2, contentMode: .fit)
                        .overlay {
                            if let featured {
                                Thumbnail(url: featured, fill: true)
                            } else {
                                ZStack {
                                    Theme.raised
                                    if looked {
                                        Image(systemName: "camera").font(.system(size: 26, weight: .light)).foregroundStyle(.tertiary)
                                    } else {
                                        ProgressView().controlSize(.small)
                                    }
                                }
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
                        .contentShape(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).strokeBorder(Theme.hairline))
                        .shadow(color: .black.opacity(hovering ? 0.16 : 0.06), radius: hovering ? ChromeStyle.hoverShadowRadius : ChromeStyle.restShadowRadius, y: hovering ? 3 : 1)
                        .offset(y: hovering ? -2 : 0)
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 5) {
                            Text(summary.name).font(Theme.TypeScale.headline).lineLimit(1)
                            if onCard {
                                Image(systemName: "externaldrive.connected.to.line.below").font(.system(size: 11)).foregroundStyle(.secondary)
                                    .help(LocalWorkbenchWords.usbHelp)
                            }
                        }
                        .frame(minHeight: 20)
                        Text(summary.details).font(Theme.TypeScale.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .padding(.horizontal, 2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(CardButtonStyle())
            .animation(Theme.quick, value: hovering)
            .onHover { hovering = $0 }
            .help("Open the photoshoot \(summary.name)")
            .navigationTag("card.photoshoot")
            ForEach(summary.galleries, id: \.id) { gallery in
                Button { open(gallery.id) } label: {
                    Label(gallery.name, systemImage: "photo.on.rectangle").lineLimit(1)
                }
                .buttonStyle(.plain)
                .font(Theme.TypeScale.caption.weight(.medium))
                .foregroundStyle(Theme.accent)
                .help("Open the gallery \(gallery.name)")
                .navigationTag("card.photoshoot.gallery")
            }
            if let backup = summary.backup {
                Text(backup).font(Theme.TypeScale.caption).foregroundStyle(.tertiary).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(folder.map(\.path) ?? summary.name)
        .task(id: [shoot.record.featured ?? "", shoot.id.path, String(volumes)]) {
            let shoot = shoot
            featured = await Task.detached(priority: .utility) { FeaturedImage.card(of: shoot) }.value
            looked = true
            // FX1: a featured image with no preview yet gets one, at low priority, while its drive is online.
            guard await Task.detached(priority: .background, operation: { FeaturedImage.makeMissing(of: shoot) }).value, !Task.isCancelled else { return }
            featured = await Task.detached(priority: .utility) { FeaturedImage.card(of: shoot) }.value
        }
        .contextMenu {
            Button("Open", action: show)
            if let folder {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
                Divider()
                let r = Registration(kind: .photoshoot, path: Library.pathKey(folder), state: .listed)
                Button(RegistrationWords.repoint) { ask(.repoint(r)) }
                Button(RegistrationWords.forgetPhotoshoot) { ask(.forget(r)) }
                Button(ArchiveWords.archive) { ask(.archive(shoot.id)) }.help(ArchiveWords.help)
                // PIN1: last in this group, so nothing above moves.
                Button(pinned ? PhotoshootPins.unpinLabel : PhotoshootPins.pinLabel, action: togglePin)
            }
            // V3: culling hints for every original now, without waiting for the Mac to be idle; gone with the switch off.
            if UISettings.shared.isOn(.cullingHints), let cull = CullShoot(shoot) {
                Divider()
                Button("Analyse This Photoshoot Now") { CullingHintsRun.shared.enqueue(cull, now: true) }
                    .disabled(CullingHintsRun.shared.analysing.contains(cull.id))
                    .help("Looks at every original for soft frames, eyes that may be closed and near-duplicates, now. Hints only; nothing is picked or rejected.")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(summary.lines.joined(separator: ". "))
    }
}

private struct AddCard: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 12) {
                Color.clear
                    .aspectRatio(3 / 2, contentMode: .fit)
                    .overlay {
                        VStack(spacing: 10) {
                            Image(systemName: "plus").font(.system(size: 22, weight: .light))
                            Text(PhotoshootWords.importGallery).font(.system(size: 13, weight: .medium))
                            Text("or drop folders here").font(.system(size: 11.5)).foregroundStyle(.tertiary)
                        }
                        .foregroundStyle(hovering ? Theme.accent : .secondary)
                    }
                    .background(hovering ? Theme.accent.opacity(0.05) : .clear, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous)
                        .strokeBorder(hovering ? Theme.accent.opacity(0.6) : Color.primary.opacity(0.16), style: StrokeStyle(lineWidth: 1.2, dash: [6, 5])))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(CardButtonStyle())
        .animation(Theme.quick, value: hovering)
        .onHover { hovering = $0 }
        .help("Point LightTable at a gallery folder that already exists (⌘O)")
    }
}

/// Home's switch (alpha 35): its photoshoots, the main screen, or every gallery. Two buttons rather than a segmented
/// picker, so each half is a control of its own to click and to check.
struct HomeSwitch: View {
    let galleries: Bool
    let choose: (Bool) -> Void

    var body: some View {
        HStack(spacing: 2) {
            Self.half("Photoshoots", symbol: "camera", chosen: !galleries, tag: "home.photoshoots",
                      help: (chosen: "Showing this persona's photoshoots", other: "Show this persona's photoshoots")) { choose(false) }
            Self.half("Galleries", symbol: "square.grid.2x2", chosen: galleries, tag: "home.galleries",
                      help: (chosen: "Showing this persona's galleries", other: "Show this persona's galleries")) { choose(true) }
        }
        .modifier(SwitchFrame())
    }

    static func half(_ title: String, symbol: String, chosen: Bool, tag: String, help: (chosen: String, other: String),
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            // Sized by the semibold label whichever half is chosen, so choosing one never moves the other (UI-STABILITY).
            Label(title, systemImage: symbol)
                .font(.system(size: 12, weight: .semibold))
                .hidden()
                .overlay {
                    Label(title, systemImage: symbol)
                        .font(.system(size: 12, weight: chosen ? .semibold : .regular))
                        .foregroundStyle(chosen ? Theme.accent : Color.primary.opacity(0.75))
                }
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(chosen ? Theme.accent.opacity(0.13) : .clear, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(chosen ? help.chosen : help.other)
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .navigationTag(tag)
    }
}

/// The frame both switches share.
struct SwitchFrame: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(2)
            .background(Theme.raised.opacity(0.7), in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).strokeBorder(Theme.hairline))
            .fixedSize()
    }
}

/// Alpha 39: a photoshoot screen's switch between its Originals (the working copy) and its Edits (the Finals folder; DK3), always in the same
/// place at the head of the grid, whatever either side holds.
struct PhotoshootSideSwitch: View {
    let side: PhotoshootSide
    /// FV2: the photoshoot has V1 Finals and V2 Finals: Originals, V2, V1 (V2 in the middle).
    var versioned = false
    /// FV2: V1's tab is chosen (on the Finals side).
    var v1 = false
    /// 208-D3: the Originals half is gone from the photoshoot's header (the stage timeline reaches it); only a versioned
    /// photoshoot's V2 / V1 switch is still drawn.
    var showsOriginals = true
    /// The side, and for the Finals side of a versioned photoshoot whether V1 is chosen.
    let choose: (PhotoshootSide, Bool) -> Void

    var body: some View {
        HStack(spacing: 2) {
            if showsOriginals {
                HomeSwitch.half("Originals", symbol: "camera.aperture", chosen: side == .originals, tag: "photoshoot.originals",
                                help: (chosen: "Showing the originals in the RAW Workbench", other: "Show the originals in the RAW Workbench")) { choose(.originals, false) }
            }
            if versioned {
                HomeSwitch.half(FinalsVersionWords.tabV2, symbol: "photo.stack", chosen: side == .finals && !v1, tag: "photoshoot.finalsV2",
                                help: (chosen: "Showing the files in this photoshoot's V2 Finals folder", other: "Show the files in this photoshoot's V2 Finals folder")) { choose(.finals, false) }
                HomeSwitch.half(FinalsVersionWords.tabV1, symbol: "photo.stack", chosen: side == .finals && v1, tag: "photoshoot.finalsV1",
                                help: (chosen: "Showing the files in this photoshoot's V1 Finals folder", other: "Show the files in this photoshoot's V1 Finals folder")) { choose(.finals, true) }
            } else {
                HomeSwitch.half(PhotoshootSide.finals.title, symbol: "photo.stack", chosen: side == .finals, tag: "photoshoot.finals",
                                help: (chosen: "Showing the edits in this photoshoot's Finals folder", other: "Show the edits in this photoshoot's Finals folder")) { choose(.finals, false) }
            }
        }
        .modifier(SwitchFrame())
    }
}
