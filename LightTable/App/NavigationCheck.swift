//
//  NavigationCheck.swift
//  LightTable
//
//  `LightTable --check-navigation` (Debug; `--check-top-bar` is the same check) runs the app's own window with the
//  example galleries in a temporary folder and a throwaway persona registry, off every screen, and walks every edge
//  of NavigationMap: it gets the window to the edge's place, clicks the control or presses the key with real events,
//  and checks the window lands where the table says. At every step it also checks the top bar and the sidebar (alpha
//  27): clicks along the bar reach it and not a scroll view stretched under the title bar (alpha 5's dead bar), the
//  bar is drawn as itself and not under the title bar's backdrop (alpha 6's dimmed bar), every navigation control is
//  shown once and sits exactly where it sat at the first step (alpha 6's moving icons), nothing (a sheet, the
//  selection's Send to PhotoBomb row) covers Home, Back, Forward or Settings, and the window has no toolbar and no
//  control in its title bar. It walks the table at full and narrowest width, light and dark, then once more in the
//  full-screen layout (see `enterFullScreenLayout`: not real full screen), then checks scrolled screens. Prints each
//  failure and exits 1, else 0.
//
//  The window is ordered in at -30000, -30000 and never activated; the app cannot take the foreground (its activation
//  policy is prohibited). HarnessWindows keeps AppKit from pulling it back onto a screen (it did, before 2026-11-15),
//  makes it and every sheet and popover transparent, below the desktop and blind to the mouse, and stops the run if
//  any window shows; `LIGHTTABLE_CHECK_WINDOW_ONLY=1` only opens the window and a sheet, checks, and quits. Because it can never be the key window, the check makes AppKit treat it (or the sheet over
//  it) as key, inside this process only, so keys reach it as they would. It never reads the user's galleries,
//  personas or Keychain, never opens the Settings window (the Settings button counts a request instead), and never
//  presses a button that publishes.
//
//  `LIGHTTABLE_REGRESSION=dead-bar,dimmed-bar,moving-icons,delete-loupe,delete-text` (Debug) puts back bugs, so
//  the check can be shown to catch each one.
//

import SwiftUI

/// Debug switches that put back one known navigation bug each, so `--check-navigation` can be shown to fail on it.
/// Release builds never read them.
enum Regression: String, CaseIterable {
    /// Alpha 5: a unified (66 point) title bar, under which each screen's scroll view took every click on the top bar.
    case deadBar = "dead-bar"
    /// Alpha 6: the title bar's own background (macOS 26's scroll-edge backdrop) drawn over the top bar.
    case dimmedBar = "dimmed-bar"
    /// Alpha 6: Home and Settings placed after each screen's own buttons, so they moved from screen to screen. Since
    /// alpha 27: the persona switcher sized to the persona's name instead of its fixed width.
    case movingIcons = "moving-icons"
    /// Delete acting from the loupe: going Back from under it.
    case deleteInLoupe = "delete-loupe"
    /// Delete going Back while a field is being typed in.
    case deleteWhileTyping = "delete-text"

    static func on(_ bug: Regression) -> Bool {
        #if DEBUG
        return active.contains(bug)
        #else
        return false
        #endif
    }

    #if DEBUG
    private static let active: Set<Regression> = Set((ProcessInfo.processInfo.environment["LIGHTTABLE_REGRESSION"] ?? "")
        .split(separator: ",").compactMap { Regression(rawValue: $0.trimmingCharacters(in: .whitespaces)) })
    #endif
}

#if DEBUG
@MainActor
enum NavigationCheck {
    typealias Place = NavigationMap.Place
    typealias Input = NavigationMap.Input

    nonisolated static let isRunning = CommandLine.arguments.contains { $0 == "--check-navigation" || $0 == "--check-top-bar" }
    private static let scratch = FileManager.default.temporaryDirectory.appending(path: "LightTableNavigationCheck-\(UUID().uuidString)")
    static let library: Library = {
        Demo.folder = scratch.appending(path: "Examples")
        return Library(persist: false, showDemo: true)
    }()
    static let navigator = Navigator(start: .personas)
    /// Frames of the tagged controls on screen now (navigationTag), by name, one entry per view showing it, in the
    /// window's content with the origin at its top left.
    static var tagged: [String: [UUID: CGRect]] = [:]
    /// Presses of the Settings button, which in the check opens no window.
    static var settingsRequests = 0
    /// Alpha 41: how many files the photoshoot's screen has checked, as it last reported.
    static var checkedCount = 0
    /// S3 click model: the highlighted file's path and whether Select Photos is on, as the photoshoot's screen last reported.
    static var highlighted: String?
    static var selecting = false
    /// The window keys go to: the main window, or the sheet over it.
    // Weak: releasing a closed sheet inside the assignment asks isKeyWindow, which reads this (an exclusivity crash).
    nonisolated(unsafe) static weak var keyTarget: NSWindow?

    private static var window: NSWindow!
    /// Alpha 40: the fake folder Add an existing photoshoot is given; nothing may ever be written in it.
    private static var fakeExisting: URL?
    private static var scope: PersonaScope = .unassigned
    private static var galleries: [Gallery] = []
    private static var failures: [String] = []
    private static var steps = 0
    /// What the check is doing now, for the NSBeep report.
    nonisolated(unsafe) private(set) static var doing = "starting"
    private static var failedSteps: Set<Int> = []
    /// Alpha 42: what would have been run for LightCraft (nothing is); the example photoshoot's Edit in… is disabled.
    private static var lightCraftCommands: [[String]] = []
    /// Home's and Settings' frames at the first step of this width, as distances from the window's right edge.
    private static var pinned: [String: CGRect] = [:]

    static func run() async -> Int32 {
        // Line by line, so a redirected run shows how far it got.
        setvbuf(stdout, nil, _IOLBF, 0)
        // Alpha 65: the scratch folder is left in $TMPDIR for the OS to clear; no check deletes anything.
        // The check never moves a file to the Trash, even if a Batch delete run were started in it.
        BatchDelete.trash = { url in throw BatchDelete.Refused(errorDescription: "the navigation check moves nothing (\(url.lastPathComponent))") }
        // Alpha 49: any preview the check makes goes to its own scratch folder, never the real cache.
        PreviewCache.root = scratch.appending(path: "Previews", directoryHint: .isDirectory)
        // Alpha 42: LightCraft is never started, asked or rendered with: every command is recorded and none is run, and
        // LightCraft always reads as closed, whatever is running on this Mac.
        LightCraft.runner = { executable, arguments in
            await MainActor.run { lightCraftCommands.append([executable] + arguments) }
            return ConnectionTest.Output(status: 1, stderr: "the navigation check runs nothing")
        }
        LightCraft.isRunning = { _ in false }
        // Alpha 43: Edit in Lightroom Classic goes through the same recorder (so Lightroom is never started), and its
        // hand-off would be written in the scratch folder, never in the real Application Support folder.
        Lightroom.pointer = scratch.appending(path: "Application Support/LightTable/\(Lightroom.fileName)")
        // Keys the check sends that nothing handles are swallowed and counted, never beeped.
        BeepGuard.install()
        BeepGuard.swallowing = true
        // Where each NSBeep happened, with the frames that called it, so its cause can be found.
        BeepGuard.onBeep = {
            let frames = Thread.callStackSymbols.dropFirst(2).prefix(18).map { "    " + $0 }
            print("NSBeep during \(NavigationCheck.doing):\n" + frames.joined(separator: "\n"))
        }
        var found: NSWindow?
        for _ in 0..<1000 where found == nil {
            found = NSApp.windows.first { $0.contentView != nil && $0.styleMask.contains(.titled) }
            if found == nil { try? await Task.sleep(for: .milliseconds(5)) }
        }
        guard let found else { print("Navigation check: the app's window never opened"); return 1 }
        window = found
        // Refused before anything is shown if the window would be on a screen, then watched to the end.
        HarnessWindows.hide(window)
        window.setFrame(NSRect(x: -30000, y: -30000, width: 1280, height: 852), display: false)
        HarnessWindows.stopIfShown("before the run")
        if ProcessInfo.processInfo.environment["LIGHTTABLE_CHECK_WINDOW_ONLY"] != nil { return await windowOnly() }
        await library.loadDemos()
        // Alpha 36: the folder picker is never opened; Choose Card or Folder gets a fake card in the scratch folder.
        let card = scratch.appending(path: "Fake Card/DCIM/100TEST", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: card, withIntermediateDirectories: true)
        for name in ["IMG_0001.JPG", "IMG_0002.CR3"] { try? Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: card.appending(path: name)) }
        AddOriginalsSheet.choose = { scratch.appending(path: "Fake Card", directoryHint: .isDirectory) }
        // Alpha 40: Add an existing photoshoot's folder picker gets a fake photoshoot folder; Add is never pressed.
        let existing = scratch.appending(path: "Fake Photoshoot", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: existing.appending(path: "Finals"), withIntermediateDirectories: true)
        try? Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: existing.appending(path: "Finals/Final-01.jpg"))
        fakeExisting = existing
        AddExistingPhotoshootSheet.choose = { _ in existing }
        guard let first = library.demos.first else { print("Navigation check: no example galleries"); return 1 }
        scope = library.scope(of: first)
        galleries = library.galleries(in: scope)
        guard galleries.count >= 2, galleries.contains(where: { $0.client != nil }) else {
            print("Navigation check: the examples need two galleries in one persona, one with a client"); return 1
        }
        pretendKey()
        window.setFrame(NSRect(x: -30000, y: -30000, width: 1280, height: 852), display: false)
        window.orderFront(nil)
        HarnessWindows.startWatching("after ordering the window in")
        print("Harness window: \(NSStringFromRect(window.frame)), alpha \(window.alphaValue); window server: "
              + HarnessWindows.measured().joined(separator: "; "))

        let edges = NavigationMap.edges
        let all: [(width: CGFloat, dark: Bool, fullScreen: Bool)] = [(1280, false, false), (1280, true, false), (960, false, false),
                                                                      (960, true, false), (1280, false, true)]
        // LIGHTTABLE_CHECK_QUICK=1 walks the table twice, at full width in light, in a window and in the full-screen
        // layout, while working on the check itself.
        let configurations = ProcessInfo.processInfo.environment["LIGHTTABLE_CHECK_QUICK"] == nil ? all : [all[0], all[4]]
        if ProcessInfo.processInfo.environment["LIGHTTABLE_CHECK_MENUS"] != nil {
            for item in NSApp.mainMenu?.items ?? [] {
                for sub in item.submenu?.items ?? [] where !sub.keyEquivalent.isEmpty {
                    print("menu", item.title, "›", sub.title, sub.keyEquivalent, sub.keyEquivalentModifierMask.rawValue)
                }
            }
        }
        for (index, configuration) in configurations.enumerated() {
            let name = "\(Int(configuration.width)) wide, \(configuration.dark ? "dark" : "light")"
                + (configuration.fullScreen ? ", full-screen layout" : "")
            NSApp.appearance = NSAppearance(named: configuration.dark ? .darkAqua : .aqua)
            window.setFrame(NSRect(x: -30000, y: -30000, width: configuration.width, height: 852), display: true)
            if configuration.fullScreen { enterFullScreenLayout() }
            pinned = [:]
            await settle(0.5)
            // Only a fresh window is on the first picker, so its rows run once, first.
            for edge in edges where (index == 0 || edge.from != .start) && edge.input.isWalked {
                await walk(edge, in: name)
            }
            await scrolled(in: name)
            if configuration.fullScreen { leaveFullScreenLayout() }
        }
        doing = "the assistant question"
        await checkArtemisQuestion()
        if !NSApp.mainMenu!.items[0].submenu!.items.contains(where: { $0.keyEquivalent == "," && $0.keyEquivalentModifierMask == .command }) {
            fail("the app menu has no ⌘, item for Settings")
        }
        print("Beeps: \(BeepGuard.beeps) NSBeep calls (silenced), \(BeepGuard.swallowed) unhandled keys swallowed"
              + (BeepGuard.nsBeepHooked ? "" : "; NSBeep NOT hooked, so its calls were not counted"))
        if !BeepGuard.nsBeepHooked { fail("NSBeep could not be hooked on this macOS, so beeps were not counted") }
        if BeepGuard.beeps > 0 { fail("NSBeep was called \(BeepGuard.beeps) times") }
        // 210-B2: every stage and Finals section of a photoshoot can be reached (programmatic, replaces 208-D3's fixed-slot clicks).
        let unreachable = NavigationMap.unreachablePhotoshootViews()
        print("Photoshoot views: \(unreachable.isEmpty ? "every stage and Finals section is reachable" : "unreachable: \(unreachable.joined(separator: ", "))")")
        for view in unreachable { fail("a photoshoot view cannot be reached: \(view)") }
        print("LightCraft and Lightroom Classic: \(lightCraftCommands.count) commands recorded, none run")
        if !lightCraftCommands.isEmpty { fail("the check reached LightCraft or Lightroom Classic: \(lightCraftCommands)") }
        if FileManager.default.fileExists(atPath: Lightroom.pointer.path) { fail("the check wrote a hand-off for Lightroom Classic") }
        print(failures.isEmpty ? "Navigation check passed at \(steps) steps (\(edges.count) edges, \(configurations.count) window states)"
                               : "Navigation check failed at \(failedSteps.count) of \(steps) steps")
        return failures.isEmpty ? 0 : 1
    }

    /// Artemis's Send to PhotoBomb question, as the real window shows it: Return must be Don't Send, never Send. Only
    /// the buttons' keys are read and nothing is pressed, so nothing could be sent.
    private static func checkArtemisQuestion() async {
        await closeSheets()
        guard let gallery = galleries.first, let photo = gallery.photos.first else { return fail("Assistant question: no example photo") }
        navigator.go(.home, scope: scope)
        navigator.go(.gallery(gallery.id, .photos))
        await settle(0.5)
        gallery.photoBombRequest = PhotoBombRequest(id: "check", photos: [photo.id], summary: "The assistant asks to send 1 photo.")
        await settle(1)
        var buttons: [NSButton] = []
        func collect(_ view: NSView) {
            if let button = view as? NSButton { buttons.append(button) }
            view.subviews.forEach(collect)
        }
        let shown = window.attachedSheet ?? NSApp.windows.first { $0 !== window && $0.isVisible && $0 is NSPanel }
        if let content = shown?.contentView { collect(content) }
        let onReturn = buttons.filter { $0.keyEquivalent == "\r" }.map(\.title)
        if onReturn != ["Don't Send"] {
            fail("Assistant question: Return is \(onReturn), not Don't Send (buttons: \(buttons.map { "\($0.title) \($0.keyEquivalent.debugDescription)" }))")
        }
        gallery.photoBombRequest = nil
        await settle(0.5)
        await closeSheets()
    }

    /// `LIGHTTABLE_CHECK_WINDOW_ONLY=1`: orders the window in, begins a plain sheet and an alert sheet over it, checks
    /// that none of them shows at each stage, prints the measured frames, and quits without walking anything.
    private static func windowOnly() async -> Int32 {
        func report(_ stage: String) {
            HarnessWindows.stopIfShown(stage)
            print("\(stage): window \(NSStringFromRect(window.frame)) alpha \(window.alphaValue) level \(window.level.rawValue); "
                  + "window server: " + HarnessWindows.measured().joined(separator: "; "))
        }
        window.orderFront(nil)
        HarnessWindows.startWatching("after ordering the window in")
        await settle(0.5)
        report("window ordered in")
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.beginSheet(sheet) { _ in }
        await settle(0.8)
        report("plain sheet")
        window.endSheet(sheet)
        await settle(0.5)
        let alert = NSAlert()
        alert.messageText = "Harness window check"
        alert.beginSheetModal(for: window) { _ in }
        await settle(0.8)
        report("alert sheet")
        if let shown = window.attachedSheet { window.endSheet(shown) }
        await settle(0.5)
        report("sheets closed")
        print("Harness window check passed")
        return 0
    }

    // MARK: Walking an edge

    private static func walk(_ edge: NavigationMap.Edge, in configuration: String) async {
        steps += 1
        HarnessWindows.stopIfShown("at step \(steps)")
        let label = "[\(configuration)] \(edge.from.rawValue) · \(edge.input.rawValue)"
        doing = "step \(steps) \(label), getting there"
        defer { doing = "after step \(steps)" }
        guard await prepare(edge.from, input: edge.input, forward: edge.outcome == .forward) else {
            fail("\(label): could not get to \(edge.from.rawValue) (got \(name(place())))"); return
        }
        let before = (place: place(), position: navigator.position, previous: navigator.previous?.screen,
                      gallery: navigator.current.galleryID, settings: settingsRequests)
        doing = "step \(steps) \(label), pressing it"
        guard await perform(edge.input) else { fail("\(label): no control for it on screen"); return }
        await settle(0.2)
        doing = "step \(steps) \(label), checking where it went"
        let after = place()
        let moved: String? = switch edge.outcome {
        case let .to(expected):
            after == expected ? nil : "went to \(name(after)), not \(expected.rawValue)"
        case let .otherGallery(expected):
            after == expected && navigator.current.galleryID != before.gallery ? nil
                : "went to \(name(after)) of \(navigator.current.galleryID == before.gallery ? "the same" : "another") gallery"
        case .back:
            navigator.position == before.position - 1 && navigator.current == before.previous && !(after?.isSheet ?? true) ? nil
                : "Back went to \(name(after)), not one step back"
        case .forward:
            navigator.position == before.position + 1 && !(after?.isSheet ?? true) ? nil : "Forward went to \(name(after)), not one step on"
        case .stays:
            after != nil && after == before.place && navigator.position == before.position ? nil : "moved to \(name(after))"
        case .settingsWindow:
            settingsRequests == before.settings + 1 && after == before.place ? nil : "the Settings window was not asked for"
        }
        let problems = (moved.map { [$0] } ?? []) + barProblems(width: window.frame.width)
        if !problems.isEmpty { fail("\(label): " + problems.joined(separator: "; ")) }
    }

    /// Gets the window to `place`: from Home, by the navigator for screens, then by real keys and clicks for what is
    /// opened over or in a screen. With `forward`, leaves a step ahead in the history to go Forward to.
    private static func prepare(_ place: Place, input: Input, forward: Bool) async -> Bool {
        if place == .start { return self.place() == .start }
        await closeSheets()
        // Out of any text field, back to SwiftUI's own view, which then gives focus to what asks for it.
        if window.firstResponder is NSText { window.makeFirstResponder(window.contentView) }
        if self.place() != .home || navigator.current != .home || navigator.scope != scope {
            navigator.go(.home, scope: scope)
            await settle(0.05)
        }
        let gallery = galleries.first { gallery in
            switch input {
            case .previousGallery, .previousGalleryButton: library.neighbour(of: gallery.id, by: -1) != nil
            case .nextGallery, .nextGalleryButton: library.neighbour(of: gallery.id, by: 1) != nil
            default: gallery.client != nil
            }
        }!
        // Alpha 35: a photoshoot of this persona with a gallery, for its card and its screen (the example wedding).
        let shoot = library.allPhotoshoots.first { library.scope(of: $0) == scope && !library.galleries(of: $0).isEmpty }
        let screen: Screen = switch place {
        case .start, .personas, .newPersona: .personas
        case .home, .search, .newPhotoshoot, .batchDelete: .home
        case .galleries, .gallerySearch: .galleries
        case .photoshoot, .photoshootSettings, .addOriginals: shoot.map { .photoshoot($0.id) } ?? .home
        case .clients: .clients
        case .collages: .collages
        case .vault: .vault
        case .client, .clientPublish: .client(galleries.first { $0.client != nil }!.client!.id)
        case .photos, .selection, .loupe, .publish: .gallery(gallery.id, .photos)
        case .profiles: .gallery(gallery.id, .profiles)
        case .gallerySettings: .gallery(gallery.id, .settings)
        }
        navigator.go(screen)
        if place.isGallery || place == .publish || place == .clientPublish { await settle(0.2) }
        if forward {
            navigator.go(screen == .clients ? .home : .clients)
            navigator.back()
        }
        await settle(0.15)
        switch place {
        case .search, .gallerySearch: _ = await perform(.find)
        case .selection: _ = await perform(.selectAll)
        case .loupe: _ = await perform(.space)
        case .publish: _ = await perform(.publishButton)
        case .newPersona: _ = await perform(.newPersonaButton)
        case .newPhotoshoot: _ = await perform(.newPhotoshootButton)
        case .clientPublish: _ = await perform(.publishClientPage)
        case .addOriginals: _ = await perform(.addOriginalsButton)
        case .batchDelete: _ = await perform(.batchDeleteMenuItem)
        case .photoshootSettings:
            // The screen is still listing its originals just after opening, when a click on the tab can be lost
            // (seen before ⌘[, ⇧⌘H and Delete): let it settle first, and click once more if it did not take.
            await settle(0.4)
            _ = await perform(.photoshootSettingsTab)
            await settle(0.4)
            if self.place() != place { _ = await perform(.photoshootSettingsTab) }
        default: break
        }
        if ![.home, .galleries, .personas, .clients, .collages, .vault, .client, .photos, .profiles, .gallerySettings].contains(place) { await settle(0.25) }
        // The photoshoot's originals are listed off the main thread; the grid (and the P key's focus) needs them shown.
        if [.photoshoot, .photoshootSettings].contains(place) { await settle(0.4) }
        // Alpha 41: the action bar acts on the checked files; one is checked first, by a real click on a tile. Since the
        // click model Clear exists only in Select Photos, so the mode is entered first.
        if place == .photoshoot, [.flagButton, .clearSelectionButton].contains(input) {
            if !selecting {
                _ = await perform(.selectPhotosButton)
                await settle(0.3)
                if !selecting { fail("Select Photos did not start Select mode before \(input.rawValue)") }
            }
            // The Flag row's checked tile can still be checked here; a second click would uncheck it.
            if checkedCount != 1 { _ = await perform(.originalTile) }
            await settle(0.3)
            if checkedCount != 1 { fail("a click on an original did not check it before \(input.rawValue)") }
        }
        return self.place() == place
    }

    /// Where the window is now, read from the navigator and what is on screen; nil under a sheet or alert that is none
    /// of the map's three sheets (each named by a tag on its content), so a step that opens the wrong one fails.
    private static func place() -> Place? {
        if window.attachedSheet != nil {
            for (tag, sheet) in sheetTags where shown(tag) { return sheet }
            return nil
        }
        switch navigator.current {
        case .personas: return navigator.canGoHome ? .personas : .start
        case .home: return window.firstResponder is NSText ? .search : .home
        case .galleries: return window.firstResponder is NSText ? .gallerySearch : .galleries
        case .clients: return .clients
        case .collages: return .collages
        case .vault: return .vault
        case .client: return .client
        case .photoshoot: return shown("photoshootSettings.panel") ? .photoshootSettings : .photoshoot
        case let .gallery(_, tab):
            switch tab {
            case .photos:
                if shown("loupe.close") { return .loupe }
                return shown("sendToPhotoBomb") ? .selection : .photos
            case .profiles: return .profiles
            case .settings: return .gallerySettings
            }
        }
    }

    private static let sheetTags: [(tag: String, place: Place)] = [
        ("sheet.newPersona", .newPersona), ("sheet.publish", .publish), ("sheet.clientPublish", .clientPublish),
        ("sheet.newPhotoshoot", .newPhotoshoot), ("sheet.addOriginals", .addOriginals), ("sheet.batchDelete", .batchDelete),
    ]

    /// Alpha 65: a closed sheet's content often never gets onDisappear off screen, so its tag stays registered, and
    /// place() names the first sheet tag shown: the alpha 64 run read the Batch delete sheet as Add from a Card or
    /// Folder (closed the step before), and a run here read it as New Photoshoot. With no sheet attached, no sheet tag
    /// can be on screen, so they are all dropped before the next sheet opens.
    private static func forgetClosedSheets() {
        guard window.attachedSheet == nil else { return }
        for sheet in sheetTags { tagged[sheet.tag] = nil }
    }

    private static func name(_ place: Place?) -> String { place?.rawValue ?? "a sheet or alert that is not in the map" }

    private static func shown(_ tag: String) -> Bool { !(tagged[tag] ?? [:]).isEmpty }

    private static func closeSheets() async {
        for _ in 0..<3 where window.attachedSheet != nil {
            _ = await perform(.escape)
            await settle(0.3)
        }
    }

    // MARK: Real input

    private static let tags: [Input: String] = [
        .homeIcon: "home", .backButton: "back", .forwardButton: "forward", .searchField: "search",
        .personasItem: "sidebar.personas", .photoshootsItem: "sidebar.photoshoots", .galleriesItem: "sidebar.galleries", .clientsItem: "sidebar.clients",
        .collagesItem: "sidebar.collages", .vaultItem: "sidebar.vault",
        .settingsItem: "settings", .breadcrumb: "breadcrumb", .photosTab: "tab.Photos", .profilesTab: "tab.Profiles",
        .settingsTab: "tab.Settings", .previousGalleryButton: "gallery.previous", .nextGalleryButton: "gallery.next",
        .clientName: "gallery.client", .publishButton: "publish", .newPersonaButton: "newPersona", .newPhotoshootButton: "newPhotoshoot",
        .personaCard: "card.persona", .galleryCard: "card.gallery", .photoshootGallery: "card.photoshoot.gallery", .clientRow: "row.client",
        .photoTile: "tile", .loupeButton: "footer.loupe",
        .clientGallery: "row.clientGallery", .closeLoupe: "loupe.close", .cancelButton: "sheet.cancel",
        .publishClientPage: "clientPage.publish", .generatePIN: "clientPage.generatePIN", .setPIN: "clientPage.setPIN",
        .newContractMenu: "menu.newContract",
        .photoshootCard: "card.photoshoot", .photoshootPhotosTab: "photoshoot.tab.Photos", .photoshootSettingsTab: "photoshoot.tab.Settings",
        .photoshootHeaderGallery: "photoshoot.gallery", .originalTile: "original",
        .addOriginalsButton: "photoshoot.add", .chooseSourceButton: "addOriginals.choose",
        .existingFolderChoice: "newPhotoshoot.existing", .chooseExistingFolderButton: "addExisting.choose",
        .originalMenu: "original", .selectPhotosButton: "photoshoot.select", .flagButton: "photoshoot.flag", .clearSelectionButton: "photoshoot.clear", .editInMenu: "photoshoot.editIn",
        .clientOptionsMenu: "menu.clientOptions", .addDocumentMenu: "menu.addDocument", .moreSettings: "settings.more",
    ]

    /// The controls that live in the top bar, the only ones a click may land on there.
    private static let topBarTags: Set<String> = ["home", "back", "forward", "search", "switcher"]

    private static let keys: [Input: (characters: String, code: UInt16, modifiers: NSEvent.ModifierFlags)] = [
        .back: ("[", 33, .command), .forward: ("]", 30, .command),
        .personas: ("p", 35, [.command, .shift]), .home: ("h", 4, [.command, .shift]), .clients: ("k", 40, [.command, .shift]),
        .section1: ("1", 18, .command), .section2: ("2", 19, .command), .section3: ("3", 20, .command),
        .previousGallery: ("[", 33, [.command, .option]), .nextGallery: ("]", 30, [.command, .option]),
        .delete: ("\u{7F}", 51, []), .escape: ("\u{1B}", 53, []), .space: (" ", 49, []),
        .selectAll: ("a", 0, .command), .find: ("f", 3, .command), .pickKey: ("p", 35, []), .flagKey: ("x", 7, []),
    ]

    /// Clicks the control, or presses the key, through NSApp as a person's would arrive. False if the control is not
    /// on screen.
    private static func perform(_ input: Input) async -> Bool {
        let target = window.attachedSheet ?? window!
        if keyTarget !== target {
            keyTarget = target
            NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: target)
        }
        if let key = keys[input] {
            refreshMenus()
            for down in [true, false] {
                let event: NSEvent?
                if key.modifiers.isEmpty {
                    // Addressed to the window, as the window server addresses a plain key to the key window.
                    event = NSEvent.keyEvent(with: down ? .keyDown : .keyUp, location: .zero, modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: target.windowNumber,
                                             context: nil, characters: key.characters, charactersIgnoringModifiers: key.characters,
                                             isARepeat: false, keyCode: key.code)
                } else {
                    // Made from a keyboard event, so its characters come from the keyboard layout exactly as a person's
                    // do: menu shortcuts with Shift do not match a hand-made event.
                    let keyboard = CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: down)
                    keyboard?.flags = CGEventFlags(rawValue: (key.modifiers.contains(.command) ? CGEventFlags.maskCommand.rawValue : 0)
                        | (key.modifiers.contains(.shift) ? CGEventFlags.maskShift.rawValue : 0)
                        | (key.modifiers.contains(.option) ? CGEventFlags.maskAlternate.rawValue : 0))
                    event = keyboard.flatMap(NSEvent.init(cgEvent:))
                }
                guard let event else { return false }
                NSApp.sendEvent(event)
            }
            return true
        }
        if input == .switcherPersona { return await choosePersonaInSwitcher() }
        // Alpha 48: Batch delete opens from the File menu. The check does what the menu item does (it sets the same flag)
        // rather than drive the menu: in the first alpha 48 run, `performActionForItem` in a background app opened the
        // sheet late or not at all, and the harness guard then stopped the run with the window over a display. Alpha
        // 48b: before the tag lookup, as the menu item has no tag (the third alpha 48 run never opened the sheet).
        if input == .batchDeleteMenuItem {
            // Alpha 49: the first run raised the flag while the previous step's sheet (Add from a Card or Folder, New
            // Photoshoot) was still going away, and got that sheet instead; the menu item can't be chosen under a sheet.
            for _ in 0..<20 where window.attachedSheet != nil { await settle(0.1) }
            forgetClosedSheets()
            library.batchDeleteAsked = true
            return true
        }
        // A sheet's own controls are in the sheet's window, everything else in the main window's.
        guard let tag = tags[input] else { return false }
        // Opening a menu would hold the check in the menu's own tracking loop; it is enough that the control is there
        // (scrolled into the form if need be). None of its items moves the window.
        if input.opensMenu {
            if !shown(tag) { scrollAll(); await settle(0.3) }
            // Alpha 42: Edit in… must sit wholly in the window at every width.
            if input == .editInMenu, let menu = tagged[tag]?.values.first, let content = window.contentView,
               !content.bounds.contains(menu) {
                fail("\(input.rawValue) is not wholly in the window: \(menu) in \(content.bounds)")
            }
            return shown(tag)
        }
        // Alpha 34: with photoshoot cards above them, Home's gallery cards can start below the window at 960 wide; a
        // person scrolls to them, so the check does too.
        if [.galleryCard, .photoshootGallery, .photoshootCard, .originalTile].contains(input),
           let frame = (tagged[tag] ?? [:]).values.min(by: { ($0.minY, $0.minX) < ($1.minY, $1.minX) }),
           let content = window.contentView, !content.bounds.contains(CGPoint(x: frame.midX, y: frame.midY)) {
            scrollAll()
            await settle(0.3)
        }
        // Alpha 41, changed by the click model: a click on an original highlights it (in Select Photos it checks or
        // unchecks it), and nothing else; the harness proves it lands.
        if input == .originalTile {
            let before = checkedCount
            guard await click(tag, in: window) else { return false }
            await settle(0.3)
            if selecting {
                if checkedCount == before { fail("a click on an original did not change what is checked (\(before) before and after)") }
            } else if highlighted == nil {
                fail("a click on an original did not highlight it")
            }
            return true
        }
        // The Select Photos button must flip Select mode, and leaving it unchecks everything.
        if input == .selectPhotosButton {
            let before = selecting
            guard await click(tag, in: window) else { return false }
            await settle(0.3)
            if selecting == before { fail("Select Photos did not change Select mode") }
            return true
        }
        // More settings sits at the foot of the Settings tab, below the window at its smaller sizes. A click on it must
        // open or close it, and nothing else.
        if input == .moreSettings {
            if let frame = tagged[tag]?.values.first, let content = window.contentView, !content.bounds.contains(CGPoint(x: frame.midX, y: frame.midY)) {
                scrollAll()
                await settle(0.3)
            }
            let before = SettingsLayout.moreOpen
            guard await click(tag, in: window) else { return false }
            await settle(0.3)
            if SettingsLayout.moreOpen == before { fail("More settings did not open or close when clicked") }
            return true
        }
        // Alpha 48: the photoshoot's tabs: switching between Photos and Settings must not move the tabs or the header's
        // buttons, as a gallery's never do.
        if input == .photoshootPhotosTab || input == .photoshootSettingsTab {
            let fixed = ["photoshoot.tab.Photos", "photoshoot.tab.Settings", "photoshoot.add", "photoshoot.finder"]
            let before = fixed.map { tagged[$0]?.values.first }
            guard await click(tag, in: window) else { return false }
            await settle(0.4)
            let after = fixed.map { tagged[$0]?.values.first }
            for (name, (old, new)) in zip(fixed, zip(before, after)) {
                guard let old, let new else { fail("\(name) is not on the photoshoot's screen"); continue }
                // Within half a point, as the pinned bar's controls are held.
                if abs(old.minX - new.minX) >= 0.5 || abs(old.minY - new.minY) >= 0.5 || abs(old.width - new.width) >= 0.5 || abs(old.height - new.height) >= 0.5 {
                    fail("\(name) moved from \(describe(old)) to \(describe(new)) when \(input.rawValue) was clicked")
                }
            }
            return true
        }
        // Alpha 40, inside New Photoshoot since alpha 48: choosing the folder fills the sheet in and writes nothing;
        // only Add (never pressed here) writes. "Use an existing folder" is chosen first, as a person would.
        if input == .chooseExistingFolderButton {
            if !shown(tag) {
                guard await click("newPhotoshoot.existing", in: target) else { return false }
                await settle(0.3)
            }
            guard await click(tag, in: target) else { return false }
            await settle(0.3)
            if let fakeExisting, FileManager.default.fileExists(atPath: fakeExisting.appending(path: PhotoshootRecord.fileName).path) {
                fail("choosing a folder in Add an existing photoshoot wrote photoshoot.json")
            }
            if !shown("addExisting.writes") { fail("Add an existing photoshoot did not show what it would write") }
            return true
        }
        return await click(tag, in: [.cancelButton, .chooseSourceButton, .existingFolderChoice].contains(input) ? target : window)
    }

    /// The persona switcher is a popover: a click on the switcher, then on the first persona in it. A dimmed switcher
    /// (the first picker) opens nothing, and nothing is chosen.
    private static func choosePersonaInSwitcher() async -> Bool {
        guard await click("switcher", in: window) else { return false }
        await settle(0.4)
        guard let popover = NSApp.windows.first(where: { $0 !== window && $0.isVisible && String(describing: type(of: $0)).contains("Popover") }) else {
            return true
        }
        keyTarget = popover
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: popover)
        let chose = await click("switcher.persona", in: popover)
        await settle(0.3)
        keyTarget = window
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        if popover.isVisible { fail("the persona switcher's list stayed open after a persona was chosen") }
        return chose
    }

    /// A real click, down and up, at the middle of the tagged control in `clicked`.
    private static func click(_ tag: String, in clicked: NSWindow) async -> Bool {
        // Alpha 35: a screen's control scrolled up under the top bar is not on screen; a click there would land on the
        // bar's strip instead. Only a copy below the bar is clicked; with none, the step fails rather than click the bar.
        let underBar = clicked === window && !topBarTags.contains(tag)
        guard let frame = (tagged[tag] ?? [:]).values.filter({ !underBar || $0.midY >= TopBar.height })
                .min(by: { ($0.minY, $0.minX) < ($1.minY, $1.minX) }),
              let content = clicked.contentView else { return false }
        let point = NSPoint(x: frame.midX, y: content.bounds.height - frame.midY)
        let events = [NSEvent.EventType.leftMouseDown, .leftMouseUp].compactMap { type in
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: clicked.windowNumber, context: nil, eventNumber: steps, clickCount: 1,
                               pressure: type == .leftMouseDown ? 1 : 0)
        }
        guard events.count == 2 else { return false }
        // The release waits in the queue, as a person's would: a text field tracks the mouse until it comes, and a
        // release sent only after the press returns would never reach it.
        NSApp.postEvent(events[1], atStart: false)
        NSApp.sendEvent(events[0])
        try? await Task.sleep(for: .milliseconds(30))
        return true
    }

    /// SwiftUI updates the menu bar's items only when it is about to show them, which an app in the background never
    /// does; this is what showing them would do, so a shortcut is on or off as the window's state says.
    private static func refreshMenus() {
        for item in NSApp.mainMenu?.items ?? [] {
            guard let menu = item.submenu else { continue }
            menu.delegate?.menuNeedsUpdate?(menu)
            menu.update()
        }
    }

    /// Makes AppKit, in this process only, treat the check's window (or the sheet over it) as the key and main window,
    /// as it would be for a person using the app. The check's app is never activated, so no window of it can be.
    private static func pretendKey() {
        let key: @convention(block) (NSWindow) -> Bool = { $0 === NavigationCheck.keyTarget }
        let keyWindow: @convention(block) (NSApplication) -> NSWindow? = { _ in NavigationCheck.keyTarget }
        let main: @convention(block) (NSApplication) -> NSWindow? = { _ in NavigationCheck.keyTarget?.sheetParent ?? NavigationCheck.keyTarget }
        keyTarget = window
        replace(NSWindow.self, #selector(getter: NSWindow.isKeyWindow), imp_implementationWithBlock(key))
        replace(NSWindow.self, #selector(getter: NSWindow.isMainWindow), imp_implementationWithBlock(key))
        replace(type(of: NSApp!), #selector(getter: NSApplication.keyWindow), imp_implementationWithBlock(keyWindow))
        replace(type(of: NSApp!), #selector(getter: NSApplication.mainWindow), imp_implementationWithBlock(main))
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        NotificationCenter.default.post(name: NSWindow.didBecomeMainNotification, object: window)
    }

    private static func replace(_ type: AnyClass, _ selector: Selector, _ implementation: IMP) {
        guard let method = class_getInstanceMethod(type, selector) else { return }
        // Added on the class itself first, so a subclass's own override is the one replaced, not its superclass's.
        class_addMethod(type, selector, implementation, method_getTypeEncoding(method))
        if let own = class_getInstanceMethod(type, selector) { method_setImplementation(own, implementation) }
    }

    private static func settle(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }

    private static func fail(_ message: String) {
        failedSteps.insert(steps)
        failures.append(message)
        print(message)
    }

    // MARK: Scrolled screens

    /// Each screen with a scroll view, scrolled to its end: the bar is still the bar, and a click on Home still lands.
    private static func scrolled(in configuration: String) async {
        for place in [Place.home, .galleries, .photoshoot, .photoshootSettings, .clients, .collages, .vault, .client, .photos, .profiles, .gallerySettings, .personas] {
            steps += 1
            doing = "step \(steps) [\(configuration)] \(place.rawValue), scrolled"
            guard await prepare(place, input: .homeIcon, forward: false) else { fail("[\(configuration)] \(place.rawValue), scrolled: could not get there"); continue }
            scrollAll()
            await settle(0.3)
            let problems = barProblems(width: window.frame.width)
            if !problems.isEmpty { fail("[\(configuration)] \(place.rawValue), scrolled: " + problems.joined(separator: "; ")) }
            _ = await perform(.homeIcon)
            await settle(0.3)
            if self.place() != .home { fail("[\(configuration)] \(place.rawValue), scrolled: Home did not take the click") }
        }
    }

    private static func scrollAll() {
        func visit(_ view: NSView) {
            if let scroll = view as? NSScrollView, let document = scroll.documentView, document.frame.height > scroll.contentSize.height {
                let bottom = document.isFlipped ? document.frame.height - scroll.contentSize.height : 0
                scroll.contentView.scroll(to: NSPoint(x: 0, y: bottom))
                scroll.reflectScrolledClipView(scroll.contentView)
            }
            view.subviews.forEach(visit)
        }
        window.contentView.map(visit)
    }

    // MARK: Full screen

    /// Whether the walk is in the full-screen layout now.
    private static var inFullScreenLayout = false
    private static var hiddenTitleBar: NSView?

    /// The nearest the check can get to full screen, and NOT real full screen: AppKit refuses the full-screen style mask
    /// outside its own transition (NSGenericException), and a real transition would take a Space on the user's display.
    /// So the window stays where it is, and the check does what full screen does that matters to the navigation: hides
    /// the title bar (its traffic lights with it) and posts `didEnterFullScreenNotification`, the same notification
    /// the window's chrome (WindowChrome) listens to, so the layout is the one full screen shows. At every step it then
    /// also checks that every navigation control is inside the content view and takes a hit test there.
    private static func enterFullScreenLayout() {
        hiddenTitleBar = window.contentView?.superview?.subviews.first { String(describing: type(of: $0)).contains("Titlebar") }
        hiddenTitleBar?.isHidden = true
        NotificationCenter.default.post(name: NSWindow.didEnterFullScreenNotification, object: window)
        inFullScreenLayout = true
        if hiddenTitleBar == nil { fail("full-screen layout: the window's title bar view was not found to hide") }
    }

    private static func leaveFullScreenLayout() {
        hiddenTitleBar?.isHidden = false
        hiddenTitleBar = nil
        NotificationCenter.default.post(name: NSWindow.didExitFullScreenNotification, object: window)
        inFullScreenLayout = false
    }

    /// Navigation that would vanish in full screen: a toolbar, a title bar accessory, or any control in the title bar
    /// other than the traffic lights. In the full-screen layout, each navigation control's middle must also hit-test
    /// to a view inside the content view.
    private static func chromeProblems() -> [String] {
        var problems: [String] = []
        if let items = window.toolbar?.items { problems.append("the window has a toolbar (\(items.count) items), which full screen hides") }
        if !window.titlebarAccessoryViewControllers.isEmpty { problems.append("the title bar has accessory views") }
        let lights = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap(window.standardWindowButton)
        var strays: [String] = []
        func visit(_ view: NSView) {
            if view === window.contentView { return }
            // The window's own title is a label (hidden here), not a control a person could use.
            let label = (view as? NSTextField).map { !$0.isEditable && !$0.isSelectable } ?? false
            if let control = view as? NSControl, !label, !control.isHiddenOrHasHiddenAncestor, !lights.contains(where: { $0 === control }) {
                strays.append(String(describing: type(of: control)))
            }
            view.subviews.forEach(visit)
        }
        window.contentView?.superview.map(visit)
        if !strays.isEmpty { problems.append("controls outside the content view: \(strays.joined(separator: ", "))") }
        guard inFullScreenLayout, let content = window.contentView, let frame = content.superview else { return problems }
        for name in pinnedNames {
            guard let tag = tagged[name]?.values.first else { continue }
            // In window coordinates, as a click arrives: the content view fills the window from its bottom left.
            let point = NSPoint(x: tag.midX, y: content.bounds.height - tag.midY)
            guard let hit = frame.hitTest(point), hit.isDescendant(of: content) else {
                problems.append("full-screen layout: \(name) does not take a hit inside the content view"); continue
            }
        }
        if let home = tagged["home"]?.values.first, home.minX > TopBar.leadingInset(fullScreen: true) + 8 {
            problems.append("full-screen layout: the top bar still leaves room for traffic lights (Home at x \(Int(home.minX)))")
        }
        return problems
    }

    // MARK: The bar

    private static var barHeight: CGFloat { TopBar.height }
    /// Every navigation control of the top bar and the sidebar.
    private static let pinnedNames = ["home", "back", "forward", "search", "switcher", "sidebar.personas", "sidebar.photoshoots",
                                      "sidebar.galleries", "sidebar.clients", "sidebar.collages", "sidebar.vault", "settings"]

    private static func barProblems(width: CGFloat) -> [String] {
        covered() + dimmed() + pinnedProblems(width: width) + overlaps() + chromeProblems()
    }

    /// Each navigation control on screen exactly once, inside the window, and in the frame it had at the first step of
    /// this window state.
    private static func pinnedProblems(width: CGFloat) -> [String] {
        var problems: [String] = []
        for name in pinnedNames {
            let frames = Array((tagged[name] ?? [:]).values)
            guard frames.count == 1, let frame = frames.first else {
                problems.append("\(name) is shown \(frames.count) times, not once \(frames.map(describe))"); continue
            }
            let fromRight = CGRect(x: width - frame.maxX, y: frame.minY, width: frame.width, height: frame.height)
            if frame.minX < 0 || frame.maxX > width || frame.minY < 0 || frame.maxY > window.frame.height {
                problems.append("\(name) is outside the window at \(describe(frame))")
            }
            // FB2: an open photo shrinks the sidebar to icons, so its two widths each hold their own place.
            let key = frame.width < SidebarRecents.compactWidth ? "\(name) compact" : name
            guard let expected = pinned[key] else { pinned[key] = fromRight; continue }
            let same = abs(fromRight.minX - expected.minX) < 0.5 && abs(fromRight.minY - expected.minY) < 0.5
                && abs(fromRight.width - expected.width) < 0.5 && abs(fromRight.height - expected.height) < 0.5
            if !same { problems.append("\(name) moved from \(describe(expected)) to \(describe(fromRight)) (x from the right)") }
        }
        // Alpha 48: each page's primary button (New Photoshoot on Photoshoots, Import Gallery on Galleries) is one size
        // in one place in the header. Only its size is compared: the header scrolls with the page, and an always-shown
        // scroller on one page and not the other moves it by the scroller's width (the first alpha 48 run).
        for name in ["newPhotoshoot", "importGallery"] {
            guard window.attachedSheet == nil, let frame = tagged[name]?.values.first else { continue }
            let size = CGRect(x: 0, y: 0, width: frame.width, height: frame.height)
            guard let expected = pinned["primary"] else { pinned["primary"] = size; continue }
            if abs(size.width - expected.width) >= 0.5 || abs(size.height - expected.height) >= 0.5 {
                problems.append("\(name) is not the size of the pages' primary button: \(describe(size)), not \(describe(expected))")
            }
        }
        return problems
    }

    /// Nothing drawn over Home, Back, Forward and Settings: no sheet, and the selection's Send to PhotoBomb row stays
    /// under the bar. A sheet may cover the search and the switcher, which do nothing under a sheet anyway.
    private static func overlaps() -> [String] {
        var problems: [String] = []
        if let send = tagged["sendToPhotoBomb"]?.values.first, send.minY < barHeight {
            problems.append("Send to PhotoBomb is drawn over the top bar")
        }
        if let sheet = window.attachedSheet, let content = window.contentView {
            for name in ["home", "back", "forward", "settings"] {
                guard let frame = tagged[name]?.values.first else { continue }
                let onScreen = window.convertToScreen(NSRect(x: frame.minX, y: content.bounds.height - frame.maxY, width: frame.width, height: frame.height))
                if sheet.frame.intersects(onScreen) { problems.append("the sheet covers \(name)") }
            }
        }
        return problems
    }

    private static func describe(_ r: CGRect) -> String { "(\(Int(r.minX)), \(Int(r.minY)), \(Int(r.width))×\(Int(r.height)))" }

    /// Clicks along the middle of the bar, past the traffic lights, that land in a scroll view instead.
    private static func covered() -> [String] {
        guard let content = window.contentView, let frame = content.superview else { return ["no content view"] }
        let blocked = stride(from: TopBar.leadingInset(fullScreen: inFullScreenLayout) + 8, to: content.bounds.width - 10, by: 40).compactMap { x -> String? in
            let hit = frame.hitTest(NSPoint(x: x, y: frame.bounds.height - barHeight / 2))
            return sequence(first: hit, next: { $0?.superview }).contains { $0 is NSScrollView } ? "\(Int(x))" : nil
        }
        return blocked.isEmpty ? [] : ["the top bar is covered by a scroll view at x \(blocked.joined(separator: ", "))"]
    }

    /// Renders the bar's strip of the whole window (title bar included) and of the content alone, and compares them,
    /// leaving out the traffic lights and the window's own edge. More than a sliver of changed pixels means something
    /// is drawn over the bar.
    private static func dimmed() -> [String] {
        guard let content = window.contentView, let frame = content.superview else { return ["no content view"] }
        // Under a sheet AppKit shades the whole window; the sheet is modal, so the bar is not in use.
        guard window.attachedSheet == nil else { return [] }
        let strip = NSRect(x: 0, y: frame.bounds.height - barHeight, width: frame.bounds.width, height: barHeight)
        guard let whole = render(frame, strip), let alone = render(content, content.convert(strip, from: frame)) else {
            return ["the bar could not be rendered"]
        }
        let scale = CGFloat(whole.pixelsWide) / strip.width
        guard let a = whole.bitmapData, let b = alone.bitmapData, whole.bytesPerRow == alone.bytesPerRow else { return ["the bar could not be read"] }
        // Brightness as HSB has it, the largest of the three channels, read straight from the two bitmaps.
        func brightness(_ data: UnsafeMutablePointer<UInt8>, _ x: Int, _ y: Int) -> Int {
            let at = y * whole.bytesPerRow + x * 4
            return Int(max(data[at], data[at + 1], data[at + 2]))
        }
        var changed = 0, total = 0
        for y in stride(from: Int(3 * scale), to: whole.pixelsHigh - Int(2 * scale), by: 2) {
            for x in stride(from: Int(100 * scale), to: whole.pixelsWide - Int(12 * scale), by: 2) {
                total += 1
                if abs(brightness(a, x, y) - brightness(b, x, y)) > 15 { changed += 1 }
            }
        }
        let share = Double(changed) / Double(max(total, 1))
        return share > 0.005 ? [String(format: "the top bar is drawn under something (%.1f%% of its pixels differ)", share * 100)] : []
    }

    /// The view's layer tree, title bar materials included (unlike cacheDisplay), for `rect` in the view's coordinates.
    private static func render(_ view: NSView, _ rect: NSRect) -> NSBitmapImageRep? {
        guard let layer = view.layer,
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(rect.width * 2), pixelsHigh: Int(rect.height * 2),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep)?.cgContext else { return nil }
        context.scaleBy(x: 2, y: 2)
        if view.isFlipped {
            context.translateBy(x: -rect.minX, y: rect.maxY)
            context.scaleBy(x: 1, y: -1)
        } else {
            context.translateBy(x: -rect.minX, y: -rect.minY)
        }
        layer.render(in: context)
        return rep
    }
}
#endif
