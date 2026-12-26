//
//  Snapshots.swift
//  LightTable
//
//  `LightTable --snapshot <folder> [--snapshot-gallery <Finals folder>]` draws the main states in a window placed off
//  every screen and writes them as PNGs, then quits: a visual check that never activates the app or takes the
//  foreground. The example galleries are generated afresh into a temporary folder
//  (placeholder photos only, never the copies in Application Support), and personas live in a temporary registry
//  with keys in memory, so nothing of the user's is read or changed and no Keychain is touched. `--snapshot-gallery`
//  adds pages for one test folder (it gets a gallery.json like any opened folder, so point it only at a throwaway
//  copy, and write those pages to docs/screenshots/local, which is not committed).
//

#if DEBUG
import SwiftUI

@MainActor
enum Snapshots {
    static var isRunning = false

    static func run(into folder: URL, gallery extra: URL?) async -> Int32 {
        isRunning = true
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let scratch = FileManager.default.temporaryDirectory.appending(path: "LightTableSnapshots-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: scratch) }
        Demo.folder = scratch.appending(path: "Examples")
        PreviewCache.root = scratch.appending(path: "Previews", directoryHint: .isDirectory)

        let empty = Library(persist: false, showDemo: false)
        let library = Library(persist: false, showDemo: true)
        await library.loadDemos()
        guard library.demos.count >= 3 else { return 1 }
        let wedding = library.demos[0], press = library.demos[1]
        for photo in library.demos.flatMap(\.photos) { _ = await Thumbnails.image(for: photo.url) }

        // A persona of the user's own beside the two examples, with a server set up.
        var own = library.personas.add(name: "Northlight")
        own.businessName = "Northlight Photography"
        own.tagline = "Portraits and weddings, Lisbon"
        own.accentHex = "#C2703D"
        own.server = WebServer(host: "gallery.example.com", user: "photos", port: 22, keyPath: "~/.ssh/id_ed25519",
                               siteAddress: "gallery.example.com")
        own.server.devPath = "public_html/dev/proofs"
        own.server.devAddress = "dev.gallery.example.com"
        own.server.livePath = "public_html/proofs"
        library.personas.update(own)
        // A real publish of the example wedding to a folder in the scratch area, with PINs in memory, for the sheet's
        // finished state. Nothing goes near a server or the Keychain.
        let published = PublishJob(environment: .dev)
        let memory = CredentialStore(keys: KeyStore.memory().store, legacyFile: nil)
        memory.store(wedding)
        await published.run(gallery: wedding, target: LocalFolderTarget(root: scratch.appending(path: "server")),
                            staging: scratch.appending(path: "staging"), credentials: memory)
        let studio = library.scope(of: wedding)
        // A client only named in a gallery, from before client folders, under a persona with no Clients folder.
        let coastal = library.demos[2]
        coastal.client = Client(name: "Harbour Café", email: "hello@example.net")
        let portfolio = library.scope(of: coastal)
        let anna = wedding.client?.id ?? ""
        let annaRecord = library.client(anna, in: studio)
        let consentDoc = library.documents(for: annaRecord).first { $0.type == .consent }

        let ceremony = wedding.sets.first { $0.key == "Ceremony" }
        let ceremonyPhotos = wedding.photos.filter { $0.set == "Ceremony" }
        let picked = Set(ceremonyPhotos.dropFirst(1).prefix(2).map(\.id))
        let loupePhoto = wedding.photos.first { wedding.mark($0.id).flag == .pick } ?? wedding.photos[0]
        let pressLoupe = press.photos[min(3, press.photos.count - 1)]
        _ = await Thumbnails.large(for: loupePhoto.url)
        _ = await Thumbnails.large(for: pressLoupe.url)

        /// A navigator that has come from the picker into a persona, so Back shows as available.
        func nav(_ screen: Screen, _ scope: PersonaScope = studio) -> Navigator {
            let navigator = Navigator(start: .personas)
            navigator.choose(scope)
            navigator.go(screen)
            return navigator
        }

        typealias Page = (String, NSAppearance.Name, AnyView, NSSize)
        let size = NSSize(width: 1280, height: 820)
        func content(_ screen: Screen, _ preset: GalleryDetail.Preset = .init(), library: Library = library, scope: PersonaScope = studio,
                     filter: HomeFilter = .init(), size: NSSize = size) -> (AnyView, NSSize) {
            let navigator = screen == .personas ? Navigator(start: .personas) : nav(screen, scope)
            return (AnyView(ContentView(library: library, navigator: navigator, preset: preset, homeFilter: filter)), size)
        }
        func page(_ name: String, _ appearance: NSAppearance.Name, _ view: (AnyView, NSSize)) -> Page { (name, appearance, view.0, view.1) }

        let context = PersonaContext(library: library, navigator: nav(.home, .persona(own.id)))
        let failure = ConnectionTest.Outcome.failure("ssh exited with status 255:\nphotos@gallery.example.com: Permission denied (publickey).")
        let settingsSize = NSSize(width: 580, height: 640)
        func sheet(_ view: some View) -> AnyView { AnyView(view.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).background(.background)) }

        let pages: [Page] = [
            page("01-empty", .aqua, content(.home, library: empty, scope: .unassigned)),
            page("02-demo-grid", .aqua, content(.gallery(wedding.id, .photos))),
            page("03-grid-selection", .aqua, content(.gallery(wedding.id, .photos), .init(photos: .init(set: ceremony, selection: picked)))),
            page("04-profiles", .aqua, content(.gallery(wedding.id, .profiles))),
            page("05-settings", .aqua, content(.gallery(wedding.id, .settings))),
            page("07-dark-grid", .darkAqua, content(.gallery(press.id, .photos))),
            page("08-dark-profiles", .darkAqua, content(.gallery(wedding.id, .profiles))),
            page("09-dark-settings", .darkAqua, content(.gallery(press.id, .settings))),
            page("10-dark-empty", .darkAqua, content(.home, library: empty, scope: .unassigned)),
            page("11-home", .aqua, content(.home)),
            page("12-dark-home", .darkAqua, content(.home)),
            page("13-loupe", .aqua, content(.gallery(wedding.id, .photos), .init(loupe: loupePhoto.id))),
            page("14-dark-loupe", .darkAqua, content(.gallery(press.id, .photos), .init(loupe: pressLoupe.id))),
            page("15-filtered", .aqua, content(.gallery(wedding.id, .photos), .init(photos: .init(minRating: 3, flag: .picked)))),
            page("16-dark-filtered", .darkAqua, content(.gallery(press.id, .photos), .init(photos: .init(minRating: 2)))),
            page("17-clients", .aqua, content(.clients)),
            page("18-dark-clients", .darkAqua, content(.clients)),
            page("19-home-client-filter", .aqua, content(.home, filter: HomeFilter(client: .client(wedding.client?.id ?? "")))),
            page("20-narrow-sets", .aqua, content(.gallery(wedding.id, .photos), size: NSSize(width: 960, height: 620))),
            page("21-clients-empty", .aqua, content(.clients, library: empty, scope: .unassigned)),
            // Alpha 35: Galleries, every persona's with each card naming its persona, and a photoshoot's own screen.
            page("22-galleries", .aqua, content(.galleries)),
            page("23-galleries-all-personas", .aqua, content(.galleries, filter: HomeFilter(persona: .all))),
            page("24-photoshoot", .aqua, content(library.allPhotoshoots.first.map { .photoshoot($0.id) } ?? .home)),
            page("25-dark-photoshoot", .darkAqua, content(library.allPhotoshoots.first.map { .photoshoot($0.id) } ?? .home)),
            // Alpha 48: the photoshoot's Settings tab (drawn without the window's bars), and New Photoshoot both ways.
            ("26-photoshoot-settings", .aqua, AnyView(library.allPhotoshoots.first.map {
                PhotoshootView(library: library, navigator: nav(.photoshoot($0.id)), shoot: $0, tab: .settings)
            }), NSSize(width: 1083, height: 820)),
            ("27-new-photoshoot", .aqua, sheet(NewPhotoshootSheet(library: library, persona: own.id) { _, _ in }), NSSize(width: 600, height: 900)),
            ("28-new-photoshoot-existing", .aqua, sheet(NewPhotoshootSheet(library: library, persona: own.id, mode: .existingFolder) { _, _ in }),
             NSSize(width: 600, height: 900)),
            page("29-galleries-narrow", .aqua, content(.galleries, size: NSSize(width: 960, height: 620))),
            page("50-client-page", .aqua, content(.client(anna))),
            page("51-dark-client-page", .darkAqua, content(.client(anna))),
            page("52-client-no-folder", .aqua, content(.client("harbour-cafe"), scope: portfolio)),
            page("53-dark-client-press", .darkAqua, content(.client("the-example-post"))),
            page("54-narrow-client-page", .aqua, content(.client(anna), size: NSSize(width: 960, height: 620))),
            page("55-settings-documents", .aqua, content(.gallery(wedding.id, .settings), size: NSSize(width: 1280, height: 1900))),
            page("56-dark-settings-documents", .darkAqua, content(.gallery(wedding.id, .settings), size: NSSize(width: 1280, height: 1900))),
            page("57-clients-empty-persona", .aqua, content(.clients, scope: .persona(own.id))),
            page("40-personas", .aqua, content(.personas)),
            page("41-dark-personas", .darkAqua, content(.personas)),
            page("42-home-tag-filter", .aqua, content(.home, filter: HomeFilter(tags: [Tags.key("Wedding")]))),
            page("43-dark-home-search", .darkAqua, content(.home, filter: HomeFilter(search: "street"))),
            page("44-home-no-match", .aqua, content(.home, filter: HomeFilter(search: "boudoir"))),
            page("45-home-empty-persona", .aqua, content(.home, scope: .persona(own.id))),
            page("46-narrow-home", .aqua, content(.home, filter: HomeFilter(tags: [Tags.key("Portrait"), Tags.key("Wedding")]),
                                                  size: NSSize(width: 960, height: 620))),
            page("47-narrow-personas", .darkAqua, content(.personas, size: NSSize(width: 960, height: 620))),
            ("30-app-settings", .aqua, sheet(AppSettingsView(context: context, persona: own.id)), settingsSize),
            ("31-app-settings-server", .aqua, sheet(AppSettingsView(context: context, persona: own.id, pane: .server, outcome: failure)), settingsSize),
            ("32-dark-app-settings-server", .darkAqua, sheet(AppSettingsView(context: context, persona: own.id, pane: .server)), settingsSize),
            ("33-dark-app-settings", .darkAqua, sheet(AppSettingsView(context: context, persona: own.id)), settingsSize),
            ("06-publish", .aqua, sheet(PublishSheet(gallery: wedding, requirements: library.requirements(for: wedding), server: own.server, library: library)), NSSize(width: 560, height: 780)),
            ("61-publish-done", .aqua, sheet(PublishSheet(gallery: wedding, requirements: library.requirements(for: wedding),
                                                          server: own.server, library: library, job: published)), NSSize(width: 560, height: 700)),
            ("22-client-editor", .aqua, sheet(ClientEditor(client: wedding.client ?? Client(name: "Anna"), isNew: false) { _ in }), NSSize(width: 460, height: 380)),
            ("48-new-persona", .aqua, sheet(NewPersonaSheet(registry: library.personas) { _ in }), NSSize(width: 460, height: 290)),
            ("49-cover-picker", .aqua, sheet(CoverPicker(gallery: wedding)), NSSize(width: 600, height: 548)),
            ("58-document-editor", .aqua, sheet(DocumentEditor(document: consentDoc ?? ClientDocument(type: .consent, title: "Image consent"),
                                                                 isNew: false, galleries: [wedding]) { _ in }), NSSize(width: 480, height: 470)),
            ("59-new-client", .aqua, sheet(ClientEditor(client: Client(name: ""), isNew: true, hasFolder: true) { _ in }), NSSize(width: 460, height: 470)),
            ("60-dark-app-settings-studio", .darkAqua, sheet(AppSettingsView(context: context, persona: PersonaRegistry.exampleStudio)), settingsSize),
        ]
        var all = pages
        // macOS 26 glass: the originals loupe over a generated bright and a generated dark picture (never a real photo).
        for (name, white) in [("bright", CGFloat(0.95)), ("dark", CGFloat(0.04))] {
            let photo = scratch.appending(path: "Loupe/\(name).png")
            try? FileManager.default.createDirectory(at: photo.deletingLastPathComponent(), withIntermediateDirectories: true)
            let flat = NSImage(size: NSSize(width: 1200, height: 800), flipped: false) { rect in NSColor(white: white, alpha: 1).setFill(); rect.fill(); return true }
            if let tiff = flat.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) { try? rep.representation(using: .png, properties: [:])?.write(to: photo) }
            guard let model = OriginalLoupeModel.open(shown: [photo], pointer: photo, inspected: nil, folder: photo.deletingLastPathComponent()) else { continue }
            let view = OriginalLoupe(model: model, stage: .editing, source: { _ in .original }, preview: { _, _ in nil },
                                     marks: { _ in OriginalLoupeModel.Marks(picked: true, flagged: false, quality: 3, content: [], edited: nil) },
                                     command: { _, _ in }, render: { _, _, _ in }, fullSize: { _, _ in nil }, close: {},
                                     photoshootName: "Example photoshoot")
            all.append(("70-originals-loupe-\(name)", .darkAqua, AnyView(view), size))
        }
        // LIGHTTABLE_SNAPSHOT_ONLY=<prefix> draws only the pages whose name starts with it.
        if let only = ProcessInfo.processInfo.environment["LIGHTTABLE_SNAPSHOT_ONLY"] { all = all.filter { $0.0.hasPrefix(only) } }
        if let extra {
            let gallery = Gallery(folder: extra)
            for photo in gallery.photos { _ = await Thumbnails.image(for: photo.url) }
            let page = { (preset: GalleryDetail.Preset) in
                AnyView(GalleryDetail(gallery: gallery, library: empty, navigator: nav(.gallery(gallery.id, .photos), .unassigned), preset: preset))
            }
            all.append(("90-test-folder", .aqua, page(.init()), size))
            all.append(("91-test-folder-dark", .darkAqua, page(.init()), size))
            for (index, set) in gallery.sets.enumerated() where set.key != nil {
                all.append((String(format: "%02d-test-folder-set", 92 + index), .aqua, page(.init(photos: .init(set: set))), size))
            }
        }
        for (name, appearance, view, size) in all {
            guard await write(view, appearance: appearance, size: size, to: folder.appending(path: name + ".png")) else { return 1 }
        }
        try? FileManager.default.removeItem(at: library.personas.folder)
        try? FileManager.default.removeItem(at: empty.personas.folder)
        return 0
    }

    /// Draws `page` in a borderless window placed off every screen and writes it as a PNG.
    static func write(_ page: AnyView, appearance: NSAppearance.Name, size: NSSize, to url: URL) async -> Bool {
        let host = NSHostingView(rootView: page.frame(width: size.width, height: size.height).tint(Color("AccentColor")))
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -30000, y: -30000), size: size),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
        window.contentView = host
        // Alpha 36: transparent, blind to the mouse and below the desktop before it is ordered in, as the navigation
        // check's window is; without it the guard stopped every snapshot run since alpha 31.
        HarnessWindows.hide(window)
        window.orderFrontRegardless()
        HarnessWindows.startWatching("after ordering a snapshot window in")
        try? await Task.sleep(for: .seconds(1.5))
        host.layoutSubtreeIfNeeded()
        guard let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return false }
        host.cacheDisplay(in: host.bounds, to: image)
        try? image.representation(using: .png, properties: [:])?.write(to: url)
        window.orderOut(nil)
        return true
    }
}
#endif
