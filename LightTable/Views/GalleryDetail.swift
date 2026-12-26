//
//  GalleryDetail.swift
//  LightTable
//
//  One gallery: the top bar (Back, Forward, Personas, Home, Clients, the name, status and client, the three sections as icons, previous and next
//  gallery, Show in Finder, Publish), then Photos, Profiles or Settings. The loupe opens from here over everything
//  under the top bar, which stays on top with Back, Home and Settings. Which section is showing is part of the
//  window's history, so Back returns to it.
//

import SwiftUI

/// What the loupe is showing: the photos it steps through (the grid's current view) and the one on screen.
struct LoupeState: Equatable {
    var photos: [Photo]
    var current: Photo.ID
}

/// Actions the menu bar sends to whatever is on screen: the set tabs of the Photos section, and the loupe.
struct StepCommands {
    var previous: (() -> Void)?
    var next: (() -> Void)?
}

/// The gallery on screen, for the Go menu's sections and previous and next gallery. Published for the whole scene,
/// so the menu has it wherever focus is: the grid, the loupe, a field in Settings.
struct GalleryCommands {
    var tab: GalleryTab
    var select: (GalleryTab) -> Void
    var previous: (() -> Void)?
    var next: (() -> Void)?
}

struct GalleryCommandsKey: FocusedValueKey { typealias Value = GalleryCommands }
struct SetCommandsKey: FocusedValueKey { typealias Value = StepCommands }
struct LoupeCommandsKey: FocusedValueKey { typealias Value = StepCommands }

extension FocusedValues {
    var setCommands: StepCommands? {
        get { self[SetCommandsKey.self] }
        set { self[SetCommandsKey.self] = newValue }
    }

    var galleryCommands: GalleryCommands? {
        get { self[GalleryCommandsKey.self] }
        set { self[GalleryCommandsKey.self] = newValue }
    }

    var loupeCommands: StepCommands? {
        get { self[LoupeCommandsKey.self] }
        set { self[LoupeCommandsKey.self] = newValue }
    }
}

struct GalleryDetail: View {
    /// Where the gallery opens, for the snapshots.
    struct Preset {
        var photos = PhotosTab.Preset()
        var loupe: Photo.ID?
    }

    @Bindable var gallery: Gallery
    let library: Library
    @Bindable var navigator: Navigator
    @State private var publishing = false
    @State private var loupe: LoupeState?
    @State private var photoBomb = PhotoBombSender()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let photosPreset: PhotosTab.Preset

    init(gallery: Gallery, library: Library, navigator: Navigator, preset: Preset = .init()) {
        self.gallery = gallery
        self.library = library
        self.navigator = navigator
        photosPreset = preset.photos
        if let id = preset.loupe {
            _loupe = State(initialValue: LoupeState(photos: gallery.photos, current: id))
        }
    }

    private var tab: GalleryTab {
        if case let .gallery(_, tab) = navigator.current { return tab }
        return .photos
    }

    private var motion: Motion.Style { Theme.motion(reduceMotion: reduceMotion) }

    private var tabBinding: Binding<GalleryTab> {
        Binding(get: { tab }, set: { show($0) })
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            // A ZStack, so the section leaving and the one arriving overlap while they cross-fade instead of sharing the
            // VStack's height. Sections only cross-fade: they sit side by side, so nothing deeper or back out to show.
            ZStack {
                Group {
                    switch tab {
                    case .photos: PhotosTab(gallery: gallery, preset: photosPreset, loupe: $loupe, photoBomb: photoBombAction,
                                        exportPhotos: exportPhotos, selectionChanged: publishExportCandidate)
                    case .profiles: ProfilesTab(gallery: gallery)
                    case .settings: SettingsTab(gallery: gallery, library: library, navigator: navigator)
                    }
                }
                .transition(Theme.screenTransition(motion))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .animation(Theme.animation(motion), value: tab)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // The loupe fills the gallery under its header, so the tabs, the breadcrumb and the gallery buttons stay usable.
            .overlay {
                if loupe != nil {
                    Loupe(gallery: gallery, state: $loupe, photoBomb: photoBombAction, exportPhotos: exportPhotos)
                        .transition(Theme.screenTransition(motion))
                }
            }
        }
        .background(Theme.well)
        // The buttons clear `pending` themselves: dismissing first would cancel before Send anyway runs.
        .alert("\(PhotoBomb.title)?", isPresented: Binding(get: { photoBomb.pending != nil }, set: { _ in })) {
            Button("Send anyway") { Task { await photoBomb.sendAnyway() } }
            Button("Cancel", role: .cancel) { photoBomb.cancel() }
        } message: {
            Text(photoBomb.question)
        }
        // Artemis's send_to_photobomb waits here for the user; only his Send sends, through the menu item's own path.
        // Don't Send is the default (Return) as well as the cancel (Escape): sending always takes a click on Send.
        .alert("\(PhotoBomb.title)?", isPresented: Binding(get: { photoBombOn && gallery.photoBombRequest != nil && photoBomb.pending == nil },
                                                                 set: { _ in })) {
            Button("Don't Send", role: .cancel) { if let asked = gallery.photoBombRequest { photoBomb.dismiss(asked, in: gallery) } }
                .keyboardShortcut(.defaultAction)
            Button("Send") {
                guard let asked = gallery.photoBombRequest else { return }
                let requirements = library.requirements(for: gallery, requires: PhotoBomb.required(gallery.requiredDocuments))
                Task { await photoBomb.confirm(asked, in: gallery, requirements: requirements, content: library.contentFlags(of: gallery),
                                               unknownContent: library.unknownContent(of: gallery)) }
            }
        } message: {
            Text(gallery.photoBombRequest?.summary ?? "")
        }
        .alert(PhotoBomb.title, isPresented: Binding(get: { photoBomb.notice != nil }, set: { if !$0 { photoBomb.notice = nil } })) {
            Button("OK") { photoBomb.notice = nil }
        } message: {
            Text(photoBomb.notice ?? "")
        }
        .animation(Theme.animation(motion), value: loupe == nil)
        .preference(key: HoldsDeleteKey.self, value: loupe != nil)
        // ⌘1 to ⌘3 from the loupe show the chosen section, not the loupe still over it.
        .onChange(of: tab) { loupe = nil }
        // PhotoBomb's status, read only while this gallery's Photos section (and with it the loupe) is on screen.
        // ASK-UX-f: not while PhotoBomb is switched off; what was read is left as it was, only hidden.
        .task(id: tab == .photos && photoBombOn) { if tab == .photos && photoBombOn { await PhotoBombStatus.watch(gallery, file: PhotoBombStatus.fileURL) } }
        .onChange(of: photoBombOn) { if !photoBombOn { gallery.photoBombRequest = nil } }
        .focusedSceneValue(\.galleryCommands, commands)
        .sheet(isPresented: $publishing) { PublishSheet(gallery: gallery, requirements: library.requirements(for: gallery),
                                                                   server: library.personas.persona(library.shownPersona(of: gallery))?.server ?? WebServer(),
                                                                   library: library,
                                                                   job: artemisJob).navigationTag("sheet.publish") }
        .onDisappear {
            gallery.flush()
            // A request the user never saw answered is dropped, never left to be sent later.
            gallery.photoBombRequest = nil
        }
    }

    /// Artemis's DEV publish of this gallery while it runs, which the Publish sheet then shows instead of a new one.
    private var artemisJob: PublishJob? {
        gallery.artemisPublish.flatMap { $0.phase.finished ? nil : $0 }
    }

    /// E2: Export Photo… for these photos, and the File menu's idea of what is selected here.
    private func exportPhotos(_ files: [URL]) { library.askExport(library.makeExportRequest(files: files, of: gallery)) }

    private func publishExportCandidate(_ files: [URL]) {
        library.exportCandidate = files.isEmpty ? nil : library.makeExportRequest(files: files, of: gallery)
    }

    private var photoBombOn: Bool { UISettings.shared.isOn(.photoBomb) }

    private var photoBombAction: PhotoBombAction {
        PhotoBombAction(unavailable: { photoBomb.unavailable($0, in: gallery) }, send: { ids in
            let requirements = library.requirements(for: gallery, requires: PhotoBomb.required(gallery.requiredDocuments))
            Task { await photoBomb.request(ids, in: gallery, requirements: requirements, content: library.contentFlags(of: gallery),
                                           unknownContent: library.unknownContent(of: gallery)) }
        }, shown: photoBombOn)
    }

    private var commands: GalleryCommands {
        let previous = library.neighbour(of: gallery.id, by: -1)
        let next = library.neighbour(of: gallery.id, by: 1)
        return GalleryCommands(tab: tab, select: show,
                               previous: previous.map { gallery in { navigator.go(.gallery(gallery.id, tab)) } },
                               next: next.map { gallery in { navigator.go(.gallery(gallery.id, tab)) } })
    }

    /// Shows a section, closing the loupe even when it is that section already (onChange(of: tab) covers the rest).
    private func show(_ section: GalleryTab) {
        loupe = nil
        navigator.go(.gallery(gallery.id, section))
    }

    /// The gallery's own navigation (alpha 27, moved out of the old top bar unchanged): the breadcrumb back to the
    /// persona's galleries, the gallery's name with its status and client, then its section tabs with the previous and
    /// next gallery, Show in Finder and Publish.
    private var header: some View {
        let previous = library.neighbour(of: gallery.id, by: -1)
        let next = library.neighbour(of: gallery.id, by: 1)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Button("Galleries") { navigator.go(.galleries) }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("This persona's galleries (⇧⌘H)")
                    .navigationTag("breadcrumb")
                Text("/").foregroundStyle(.tertiary)
                Text(gallery.name).fontWeight(.semibold).lineLimit(1).truncationMode(.tail)
            }
            .font(.system(size: 12))
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(gallery.name).font(Theme.TypeScale.pageTitle).lineLimit(1).truncationMode(.tail)
                        .help(gallery.state.showsChip ? "\(gallery.name) · \(gallery.state.label)" : gallery.name)
                    if gallery.state.showsChip { StatusChip(state: gallery.state).fixedSize() }
                }
                HStack(spacing: 6) {
                    Text(gallery.photos.count == 1 ? "1 photo" : "\(gallery.photos.count) photos")
                    if let client = gallery.client {
                        Text("·").foregroundStyle(.tertiary)
                        Button(client.name) { navigator.go(.client(client.id)) }
                            .navigationTag("gallery.client")
                            .buttonStyle(.plain)
                            .lineLimit(1)
                            .help("Client: \(client.name). Open their page, with their documents")
                    }
                }
                .font(Theme.TypeScale.body)
                .foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                PillTabs(items: GalleryTab.allCases, selection: tabBinding, label: \.rawValue,
                         help: { "\($0.rawValue) (⌘\($0.shortcut))" }, symbol: \.symbol)
                    .fixedSize()
                Spacer(minLength: 8)
                HStack(spacing: 0) {
                    BarIconButton(symbol: "chevron.up", help: previous.map { "Previous gallery: \($0.name) (⌥⌘[)" } ?? "No previous gallery",
                                  enabled: previous != nil) { if let previous { navigator.go(.gallery(previous.id, tab)) } }
                        .navigationTag("gallery.previous")
                    BarIconButton(symbol: "chevron.down", help: next.map { "Next gallery: \($0.name) (⌥⌘])" } ?? "No next gallery",
                                  enabled: next != nil) { if let next { navigator.go(.gallery(next.id, tab)) } }
                        .navigationTag("gallery.next")
                }
                Rectangle().fill(Theme.hairline).frame(width: 1, height: 18)
                BarIconButton(symbol: "folder", help: "Show \(gallery.folder.lastPathComponent) in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([gallery.folder])
                }
                Button {
                    publishing = true
                } label: {
                    if artemisJob != nil {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.mini)
                            Text("Publishing")
                        }
                        .padding(.horizontal, 2)
                    } else {
                        Label("Publish", systemImage: "paperplane").padding(.horizontal, 2)
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
                .help(artemisJob != nil ? "This gallery is being published to DEV; open to watch it" : "Publish this gallery to DEV, or to LIVE after a confirmation")
                .navigationTag("publish")
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 16)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.bar)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.hairline).frame(height: 1) }
    }
}
