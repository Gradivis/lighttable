//
//  NavigationMap.swift
//  LightTable
//
//  The window's navigation graph as one table: for each place, what each mouse action and each key does there.
//  docs/NAVIGATION.md prints the same table (`markdown()`, and a test keeps the two equal), and
//  `LightTable --check-navigation` (Debug) walks every row in the running window. Change the app's navigation here
//  first, then make the app and the check agree.
//

import Foundation

enum NavigationMap {
    /// Where the window can be. A place is a screen, or a screen with something over it or in it.
    enum Place: String, CaseIterable {
        case start = "Personas, first"
        case personas = "Personas"
        case newPersona = "New Persona sheet"
        case home = "Home"
        case search = "Home, typing in search"
        case galleries = "Galleries"
        case gallerySearch = "Galleries, typing in search"
        case newPhotoshoot = "New Photoshoot sheet"
        case photoshoot = "Photoshoot"
        case photoshootSettings = "Photoshoot Settings"
        case addOriginals = "Ingest a card or folder sheet"
        case batchDelete = "Batch delete sheet"
        case clients = "Clients"
        case client = "Client page"
        case collages = "Collages"
        case vault = "Vault"
        case photos = "Photos"
        case selection = "Photos, some selected"
        case loupe = "Loupe"
        case profiles = "Profiles"
        case gallerySettings = "Gallery Settings"
        case publish = "Publish sheet"
        case clientPublish = "Client page publish sheet"

        var summary: String {
            switch self {
            case .start: "The picker as the app opens, before any persona is chosen"
            case .personas: "The picker, after a persona was chosen"
            case .newPersona: "Adding a persona, over the picker"
            case .home: "One persona's photoshoots, its main screen (alpha 35)"
            case .search: "Home with the search field being typed in"
            case .galleries: "Every gallery of the persona, sorted and filtered: its own page in the sidebar since alpha 48 (alpha 35)"
            case .gallerySearch: "Galleries with the search field being typed in"
            case .newPhotoshoot: "Making a photoshoot, from new folders or an existing folder (alpha 48), over Home (alpha 32)"
            case .photoshoot: "One photoshoot: its details, galleries and originals, with picks; its Photos tab (alpha 35)"
            case .photoshootSettings: "A photoshoot's settings panel, in place of its photos (alpha 48)"
            case .addOriginals: "Choosing a card or folder and the files to copy into a photoshoot, over it (alpha 36)"
            case .batchDelete: "Every rejected original in every photoshoot, to untick or move to the Trash, over Home (alpha 37)"
            case .clients: "The persona's clients"
            case .client: "One client's details, galleries and documents"
            case .collages: "Making a collage from any of the persona's finals (COL-M2)"
            case .vault: "Every photoshoot's backups and sends to the Photography Vault, needing attention first; read only (BATCH6)"
            case .photos: "A gallery's photo grid, nothing selected"
            case .selection: "The grid with photos selected; its foot shows Send to PhotoBomb"
            case .loupe: "One photo at a time, filling the gallery under its header"
            case .profiles: "A gallery's visitors"
            case .gallerySettings: "A gallery's settings: about it, sharing, documents needed, and More settings"
            case .publish: "Publishing, over a gallery"
            case .clientPublish: "Publishing a client page to DEV, over the client's page"
            }
        }

        /// A sheet over the window: nothing behind it moves until it closes.
        var isSheet: Bool { [.publish, .newPersona, .clientPublish, .newPhotoshoot, .addOriginals, .batchDelete].contains(self) }
        var isGallery: Bool { [.photos, .selection, .loupe, .profiles, .gallerySettings].contains(self) }
    }

    enum Input: String, CaseIterable {
        // The mouse: the top bar
        case homeIcon = "Home icon"
        case backButton = "Back button"
        case forwardButton = "Forward button"
        case searchField = "The search field"
        case switcherPersona = "A persona in the persona switcher"
        // The sidebar
        case personasItem = "Personas in the sidebar"
        case photoshootsItem = "Photoshoots in the sidebar"
        case galleriesItem = "Galleries in the sidebar"
        case clientsItem = "Clients in the sidebar"
        case collagesItem = "Collages in the sidebar"
        case vaultItem = "Vault in the sidebar"
        case settingsItem = "Settings in the sidebar"
        // A screen's own
        case breadcrumb = "Galleries in the breadcrumb"
        case photosTab = "Photos tab"
        case profilesTab = "Profiles tab"
        case settingsTab = "Settings tab"
        case previousGalleryButton = "Previous gallery button"
        case nextGalleryButton = "Next gallery button"
        case clientName = "Client's name under the gallery's title"
        case publishButton = "Publish button"
        case newPersonaButton = "New Persona button"
        case newPhotoshootButton = "New Photoshoot button"
        case personaCard = "A persona's card"
        case galleryCard = "A gallery's card"
        case photoshootCard = "A photoshoot's card"
        case photoshootHeaderGallery = "A gallery in the photoshoot's header"
        case originalTile = "An original"
        /// Alpha 36: on a photoshoot's screen, and in its sheet the folder picker (a fake card in the check).
        case addOriginalsButton = "Ingest Another Card button"
        case chooseSourceButton = "Choose Card or Folder button"
        /// Alpha 37: on a photoshoot, an original's right-click menu (add to or remove from the next Batch delete run).
        case originalMenu = "An original's right-click menu"
        /// Alpha 40, inside New Photoshoot since alpha 48: the existing folder's picker (a fake folder in the check).
        case chooseExistingFolderButton = "Choose the photoshoot's folder button"
        /// Alpha 41: on a photoshoot, the action bar over the checked files.
        /// S3 click model: starts (and, as Done, leaves) multi-selection; Select All and Clear show only inside it.
        case selectPhotosButton = "Select Photos in the action bar"
        case flagButton = "Reject in the action bar"
        case clearSelectionButton = "Clear in the action bar"
        /// Alpha 42: on a photoshoot, the Edit in… menu (LightCraft, Lightroom Classic from alpha 43, Export to Finals) over the checked originals.
        case editInMenu = "Edit in… at the right of the filter row"
        /// Alpha 34: a gallery listed in a photoshoot's card on Home.
        case photoshootGallery = "A gallery in a photoshoot card"
        case photoTile = "A photo"
        case loupeButton = "Loupe button at the foot"
        case clientRow = "A client's row"
        case clientGallery = "A gallery on a client page"
        case closeLoupe = "Loupe's close button"
        // Alpha 28: the client page and contracts from templates
        case publishClientPage = "Publish Client Page button"
        case generatePIN = "Generate PIN button"
        case setPIN = "Set PIN button"
        case newContractMenu = "The + New contract menu"
        // Alpha 30: the gallery Settings tab's own
        case clientOptionsMenu = "The client options menu"
        case addDocumentMenu = "The + Add document menu"
        case moreSettings = "More settings"
        case cancelButton = "The sheet's Cancel or Close"
        // Alpha 48: a photoshoot's two tabs, New Photoshoot's existing-folder choice, and Batch delete from the File menu.
        case photoshootPhotosTab = "Photos tab of a photoshoot"
        case photoshootSettingsTab = "Settings tab of a photoshoot"
        case existingFolderChoice = "Use an existing folder in New Photoshoot"
        case batchDeleteMenuItem = "File › Batch Delete…"
        // FU1: controls from CU2 to SP3, listed here and not walked by the check (`isWalked`).
        case licensedPhoto = "A photo in the customer page's Licences"
        case removeCustomer = "Remove… on the customer's Edit sheet"
        case rfExcludesFreeSitesToggle = "Royalty-free placements exclude free sites, on the customer's Edit sheet"
        case releaseDocumentMenu = "Release document in the licence sheet"
        case revealRelease = "Reveal in Finder beside a licence's release"
        case redEyeTool = "Red Eye on the loupe's tool rail"
        case rulerToggle = "Ruler on the crop bar"
        case softProofButton = "Soft Proof on the loupe's tool rail (⌘Y)"
        case printAdjustments = "Print Adjustments over the soft proof"
        case exportForPrintMenuItem = "File › Export for Print…"
        // The keyboard
        case back = "⌘["
        case forward = "⌘]"
        case personas = "⇧⌘P"
        case home = "⇧⌘H"
        case clients = "⇧⌘K"
        case section1 = "⌘1"
        case section2 = "⌘2"
        case section3 = "⌘3"
        case previousGallery = "⌥⌘["
        case nextGallery = "⌥⌘]"
        case delete = "Delete"
        case escape = "Esc"
        case space = "Space"
        case selectAll = "⌘A"
        case find = "⌘F"
        /// Alpha 35: on a photoshoot, selects the highlighted originals for editing.
        case pickKey = "P"
        case flagKey = "X"

        var isKey: Bool { Self.allCases.firstIndex(of: self)! >= Self.allCases.firstIndex(of: .back)! }
        /// Opens a menu of choices, none of which moves the window: the check sees the control there and does not open it.
        var opensMenu: Bool { [.newContractMenu, .clientOptionsMenu, .addDocumentMenu, .originalMenu, .editInMenu].contains(self) }
        /// FU1: the check walks every row but these, which need a licensed photo, a customer's Edit sheet or the originals
        /// loupe open, none of which its window has.
        var isWalked: Bool {
            ![.licensedPhoto, .removeCustomer, .rfExcludesFreeSitesToggle, .releaseDocumentMenu, .revealRelease, .redEyeTool,
              .rulerToggle, .softProofButton, .printAdjustments, .exportForPrintMenuItem].contains(self)
        }
    }

    enum Outcome: Equatable {
        /// To a place, or staying on it when it is already there.
        case to(Place)
        /// One step back in the window's history, to the place that was there.
        case back
        /// One step forward in the history.
        case forward
        /// Nothing moves.
        case stays
        /// The same section of the previous or next gallery.
        case otherGallery(Place)
        /// The Settings window opens; the main window stays where it is.
        case settingsWindow

        /// How docs/NAVIGATION.md shows it, for an input pressed at `from`.
        func label(at from: Place) -> String {
            switch self {
            case let .to(place): place == from ? "nothing (already there)" : "→ \(place.rawValue)"
            case .back: "Back"
            case .forward: "Forward"
            case .stays: "nothing"
            case let .otherGallery(place): "→ \(place.rawValue), other gallery"
            case .settingsWindow: "Settings window"
            }
        }

        /// Leaves the place it starts from.
        func leaves(_ place: Place) -> Bool {
            switch self {
            case let .to(to): to != place
            case .back, .forward, .otherGallery: true
            case .stays, .settingsWindow: false
            }
        }
    }

    struct Edge: Equatable {
        let from: Place
        let input: Input
        let outcome: Outcome
    }

    /// The top bar, left to right: Home, Back and Forward, the search in the middle, the persona switcher at the far
    /// right with nothing between it and the search.
    static let topBar: [Input] = [.homeIcon, .backButton, .forwardButton, .searchField, .switcherPersona]
    /// The sidebar, top to bottom; Settings is pinned at its foot under a divider.
    static let sidebar: [Input] = [.personasItem, .photoshootsItem, .galleriesItem, .clientsItem, .collagesItem, .vaultItem, .settingsItem]

    /// Places with the top bar and the sidebar to use: every one but the sheets.
    static let barPlaces: [Place] = Place.allCases.filter { !$0.isSheet }
    static let galleryPlaces: [Place] = Place.allCases.filter(\.isGallery)

    /// The table. Rows run place by place; for a place, the bar's mouse rows, then its own mouse rows, then keys.
    static let edges: [Edge] = Place.allCases.flatMap(edges(from:))

    static func edges(from place: Place) -> [Edge] {
        var rows: [(Input, Outcome)] = []
        let start = place == .start
        let section: Place = [.selection, .loupe].contains(place) ? .photos : place
        // While typing in the search, Home leaves the field as it is: from Galleries it shows the photoshoots, still typing.
        let home: Outcome = start || place == .search ? .stays : place == .gallerySearch ? .to(.search) : .to(.home)
        // The search filters the Home it is typed on, photoshoots or galleries. FBB1: on Clients it filters the customers.
        let search: Outcome = place == .clients ? .stays : [.galleries, .gallerySearch].contains(place) ? .to(.gallerySearch) : .to(.search)
        // Alpha 48: the sidebar's Galleries, Home's mirror: typing in the search on Photoshoots carries over to Galleries.
        let galleries: Outcome = start || place == .gallerySearch ? .stays : place == .search ? .to(.gallerySearch) : .to(.galleries)

        if !place.isSheet {
            // The top bar and the sidebar. On the first picker there is nowhere back or forward yet, and no persona for
            // Home, Galleries, Clients, the search or the switcher. While typing in the search, Home and Galleries
            // leave the field as it is.
            rows += [(.homeIcon, home), (.backButton, start ? .stays : .back), (.forwardButton, start ? .stays : .forward),
                     (.searchField, start ? .stays : search), (.switcherPersona, start ? .stays : .to(.home)),
                     (.personasItem, start ? .stays : .to(.personas)), (.photoshootsItem, home), (.galleriesItem, galleries),
                     (.clientsItem, start ? .stays : .to(.clients)), (.collagesItem, start ? .stays : .to(.collages)),
                     (.vaultItem, start ? .stays : .to(.vault)),
                     (.settingsItem, .settingsWindow)]
        }
        // Closing the loupe, however it is closed, leaves the photo it showed selected in the grid.
        let photos: Outcome = place == .selection ? .stays : place == .loupe ? .to(.selection) : .to(.photos)
        if place.isGallery {
            // A section's tab closes the loupe even when it is already that section's.
            rows += [(.breadcrumb, .to(.galleries)), (.photosTab, photos), (.profilesTab, .to(.profiles)),
                     (.settingsTab, .to(.gallerySettings)),
                     (.previousGalleryButton, .otherGallery(section)), (.nextGalleryButton, .otherGallery(section)),
                     (.clientName, .to(.client))]
        }
        switch place {
        case .start: rows.append((.personaCard, .to(.home)))
        case .personas: rows += [(.personaCard, .to(.home)), (.newPersonaButton, .to(.newPersona))]
        // Alpha 48: Batch delete is opened from the File menu (its button left the page); the check uses the menu item.
        case .home: rows += [(.photoshootCard, .to(.photoshoot)), (.photoshootGallery, .to(.photos)), (.newPhotoshootButton, .to(.newPhotoshoot)),
                             (.batchDeleteMenuItem, .to(.batchDelete))]
        case .galleries: rows.append((.galleryCard, .to(.photos)))
        case .vault: rows.append((.photoshootCard, .to(.photoshoot)))
        case .photoshoot: rows += [(.photoshootHeaderGallery, .to(.photos)), (.photoshootPhotosTab, .stays), (.photoshootSettingsTab, .to(.photoshootSettings)),
                                   (.originalTile, .stays), (.addOriginalsButton, .to(.addOriginals)),
                                   (.originalMenu, .stays), (.selectPhotosButton, .stays), (.flagButton, .stays), (.clearSelectionButton, .stays), (.editInMenu, .stays),
                                   // FU1: the licence sheet in the photo panel; the originals loupe's tools; File › Export for Print….
                                   (.releaseDocumentMenu, .stays), (.revealRelease, .stays), (.redEyeTool, .stays), (.rulerToggle, .stays),
                                   (.softProofButton, .stays), (.printAdjustments, .stays), (.exportForPrintMenuItem, .stays)]
        case .photoshootSettings: rows += [(.photoshootHeaderGallery, .to(.photos)), (.photoshootPhotosTab, .to(.photoshoot)),
                                           (.photoshootSettingsTab, .stays)]
        case .addOriginals: rows.append((.chooseSourceButton, .stays))
        // Alpha 48: Add an existing photoshoot is New Photoshoot's second way in, no longer a sheet of its own.
        case .newPhotoshoot: rows += [(.existingFolderChoice, .stays), (.chooseExistingFolderButton, .stays)]
        case .clients: rows.append((.clientRow, .to(.client)))
        case .client: rows += [(.clientGallery, .to(.photos)), (.publishClientPage, .to(.clientPublish)), (.generatePIN, .stays),
                               (.setPIN, .stays), (.newContractMenu, .stays),
                               // FU1: a licensed photo opens its photoshoot at that photo; Remove… asks first.
                               (.licensedPhoto, .to(.photoshoot)), (.revealRelease, .stays), (.removeCustomer, .stays),
                               (.rfExcludesFreeSitesToggle, .stays)]
        // Alpha 30: More settings opens or closes in place; the + Add document menu holds + New contract's templates.
        case .gallerySettings: rows += [(.clientOptionsMenu, .stays), (.addDocumentMenu, .stays), (.moreSettings, .stays)]
        case .photos: rows += [(.publishButton, .to(.publish)), (.photoTile, .to(.selection))]
        case .selection: rows.append((.loupeButton, .to(.loupe)))
        case .loupe: rows.append((.closeLoupe, .to(.selection)))
        default: break
        }

        if place.isSheet {
            // Under a sheet the window does not move: no menu shortcut and no Delete reaches it. Esc closes the sheet.
            rows += [Input.back, .personas, .home, .clients, .find, .delete].map { ($0, .stays) }
            let under: Place = switch place {
            case .publish: .photos
            case .clientPublish: .client
            case .newPhotoshoot, .batchDelete: .home
            case .addOriginals: .photoshoot
            default: .personas
            }
            rows.insert((.cancelButton, .to(under)), at: 0)
            rows.append((.escape, .to(under)))
        } else {
            rows += [(.back, start ? .stays : .back), (.forward, start ? .stays : .forward),
                     (.personas, start ? .stays : .to(.personas)), (.home, home),
                     (.clients, start ? .stays : .to(.clients)), (.find, start ? .stays : search)]
            if place.isGallery {
                rows += [(.section1, photos), (.section2, .to(.profiles)),
                         (.section3, .to(.gallerySettings)),
                         (.previousGallery, .otherGallery(section)), (.nextGallery, .otherGallery(section))]
            }
            // Delete is a way back from a screen, and nothing else: never while typing, never in the loupe.
            rows.append((.delete, start || [.search, .gallerySearch, .loupe].contains(place) ? .stays : .back))
            switch place {
            case .loupe: rows.append((.escape, .to(.selection)))
            case .selection: rows.append((.escape, .to(.photos)))
            // The search field's own Esc (onExitCommand) clears it and leaves it, back to Home (alpha 26).
            case .search: rows.append((.escape, .to(.home)))
            case .gallerySearch: rows.append((.escape, .to(.galleries)))
            default: rows.append((.escape, .stays))
            }
            switch place {
            case .photos: rows += [(.space, .to(.loupe)), (.selectAll, .to(.selection))]
            case .selection: rows.append((.space, .to(.loupe)))
            case .photoshoot: rows += [(.pickKey, .stays), (.flagKey, .stays)]
            default: break
            }
        }
        // BUG1: Back inside a photoshoot steps through its own places first, so from its Settings it goes to its Photos.
        if place == .photoshootSettings {
            let backs: Set<Input> = [.backButton, .back, .delete]
            rows = rows.map { row -> (Input, Outcome) in backs.contains(row.0) && row.1 == .back ? (row.0, .to(.photoshoot)) : row }
        }
        // The first picker exists only once, as the app opens, so the rows that leave it come last.
        if start { rows = rows.filter { !$0.1.leaves(place) } + rows.filter { $0.1.leaves(place) } }
        return rows.map { Edge(from: place, input: $0.0, outcome: $0.1) }
    }

    /// The places reachable from `place` by following edges whose input passes `using`.
    static func reachable(from place: Place, using: (Input) -> Bool) -> Set<Place> {
        var seen: Set<Place> = [place]
        var queue = [place]
        while let here = queue.popLast() {
            for edge in edges where edge.from == here && using(edge.input) {
                guard case let .to(next) = edge.outcome, !seen.contains(next) else { continue }
                seen.insert(next)
                queue.append(next)
            }
        }
        return seen
    }

    /// 210-B2: the views inside a photoshoot, which the table's places do not list: each stage of the timeline and each
    /// Finals section, by name. Programmatic and off screen (no clicks): a stage is reached from the Photoshoot place,
    /// which must itself be reachable by mouse; a Finals section from a Finals-side stage that is not the Vault page.
    /// Returns what cannot be reached, so an empty list passes. The inputs are the app's own data, and a test hands in
    /// broken ones to see this fail.
    static func unreachablePhotoshootViews(places: Set<Place> = reachable(from: .start) { !$0.isKey },
                                           stages: [StageDefinition] = PhotoshootStages.all,
                                           sections: [FinalsSection] = FinalsSection.allCases) -> [String] {
        let stageNames = stages.map { "Stage \($0.label)" }
        let sectionNames = sections.map { "Finals section \($0.title)" }
        guard places.contains(.photoshoot) else { return stageNames + sectionNames }
        var problems: [String] = []
        var seen: Set<String> = []
        for stage in stages where !seen.insert(stage.id).inserted { problems.append("Stage \(stage.label) shares its id, so a click cannot pick it") }
        let showsSections = stages.contains { $0.view.side == .finals && StageHeader(stage: $0.id, side: .finals) != .vault }
        if !showsSections { problems += sectionNames }
        return problems
    }

    /// The tables as docs/NAVIGATION.md shows them: a summary per place, then every edge.
    static func markdown() -> String {
        func into(_ place: Place, keys: Bool) -> String {
            var from: [Input: [Place]] = [:]
            var order: [Input] = []
            for edge in edges where edge.input.isKey == keys && edge.from != place {
                switch edge.outcome {
                case .to(place), .otherGallery(place): break
                default: continue
                }
                if from[edge.input] == nil { order.append(edge.input) }
                from[edge.input, default: []].append(edge.from)
            }
            let text = order.map { input in
                let places = from[input]!
                let many = places.count == Place.allCases.count - 1 || places.count > 5
                return "\(input.rawValue) (\(many ? "most places" : places.map(\.rawValue).joined(separator: ", ")))"
            }
            return text.isEmpty ? (place == .start ? "only as the app opens" : "none") : text.joined(separator: "; ")
        }
        func out(of place: Place, keys: Bool) -> String {
            let inputs = edges.filter { $0.from == place && $0.input.isKey == keys && $0.outcome.leaves(place) }.map(\.input.rawValue)
            return inputs.isEmpty ? "none" : inputs.joined(separator: ", ")
        }
        func does(_ input: Input, at place: Place) -> String {
            edges.first { $0.from == place && $0.input == input }?.outcome.label(at: place) ?? "not used"
        }
        func sections(at place: Place) -> String {
            let three = [Input.section1, .section2, .section3].map { does($0, at: place) }
            return three.allSatisfy { $0 == "not used" } ? "not used" : three.joined(separator: ", ")
        }
        var lines = ["| Place | Reached by mouse | Reached by keyboard | Left by mouse | Left by keyboard | ⌘[ | Esc | Delete | ⌘1, ⌘2, ⌘3 |",
                     "|---|---|---|---|---|---|---|---|---|"]
        for place in Place.allCases {
            let cells = [into(place, keys: false), into(place, keys: true), out(of: place, keys: false), out(of: place, keys: true),
                         does(.back, at: place), does(.escape, at: place), does(.delete, at: place), sections(at: place)]
            lines.append("| **\(place.rawValue)**: \(place.summary) | " + cells.joined(separator: " | ") + " |")
        }
        lines += ["", "| From | Input | Outcome |", "|---|---|---|"]
        lines += edges.map { "| \($0.from.rawValue) | \($0.input.rawValue) | \($0.outcome.label(at: $0.from)) |" }
        return lines.joined(separator: "\n") + "\n"
    }
}
