//
//  LightTableApp.swift
//  LightTable
//
//  The Mac admin app for client galleries. Alpha 5 (2026-11-06) adds icon navigation, a labelled Back and the Delete
//  key for Back. Alpha 3 (2026-11-04): it opens on the persona picker; each persona has its
//  own galleries, branding and web server, galleries carry tags and a chosen cover, and Home filters by tag, client
//  and search. Alpha 4 adds client folders in a Clients folder per persona, their documents, and each gallery's
//  documents needed. Galleries, sets, the cull, profiles, clients and settings work against real Finals folders and
//  sidecars. Alpha 7 publishes for real (PublishJob): to DEV, or LIVE after a confirmation.
//
//  `LightTable --snapshot <folder>` (Debug builds) writes the main states as PNGs, then quits (Snapshots.swift).
//  `LightTable --publish-dev-test` (Debug builds) publishes a throwaway gallery to DEV, then quits (DevPublishTest.swift).
//

import SwiftUI

@main
struct LightTableApp: App {
    #if DEBUG
    // Before everything: the isolated copy refuses to start without LT_DATA_ROOT.
    private let isolationGuard: Void = IsolatedRun.refuseIfUnsafe()
    // First of all the properties, so a DEV publish test runs and quits before the library reads the user's galleries.
    private let devPublishTest: Void = DevPublishTest.runIfAsked()
    #endif
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    #if DEBUG
    // Combined pass review: a harness launch (--check-*, --snapshot, ...) never opens the real settings or registrations.
    @State private var library = NavigationCheck.isRunning ? NavigationCheck.library : Library(persist: !ArtemisBridge.isHarnessLaunch)
    @State private var navigator = NavigationCheck.isRunning ? NavigationCheck.navigator : Navigator(start: .personas)
    #else
    @State private var library = Library(persist: !ArtemisBridge.isHarnessLaunch)
    @State private var navigator = Navigator(start: .personas)
    #endif

    // Runs after the property initializers above, so a refused isolated run never reaches it.
    init() {
        TooltipDelay.register()
    }

    var body: some Scene {
        Window("LightTable", id: "main") {
            ContentView(library: library, navigator: navigator)
                // PUBLIC-BLUR: every photo view looks its flags up here (Thumbnail and the loupes).
                .environment(library)
                .frame(minWidth: 960, minHeight: 600)
                .tint(Theme.accent)
                .controlDensityRoot()
                .task {
                    // FBB1: never in a harness launch, whose library and navigator are the check's own.
                    if !ArtemisBridge.isHarnessLaunch { startWithDefaultPersona() }
                    delegate.begin(library: library, navigator: navigator)
                    // S3b-1: only when the linked-in engine is chosen (EngineChoice), the GPU starts warming up now.
                    EngineChoice.warmUpIfChosen()
                    // RESUME1: back where LightTable was left, once the library has been read (never in a harness launch).
                    await ResumeTracker.shared.restore(library: library, navigator: navigator)
                }
                .background(WindowAttachHook { delegate.mainWindowAttached($0) })
                .background(OpenWindowHook { action in
                    delegate.reopenMain = { action(id: "main") }
                    delegate.openQuickRaw = { action(id: QuickRaw.windowID) }
                })
        }
        .defaultSize(width: 1280, height: 820)
        // No toolbar and no title bar of its own: all navigation is in the content view, so full screen keeps it.
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(after: .newItem) {
                // QUICK-RAW: the main window only when he asks for it.
                Button(QuickRaw.openMainMenuItem) { delegate.showMainWindow() }
                Button("New Photoshoot…") { library.newPhotoshootAsked = true }
                    .disabled(library.visiblePersonas.isEmpty)
                // Alpha 48: an existing photoshoot is registered through New Photoshoot's "Use an existing folder"; Batch
                // delete is opened from here (its button left the Photoshoots page).
                Button("Batch Delete…") { library.batchDeleteAsked = true }
                // Alpha 52: for the photoshoot on screen; it opens that screen's sheet, which asks before anything moves.
                Button(CleanupWords.menuItem) { library.cleanupRequested = library.photoshootOnScreen }
                    .disabled(library.photoshootOnScreen == nil)
                // E2: the photos selected on the screen now; off with nothing selected.
                Button(ExportWords.menuItem) { library.askExportOfSelection() }
                    .disabled(library.exportCandidate == nil || library.exportRequest != nil)
                // SP3: the same sheet, for a 16-bit TIFF converted to the printer profile.
                Button(PrintWords.menuItem) { library.askExportOfSelection(forPrint: true) }
                    .disabled(library.exportCandidate == nil || library.exportRequest != nil)
                Button("Open Finals Folder…") { library.opened = library.pickAndAdd(persona: navigator.personaID)?.id }.keyboardShortcut("o")
                // PRE1b: into LightTable's Presets and the Profile menu.
                Divider()
                Button(PresetImportWords.menuItem) { PresetImportModel.shared.start(cli: library.places.lightCraft.cli) }
                Button(LutImportWords.menuItem) { LutImportModel.shared.start(cli: library.places.lightCraft.cli) }
                // MOBILE-SHOOTS: the photoshoots' previews copied to iCloud Drive for LightTable on iPhone, now.
                Divider()
                Button(MobileMirrorJob.menuItem) { MobileMirrorJob.shared.updateNow() }
                // OPEN1 (8): only with the separate finals-to-Photos tool installed. While it runs the title says so; a
                // second click says it is still running.
                if FinalsPhotosSyncNow.shared.isInstalled {
                    Button(FinalsPhotosSyncNow.shared.menuTitle) {
                        Task { SaveNotice.shared.say(await FinalsPhotosSyncNow.shared.run(), title: FinalsPhotosSyncNow.title) }
                    }
                }
            }
            CommandGroup(after: .sidebar) {
                Toggle("Show Example Galleries", isOn: $library.showDemo)
                // PUBLIC-BLUR: photos with a content flag blurred on screen, nothing else changed.
                PublicModeMenuItem()
            }
            // W1: Setup again from the Help menu (Settings › Personas gets its own row in W3).
            CommandGroup(after: .help) {
                Button(SetupWords.menuItem) { SetupCentre.shared.open(library: library) }.disabled(ArtemisBridge.isHarnessLaunch)
            }
            GoCommands(library: library, navigator: navigator)
            DevelopCommands()
            PhotoCommands()
            EditSettingsCommands()
            SoftProofCommands()
        }

        // EDN1d: listed in the Window menu by its title; also opened from the Channels section under the Finals.
        Window(EditionWords.registerTitle, id: EditionRegisterView.windowID) {
            EditionRegisterView(library: library)
                .environment(library)
                .tint(Theme.accent)
                .controlDensityRoot()
        }
        .defaultSize(width: 1100, height: 640)

        // QUICK-RAW: the one Quick RAW window, its strip filled by Open With, the Dock icon and drops (QuickRawQueue);
        // never restored at the next launch.
        Window(QuickRaw.title, id: QuickRaw.windowID) {
            QuickRawView(library: library, openMain: { delegate.showMainWindow() })
                .onAppear { delegate.quickRawAppeared() }
                .environment(library)
                .frame(minWidth: 960, minHeight: 600)
                .tint(Theme.accent)
                .controlDensityRoot()
        }
        .defaultSize(width: 1100, height: 720)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)

        Settings {
            TabView {
                AppSettingsView(context: PersonaContext(library: library, navigator: navigator))
                    .tabItem { Label("Personas", systemImage: "person.crop.square") }
                PhotoshootSettingsView(places: library.places, library: library)
                    .tabItem { Label("Photoshoots", systemImage: "camera") }
                AppearanceSettingsView()
                    .tabItem { Label("Appearance", systemImage: "paintpalette") }
                ModulesSettingsView()
                    .tabItem { Label(ModuleSwitch.tab, systemImage: "square.grid.2x2") }
                TestFeaturesSettingsView()
                    .tabItem { Label(TestFeatureWords.tab, systemImage: "flask") }
            }
            // UI1: Roomier controls steps the forms' controls up a size (sliders keep theirs).
            .densityControl(.regular)
            .controlDensityRoot()
            .environment(library)
        }
        .windowResizability(.contentMinSize)
    }

    /// FBB1: the first launch with no choice made takes the seed (written once); a persona still downloading is skipped.
    private func startWithDefaultPersona() {
        guard !library.personas.notReady else { return }
        let settings = UISettings.shared
        let (open, write) = DefaultPersona.resolve(stored: settings.defaultPersona, personas: library.personas.personas)
        if let write { settings.defaultPersona = write }
        if let open { navigator.start(with: open) }
    }
}

/// PUBLIC-BLUR: View › Public Mode. A view of its own, so its tick follows the switch however it changes (the top bar's
/// badge turns it off too): a view's body is observed, whatever the menu's own Commands body is.
private struct PublicModeMenuItem: View {
    @Bindable private var ui = UISettings.shared

    var body: some View {
        Toggle(PublicMode.menuItem, isOn: $ui.publicMode)
            .keyboardShortcut("p", modifiers: [.command, .option])
    }
}

/// PRE1a: the Edit menu's settings items, after Paste. No key equivalents here: ⇧⌘V belongs to the editing panel's
/// Paste button in the loupe and to the grid's own keys, and a menu item would take it from both.
struct EditSettingsCommands: Commands {
    @FocusedValue(\.pasteSettingsCommand) private var paste
    @FocusedValue(\.savePresetCommand) private var savePreset
    private var batch: BatchPaste { .shared }

    var body: some Commands {
        CommandGroup(after: .pasteboard) {
            Divider()
            Button(EditWords.pasteToSelection) { paste?.run() }.disabled(paste == nil || batch.isRunning)
            Button(EditWords.undoPasteToSelection) { Task { await batch.undo(saved: paste?.saved) } }.disabled(!batch.canUndo)
            Button(SavePresetWords.menu) { savePreset?.run() }.disabled(savePreset == nil)
        }
    }
}

/// RST1: the Develop menu. Reset to Original acts on the photo in the loupe, or on every selected photo (the photoshoot
/// on screen publishes the command; nil while there is none).
struct DevelopCommands: Commands {
    @FocusedValue(\.resetToOriginalCommand) private var reset
    @FocusedValue(\.newVersionCommand) private var newVersion

    var body: some Commands {
        CommandMenu(EditWords.developMenu) {
            Button(EditWords.resetToOriginal) { reset?.run() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(reset == nil)
            // VC1e: after Reset, so it keeps its place; the loupe publishes it whether its version strip shows or not.
            Button(VersionStripWords.newVersionMenu) { if let newVersion { Task { await newVersion.run() } } }
                .keyboardShortcut(NewVersionCommand.key)
                .disabled(newVersion == nil)
        }
    }
}

/// OPEN1: the Photo menu, the editor's right-click actions on the photo on screen (greyed outside the editor).
struct PhotoCommands: Commands {
    @FocusedValue(\.photoMenuCommands) private var photo

    var body: some Commands {
        CommandMenu(PhotoMenuWords.menu) {
            PhotoMenuItems(entries: (photo ?? PhotoMenuCommands()).entries)
        }
    }
}

/// PRE1a: Paste Settings to Selection for the grid on screen (nil while nothing can take it), and what to refresh after.
struct PasteSettingsCommand {
    var run: () -> Void
    var saved: (() async -> Void)?
}

/// PRE1a: Save as Preset for the photo being edited (nil without a developed document).
struct SavePresetCommand {
    var run: () -> Void
}

struct PasteSettingsCommandKey: FocusedValueKey { typealias Value = PasteSettingsCommand }
struct SavePresetCommandKey: FocusedValueKey { typealias Value = SavePresetCommand }

extension FocusedValues {
    var pasteSettingsCommand: PasteSettingsCommand? {
        get { self[PasteSettingsCommandKey.self] }
        set { self[PasteSettingsCommandKey.self] = newValue }
    }

    var savePresetCommand: SavePresetCommand? {
        get { self[SavePresetCommandKey.self] }
        set { self[SavePresetCommandKey.self] = newValue }
    }
}

/// The Go menu: every way of moving around the window, with the same shortcuts the on-screen buttons show.
struct GoCommands: Commands {
    let library: Library
    let navigator: Navigator
    @FocusedValue(\.galleryCommands) private var gallery
    @FocusedValue(\.setCommands) private var sets
    @FocusedValue(\.loupeCommands) private var loupe
    @FocusedValue(\.decisionModeCommand) private var decision

    /// A sheet or alert is up (a menu shortcut still reaches the menu bar then). Nothing behind it moves until it closes.
    private var underSheet: Bool { NSApp.windows.contains { $0.attachedSheet != nil } || NSApp.modalWindow != nil }

    private func move(_ action: (() -> Void)?) { if !underSheet { action?() } }

    var body: some Commands {
        CommandMenu("Go") {
            Button("Back") { move(navigator.back) }.keyboardShortcut("[").disabled(!navigator.canGoBack)
            Button("Forward") { move(navigator.forward) }.keyboardShortcut("]").disabled(!navigator.canGoForward)
            Divider()
            Button("Personas") { move { navigator.go(.personas) } }.keyboardShortcut("p", modifiers: [.command, .shift])
            // As the bar's icons: off on the picker until a persona is chosen.
            Button("Home") { move { navigator.go(.home) } }.keyboardShortcut("h", modifiers: [.command, .shift])
                .disabled(!navigator.canGoHome)
            Button("Customers") { move { navigator.go(.clients) } }.keyboardShortcut("k", modifiers: [.command, .shift])
                .disabled(!navigator.canGoHome)
            Divider()
            Button("Previous Gallery") { move(gallery?.previous) }
                .keyboardShortcut("[", modifiers: [.command, .option]).disabled(gallery?.previous == nil)
            Button("Next Gallery") { move(gallery?.next) }
                .keyboardShortcut("]", modifiers: [.command, .option]).disabled(gallery?.next == nil)
            Divider()
            ForEach(GalleryTab.allCases) { section in
                Toggle(section.rawValue, isOn: Binding(get: { gallery?.tab == section }, set: { _ in move { gallery?.select(section) } }))
                    .keyboardShortcut(KeyEquivalent(section.shortcut))
                    .disabled(gallery == nil)
            }
            Divider()
            Button("Previous Set") { sets?.previous?() }.keyboardShortcut("[", modifiers: [.command, .shift]).disabled(sets?.previous == nil)
            Button("Next Set") { sets?.next?() }.keyboardShortcut("]", modifiers: [.command, .shift]).disabled(sets?.next == nil)
            // No key equivalents: the loupe takes the arrow keys itself, and a menu item would take them everywhere.
            Button("Previous Photo in Loupe") { loupe?.previous?() }.disabled(loupe?.previous == nil)
            Button("Next Photo in Loupe") { loupe?.next?() }.disabled(loupe?.next == nil)
            Divider()
            // Decision mode: the photoshoot's Originals one at a time.
            Button(DecisionMode.menuItem) { move(decision?.start) }
                .keyboardShortcut(KeyEquivalent(DecisionMode.shortcut), modifiers: [.command, .shift]).disabled(decision == nil)
        }
    }
}

/// Hands the scene's openWindow action to the app delegate, which has no SwiftUI environment of its own.
private struct OpenWindowHook: View {
    @Environment(\.openWindow) private var openWindow
    let store: (OpenWindowAction) -> Void

    var body: some View { Color.clear.frame(width: 0, height: 0).onAppear { store(openWindow) } }
}

/// QUICK-RAW: hands the main window to the app delegate as soon as its content is put in it, before it is first drawn.
struct WindowAttachHook: NSViewRepresentable {
    let attached: (NSWindow) -> Void

    final class Probe: NSView {
        var attached: ((NSWindow) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { attached?(window) }
        }
    }

    func makeNSView(context: Context) -> Probe {
        let probe = Probe()
        probe.attached = attached
        return probe
    }

    func updateNSView(_ probe: Probe, context: Context) {}
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var library: Library?
    private var navigator: Navigator?
    /// Files opened (Open With LightTable, or the Services item: `copyLoose`) before the window was up.
    private var waiting: [(urls: [URL], copyLoose: Bool)] = []

    /// At the first appearance of the window, once the galleries exist. Not in any check, snapshot or test launch.
    func begin(library: Library, navigator: Navigator) {
        guard !ArtemisBridge.isHarnessLaunch else { return }
        self.library = library
        self.navigator = navigator
        // QUICK-RAW: a cold launch only to open RAWs: the hidden main window closes once a Quick RAW window is up.
        closeMainForQuickRaw = hiddenMain != nil
        for asked in waiting { open(asked.urls, copyLoose: asked.copyLoose) }
        waiting = []
    }

    /// Open With LightTable (and PhotoBomb's return path): shows the photo in its gallery; a RAW in no gallery opens in a
    /// Quick RAW window (QUICK-RAW); any other photo does nothing (OpenInLightTable). OPEN1: in a selection partly in a
    /// gallery, the rest is named in an alert. Never in a check,
    /// snapshot or test launch, where `library` stays nil.
    func application(_ application: NSApplication, open urls: [URL]) { open(urls, copyLoose: false) }

    /// OPEN1 (3): Finder's right-click Services item "Open in LightTable" (NSServices in Info.plist): as Open With, and
    /// the photos in no gallery are copied into Randoms (OpenInRandoms, one request at a time).
    @objc func openInLightTable(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !urls.isEmpty else { return }
        open(urls, copyLoose: true)
    }

    private func open(_ asked: [URL], copyLoose: Bool) {
        guard !ArtemisBridge.isHarnessLaunch else { return }
        guard let library, let navigator else {
            waiting.append((asked, copyLoose))
            hideMainForColdQuickRaw()
            return
        }
        // QUICK-RAW: Open With's RAWs (Finder, a double-click, the Dock icon) each open in a Quick RAW window, never the
        // main window; the rest go as they always went. The app is activated by the Quick RAW window once it is key
        // (quickRawAppeared), so only that window comes forward.
        let (quick, urls) = copyLoose ? ([], asked) : QuickRaw.split(asked)
        if QuickRawQueue.shared.add(quick) {
            quickWaiting = true
            openWaitingQuickRaws()
        }
        guard !urls.isEmpty else { return }
        let underSheet = NSApp.windows.contains { $0.attachedSheet != nil } || NSApp.modalWindow != nil
        Task {
            let opened = await OpenInLightTable.open(urls, galleries: library.galleries, scope: library.scope(of:), navigator: navigator,
                                                     underSheet: underSheet, show: showMainWindow)
            let loose = urls.filter { OpenInLightTable.locate($0, in: library.galleries) == nil }
            guard !loose.isEmpty else { return }
            guard copyLoose else {
                if opened { SaveNotice.shared.say(OpenInRandoms.notInGallery(loose.count), title: OpenInRandoms.title) }
                return
            }
            if !underSheet { showMainWindow() }
            do {
                let (shoot, _) = try await OpenInRandoms.copy(loose, into: library)
                if !opened, !underSheet { navigator.go(.photoshoot(shoot.id), scope: library.scope(of: shoot)) }
            } catch {
                SaveNotice.shared.say((error as? ToolError)?.message ?? error.localizedDescription, title: OpenInRandoms.title)
            }
        }
    }

    /// The scene's `openWindow(id: "main")`, kept from the window's first appearance.
    var reopenMain: (() -> Void)?

    /// QUICK-RAW: the scene's `openWindow(id: QuickRaw.windowID)`, kept from the main window's first appearance.
    var openQuickRaw: (() -> Void)? { didSet { openWaitingQuickRaws() } }
    private var quickWaiting = false
    /// The launch only opened Quick RAW windows: the main window closes when the first of them is up.
    private var closeMainForQuickRaw = false
    /// QUICK-RAW: the main window, kept transparent and out of the mouse's way from its first frame on a cold launch that
    /// only opens RAWs (QuickRaw.hidesMainAtLaunch); it still appears to SwiftUI, so the library is handed over.
    private weak var hiddenMain: NSWindow?
    private weak var mainWindow: NSWindow?

    /// The main window's content was put in its window (before it is first drawn).
    func mainWindowAttached(_ window: NSWindow) {
        mainWindow = window
        hideMainForColdQuickRaw()
    }

    /// Whichever comes first, the window or the launch's open: both call this, so the window is hidden before it shows.
    private func hideMainForColdQuickRaw() {
        guard library == nil, hiddenMain == nil, let mainWindow, QuickRaw.hidesMainAtLaunch(waiting) else { return }
        mainWindow.alphaValue = 0
        mainWindow.ignoresMouseEvents = true
        hiddenMain = mainWindow
    }

    private func revealMain() {
        guard let window = hiddenMain else { return }
        window.alphaValue = 1
        window.ignoresMouseEvents = false
        hiddenMain = nil
    }

    private func openWaitingQuickRaws() {
        guard quickWaiting, let openQuickRaw else { return }
        quickWaiting = false
        openQuickRaw()
    }

    /// QUICK-RAW: a Quick RAW window is up and key. Only it is brought forward (activation brings the key window, never
    /// the main one). Closing the hidden main window only now means the app never has no window to keep it.
    func quickRawAppeared() {
        NSApp.activate()
        guard closeMainForQuickRaw else { return }
        closeMainForQuickRaw = false
        let window = hiddenMain
        hiddenMain = nil
        window?.close()
    }

    /// Brings the main window forward, out of the Dock if minimised, or opens it again if it was closed while
    /// Settings kept the app running (closing the last window quits). QUICK-RAW: File › Open LightTable and the Quick RAW
    /// window's button come here; nothing in Quick RAW does otherwise.
    func showMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        revealMain()
        if let window = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("main") == true }) {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else {
            reopenMain?()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        // RESUME1: where the window was left, written now rather than a second later.
        ResumeTracker.shared.flush()
        // ST1c: anything written while quitting is copied too (bounded; the next launch's reconcile finds the rest).
        RecordMirror.current?.flush(timeout: 10)
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        if !ArtemisBridge.isHarnessLaunch { NSApp.servicesProvider = self }
        #if DEBUG
        let arguments = CommandLine.arguments
        if NavigationCheck.isRunning {
            HarnessWindows.install()
            Task { @MainActor in exit(await NavigationCheck.run()) }
            return
        }
        if let index = arguments.firstIndex(of: "--snapshot"), arguments.count > index + 1 {
            let folder = URL(fileURLWithPath: arguments[index + 1])
            HarnessWindows.install()
            let extra = arguments.firstIndex(of: "--snapshot-gallery").flatMap { arguments.indices.contains($0 + 1) ? URL(fileURLWithPath: arguments[$0 + 1]) : nil }
            Task { @MainActor in exit(await Snapshots.run(into: folder, gallery: extra)) }
        }
        #endif
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Alpha 53 review fix 1: quitting (and closing the last window, which quits through here) waits for any pick or
    /// flag still being written to picks.json, at most 30 seconds, then says so if one did not finish.
    /// S3a step 4: first the editor's edits are saved where they can be; edits kept only in memory ask before quitting.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // QUICK-RAW: edits made in the Quick RAW window and not exported: one question first.
        guard QuickRawCloseGuard.confirmed() else { return .terminateCancel }
        // ST1c: records still waiting for their iCloud copy are copied first, at most 30 seconds; whatever is left is
        // found again by the next launch's reconcile.
        guard let mirror = RecordMirror.current, mirror.waiting > 0, !MirrorStatus.shared.finishing else { return editsReply(sender) }
        MirrorStatus.shared.finishing = true
        DispatchQueue.global(qos: .userInitiated).async {
            mirror.flush(timeout: 30)
            DispatchQueue.main.async {
                MirrorStatus.shared.finishing = false
                let reply = self.editsReply(sender)
                if reply != .terminateLater { sender.reply(toApplicationShouldTerminate: reply == .terminateNow) }
            }
        }
        return .terminateLater
    }

    private func editsReply(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let edits = EditSessions.shared
        guard edits.sessions.isEmpty else {
            Task { @MainActor in
                await edits.flushAll()
                if edits.unsaved > 0 {
                    let alert = NSAlert()
                    alert.messageText = EditWords.quitTitle
                    alert.informativeText = EditWords.quitMessage(edits.unsaved)
                    alert.addButton(withTitle: EditWords.quitAnyway)
                    alert.addButton(withTitle: EditWords.cancel)
                    guard alert.runModal() == .alertFirstButtonReturn else { sender.reply(toApplicationShouldTerminate: false); return }
                }
                if self.picksReply(sender) == .terminateNow { sender.reply(toApplicationShouldTerminate: true) }
            }
            return .terminateLater
        }
        return picksReply(sender)
    }

    private func picksReply(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let library else { return .terminateNow }
        return library.terminationReply { quit, notice in
            if let notice {
                let alert = NSAlert()
                alert.messageText = "Quitting LightTable"
                alert.informativeText = notice
                alert.runModal()
            }
            sender.reply(toApplicationShouldTerminate: quit)
        }
    }
}
