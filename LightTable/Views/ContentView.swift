//
//  ContentView.swift
//  LightTable
//
//  The main window (alpha 27): the top bar across the top (Home, Back and Forward; the search; the persona
//  switcher), the sidebar down the left (Personas, Galleries, Clients; Settings at its foot), and the screen the
//  navigator is on beside it: the persona picker, a persona's Home, Clients, a client, or one gallery. All of it is
//  in the content view, with no toolbar and nothing in the title bar, so full screen keeps it. The Delete key goes
//  Back too (BackKeyMonitor, by BackKeyRule). The preset exists so the snapshots (Snapshots.swift) can open on any
//  state. Map and promises: docs/NAVIGATION.md.
//

import SwiftUI

struct ContentView: View {
    @Bindable var library: Library
    @Bindable var navigator: Navigator
    private let initial: GalleryDetail.Preset
    private let homeFilter: HomeFilter
    @State private var holdsDelete = false
    @State private var search: String
    @State private var fullScreen = false
    @State private var barePhoto = false
    @FocusState private var searching: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @MainActor init(library: Library, navigator: Navigator,
         preset: GalleryDetail.Preset = .init(), homeFilter: HomeFilter = .init()) {
        self.library = library
        self.navigator = navigator
        initial = preset
        self.homeFilter = homeFilter
        _search = State(initialValue: homeFilter.search)
    }

    var body: some View {
        withSheets
    }

    // Split from `body` only so the compiler can type-check the chain in reasonable time.
    private var chrome: some View {
        VStack(spacing: 0) {
            Group {
                TopBar(library: library, navigator: navigator, search: $search, searching: $searching, fullScreen: fullScreen)
                ReadOnlyBanner(files: library.readOnlyStores)
                if navigator.current.isHome { SetupHomeLine(centre: .shared, library: library) }
            }
            .steppedAside(barePhoto, past: .top)
            HStack(spacing: 0) {
                Group {
                    Sidebar(library: library, navigator: navigator, compact: SidebarRecents.compact(on: navigator.current, loupeOpen: holdsDelete))
                    Rectangle().fill(Theme.hairline).frame(width: 1)
                }
                .steppedAside(barePhoto, past: .leading)
                screen.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .animation(nil, value: barePhoto)
        .environment(\.windowFullScreen, fullScreen)
        .environment(\.toolTipsHidden, barePhoto)
        .ignoresSafeArea(.container, edges: .top)
        .background(WindowChrome(fullScreen: $fullScreen))
        // SwiftUI otherwise shows the title bar's own background, on macOS 26 a 90% opaque scroll-edge backdrop, over the
        // top of the top bar.
        .toolbarBackground(Regression.on(.dimmedBar) ? .automatic : .hidden, for: .windowToolbar)
        .background(BackKeyMonitor(navigator: navigator, holds: holdsDelete))
        .background {
            // ⌘F from any screen with a persona: the search field, on Home.
            Button("Search") { searching = true }.keyboardShortcut("f").disabled(!navigator.canGoHome)
                .opacity(0).allowsHitTesting(false).accessibilityHidden(true)
        }
    }

    private var withTasks: some View {
        chrome
        // The search filters a persona's galleries, so typing in it (clicked or ⌘F) shows Home. FBB1: on Customers it
        // filters the customers instead, so it stays there.
        .onChange(of: searching) { if searching, !navigator.current.isHome, navigator.current != .clients { navigator.go(.home) } }
        .onChange(of: navigator.scope) { search = "" }
        // Leaving Home leaves the field too, as when the field was Home's own.
        .onChange(of: navigator.current) { if !navigator.current.isHome, navigator.current != .clients { searching = false } }
        .onPreferenceChange(HoldsDeleteKey.self) { holdsDelete = $0 }
        .onPreferenceChange(BarePhotoKey.self) { barePhoto = $0 }
        .overlay(alignment: .bottom) { if !barePhoto { CredentialBanner(store: .shared).frame(maxWidth: 720).padding(16) } }
        .task {
            CredentialStore.shared.check()
            // V3: each finished ingest queues its originals for culling hints; never in a harness launch.
            if !ArtemisBridge.isHarnessLaunch { library.cullHints = .shared }
            await library.loadDemos()
        }
        // W1: Setup for a new user, once the settings are read; never in a harness launch or a library that keeps none.
        .task {
            guard !ArtemisBridge.isHarnessLaunch, library.preferences != nil else { return }
            await SetupCentre.shared.atLaunch(library: library)
        }
        .sheet(isPresented: Binding(get: { SetupCentre.shared.showing }, set: { if !$0, SetupCentre.shared.showing { SetupCentre.shared.later() } })) {
            SetupSheet(centre: .shared, library: library) { id in
                if UISettings.shared.defaultPersona == nil { UISettings.shared.defaultPersona = id }
                navigator.choose(.persona(id))
            }
        }
        // AN1, CAP1: Analyse Finals (Settings › Modules) runs in the background while the switch is on; never in a harness
        // launch. Whatever the switch, AN1's captions.json is first moved into the photoshoots' analysis.json files, once.
        .task(id: UISettings.shared.isOn(.analyseFinals)) {
            guard !ArtemisBridge.isHarnessLaunch else { return }
            // Both wait for the photoshoots and galleries to be read.
            while library.launching, !Task.isCancelled { try? await Task.sleep(for: .seconds(2)) }
            guard !Task.isCancelled else { return }
            FinalsCaptions.shared.places = { [library] in library.analysisPlaces }
            await FinalsCaptions.shared.migrate(places: library.analysisPlaces)
            guard !Task.isCancelled else { return }
            if UISettings.shared.isOn(.analyseFinals) {
                FinalsCaptions.shared.start { [library] in library.analysisPlaces }
            } else {
                FinalsCaptions.shared.stop()
            }
        }
        .onChange(of: library.opened) {
            guard let id = library.opened, let gallery = library.all.first(where: { $0.id == id }) else { return }
            navigator.go(.gallery(id, .photos), scope: library.scope(of: gallery))
            library.opened = nil
        }
    }

    private var withSheets: some View {
        withTasks
        // New Photoshoot (alpha 32), from Home's button or File › New Photoshoot…; FIN3: the new photoshoot's screen
        // opens once it is made (no gallery is made), with Create and Add (alpha 36) Add from a Card or Folder over it.
        // Alpha 48: its "Use an existing folder" (alpha 40's Add an existing photoshoot) opens the photoshoot it recorded.
        .sheet(isPresented: Bindable(library).newPhotoshootAsked) {
            NewPhotoshootSheet(library: library, persona: navigator.personaID) { id, adding in
                guard let shoot = library.photoshoot(id) else { return }
                if adding { library.addOriginalsTo = shoot.id }
                navigator.go(.photoshoot(shoot.id), scope: library.scope(of: shoot))
            } onAddExisting: { id in
                guard let shoot = library.photoshoot(id) else { return }
                navigator.go(.photoshoot(shoot.id), scope: library.scope(of: shoot))
            }
                .navigationTag("sheet.newPhotoshoot")
        }
        // PRE1b: File › Import Lightroom Preset… and Import LUT Profile….
        .sheet(isPresented: Bindable(PresetImportModel.shared).isShown) {
            PresetImportSheet(model: .shared, cli: library.places.lightCraft.cli).navigationTag("sheet.importPresets")
        }
        .sheet(isPresented: Bindable(LutImportModel.shared).isShown) {
            LutImportSheet(model: .shared).navigationTag("sheet.importLuts")
        }
        // Alpha 56: Forget, Re-point and Relocate Originals, from any card's menu, Settings tab or line on Home.
        .sheet(item: Bindable(library).registrationAction) { action in
            RegistrationSheet(library: library, navigator: navigator, action: action).navigationTag("sheet.registration")
        }
        // Alpha 48: from File › Batch Delete… (its button left the Photoshoots page).
        .sheet(isPresented: Bindable(library).batchDeleteAsked) {
            BatchDeleteSheet(library: library).navigationTag("sheet.batchDelete")
        }
        // E2: Export Photo…, from File, a right-click menu or the editor's rail; every entry point sets the one request.
        .sheet(item: Bindable(library).exportRequest) { request in
            ExportSheet(request: request, presets: library.exportPresets(), soldOut: { await library.soldOutForPrint(request.files) }) { await library.recordExport($0, forPrint: $1) }.navigationTag("sheet.export")
        }
        // Alpha 47 review fix: one alert the first time a store LightTable can't write refuses a save.
        .alert(SaveNotice.shared.title, isPresented: Binding(get: { SaveNotice.shared.message != nil },
                                                             set: { if !$0 { SaveNotice.shared.message = nil } })) {
            Button("OK") { SaveNotice.shared.message = nil }
        } message: {
            Text(SaveNotice.shared.message ?? "")
        }
        // Combined pass D2: a change Artemis asked for waits here; Do It runs the window's own code for it. ASK-UX-i: Return
        // is Do It only when every ticked row is copy-only, else Later; Escape is Later; Don't always takes a click.
        // MCP slice 1 review (item 6b): the text and Do It come from the one request presented; Do It takes it only when
        // it is still the one waiting (a newer one is then asked about afresh). ASK-UX-a: a sheet, not an alert.
        // MULTI-b: the sheet is the approvals list of everything waiting, presented while one is shown and Later was not
        // pressed (so taking the shown one never closes and reopens it). A problem shows in the list (kept in the Library,
        // so a reopened list shows it); when the list has closed, as a notice.
        // MULTI-c: also while a Do It (n) runs, so its rows show how they stand; Later closes it and they run on.
        .sheet(isPresented: Binding(get: { (library.artemisRequest != nil || library.artemisBatchRunning) && !library.artemisLater }, set: { _ in })) {
            ArtemisAskSheet(library: library) { ids in
                let problems = await library.approveArtemisRequests(ids)
                // The list closed (with the last row, or Later while it ran): a notice instead, and the problems are not
                // shown again.
                if !problems.isEmpty, library.artemisRequest == nil || library.artemisLater {
                    SaveNotice.shared.say(problems.joined(separator: "\n"), title: ArtemisRequest.outcomeTitle)
                    library.artemisBatchProblems = []
                }
            }
            .navigationTag("sheet.artemisAsk")
        }
        // ASK-UX-b: a request asked while a sheet or alert was up waits in the queue; it is shown once that closes.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEndSheetNotification)) { _ in
            guard !NSApp.windows.contains(where: { $0.attachedSheet != nil }), NSApp.modalWindow == nil else { return }
            library.promoteArtemisRequest()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // Combined pass review: another LightTable (a Debug build beside the installed one) may have saved settings.
            library.preferences?.reload()
            if !NSApp.windows.contains(where: { $0.attachedSheet != nil }), NSApp.modalWindow == nil { library.promoteArtemisRequest() }
            Task { await library.refreshAll(.activation) }
        }
    }

    private var motion: Motion.Style { Theme.motion(reduceMotion: reduceMotion) }
    private var arriving: AnyTransition {
        Theme.screenTransition(motion, Motion.direction(from: navigator.cameFrom, to: navigator.current))
    }

    // A ZStack, so the screen leaving and the one arriving overlap while they cross-fade: in the HStack around it they
    // would share its width for the length of the fade.
    private var screen: some View {
        ZStack {
            Group {
                // Home's photoshoots and its galleries are one view with a switch, so its filters and search carry across.
                if navigator.current.isHome { home } else {
                switch navigator.current {
                case let .gallery(id, _):
                    if let gallery = library.all.first(where: { $0.id == id }) {
                        GalleryDetail(gallery: gallery, library: library, navigator: navigator, preset: initial)
                            .id(gallery.id)
                            .transition(arriving)
                    } else {
                        home
                    }
                case .clients:
                    ClientsView(library: library, navigator: navigator, search: $search).transition(arriving)
                case .collages:
                    CollagesView(library: library, navigator: navigator).id(navigator.scope).transition(arriving)
                case .vault:
                    VaultOverview(library: library, navigator: navigator).id(navigator.scope).transition(arriving)
                case let .client(id):
                    ClientPage(library: library, navigator: navigator, clientID: id).id(id).transition(arriving)
                case let .photoshoot(id):
                    if let shoot = library.photoshoot(id) {
                        PhotoshootView(library: library, navigator: navigator, shoot: shoot).id(id).transition(arriving)
                    } else {
                        home
                    }
                case .home, .galleries:
                    home
                case .personas:
                    PersonaPicker(library: library, navigator: navigator).transition(arriving)
                }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .slimScrollers(navigator.current)
        }
        // The drift would otherwise cross the sidebar's hairline for a moment.
        .clipped()
        .animation(Theme.animation(motion), value: navigator.current)
        .animation(Theme.animation(motion), value: navigator.scope)
        // RESUME1: every move is the place to come back to (saved a second after the last one).
        .onChange(of: navigator.current) { reportPlace() }
        .onChange(of: navigator.scope) { reportPlace() }
    }

    private func reportPlace() {
        ResumeTracker.shared.navigated(to: ResumePlace.base(navigator.current, scope: navigator.scope,
                                                            photoshootID: { library.photoshoot($0)?.record.id },
                                                            galleryID: { id in library.all.first { $0.id == id }?.galleryID }))
    }

    private var home: some View {
        HomeView(library: library, navigator: navigator, search: $search, filter: homeFilter)
            .id(navigator.scope)
            .transition(arriving)
    }
}

/// True while the loupe is open, so the Delete key does not go Back from under it (in the loupe it does nothing).
struct HoldsDeleteKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

/// True while a photo alone fills the display (PhotoOnlyModel.bare): the bars and columns round the screen step aside.
struct BarePhotoKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

/// Watches the main window for the Delete key and goes Back when BackKeyRule says so. A local monitor rather than a
/// key handler, because most screens have nothing focused for a handler to hang on.
struct BackKeyMonitor: NSViewRepresentable {
    let navigator: Navigator
    let holds: Bool

    final class Coordinator {
        var navigator: Navigator?
        var holds = false
        var monitor: Any?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let coordinator = context.coordinator
        coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak view, coordinator] event in
            guard let navigator = coordinator.navigator, let window = view?.window else { return event }
            var rule = BackKeyRule(keyCode: event.keyCode, modifiers: event.modifierFlags,
                                   inMainWindow: event.window === window && window.isKeyWindow,
                                   sheetOpen: window.attachedSheet != nil || NSApp.modalWindow != nil,
                                   editingText: window.firstResponder is NSText && !Regression.on(.deleteWhileTyping),
                                   loupeOpen: coordinator.holds && !Regression.on(.deleteInLoupe), canGoBack: navigator.canGoBack)
            if case .gallery(_, .photos) = navigator.current { rule.photosOnScreen = true }
            // COL-M4: Esc puts the Collages page's eyedropper away; it never reaches the page itself.
            if rule.takesQuietEscape, CollageDesk.shared.pickingColour { CollageDesk.shared.pickingColour = false }
            if rule.stopsInLoupe || rule.takesQuietEscape { return nil }
            guard rule.goesBack else { return event }
            navigator.back()
            return nil
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.navigator = navigator
        context.coordinator.holds = holds
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        if let monitor = coordinator.monitor { NSEvent.removeMonitor(monitor) }
    }
}

/// A quiet icon button for the top bars, with a soft hover and press so it reads as clickable.
struct BarIconButton: View {
    let symbol: String
    let help: String
    var enabled = true
    var selected = false
    var size: CGFloat = 13
    /// The top bar's circular dark-glass look; the other bars keep the quiet square one.
    var round = false
    let action: () -> Void
    @Environment(\.controlDensity) private var density

    var body: some View {
        let side = density.barButtonSide
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(enabled ? Color.primary.opacity(selected ? 0.9 : 0.7) : Color.primary.opacity(0.22))
                .frame(width: side, height: round ? side : side - 2)
        }
        .modifier(BarButtonStyle(round: round, selected: selected))
        .disabled(!enabled)
        .help(help)
        .accessibilityLabel(help)
    }

    private struct BarButtonStyle: ViewModifier {
        let round: Bool
        let selected: Bool

        func body(content: Content) -> some View {
            if round {
                content.buttonStyle(RoundToolButtonStyle(active: selected))
            } else {
                content.buttonStyle(QuietButtonStyle(selected: selected))
            }
        }
    }
}

/// Combined pass A: while any of LightTable's own stores can't be saved, a red line under the top bar says which, for
/// as long as it lasts (the one alert is easily missed, and changes to these files are lost when LightTable quits).
struct ReadOnlyBanner: View {
    let files: [String]

    static func text(_ files: [String]) -> String {
        let names = files.count == 1 ? files[0] : files.dropLast().joined(separator: ", ") + " and " + files[files.count - 1]
        return "\(names) can't be saved (unreadable or from a newer LightTable). Changes to \(files.count == 1 ? "it" : "them") stay only until you quit."
    }

    var body: some View {
        if !files.isEmpty {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 12, weight: .semibold))
                Text(Self.text(files)).font(.system(size: 12, weight: .medium)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                Spacer(minLength: 0)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.red.opacity(0.85))
            .accessibilityElement(children: .combine)
            .navigationTag("banner.readOnly")
        }
    }
}
