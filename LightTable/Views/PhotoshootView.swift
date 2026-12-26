//
//  PhotoshootView.swift
//  LightTable
//
//  One photoshoot's own screen (alpha 35), opened from its card: the header (name, persona, kind, client, the backup
//  fact once a destination is set up), its galleries, and a grid of its originals, the image files in the one folder
//  photoshoot.json records for them. Stage 1 of picks: P selects originals for editing, U removes them, saved to
//  picks.json beside photoshoot.json. No file is copied, moved or renamed by a pick.
//  Alpha 36: the capture-date folders one level down, each tile drawn from its preview when there is one, picks whose
//  file has gone shown as missing, and Add from a Card or Folder (AddOriginalsSheet).
//  Alpha 37: flag for deletion, called Rejected since REJ-1 (the info panel's checkbox, or a tile's right-click menu on the highlighted originals),
//  a neutral mark on flagged tiles and a Flagged filter. Flagging moves nothing; Home's Batch Delete… does, once confirmed.
//  Alpha 39: an Originals | Finals switch in the section's title slot. Finals lists the photoshoot's own Finals folder in
//  the same grid, drawn from previews cached in previews/finals/, with stage-2 picks ("Selected as final"). Flagging
//  for deletion stays with the originals: its controls are shown disabled under Finals, never removed.
//  Alpha 41: one action bar in a fixed slot. S3 click model (GridSelection): a click highlights a photo and a double-click
//  opens it; Select Photos mode checks several (a click checks or unchecks, ⇧-click a range, Done leaves it). The action
//  bar, the right-click menu and P, U and X act on the checked photos, else on the highlighted one (the keys: else the
//  one under the pointer); Delete only ever on checked ones. Picks and flags are marks on the tile, and the info panel
//  describes the highlighted photo, read only.
//  S3a step 4: the originals loupe's editing panel (LoupeEditor, EditInspector).
//  Alpha 45: Photoshoot Settings at the right end of the header, for linking the photoshoot's Lightroom catalog.
//  Alpha 46: a mark on tiles whose final is out of date, and Update finals left of Edit in… (FinalsSync).
//  Alpha 48: laid out as a gallery is (its header with Photos and Settings tabs, the grid wide, the info panel a narrow
//  column); the Settings tab (PhotoshootSettingsPanel) replaced the Photoshoot Settings menu; Delete in the action bar;
//  Use as Featured Image in a tile's menu.
//  Alpha 49: tiles drawn from LightTable's own preview cache (PreviewCache), made by a PreviewJob with its progress in a
//  fixed slot at the foot of the info column; with the originals' drive offline, the grid comes from the cache's
//  manifest, each tile marked, and only what needs the originals is dimmed.
//  Alpha 61: the finals watcher (FinalsWatch) reads both sides again when the Finals folder changes; the matching of
//  finals to originals in a fixed block of the info column and a line per file. Alpha 62: simplified to "N
//  originals, N exported", one line for finals that match no original, and a "Not exported yet" filter (alpha 61's
//  "Without a final" renamed, originals only); under the Finals grid, the photoshoot's Collages folder, listed only.
//  Alpha 50: Ingest Another Card… (it was Add from a Card or Folder…); the ingest's progress by bytes takes the same
//  fixed slot while it runs, and the grid reloads as each batch of files is verified.
//

import SwiftUI
import UniformTypeIdentifiers
import LightTableKit

struct PhotoshootView: View {
    let library: Library
    @Bindable var navigator: Navigator
    let shoot: Photoshoot
    @State private var listing: Originals.Listing?
    /// S3 click model: the highlight, Select Photos mode and the batch checks (GridSelection). `checked` is its batch.
    @State private var selection = GridSelection()
    private var checked: CheckedSet { selection.checked }
    @State private var filter: OriginalsFilter = .all
    @Environment(\.controlDensity) private var density
    @Environment(\.undoManager) private var undoManager
    /// Alpha 57: the quality stars and content flag filters, with the Show filter, on both sides.
    @State private var marksFilter = PhotoMarksFilter()
    /// FILTER1: the edit screen's filmstrip filter; in memory for as long as this photoshoot's view lives, not saved.
    @State private var stripFilter = FilmstripFilter()
    /// MULTI-FLAG: P, U, X (BATCH5: or a star key) in the editor waiting on its ask to mark every checked photo, and the
    /// ask's Don't ask again.
    @State private var multiMark: (command: OriginalLoupeModel.Command, keys: Set<String>)?
    @State private var multiMarkNoAsk = false
    /// V3: the culling hint chips (Originals only) and the hints they filter on, read for this photoshoot.
    @State private var cullFilter = CullFilter()
    @State private var cullMarks = CullMarks()
    /// V5: the grid's order, never saved; Apple's scores by key, read only while that sort is chosen.
    @State private var photoSort = PhotoSort.initial
    @State private var appleScores: [String: Float] = [:]
    @State private var problem: String?
    @State private var previews: [String: URL] = [:]
    /// Alpha 49: making the side's missing previews; one per screen.
    @State private var job = PreviewJob()
    /// S1: originals with edits, shown developed once their developed preview is ready (DevelopedOriginals).
    @State private var developed: DevelopedOriginals?
    /// S4: the info column's width, set by dragging its divider; this window's own, not a preference.
    @SceneStorage("photoshoot.infoWidth") private var infoWidth = Double(InfoColumnWidth.standard)
    @State private var infoWindowWidth: CGFloat = 2000
    @State private var infoDragStart: Double?
    /// S1c: the loupe for originals, over the Photos tab (OriginalLoupe), while open.
    @State private var originalLoupe: OriginalLoupeModel?
    @State private var barePhoto = false
    /// Decision mode: the loupe is open in it.
    @State private var deciding = false
    /// TOOLS2: Decision mode opened by Artemis's open_view, whose closing records no resume point (a decision still does).
    @State private var decidingShown = false
    /// 211-D: the timeline drawer beside the editor and Decision mode (one remembered setting).
    @State private var drawer = TimelineDrawer()
    /// BUG1: the loupe was opened by Edit's landing, so it stands in for the Edit page in the photoshoot's Back.
    @State private var landed = false
    /// BUG1: the places visited in this photoshoot, which the window's Back steps through before leaving it.
    @State private var trail = PhotoshootTrail()
    @State private var trailOwner = UUID()
    /// S3a step 4: that loupe's editing panel (nil for an example).
    @State private var loupeEditor: LoupeEditor?
    /// SET1: the view settings kept in preferences.json (UISettings), read live so the screen notices them change.
    private var ui: UISettings { .shared }
    /// The photo size slider's value (GridSize): one for the whole app, today's grid until it is moved.
    private var photoSize: Double {
        get { ui.photoGridSize }
        nonmutating set { ui.photoGridSize = newValue }
    }
    /// The grid's measured width, which the 3 and 2 per row zoom stops are worked out from (0 until measured).
    @State private var gridWidth: CGFloat = 0
    /// Slice B: the test-feature switch in Settings. Read here so the screen notices it change.
    private var embeddedChosen: Bool { ui.embeddedEngine }
    /// Alpha 49: the side's files as the cache's manifest last saw them, while its folder can't be reached.
    @State private var offlineFiles: [URL] = []
    /// Slice 2a-UI-2: the temporary copy the originals grid lists, read-only, while the Workbench is away; nil otherwise.
    @State private var listedCopy: Photoshoot?
    /// The original under the pointer, which P, U and X act on when nothing is checked.
    @State private var pointer: URL?
    @State private var sidePanels = SidePanels.shared
    @State private var photoOnly = PhotoOnlyModel()
    @State private var photoOnlyHeld = PhotoOnlyHeld()
    /// BA2: before and after in the grid's full screen; each visit starts on the edits.
    @State private var compare = BeforeAfterModel()
    @State private var adding = false
    @FocusState private var focused: Bool

    init(library: Library, navigator: Navigator, shoot: Photoshoot, tab: PhotoshootTab = .photos) {
        self.library = library
        self.navigator = navigator
        self.shoot = shoot
        _tab = State(initialValue: tab)
    }

    @State private var index: [String: OriginalEntry] = [:]
    @State private var side: PhotoshootSide = .originals
    /// FV2: on the Finals side of a photoshoot with V2 Finals, the V1 tab (V1 Finals) rather than V2.
    @State private var finalsV1 = false
    /// FU1: the photo this screen was opened at, until it is listed; then the tile scrolled to.
    @State private var revealing: PhotoReveal?
    @State private var scrolledTo: URL?
    /// RESUME1: the state this screen was left in at the last quit, until its side is listed; then the grid is put back.
    @State private var resuming: ShootResume?
    /// RESUME1: the tile that was at the top of the grid, scrolled to the top again.
    @State private var resumeScroll: URL?
    /// RESUME1: the tile at the top of the grid's view, from its scroll position (not observed, so scrolling redraws nothing).
    @State private var gridTop = GridTop()
    /// RESUME1: the time limit on putting the state back, stopped when the screen goes.
    @State private var resumeGiveUp: Task<Void, Never>?
    /// ARROWS1: the photo an arrow key landed on, scrolled into view only if it is not already (no anchor).
    @State private var arrowedTo: URL?
    /// Alpha 42: why Edit in LightCraft could not open the files; alpha 43: what Edit in Lightroom Classic did. An alert.
    @State private var editNotice: EditNotice?
    @State private var exporting: ExportRequest?
    /// DK3: Export Final Selection's questions, while one is up.
    @State private var finalSelection: FinalSelectionFlow?
    /// Alpha 46: each final in the Finals folder, by name: current, stale or unknown (FinalsSync).
    @State private var finalsStatus: [String: FinalStatus] = [:]
    /// 207-A: each final's original by key in the RAW Workbench, from those statuses, for FinalMarks' read-through.
    @State private var finalOriginals: [String: String] = [:]
    /// VC1c: each final made from a version 2+, by name: that version's name (finals.json keeps its id).
    @State private var finalVersionNames: [String: String] = [:]
    /// Alpha 61: which finals have an original and which originals have a final (FinalsWatch), read with the statuses.
    @State private var seen = FinalsWatch.Seen()
    @State private var videosFolderThere = false
    /// The finished videos shown under Collages: listed, read and selected on their own, never part of `selection`, so no
    /// Collage, Finals, Delete, Export, Flag or rating action can reach one.
    @State private var videoItems: [VideoItem] = []
    @State private var videoReads: [URL: VideoRead] = [:]
    @State private var selectedVideo: URL?
    /// The collages shown as tiles, kept apart from `selection` and the photo loupe in the same way (CollageSelection).
    @State private var collageItems: [CollageItem] = []
    @State private var collageReads: [CollageItem.Version: CollageRead] = [:]
    @State private var collageSelection = CollageSelection()
    /// HE1: the Historical Edits folder's files, listed under Collages; moved in or out only by the user's own action.
    @State private var historicalItems: [HistoricalEdits.Item] = []
    /// HE1: the finals "Move to Historical Edits…" asks about, until answered.
    @State private var retiring: [URL]?
    /// FIN3: Send finals to gallery's confirm sheet, while it is up.
    @State private var sendingToGallery: FinalsGalleryPlan?
    /// MATCH1: the frame and every photo in the photoshoot, while the whole-photoshoot question is up.
    @State private var matchAsk: (frame: URL, files: [URL])?
    /// Alpha 47: the finals "Adopt existing finals…" would record, worked out before asking.
    @State private var adoption: [String: FinalRecord]?
    /// Review fix: finals.json is from a newer LightTable, so nothing can be adopted.
    @State private var adoptionNewer = false
    /// Alpha 48: the photoshoot's Photos or its Settings panel, as a gallery's tabs are.
    @State private var tab: PhotoshootTab = .photos
    /// Alpha 48: Delete's plan for the checked originals, while its one confirmation is up.
    @State private var deleting: BatchDelete.Group?
    /// Alpha 51: after the finals are brought up to date, the one question about relinking to the backup.
    @State private var askRelink = false
    /// Alpha 52: Clean Up RAW Workbench's sheet, and its one question after the finals.
    @State private var cleaningUp = false
    @State private var askCleanup = false
    /// Alpha 51: the Lightroom catalog found in Catalogue/Lightroom, while its question is up.
    @State private var catalogOffer: URL?
    /// Alpha 51: the backup state (not backed up, N of M, backed up, offline), read off the main thread.
    @State private var backupLine: String?
    /// Combined pass G: originals not yet verified on the Photography Vault, nil while not known (Back Up Now).
    @State private var vaultLeft: Int?
    @State private var vaultTotal: Int?
    /// Alpha 64: Mark Complete…'s question, the last Vault result, and how many files changed since the Vault copy.
    @State private var askComplete = false
    @State private var vaultLine: String?
    @State private var askNotComplete = false
    /// VAULT-COUNT: how many files Send Finals to Vault… would copy from Finals, counted when it is pressed.
    @State private var vaultFinalsFiles: Int?
    /// STAGE1: the stage last clicked in the timeline (nothing until one is), and what it counts that is not already read.
    @State private var selectedStage: String?
    /// EDL1: an Edit stage click waiting for the originals to be listed; the line said when nothing could be opened.
    @State private var editLanding = false
    @State private var editLandingNote: String?
    @State private var stageCounts = StageCounts()
    private struct StageCounts: Equatable {
        var keys: [String] = []
        var verified = 0
        var vault = VaultTimeline.notBackedUp
    }

    /// 207-B: which part of the Finals view is shown (Finals, Historical Edits, Collages or Videos).
    @State private var finalsSection = FinalsSection.finals
    /// 207-B: the banners and header's height, so the stage timeline's titles start level with the photo panel.
    @State private var headerHeight: CGFloat = 0

    private var stage: PickStage { side.stage }
    /// FV2: V1's tab is V1 Finals read as the photoshoot's Finals: listed, previewed and marked the same way; nothing new
    /// is exported into it and Update finals is off there.
    private var showingV1: Bool { finalsV1 && side == .finals && FinalsVersions.isVersioned(shoot.record) }
    private var viewedShoot: Photoshoot {
        guard showingV1, let v1 = FinalsVersions.v1Folder(finalsPath: shoot.record.finalsPath) else { return shoot }
        var viewed = shoot
        viewed.record.finalsPath = v1.path
        return viewed
    }
    private var folderName: String { shoot.folder.lastPathComponent }
    private var finals: Bool { side == .finals }
    // The temporary copy's files carry none of the photoshoot's marks (its names may match the photoshoot's own).
    /// HE1: a final picked before it was moved to Historical Edits is not shown as a missing final.
    private var picks: Set<String> {
        listedCopy != nil ? [] : library.picks(stage, of: shoot).subtracting(finals ? Set(historicalItems.map(\.key)) : [])
    }
    /// Rejected (`flags.deletion`) belongs to the originals only.
    private var flags: Set<String> { finals || listedCopy != nil ? [] : library.flags(of: shoot) }
    private var files: [URL] { offline ? offlineFiles : listing?.files ?? [] }
    private var offline: Bool { !offlineFiles.isEmpty || listedCopy != nil }
    /// Alpha 50: this photoshoot's ingest, held by the library so it runs on when the sheet or this screen closes.
    private var ingest: IngestJob? { library.ingestJob(for: shoot) }
    private var folder: URL { URL(fileURLWithPath: stage.folder(of: (listedCopy ?? viewedShoot).record), isDirectory: true) }
    /// Slice 1: the drives that are not connected, checked once per drive off the main thread, so the grid never touches a missing one.
    @State private var reachability = PhotoReachability()
    private nonisolated static let driveGuard = VolumeGuard(name: "Drive")

    private func checkDrive() async {
        let path = folder.path
        reachability = await Task.detached(priority: .utility) { PhotoReachability.scan([path], guard: Self.driveGuard) }.value
    }
    /// Picks and flags whose file has gone, shown after the others under their own filter (alpha 39: not under All).
    private var missing: [URL] {
        OriginalsFilter.missingShown(filter, files, in: folder, picks: picks, flags: flags).map { folder.appending(path: $0) }
    }
    @State private var shownMemo = ShownMemo()
    private var shown: [URL] {
        let webshop = finals ? library.webshop(of: shoot) : [:]
        return shownMemo.shown(ShownInputs(
            files: files, folder: folder, filter: filter, picks: picks, flags: flags,
            notExported: seen.matching?.notExported(side) ?? [], ratings: ratings, content: content,
            licensed: Set(webshop.compactMap { WebshopRules.isLicensed($0.value) ? $0.key : nil }),
            pending: marksFilter.hasSuggestions ? suggestionsPending : [], marksFilter: marksFilter, cullFilter: cullFilter,
            cullMarks: cullMarks, cullHints: cullHints, photoSort: photoSort, scores: appleScores,
            uneditedPicks: marksFilter.uneditedPicks ? uneditedPicks : [], picked: finalPicked))
    }
    /// The originals' P mark (Final Selection); none on Edits or a temporary copy.
    private var finalPicked: Set<String> { finals || listedCopy != nil ? [] : library.picks(.picked, of: shoot) }
    /// DK3: the originals picked for Final Selection with no final yet; none on Edits, a temporary copy or before matching.
    private var uneditedPicks: Set<String> {
        guard !finals, listedCopy == nil, let matching = seen.matching else { return [] }
        return UneditedPicks.keys(picked: library.picks(.picked, of: shoot), matching: matching, rejected: flags)
    }
    /// V3: Settings › Modules › Culling Hints; off hides the chips and badges (and the run stops).
    private var cullHintsOn: Bool { ui.isOn(.cullingHints) }
    /// V3: the hints show in the cull view only: Originals, never Finals or a temporary copy.
    private var cullHints: Bool { cullHintsOn && !finals && listedCopy == nil }
    private var cullShoot: CullShoot? { CullShoot(shoot) }
    /// SG2: the finals with an analysis suggestion waiting in Info (none on Originals).
    private var suggestionsPending: Set<URL> {
        finals && listedCopy == nil ? SuggestionMarks.pending(files, in: FinalsCaptions.shared.index) : []
    }
    /// ED1: Settings › Modules › Show Webshop Elements; off hides the webshop's views only, never its data.
    private var showsWebshop: Bool { UISettings.shared.isOn(.webshop) }
    /// Alpha 57: the side's quality stars and content flags, by key.
    /// 207-A: on the Finals side, a final with none of its own shows its original's (FinalMarks).
    private var ratings: [String: Int] {
        let own = library.ratings(side, of: shoot)
        guard finals else { return own }
        return FinalMarks.ratings(own, originals: library.ratings(.originals, of: shoot), originalOf: finalOriginals)
    }
    private var content: [String: Set<String>] {
        let own = library.content(side, of: shoot)
        guard finals else { return own }
        return FinalMarks.content(own, originals: library.content(.originals, of: shoot), originalOf: finalOriginals)
    }
    /// PUBLIC-BLUR: the photo (by key) is blurred on screen: a content flag shown here, or as every other screen has it.
    private func publicHidden(_ key: String) -> Bool {
        guard ui.publicMode else { return false }
        return PublicMode.hides(flags: content[key] ?? [], flagsKnown: library.picksReady(shoot), on: true)
            || library.hidesInPublicMode(key, side, of: shoot, on: true)
    }
    /// The file the info panel describes: the highlighted one, while it is shown.
    private var inspected: URL? { selection.inspected.flatMap { shown.contains($0) ? $0 : nil } }
    /// The action bar's files: the checked ones, else the highlighted photo.
    private var actionKeys: Set<String> { Set(actionFiles.map { Originals.key($0, in: folder) }) }
    /// Review fix: only files shown now are targets (a highlight hidden by a filter or left from the other side is not).
    private var actionFiles: Set<URL> { selection.actionTargets.intersection(shown) }
    /// Delete's files: the checked ones only (Select Photos mode); a lone highlight never reaches it.
    private var deleteKeys: Set<String> { Set(selection.deleteTargets.map { Originals.key($0, in: folder) }) }

    /// S1c: the loupe is over the Photos tab; layout slice: over the photoshoot's header too, so its bars are flush to the
    /// screen's edges. A layer beside the screen, not a modifier on it (the chain is already at the type-checker's limit).
    var body: some View {
        ZStack {
            screen
            if let originalLoupe, tab == .photos {
                // 211-D: beside the loupe the timeline is a drawer (a strip when closed); the loupe keeps its own rails.
                HStack(spacing: 0) {
                    Group {
                        if drawer.showsFullPanel(inEditorOrDecision: true) {
                            StageTimeline(facts: stageFacts, selected: selectedStage, drawer: drawer, toggleDrawer: { drawer.toggle() },
                                          choose: { stage in self.originalLoupe = nil; focused = true; chooseStage(stage) })
                        } else {
                            TimelineStrip(drawer: drawer) { drawer.toggle() }
                        }
                        Rectangle().fill(Theme.hairline).frame(width: 1)
                    }
                    .steppedAside(barePhoto, past: .leading)
                    loupe(originalLoupe)
                }
                .animation(nil, value: barePhoto)
            }
            if let open = collageSelection.open, tab == .photos, finals {
                CollageLoupe(items: collageItems, current: open, step: { collageSelection.step($0, in: collageItems) },
                             close: { collageSelection.close(); focused = true })
            }
            // Bare full screen from the grid: over the photoshoot's own header and timeline, not only the grid.
            // The first F's own overlay is the grid's size, so this is a second place; `photoOnlyHeld` goes between them.
            if photoOnly.bare, let url = photoOnly.shown {
                photoOnlyView(url)
                    .modifier(PhotoOnlyFollowsWindow(photoOnly: $photoOnly, behind: [originalLoupe != nil]))
                    // Outside the grid, which has the keys: a click here must not leave them nowhere. Only a click, so a
                    // sheet, an alert or the search field keeps the keys it takes.
                    .simultaneousGesture(DragGesture(minimumDistance: 0).onEnded { _ in focused = true })
            }
        }
        .onPreferenceChange(BarePhotoKey.self) { barePhoto = $0 }
        // E2: File › Export Photo… acts on what is selected here (the loupe's photo while it is open).
        .onChange(of: exportFiles, initial: true) { publishExportCandidate() }
        .onDisappear { library.exportCandidate = nil }
        .focusedSceneValue(\.pasteSettingsCommand, tab == .photos && originalLoupe == nil && canPasteSettings && !actionFiles.isEmpty
                           ? PasteSettingsCommand(run: { pasteSettings(to: Array(actionFiles)) }, saved: refreshDeveloped) : nil)
        .focusedSceneValue(\.resetToOriginalCommand, ResetToOriginalCommand.make(files: resetFiles, reset: .shared) { resetToOriginal(resetFiles) })
        .focusedSceneValue(\.decisionModeCommand, canDecide ? DecisionModeCommand(start: startDecisionMode) : nil)
        .onChange(of: originalLoupe == nil) { _, closed in if closed { deciding = false; decidingShown = false; landed = false } }
        .onChange(of: trailPlace, initial: true) { trail.visit(trailPlace) }
        .onChange(of: trail, initial: true) { publishInnerBack() }
        .onAppear(perform: takeResume)
        .onDisappear {
            resumeGiveUp?.cancel()
            if navigator.inner?.owner == trailOwner { navigator.inner = nil }
        }
        .onChange(of: resumeReport, initial: true) { if let resumeReport { ResumeTracker.shared.photoshootChanged(resumeReport, photoshoot: shoot.record.id) } }
        .sheet(isPresented: Binding(get: { BatchPaste.shared.run != nil }, set: { if !$0 { BatchPaste.shared.dismiss() } })) {
            BatchPasteSheet(batch: .shared, saved: refreshDeveloped)
        }
        .sheet(isPresented: Binding(get: { StackRun.shared.state != nil }, set: { if !$0 { StackRun.shared.dismiss() } })) {
            StackSheet(run: .shared) { await reload() }
        }
        .sheet(isPresented: Binding(get: { TrailRun.shared.asking != nil || TrailRun.shared.state != nil },
                                    set: { if !$0 { TrailRun.shared.asking = nil; TrailRun.shared.dismiss() } })) {
            TrailSheet(run: .shared)
        }
        .sheet(isPresented: Binding(get: { ReelRun.shared.isShown }, set: { if !$0 { ReelRun.shared.dismiss() } })) {
            ReelSheet(run: .shared) {
                videosFolderThere = await library.prepareVideosFolder(shoot)
                await loadVideos()
            }
        }
    }

    /// The files File › Export Photo… would act on: the loupe's photo, else the checked or highlighted originals. Only a
    /// set of names, so a redraw does no file work; the files that are gone are left out when it is published.
    private var exportFiles: Set<URL> {
        guard tab == .photos else { return [] }
        return OriginalLoupeModel.exportTargets(loupe: originalLoupe?.current, side: side, selected: actionFiles)
    }

    private func existing(_ files: some Collection<URL>) -> [URL] {
        files.filter { FileManager.default.fileExists(atPath: $0.path) }
            .sorted { Originals.key($0, in: folder).localizedStandardCompare(Originals.key($1, in: folder)) == .orderedAscending }
    }

    private func publishExportCandidate() {
        let files = existing(exportFiles)
        library.exportCandidate = files.isEmpty ? nil : library.makeExportRequest(files: files, of: shoot)
    }

    /// The loupe's Export on `file`: the whole checked set when it holds several including `file`, else `file` alone.
    private func exportPhotos(from file: URL) -> [URL] {
        OriginalLoupeModel.exportFiles(loupe: file, side: side, selected: actionFiles, shown: shown)
    }

    /// Any entry point's ask for these photos (a file that is gone is left out; when all are, it says so).
    private func askExport(_ files: [URL]) {
        let there = existing(files)
        guard !there.isEmpty else {
            editNotice = EditNotice(title: "Nothing to export", message: "None of the selected photos is in the RAW Workbench now.")
            return
        }
        library.askExport(library.makeExportRequest(files: there, of: shoot))
    }

    @ViewBuilder private var screen: some View {
        let summary = library.summary(of: shoot)
        // STAGE1: the stage timeline down the left, beside the icon-only sidebar.
        HStack(spacing: 0) {
            StageTimeline(facts: stageFacts, selected: selectedStage, topInset: headerHeight, choose: { chooseStage($0) })
            Rectangle().fill(Theme.hairline).frame(width: 1)
            page(summary)
        }
        .task(id: library.viewAsk?.id) { await takeViewAsk() }
        .task(id: "\(shoot.id)|\(ingest?.revision ?? 0)|\(side.rawValue)|\(files.count)|\(String(describing: shoot.record.completedAt))|\(library.vaultProgress[shoot.id] == nil)") { await readStageCounts() }
    }

    @ViewBuilder private func page(_ summary: PhotoshootSummary) -> some View {
        // Alpha 48: laid out as a gallery is (GalleryDetail): its header in the bar's colour with the tabs, then the tab.
        VStack(spacing: 0) {
            VStack(spacing: 0) {
            VaultAlternateBanner(library: library, shoot: shoot)
            CheckoutBanner(library: library, shoot: shoot)
            WorkbenchAwayBanner(library: library, shoot: shoot)
            MergeBackBanner(library: library, shoot: shoot)
            ShootRenameBanner(library: library, shoot: shoot)
            alpha51(header(summary))
                // Alpha 64's question, on the header so the Finals header's button raises it on either tab (BATCH2).
                .alert(VaultCopyWords.sheetTitle, isPresented: $askComplete) {
                    Button(VaultCopyWords.confirm) { runVault(complete: true) }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text(([VaultCopyWords.sheetBody] + VaultCopyWords.confirmation(seen.matching, files: vaultFinalsFiles)).joined(separator: "\n\n"))
                }
                .alert(VaultPageButtons.markNotCompleteTitle, isPresented: $askNotComplete) {
                    Button(VaultPageButtons.markNotComplete) { vaultLine = library.markNotComplete(shoot) ?? "Marked Not Complete." }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text(VaultPageButtons.markNotCompleteBody)
                }
            }
            .background(GeometryReader { Color.clear.preference(key: HeaderHeightKey.self, value: $0.size.height) })
            .onPreferenceChange(HeaderHeightKey.self) { headerHeight = $0 }
            ZStack {
                switch tab {
                case .photos:
                    // BATCH6: the Vault stage shows its read-only page in place of the grid (on its own side only).
                    if showsVaultPage {
                        VStack(spacing: 0) {
                            if let vaultLine {
                                Text(vaultLine).font(Theme.TypeScale.caption).foregroundStyle(.secondary).textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, Theme.pageInset).padding(.top, 8)
                            }
                            VaultReportPanel(library: library, shoot: shoot)
                        }
                    } else { originals }
                case .settings:
                    PhotoshootSettingsPanel(library: library, navigator: navigator, shoot: shoot, summary: summary,
                                            linkCatalog: { guard let url = Self.chooseCatalog(shoot.record.lightroomCatalog) else { return }
                                                           linkCatalog(url.path) },
                                            unlinkCatalog: { linkCatalog(nil) }, adoptFinals: planAdoption,
                                            resetFeatured: { useAsFeatured(nil) }, chooseFeatured: { useAsFeatured($0) })
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Theme.well)
        .preference(key: HoldsDeleteKey.self, value: originalLoupe != nil)
        .transformPreference(BarePhotoKey.self) { $0 = $0 || photoOnly.bare }
        .onChange(of: side) {
            // Review fix: closing by a side change gives the grid its keys back, as closing from the loupe does.
            if originalLoupe != nil { originalLoupe = nil; focused = true }
        }
        .onChange(of: tab) { originalLoupe = nil; collageSelection.close(); landOnEdit() }
        .alert(deleting.map { CheckedDelete.question($0).title } ?? "", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
               presenting: deleting) { group in
            if CheckedDelete.question(group).canMove {
                Button(CheckedDelete.question(group).button, role: .destructive) { runDelete(group) }
            }
            Button("Cancel", role: .cancel) { deleting = nil }
        } message: { group in
            Text(CheckedDelete.question(group, hidden: checked.hidden(shown: shown)).message)
        }
        .task(id: "\(side.rawValue)|\(showingV1)|\(filter == .flagged)") { await reload() }
        .modifier(DriveWatch(id: folder.path) { await checkDrive() })
        .task(id: "\(shoot.id.path)|\(shoot.record.finalsPath)") { await watchFinals() }
        .task(id: shoot.id) {
            await library.prepareCollagesFolder(shoot)
            videosFolderThere = await library.prepareVideosFolder(shoot)
            await loadVideos()
            await loadCollages()
            await loadHistorical()
        }
        .task(id: videoItems) { await readVideos() }
        .modifier(CollagesWatch(items: collageItems, folder: seen.collagesFolder, read: { await readCollages() }, load: { await loadCollages() }))
        // Alpha 50: each batch of verified files, and the end of the run, shows on the grid at once.
        .onChange(of: ingest?.revision) { Task { await reload() } }
        // Slice 2a-UI-2: the Workbench going or coming back switches the grid between the temporary copy and its own originals.
        .modifier(AwayWatch(away: library.workbenchAway(shoot)) { await reload() })
        .onChange(of: embeddedChosen) { if originalLoupe == nil { Task { await reload() } } }
        .onAppear {
            selection = SelectionMemory.app.recall(shoot: shoot.id, side: side)
            ScreenJobs.shared.show(job)
        }
        .onDisappear {
            job.stop()
            ScreenJobs.shared.hide(job)
            SelectionMemory.app.remember(selection, shoot: shoot.id, side: side)
        }
        .sheet(isPresented: $adding, onDismiss: { Task { await reload() } }) {
            AddOriginalsSheet(library: library, shoot: shoot).navigationTag("sheet.addOriginals")
        }
        .sheet(item: $exporting, onDismiss: { Task { await reload(); await offerAfterFinals() } }) { request in
            ExportToFinalsSheet(request: request, finals: shoot.record.finalsPath.isEmpty ? nil : URL(fileURLWithPath: shoot.record.finalsPath, isDirectory: true),
                                place: finalsPlace, settings: library.places.lightCraft, protectedFolders: library.protectedOriginalsFolders)
                .navigationTag("sheet.exportToFinals")
        }
        .overlay(alignment: .bottom) { pasteDropNote }
        .alert(editNotice?.title ?? "", isPresented: Binding(get: { editNotice != nil }, set: { if !$0 { editNotice = nil } })) {
            Button("OK") { editNotice = nil }
        } message: {
            Text(editNotice?.message ?? "")
        }
        .alert(MatchFrameWords.wholeQuestion, isPresented: Binding(get: { matchAsk != nil }, set: { if !$0 { matchAsk = nil } })) {
            if let ask = matchAsk {
                Button(MatchFrameWords.wholeButton(ask.files.count)) { matchAsk = nil; matchToFrame(ask.frame, ask.files) }
            }
            Button("Cancel", role: .cancel) { matchAsk = nil }
        } message: {
            Text(MatchFrameWords.wholeMessage(matchAsk?.frame.lastPathComponent ?? ""))
        }
        .alert("Adopt existing finals", isPresented: Binding(get: { adoption != nil }, set: { if !$0 { adoption = nil } })) {
            if let records = adoption, !records.isEmpty {
                Button("Adopt \(records.count)") { adopt(records) }
                Button("Cancel", role: .cancel) { adoption = nil }
            } else {
                Button("OK") { adoption = nil }
            }
        } message: {
            Text(FinalsAdoption.question(adoption ?? [:], newer: adoptionNewer))
        }
        .task {
            guard library.addOriginalsTo == shoot.id else { return }
            library.addOriginalsTo = nil
            // After Create and Add: New Photoshoot's sheet is still closing, and a sheet asked for during that is lost.
            try? await Task.sleep(for: .milliseconds(500))
            adding = true
        }
    }

    /// Lists the side and finds its previews in the cache off the main thread, then has the job make what is missing.
    private func reload() async {
        // Alpha 53: off the main thread; the tiles show no marks until it has landed (picksReady).
        await library.reloadPicks(of: shoot)
        defer { keepChecked() }
        if !shoot.isDemo, !shoot.record.finalsPath.isEmpty, !shoot.record.photoDumpPath.isEmpty {
            let place = finalsPlace, finalsFolder = URL(fileURLWithPath: viewedShoot.record.finalsPath, isDirectory: true)
            // Alpha 61: an archived photoshoot's matching is never written into its folder.
            let record = !library.isArchived(shoot)
            let read = await Task.detached(priority: .utility) {
                FinalsWatch.read(finalsFolder: finalsFolder, workingCopy: place.workingCopy, shootFolder: place.shootFolder,
                                 photoshoot: place.photoshoot, record: record)
            }.value
            finalsStatus = read.statuses
            finalOriginals = read.statuses.compactMapValues { $0.original.map { Originals.key($0, in: place.workingCopy) } }
            seen = read
            if ui.publicMode { Task { await library.readFinalsForPublicMode(of: shoot) } }
            let versionIDs = read.statuses.compactMapValues(\.version)
            let shootFolder = place.shootFolder
            finalVersionNames = await Task.detached(priority: .utility) {
                guard !versionIDs.isEmpty, let store = try? VersionStore.forPhotoshoot(shootFolder) else { return [:] }
                let contents = store.read()
                return versionIDs.compactMapValues { contents.name(ofVersion: $0) }
            }.value
        }
        // Slice 2a-UI-2: with the Workbench away and a temporary copy there, the originals grid lists the copy, read-only.
        let listed = side == .originals && !shoot.isDemo ? library.listedShoot(for: shoot) : viewedShoot
        listedCopy = listed.id == shoot.id ? nil : listed
        let (side, shoot, folder, current) = (side, listed, folder, self.shoot.record.finalsPath)
        let (found, index) = await Task.detached(priority: .userInitiated) {
            (side.listing(of: shoot.record), side == .finals || shoot.isDemo ? [:] : OriginalsIndex.read(in: shoot.folder))
        }.value
        guard side == self.side else { return }
        listing = found
        self.index = index
        // The examples' files are small placeholders, drawn as they are.
        guard !shoot.isDemo else { previews = [:]; offlineFiles = []; return }
        if case .unreachable = found {
            let (offline, newer) = await Task.detached(priority: .userInitiated) {
                (PreviewCache.offline(side, shoot: shoot), PreviewManifest.read(in: PreviewCache.folder(for: shoot)).newer)
            }.value
            guard side == self.side else { return }
            offlineFiles = offline.files
            previews = offline.previews
            if newer { problem = PreviewManifest.newerNote + "." }
            return
        }
        offlineFiles = []
        // REJ-2: Rejected originals are planned only under the Rejected filter, so they are never previewed or counted in
        // the load otherwise; that filter's plan is not recorded (the manifest keeps the other originals' rows).
        let (rejectedOnly, planned) = (filter == .flagged, Rejects.visible(found.files, in: folder, rejected: flags, filter: filter))
        // Alpha 51 review fix 3: a manifest that can't be written is said, not swallowed.
        let (plan, manifestProblem) = await Task.detached(priority: .userInitiated) { () -> (PreviewPlan, String?) in
            let plan = PreviewCache.plan(side, files: planned, listed: folder, shoot: shoot)
            // FV2: the manifest is V2's (the record's); V1's tab is never written into it.
            guard shoot.record.finalsPath == current, !rejectedOnly else { return (plan, nil) }
            do { try PreviewManifest.record(side, plan.entries, shoot: shoot) } catch { return (plan, error.localizedDescription) }
            return (plan, nil)
        }.value
        if let manifestProblem { problem = "The preview list couldn't be saved: \(manifestProblem)." }
        guard side == self.side, !Task.isCancelled else { return }
        // REJ-2: the Rejected filter's plan adds its previews to the others' instead of dropping them.
        previews = rejectedOnly ? previews.merging(plan.shown) { $1 } : plan.shown
        if listedCopy != nil {
            // Shown as the offline cache is, so every control that writes stays off; no edits are drawn for the copy.
            offlineFiles = found.files
            developed = nil
        } else if side == .originals {
            let cli = library.places.lightCraft.cli
            // Slice B: an open loupe keeps the engine it opened on (its editor and pictures are built from it); the other
            // engine takes over when it closes (see `engineMoved`).
            if developed == nil || (originalLoupe == nil && engineMoved) { developed = DevelopedOriginals(engine: EngineChoice.engine(cli: cli)) }
            await developed?.refresh(planned.map { (Originals.key($0, in: folder), $0) }, in: PreviewCache.folder(for: shoot), versions: gridVersions)
            if side == self.side { landOnEdit() }
        }
        // Alpha 50: previews come after the copy, never alongside it (the end of the run reloads and starts them).
        guard ingest?.running != true else { return }
        job.start(plan.work, side: side, shoot: shoot, concurrency: PreviewJob.concurrency(for: folder))
    }

    /// Alpha 61: while the screen is open and the photoshoot is not archived, looks at its Finals folder every two seconds
    /// off the main thread and reads both sides again once a change has settled. Ends with the screen (the task's id).
    private func watchFinals() async {
        guard !shoot.isDemo, !shoot.record.finalsPath.isEmpty else { return }
        let (folder, shootFolder) = (URL(fileURLWithPath: shoot.record.finalsPath, isDirectory: true), shoot.folder)
        var settle = FinalsWatch.Settle()
        while !Task.isCancelled {
            if !library.isArchived(shoot) {
                let look = await Task.detached(priority: .utility) { FinalsWatch.look(folder, shootFolder: shootFolder) }.value
                if settle.changed(look), !Task.isCancelled { await reload() }
            }
            try? await Task.sleep(for: FinalsWatch.interval)
        }
    }

    /// Alpha 61: the matching in a fixed block above the previews' slot, the same on both sides; alpha 62: three lines,
    /// the second left blank (never removed) while every final is matched.
    private var matchingBlock: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(FinalsMatchWords.title).font(Theme.TypeScale.caption.weight(.semibold))
            ForEach(Array(FinalsMatchWords.lines(seen.matching?.withoutRejected(flags), fromRecord: seen.fromRecord, watched: !library.isArchived(shoot), kept: seen.keptFromRecord).enumerated()), id: \.offset) { _, line in
                Text(line.isEmpty ? " " : line).monospacedDigit()
            }
        }
        .font(Theme.TypeScale.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
        .frame(maxWidth: .infinity, minHeight: 76, maxHeight: 76, alignment: .topLeading)
        .padding(.horizontal, 16)
        .help(FinalsMatchWords.help)
        .navigationTag("photoshoot.finalsMatching")
    }

    /// 208-D5: in place of Alpha 64's Complete status and its three buttons, the photoshoot's
    /// storage in a fixed block: the RAW Workbench, the Photography Vault and the backup status. Read only: it shows
    /// what LightTable already knows and starts nothing (Send Finals to Vault is in the Finals header).
    private var storageBlock: some View {
        let vault = shoot.isDemo ? nil : PhotoshootStorageWords.vault(setUp: library.places.photographyVault != nil, state: library.vaultState)
        return VStack(alignment: .leading, spacing: 2) {
            Text(PhotoshootStorageWords.title).font(Theme.TypeScale.caption.weight(.semibold)).lineLimit(1)
            // Alpha 63: whether this photoshoot's RAW Workbench drive is connected; blank for the example.
            RawWorkbenchStatusLine(library: library, path: shoot.isDemo ? "" : shoot.record.photoDumpPath)
            Label(vault?.text ?? " ", systemImage: vault?.connected == false ? "externaldrive.badge.xmark" : "externaldrive.connected.to.line.below")
                .labelStyle(.titleAndIcon)
                .opacity(vault == nil ? 0 : 1)
                .foregroundStyle(vault?.connected == false ? Color.orange : Color.secondary)
                .lineLimit(1).truncationMode(.tail)
            Label(shoot.isDemo ? " " : PhotoshootStorageWords.backup(stageCounts.vault), systemImage: "checkmark.icloud")
                .labelStyle(.titleAndIcon)
                .opacity(shoot.isDemo ? 0 : 1)
                .lineLimit(1).truncationMode(.tail)
                .help(PhotoshootStorageWords.backupHelp)
        }
        .font(Theme.TypeScale.caption).foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, minHeight: Self.vaultBlockHeight, maxHeight: Self.vaultBlockHeight, alignment: .topLeading)
        .padding(.horizontal, 16)
        .navigationTag("photoshoot.storage")
    }

    /// Send Finals to Vault…, from the info column or (BATCH2) the Finals header: dimmed when it can't run now.
    private var canSendFinalsToVault: Bool {
        let done = shoot.record.completedAt != nil, running = library.vaultProgress[shoot.id] != nil
        let usable = !shoot.isDemo && library.places.photographyVault != nil
        return usable && !done && !running && library.vaultState?.allowsWriting == true
    }

    /// Counts the Finals files it would copy, then asks (the question is on the page, so either button can raise it).
    private func askSendFinalsToVault() {
        let record = shoot.record
        Task {
            vaultFinalsFiles = await Task.detached(priority: .userInitiated) { VaultCopy.finalsFiles(record).count }.value
            askComplete = true
        }
    }

    private func runVault(complete: Bool) {
        let shoot = shoot
        Task {
            let outcome = complete ? await library.completePhotoshoot(shoot) : await library.updateVaultCopy(library.photoshoot(shoot.id) ?? shoot)
            vaultLine = outcome.line
        }
    }

    /// Alpha 62: the Collages folder's files, shown as tiles like the videos' (never matched or counted; COL-M4: only
    /// Edit Collage is offered on them). The folder is made when the photoshoot opens (Collages.ensure); where a guard
    /// blocks that, the section stays and says nothing. A click selects one (details in the info panel); a double-click
    /// opens it large.
    private var collagesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider().padding(.vertical, 6)
            HStack(spacing: 10) {
                Text(Collages.folderName).font(Theme.TypeScale.headline)
                Spacer(minLength: 8)
            }
            if seen.collages?.isEmpty == true {
                Text("Nothing in the Collages folder yet.").font(Theme.TypeScale.caption).foregroundStyle(.secondary)
            } else if !collageItems.isEmpty {
                let tile = GridSize.tile(photoSize, gridWidth: gridWidth)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: tile.min, maximum: tile.max), spacing: GridSize.gap, alignment: .top)], alignment: .leading, spacing: GridSize.gap) {
                    ForEach(collageItems) { item in
                        Button { clickCollage(item.url) } label: {
                            CollageTile(item: item, read: collageReads[item.version], selected: collageSelection.selected == item.url)
                        }
                        .buttonStyle(TileButtonStyle())
                        .contextMenu {
                            Button(CollageReopenWords.edit) { editCollage(item.url) }
                                .disabled(!item.hasRecipe || shoot.isDemo)
                                .help(item.hasRecipe ? CollageReopenWords.help : CollageReopenWords.noRecipe)
                        }
                    }
                }
            }
        }
        .help(Collages.help)
        .navigationTag("photoshoot.collages")
    }

    /// A click selects the collage (the photo selection and the selected video let go); a double-click opens it large.
    /// HE1: the Historical Edits folder's files by name, each with Move Back to Finals; nothing else is offered on them.
    private var historicalSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider().padding(.vertical, 6)
            HStack(spacing: 10) {
                Text(HistoricalEdits.folderName).font(Theme.TypeScale.headline)
                Spacer(minLength: 8)
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([HistoricalEdits.folder(in: shoot.folder)]) }
                    .controlSize(.small)
                    .disabled(shoot.isDemo || historicalItems.isEmpty)
            }
            if historicalItems.isEmpty {
                Text(HistoricalEditsWords.empty).font(Theme.TypeScale.caption).foregroundStyle(.secondary)
            } else {
                // 207-B: preview tiles, reversing HE1's file names only.
                let tile = GridSize.tile(photoSize, gridWidth: gridWidth)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: tile.min, maximum: tile.max), spacing: GridSize.gap, alignment: .top)], alignment: .leading, spacing: GridSize.gap) {
                    ForEach(historicalItems, id: \.url) { item in
                        HistoricalTile(item: item)
                            .contextMenu {
                                Button(HistoricalEditsWords.moveBack) { moveHistorical([item.url], back: true) }.disabled(shoot.isDemo)
                            }
                    }
                }
            }
        }
        .help(HistoricalEdits.help)
        .navigationTag("photoshoot.historicalEdits")
    }

    /// FIN2: a tile's "Move to Historical Edits", only in the Finals view.
    @ViewBuilder private func historicalMenuItem(_ url: URL, gone: Bool) -> some View {
        if HistoricalEditsWords.offered(on: side) {
            Button(HistoricalEditsWords.menuItem) {
                retiring = HistoricalEditsWords.targets(checked.menuTargets(url), missing: missing)
            }
            .disabled(shoot.isDemo || listedCopy != nil || gone)
        }
    }

    private var retiringShown: Binding<Bool> { Binding(get: { retiring != nil }, set: { if !$0 { retiring = nil } }) }

    private func loadHistorical() async {
        guard !shoot.isDemo else { return }
        let folder = shoot.folder
        historicalItems = await Task.detached(priority: .utility) { HistoricalEdits.items(in: folder) }.value
    }

    /// Moves exactly the files the user picked, off the main thread; a refusal (a name taken, a shared sidecar) is said and
    /// nothing moves. The Finals watcher sees the change and reads the side again.
    private func moveHistorical(_ files: [URL], back: Bool) {
        retiring = nil
        let (finalsFolder, shootFolder) = (URL(fileURLWithPath: viewedShoot.record.finalsPath, isDirectory: true), shoot.folder)
        Task {
            let failure = await Task.detached(priority: .userInitiated) { () -> String? in
                do {
                    if back {
                        try HistoricalEdits.restore(files, finalsFolder: finalsFolder, shootFolder: shootFolder)
                    } else {
                        try HistoricalEdits.retire(files, finalsFolder: finalsFolder, shootFolder: shootFolder)
                    }
                    return nil
                } catch {
                    return error.localizedDescription
                }
            }.value
            if let failure { editNotice = EditNotice(title: HistoricalEditsWords.notMoved, message: failure) }
            await loadHistorical()
            await reload()
        }
    }

    private func clickCollage(_ url: URL) {
        let event = NSApp.currentEvent
        if EventClicks.isGesture(event) { return }
        focused = true
        selectedVideo = nil
        collageSelection.click(url, count: EventClicks.count(event), photos: &selection)
    }

    /// COL-M4: opens the Collages page, under this photoshoot's persona, on the collage's recipe.
    private func editCollage(_ url: URL) {
        CollageDesk.shared.request = url
        navigator.go(.collages, scope: library.scope(of: shoot))
    }

    private func loadCollages() async {
        guard !shoot.isDemo else { return }
        let folder = shoot.folder
        collageItems = await Task.detached(priority: .utility) { CollageItem.items(in: folder) }.value
        collageSelection.keep(only: collageItems)
        let versions = Set(collageItems.map(\.version))
        collageReads = collageReads.filter { versions.contains($0.key) }
    }

    /// Reads each collage once, one after another, off the main thread; the verdict (not an image, not downloaded, too
    /// large) comes before any decode.
    private func readCollages() async {
        for item in collageItems where collageReads[item.version] == nil {
            if Task.isCancelled { return }
            let result = await CollagePreview.tile(item.url, size: item.size)
            guard !Task.isCancelled else { return }
            collageReads[item.version] = CollageRead(check: result.check, image: result.image)
        }
    }

    private var selectedCollageItem: CollageItem? { collageSelection.selected.flatMap { url in collageItems.first { $0.url == url } } }

    private func collageInfo(_ item: CollageItem) -> some View {
        let state: CollageState = item.notDownloaded ? .read(CollageCheck(verdict: .notDownloaded))
            : collageReads[item.version].map { .read($0.check) } ?? .reading
        let lines = CollageWords.infoLines(name: item.url.lastPathComponent, extension: item.url.pathExtension, size: item.size, state: state)
        return VStack(alignment: .leading, spacing: 8) {
            Text(lines[0]).font(Theme.TypeScale.headline).lineLimit(2).truncationMode(.middle)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(lines.dropFirst().enumerated()), id: \.offset) { Text($0.element) }
            }
            .font(Theme.TypeScale.caption).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
        }
    }

    /// The Videos folder's finished videos, shown (never played) under Collages: a tile each, then a way to the folder in
    /// Finder. The slot is always there, so nothing moves.
    private var videosLine: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text(VideosFolder.folderName).font(Theme.TypeScale.headline)
                Spacer(minLength: 8)
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([VideosFolder.folder(in: shoot.folder)]) }
                    .controlSize(.small)
                    .disabled(shoot.isDemo || !videosFolderThere)
            }
            if videoItems.isEmpty {
                Text(videosFolderThere ? "No finished videos yet. Add them in Finder, or make a reel from checked finals." : "This photoshoot has no Videos folder.")
                    .font(Theme.TypeScale.caption).foregroundStyle(.secondary)
            } else {
                let tile = GridSize.tile(photoSize, gridWidth: gridWidth)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: tile.min, maximum: tile.max), spacing: GridSize.gap, alignment: .top)], alignment: .leading, spacing: GridSize.gap) {
                    ForEach(videoItems) { item in
                        Button {
                            selection.reset()
                            collageSelection.clear()
                            selectedVideo = item.url
                        } label: {
                            VideoTile(item: item, read: videoReads[item.url], selected: selectedVideo == item.url,
                                      hidden: library.hidesVideosInPublicMode(of: shoot))
                        }
                        .buttonStyle(TileButtonStyle())
                    }
                }
            }
        }
        .padding(.top, 6)
        .help(VideosFolder.help)
        .navigationTag("photoshoot.videos")
    }

    private func loadVideos() async {
        guard !shoot.isDemo else { return }
        let folder = shoot.folder
        videoItems = await Task.detached(priority: .utility) { VideoItem.items(in: folder) }.value
        if let selectedVideo, !videoItems.contains(where: { $0.url == selectedVideo }) { self.selectedVideo = nil }
    }

    /// Reads each downloaded video once, one after another, off the main thread; a file iCloud has not downloaded is skipped.
    private func readVideos() async {
        for item in videoItems where !item.notDownloaded && videoReads[item.url] == nil {
            if Task.isCancelled { return }
            videoReads[item.url] = await Task.detached(priority: .utility) { await VideoReader.read(item.url) }.value
        }
    }

    private var selectedVideoItem: VideoItem? { selectedVideo.flatMap { url in videoItems.first { $0.url == url } } }

    private func videoInfo(_ item: VideoItem) -> some View {
        let state: VideoState = item.notDownloaded ? .notDownloaded
            : videoReads[item.url].map { $0.facts.map(VideoState.read) ?? .unavailable } ?? .reading
        let lines = VideoWords.infoLines(name: item.url.lastPathComponent, extension: item.url.pathExtension, size: item.size, state: state)
        return VStack(alignment: .leading, spacing: 8) {
            Text(lines[0]).font(Theme.TypeScale.headline).lineLimit(2).truncationMode(.middle)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(lines.dropFirst().enumerated()), id: \.offset) { Text($0.element) }
            }
            .font(Theme.TypeScale.caption).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
        }
    }


    /// The tile's image: its preview, one the job has just made, or for an example the file itself.
    private func image(for url: URL, key: String) -> URL? {
        previews[key] ?? (job.side == side ? job.made[key] : nil) ?? (shoot.isDemo ? url : nil)
    }

    /// Alpha 49: one fixed slot at the foot of the info column: the offline line. JOBS1: an ingest's and the previews'
    /// progress with Stop show in the top bar's jobs pill; while an ingest runs the slot keeps what the RAW Workbench is.
    private var previewStatus: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let ingest, ingest.running {
                // Alpha 52: what the RAW Workbench is, with its folder.
                RawWorkbenchLine(folder: RawWorkbench.folderToReveal(shoot, places: library.places), compact: true)
            } else if offline {
                Label(PreviewCache.offlineLine, systemImage: PreviewCache.offlineSymbol)
            }
        }
        .font(Theme.TypeScale.caption).foregroundStyle(.secondary).lineLimit(1)
        .frame(maxWidth: .infinity, minHeight: 62, maxHeight: 62, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .help(offline ? PreviewCache.offlineNote : "")
        .navigationTag("photoshoot.previewStatus")
    }

    /// FU1: opened at a photo (a licence on a customer's page, a search hit): its side, every filter off, then
    /// `showReveal` highlights and scrolls to it once it is listed.
    private func takeReveal() {
        guard let reveal = library.takeReveal(for: shoot.id) else { return }
        tab = .photos
        filter = .all
        marksFilter = PhotoMarksFilter()
        cullFilter = CullFilter()
        revealing = reveal
        if side != reveal.side {
            selection = SelectionMemory.app.switchSide(selection, shoot: shoot.id, from: side, to: reveal.side)
            job.stop()
            side = reveal.side
        } else {
            showReveal()
        }
        // BUG1: opened at a photo, the photoshoot starts there.
        trail = PhotoshootTrail(start: trailPlace)
    }

    private func showReveal() {
        guard let revealing, revealing.side == side,
              let url = shown.first(where: { Originals.key($0, in: folder) == revealing.key }) else { return }
        self.revealing = nil
        selection.apply(.highlight, on: url, shown: shown)
        scrolledTo = url
    }

    // MARK: RESUME1: back where it was left

    /// The state saved for the next launch; nil while a restored state is still being put back.
    private var resumeReport: ShootResume? {
        guard resuming == nil else { return nil }
        let photo = originalLoupe?.current ?? selection.highlighted
        return ShootResume(tab: tab, side: side, finalsV1: showingV1, loupe: originalLoupe != nil, photo: photo.map { Originals.key($0, in: folder) },
                           filter: filter, marks: marksFilter, sort: photoSort)
    }

    /// While a restored state waits: what decides whether the side has been listed (empty otherwise, so nothing is
    /// compared on every redraw).
    private var resumeWaiting: [String] {
        guard resuming != nil else { return [] }
        return [listing.map { "\($0)" } ?? "", String(library.picksReady(shoot)), String(offlineFiles.count)] + shown.map(\.path)
    }

    /// Opens the screen in the state it was left in at the last quit (once, at launch), else starts asking for the top
    /// photo in view.
    private func takeResume() {
        guard let resume = ResumeTracker.shared.take(for: shoot.id) else { return anchorResume() }
        tab = resume.tab
        filter = OriginalsFilter.onSwitch(resume.filter, to: resume.side)
        marksFilter = resume.marks
        photoSort = resume.sort
        finalsV1 = resume.finalsV1
        if side != resume.side {
            selection = SelectionMemory.app.switchSide(selection, shoot: shoot.id, from: side, to: resume.side)
            side = resume.side
        }
        resuming = resume
        // BUG1: the place it was left in is where this photoshoot starts, not a step after its first page.
        trail = PhotoshootTrail(start: trailPlace)
        // A side that is never listed (a drive offline with nothing cached) gives up rather than holding the saves.
        resumeGiveUp = Task {
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled, resuming == resume else { return }
            ResumeTracker.log.notice("The grid was not listed in time; the place is not put back")
            resuming = nil
            anchorResume()
        }
        showResume()
    }

    private func anchorResume() {
        ResumeTracker.shared.anchor(photoshoot: shoot.record.id) { [gridTop] in gridTop.anchor }
    }

    /// Once the side is listed: the photo highlighted (and the loupe opened on it), the grid scrolled where it was.
    private func showResume() {
        guard let resuming, resuming.side == side, library.picksReady(shoot), let listing else { return }
        switch listing {
        case let .files(listed, _), let .empty(listed):
            guard Library.pathKey(listed) == Library.pathKey(folder) else { return }
        case let .unreachable(listed):
            guard Library.pathKey(listed) == Library.pathKey(folder), !offlineFiles.isEmpty else { return }
        case .notRecorded: break
        }
        self.resuming = nil
        resumeGiveUp?.cancel()
        let keys = shown.map { Originals.key($0, in: folder) }
        let byKey = Dictionary(zip(keys, shown)) { first, _ in first }
        let landing = resuming.landing(shown: keys)
        if let note = landing.note { ResumeTracker.log.notice("\(note, privacy: .public)") }
        if let key = landing.highlight, let url = byKey[key] {
            selection.apply(.highlight, on: url, shown: shown)
            if landing.loupe, tab == .photos { openLoupe(at: url) }
        }
        if let key = landing.scroll, let url = byKey[key] {
            if landing.atTop { resumeScroll = url } else { scrolledTo = url }
        }
        anchorResume()
    }

    /// Only files still listed (or shown as missing) stay checked after the folder is read again.
    private func keepChecked() {
        let gone = OriginalsFilter.missing(files, in: folder, picks: picks.union(flags))
        selection.keep(files + gone.map { folder.appending(path: $0) })
    }

    /// Alpha 48: the gallery's header, for a photoshoot (GalleryDetail.header): the breadcrumb back to Photoshoots, the
    /// name, its details and galleries, then its tabs at the left and its own buttons at the right, each in a fixed
    /// slot (Show in Finder is dimmed for an example, never removed).
    private func header(_ summary: PhotoshootSummary) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Button("Photoshoots") { navigator.go(.home) }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("This persona's photoshoots (⇧⌘H)")
                Text("/").foregroundStyle(.tertiary)
                Text(summary.name).fontWeight(.semibold).lineLimit(1).truncationMode(.tail)
            }
            .font(.system(size: 12))
            HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(summary.name).font(Theme.TypeScale.pageTitle).lineLimit(1).truncationMode(.tail).help(summary.name)
                HStack(spacing: 6) {
                    Text(summary.details).lineLimit(1)
                    if let backup = backupLine ?? summary.backup {
                        Text("·").foregroundStyle(.tertiary)
                        Text(backup).lineLimit(1)
                    }
                    ForEach(summary.galleries, id: \.id) { gallery in
                        Text("·").foregroundStyle(.tertiary)
                        Button {
                            if let g = library.all.first(where: { $0.id == gallery.id }) {
                                navigator.go(.gallery(g.id, .photos), scope: library.scope(of: g))
                            }
                        } label: {
                            // FBB1: the photoshoot's name is already the title above; the gallery's is in the tooltip.
                            Label(PhotoshootWords.openLinkedGallery, systemImage: "photo.on.rectangle").lineLimit(1)
                        }
                        .buttonStyle(.plain)
                        .fontWeight(.medium)
                        .foregroundStyle(Theme.accent)
                        .help("Open the gallery \(gallery.name)")
                        .navigationTag("photoshoot.gallery")
                    }
                }
                .font(Theme.TypeScale.body)
                .foregroundStyle(.secondary)
                // 208-D2: on every view the folder path sits here, under the title and subtitle.
                if let path = listedPath {
                    Text(path).font(Theme.TypeScale.caption).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // 208-D4: the view's name opposite the photoshoot's title, in the RGB glitch split when that option is on.
            if let viewTitle = stageHeader.viewTitle {
                GlitchTitle(title: viewTitle, size: 24, glitched: true, weight: .semibold)
                    .foregroundStyle(.primary.opacity(0.9))
                    .fixedSize()
                    .padding(.trailing, 2)
                    .accessibilityAddTraits(.isHeader)
                    .navigationTag("photoshoot.viewTitle")
            }
            }
            backupSlot
            // One row, or two when the window is too narrow: never wider than the page.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { headerTabs; Spacer(minLength: 8); headerActions }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) { headerTabs }
                    HStack(spacing: 10) { headerActions }
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 16)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.bar)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.hairline).frame(height: 1) }
    }

    private var finalsSectionCounts: [FinalsSection: Int] {
        [.finals: finalsStatus.count, .historical: historicalItems.count, .collages: collageItems.count, .videos: videoItems.count]
    }

    @ViewBuilder private var headerTabs: some View {
        PillTabs(items: PhotoshootTab.allCases, selection: $tab, label: \.rawValue,
                 help: { $0 == .photos ? "The photoshoot's originals and finals" : "The photoshoot's settings: its folders, Lightroom catalog and featured image" },
                 symbol: \.symbol, tagPrefix: "photoshoot.tab.")
            .fixedSize()
        // Kept (unseen) under Settings, so both tabs wrap alike and nothing moves between them.
        Group {
            // 208-D3: no Originals / Edits switch (the stage timeline reaches both). On the Finals side the switch is Finals /
            // Historical Edits / Collages / Videos; 212-P2: a photoshoot with V1 and V2 Finals has it too, with V2 / V1 (the
            // only way to V1) beside it.
            if side == .finals {
                FinalsSectionSwitch(selection: $finalsSection, counts: finalsSectionCounts)
                if FinalsVersions.isVersioned(shoot.record) {
                    PhotoshootSideSwitch(side: side, versioned: true, v1: showingV1, showsOriginals: false) { chosen, v1 in
                        switchSide(to: chosen, v1: v1)
                    }
                }
            }
        }
        .opacity(tab == .photos ? 1 : 0)
        .disabled(tab != .photos)
        .accessibilityHidden(tab != .photos)
    }

    private func switchSide(to chosen: PhotoshootSide, v1: Bool) {
        editLanding = false
        guard chosen != side || v1 != finalsV1 else { return }
        finalsV1 = v1
        guard chosen != side else {
            // V2 and V1 name different files: nothing checked carries over.
            selection = GridSelection()
            job.stop()
            return
        }
        selection = SelectionMemory.app.switchSide(selection, shoot: shoot.id, from: side, to: chosen)
        selectedVideo = nil
        collageSelection.clear()
        job.stop()
        marksFilter = PhotoMarksFilter()
        cullFilter = CullFilter()
        filter = OriginalsFilter.onSwitch(filter, to: chosen)
        side = chosen
    }

    // MARK: STAGE1: the stage timeline

    /// A stage's click: chosen, and the closest existing view shown (the Photos tab, its side and filter).
    /// `landing` false: the Edit stage shows its grid and opens nothing (open_view).
    private func chooseStage(_ stage: StageDefinition, landing: Bool = true) {
        selectedStage = stage.id
        if stage.id == "finals" { finalsSection = .finals }
        // 208-F: Import offers no stars, content or Apple score control, so none stays set from another stage.
        if StageHeader(stage: stage.id, side: stage.view.side) == .ingest {
            let plain = PhotoMarksFilter()
            (marksFilter.minRating, marksFilter.ratingMatch, marksFilter.content) = (plain.minRating, plain.ratingMatch, plain.content)
            photoSort = .initial
        }
        let (sideBefore, tabBefore) = (side, tab)
        editLandingNote = nil
        tab = .photos
        switchSide(to: stage.view.side, v1: false)
        filter = OriginalsFilter.onSwitch(stage.view.filter, to: stage.view.side)
        editLanding = landing && stage.id == "edit"
        // A side or tab change closes the loupe once this update is done: the landing then waits for that (onChange, reload).
        if side == sideBefore, tab == tabBefore { landOnEdit() }
    }

    /// EDL1: opens the first culled photo with no edit (else the first culled) in the editor, once the originals are listed.
    private func landOnEdit() {
        guard editLanding, side == .originals, tab == .photos, listedCopy == nil, listedHere else { return }
        editLanding = false
        let keys = shownKeys
        let culled = PhotoshootStages.culledKeys(keys, ratings: ratings, rejected: flags, picked: library.picks(.picked, of: shoot))
        guard let key = EditLanding.target(culled: culled, edited: developed?.edited ?? []),
              let url = shown.first(where: { Originals.key($0, in: folder) == key }) else {
            editLandingNote = EditLanding.note(culledTotal: stageFacts.culled)
            return
        }
        selection.apply(.highlight, on: url, shown: shown)
        openLoupe(at: url)
        landed = originalLoupe != nil
    }

    // MARK: TOOLS2: Artemis's open_view

    /// Goes to the stage asked for, then, once its photos are listed, to the photo. Looks again every tenth of a second
    /// (each step lands after the page has settled: a change of side or tab closes a loupe opened with it) and gives up
    /// after ten seconds, on a side that can't be listed. Ends early when the screen goes or a newer ask comes.
    private func takeViewAsk() async {
        guard let ask = library.viewAsk, ask.shoot == shoot.id, let stage = PhotoshootStages.stage(ask.stage) else { return }
        defer { if library.viewAsk?.id == ask.id { library.viewAsk = nil } }
        if resuming != nil {
            resuming = nil
            resumeGiveUp?.cancel()
            anchorResume()
        }
        originalLoupe = nil
        collageSelection.close()
        try? await Task.sleep(for: .milliseconds(50))
        guard !Task.isCancelled else { return }
        chooseStage(stage, landing: ask.landsOnEdit)
        guard !ask.landsOnEdit else { return }
        marksFilter = PhotoMarksFilter()
        cullFilter = CullFilter()
        for _ in 0..<100 {
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled, side == stage.view.side, tab == .photos else { return }
            if showViewAsk(ask) { return }
        }
    }

    /// True once there is nothing more to do.
    private func showViewAsk(_ ask: ShootViewAsk) -> Bool {
        guard listedHere, library.picksReady(shoot) else { return false }
        // The editor's pictures and session need the grid's engine, which the first listing makes.
        guard ask.mode == .grid || finals || shoot.isDemo || offline || developed != nil else { return false }
        let wanted = ask.filter(rejected: flags)
        guard filter == wanted else { filter = wanted; return false }
        if ask.key == nil, ask.mode == .decision {
            startDecisionMode()
            decidingShown = deciding
            return deciding
        }
        guard let key = ask.key else { return true }
        guard let url = shown.first(where: { Originals.key($0, in: folder) == key }) else { return false }
        selection.apply(.highlight, on: url, shown: shown)
        scrolledTo = url
        if ask.mode == .decision {
            guard canDecide else { return false }
            (deciding, decidingShown) = (true, true)
        }
        if ask.mode != .grid { openLoupe(at: url) }
        return true
    }

    // MARK: BUG1: Back inside the photoshoot

    private var trailPlace: PhotoshootTrail.Place {
        let overlay: PhotoshootTrail.Overlay = originalLoupe == nil || tab != .photos ? .none
            : deciding ? .decision : landed ? .editLanding : .loupe
        return PhotoshootTrail.Place(page: PhotoshootTrail.Page(stage: selectedStage, tab: tab, side: side), overlay: overlay)
    }

    private func publishInnerBack() {
        guard case .photoshoot = navigator.current, let destination = trail.destination else {
            if navigator.inner?.owner == trailOwner { navigator.inner = nil }
            return
        }
        let title = destination.page.stage.flatMap(PhotoshootStages.stage)?.label ?? destination.page.tab.rawValue
        navigator.inner = Navigator.InnerBack(owner: trailOwner, screen: navigator.current, title: title, step: stepBack)
    }

    /// Back to the place before, inside this photoshoot: the overlay closed, then that page's stage, tab and side.
    private func stepBack() {
        guard let place = trail.back() else { return }
        if originalLoupe != nil { originalLoupe = nil; focused = true }
        collageSelection.close()
        guard place.page != trailPlace.page else { return }
        editLandingNote = nil
        selectedStage = place.page.stage
        tab = place.page.tab
        switchSide(to: place.page.side, v1: finalsV1)
        if let stage = place.page.stage.flatMap(PhotoshootStages.stage), stage.view.side == side {
            filter = OriginalsFilter.onSwitch(stage.view.filter, to: side)
        }
    }

    private var listedHere: Bool {
        switch listing {
        case let .files(listed, _), let .empty(listed), let .unreachable(listed): Library.pathKey(listed) == Library.pathKey(folder)
        case .notRecorded: true
        case nil: false
        }
    }

    private var stageFacts: PhotoshootFacts {
        let rejected = library.flags(of: shoot)
        let picked = library.picks(.picked, of: shoot)
        let ratings = library.ratings(.originals, of: shoot)
        return PhotoshootFacts(
            verified: stageCounts.verified, ingesting: ingest?.running == true, originals: stageCounts.keys.count,
            undecided: PhotoshootStages.undecided(stageCounts.keys, ratings: ratings, rejected: rejected, picked: picked),
            culled: PhotoshootStages.culled(stageCounts.keys, ratings: ratings, rejected: rejected, picked: picked),
            editedCulled: PhotoshootStages.culledKeys(stageCounts.keys, ratings: ratings, rejected: rejected, picked: picked)
                .count { developed?.edited.contains($0) == true },
            picked: picked.subtracting(rejected).count,
            uneditedPicks: seen.matching.map { UneditedPicks.keys(picked: picked, matching: $0, rejected: rejected).count } ?? 0,
            finals: finalsStatus.count, outOfDate: FinalsSync.staleCount(finalsStatus, only: nil),
            complete: shoot.record.completedAt != nil, sendingToVault: library.vaultProgress[shoot.id] != nil,
            vault: stageCounts.vault)
    }

    /// The originals' keys and the verified count, read off the main thread; again after each ingest batch.
    private func readStageCounts() async {
        guard !shoot.isDemo else { return }
        let (path, folder) = (PickStage.editing.folder(of: shoot.record), shoot.folder)
        let vaultInput = library.vaultReportInput(shoot)
        stageCounts = await Task.detached(priority: .utility) {
            let originals = URL(fileURLWithPath: path, isDirectory: true)
            let keys = Originals.list(path, skipRejected: true).files.map { Originals.key($0, in: originals) }
            return StageCounts(keys: keys, verified: OriginalsIndex.read(in: folder).count, vault: VaultReport.read(vaultInput).timeline)
        }.value
    }

    /// The listed folder's path as the header shows it, under the title and subtitle.
    private var listedPath: String? {
        listing.flatMap { if case let .files(folder, _) = $0 { PhotoshootPlan.shown(folder) } else { nil } }
    }

    private var showsVaultPage: Bool {
        selectedStage == "vault" && side == PhotoshootStages.stage("vault")?.view.side && !shoot.isDemo
    }

    /// Why Clean Up RAW Workbench (Delete from RAW Workbench on the Vault page) is dimmed, or nil.
    private var cleanUpRefusal: String? {
        shoot.isDemo || shoot.record.photoDumpPath.isEmpty || shoot.record.originalsRelinked
            ? "Clean Up RAW Workbench: this photoshoot has no RAW Workbench copy" : nil
    }

    /// BATCH2: what the header and filter row offer for the stage and side shown.
    private var stageHeader: StageHeader { StageHeader(stage: selectedStage, side: side) }

    @ViewBuilder private var headerActions: some View {
        // BATCH2: not on the Cull stage. 207-B: Finals keeps only Open Finals in Finder; the Vault
        // page has its own two buttons.
        if stageHeader.showsCatalogue {
        // FBB1: always in its place, left of Show in Finder, dimmed with its reason.
        BarIconButton(symbol: LightroomCatalogue.symbol, help: catalogueRefusal ?? LightroomCatalogue.help, enabled: catalogueRefusal == nil) {
            makeCatalogueFolder()
        }
        .navigationTag("photoshoot.lightroom")
        }
        if stageHeader.showsFinder {
        let onFinals = stageHeader == .finals
        let finalsFolder = shoot.record.finalsPath.isEmpty ? nil : URL(fileURLWithPath: shoot.record.finalsPath, isDirectory: true)
        BarIconButton(symbol: "folder",
                      help: shoot.isDemo ? "Not for the example photoshoot"
                          : onFinals ? (finalsFolder == nil ? "This photoshoot has no Finals folder" : "Open Finals in Finder") : "Show \(folderName) in Finder",
                      enabled: !shoot.isDemo && (!onFinals || finalsFolder != nil)) {
            NSWorkspace.shared.activateFileViewerSelecting([onFinals ? (finalsFolder ?? shoot.folder) : shoot.folder])
        }
        .navigationTag("photoshoot.finder")
        }
        if stageHeader.showsCleanUp {
        // Alpha 52: always in its place, dimmed when there is no RAW Workbench copy to clean up.
        BarIconButton(symbol: "externaldrive.badge.checkmark", help: cleanUpRefusal ?? CleanupWords.help, enabled: cleanUpRefusal == nil) {
            cleaningUp = true
        }
        .navigationTag("photoshoot.cleanup")
        }
        // Combined pass G: this photoshoot to the Photography Vault, now; always in its place, dimmed with its reason.
        let vaultRefusal = library.vaultBackupRefusal(shoot, left: vaultLeft, total: vaultTotal)
        if stageHeader.showsBackUp {
        Button { library.startBackup(shoot, only: PhotographyVault.destinationID) } label: {
            Label(VaultBackupWords.button, systemImage: "externaldrive.badge.plus").padding(.horizontal, 2)
        }
        .disabled(vaultRefusal != nil)
        .help(vaultRefusal ?? VaultBackupWords.help)
        .navigationTag("photoshoot.backUpNow")
        }
        // 207-B: the Vault page's two buttons, with his tooltips (a refusal's reason replaces one).
        if stageHeader.showsVaultButtons {
            Button { library.startBackup(shoot, only: PhotographyVault.destinationID) } label: {
                Label(VaultPageButtons.backup, systemImage: "externaldrive.badge.plus").padding(.horizontal, 2)
            }
            .disabled(vaultRefusal != nil)
            .help(vaultRefusal ?? VaultPageButtons.backupHelp)
            .navigationTag("photoshoot.backUpNow")
            Button { cleaningUp = true } label: {
                Label(VaultPageButtons.delete, systemImage: "externaldrive.badge.minus").padding(.horizontal, 2)
            }
            .disabled(cleanUpRefusal != nil)
            .help(cleanUpRefusal ?? VaultPageButtons.deleteHelp)
            .navigationTag("photoshoot.cleanup")
            // 209-V: the two secondary actions that lost their buttons in 208-D5.
            let updateRefusal = library.updateVaultCopyRefusal(shoot)
            Button { runVault(complete: false) } label: {
                Label(VaultPageButtons.update, systemImage: "arrow.triangle.2.circlepath").padding(.horizontal, 2)
            }
            .disabled(updateRefusal != nil)
            .help(updateRefusal ?? VaultPageButtons.updateHelp)
            .navigationTag("photoshoot.updateVaultCopy")
            let notCompleteRefusal = library.markNotCompleteRefusal(shoot)
            Button { askNotComplete = true } label: {
                Label(VaultPageButtons.markNotComplete, systemImage: "arrow.uturn.backward").padding(.horizontal, 2)
            }
            .disabled(notCompleteRefusal != nil)
            .help(notCompleteRefusal ?? VaultPageButtons.markNotCompleteHelp)
            .navigationTag("photoshoot.markNotComplete")
        }
        // BATCH2: the primary slot by stage: the ingest button, Launch Decision Mode on Cull, and on
        // the Finals side Send finals to gallery and Send Finals to Vault in its place.
        Group {
            switch stageHeader.primary {
            case .ingestAnotherCard:
                Button { adding = true } label: {
                    Label(PhotoshootIngestWords.ingestAnotherCard, systemImage: "sdcard").padding(.horizontal, 2)
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(offline && listedCopy == nil)
                .help(offline && listedCopy == nil ? PreviewCache.offlineNote : "Copy originals from a card or any folder into this photoshoot's RAW Workbench folder, checking each copy")
                .navigationTag("photoshoot.add")
            case .launchDecisionMode:
                Button { startDecisionMode() } label: {
                    Label(DecisionMode.launchButton, systemImage: "rectangle.stack").padding(.horizontal, 2)
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(!canDecide)
                .help("Open the loupe in Decision mode where it was left, else on the first undecided original (⇧⌘D)")
                .navigationTag("photoshoot.launchDecisionMode")
            case .none:
                EmptyView()
            case .sendFinals:
                // FIN3: the whole Finals folder to a gallery, asked first.
                let galleryPlan = library.finalsGalleryPlan(shoot, finals: finalsStatus.count)
                let galleryRefusal = galleryPlan.refusal(isDemo: shoot.isDemo)
                Button { sendingToGallery = galleryPlan } label: {
                    Label(FinalsGalleryPlan.button, systemImage: "photo.on.rectangle").padding(.horizontal, 2)
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(galleryRefusal != nil)
                .help(galleryRefusal ?? FinalsGalleryPlan.help)
                .navigationTag("photoshoot.sendFinalsToGallery")
                // Alpha 64: the same send as the info column's button, asked first.
                Button { askSendFinalsToVault() } label: {
                    Label(VaultCopyWords.markCompleteShort, systemImage: "archivebox").padding(.horizontal, 2)
                }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(!canSendFinalsToVault)
                .help(VaultCopyWords.markComplete + " " + VaultCopyWords.help)
                .navigationTag("photoshoot.sendFinalsToVault")
            }
        }
        .sheet(item: $sendingToGallery) { plan in
            FinalsGallerySheet(library: library, shoot: shoot, plan: plan) { gallery in
                navigator.go(.gallery(gallery.id, .photos), scope: library.scope(of: gallery))
            }
        }
        // DK3: the existing Export to Finals on the picks for Final Selection, asking first when some have no edit yet.
        // FIN2: hidden (FinalSelectionExport.offered); the flow stays in place.
        if FinalSelectionExport.offered {
        Button { exportFinalSelection() } label: {
            Label(FinalSelectionExport.button, systemImage: "square.and.arrow.up.on.square").padding(.horizontal, 2)
        }
        .disabled(finalSelectionRefusal != nil)
        .help(finalSelectionRefusal ?? FinalSelectionExport.help)
        .navigationTag("photoshoot.exportFinalSelection")
        .alert(finalSelectionWarning.title, isPresented: Binding(get: { finalSelection?.step == .warning }, set: { if !$0, finalSelection?.step == .warning { finalSelection = nil } })) {
            Button("Cancel", role: .cancel) { finalSelection = nil }
            Button("Proceed") { advanceFinalSelection { $0.proceed() } }
        } message: {
            Text(finalSelectionWarning.detail)
        }
        .alert(FinalSelectionExport.existingQuestion(finalSelection?.edited.count ?? 0),
               isPresented: Binding(get: { finalSelection?.step == .existing }, set: { if !$0, finalSelection?.step == .existing { finalSelection = nil } })) {
            ForEach(ExistingEdits.allCases, id: \.self) { choice in
                Button(choice.label) { advanceFinalSelection { $0.choose(choice) } }
                    .keyboardShortcut(choice == .skip ? .defaultAction : nil)
            }
        } message: {
            Text(FinalSelectionExport.existingDetail)
        }
        }
    }

    private var finalSelectionWarning: (title: String, detail: String) {
        guard let flow = finalSelection else { return ("", "") }
        return FinalSelectionExport.warning(unedited: flow.unedited.count, total: flow.unedited.count + flow.edited.count) ?? ("", "")
    }

    /// DK3: one step of the flow; at its export step the old edits are moved first when Overwrite was chosen.
    private func advanceFinalSelection(_ step: (inout FinalSelectionFlow) -> Void) {
        guard var flow = finalSelection else { return }
        step(&flow)
        guard case let .export(files) = flow.step else {
            finalSelection = flow.step == .done ? nil : flow
            return
        }
        finalSelection = nil
        if flow.retiring, let matching = seen.matching {
            let originalsFolder = URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true)
            let names = FinalSelectionExport.edits(of: flow.edited.map { Originals.key($0, in: originalsFolder) }, matching: matching)
            do {
                try FinalSelectionExport.retire(names, finalsFolder: URL(fileURLWithPath: shoot.record.finalsPath, isDirectory: true), shootFolder: shoot.folder)
            } catch {
                editNotice = EditNotice(title: "Nothing exported", message: (error as? LocalizedError)?.errorDescription ?? "\(error)")
                return
            }
            Task { await loadHistorical() }
        }
        exporting = ExportRequest(files: files)
    }

    private var finalSelectionRefusal: String? {
        if shoot.isDemo { return "Not for the example photoshoot" }
        if offline { return PreviewCache.offlineNote }
        if library.picks(.picked, of: shoot).subtracting(library.flags(of: shoot)).isEmpty { return FinalSelectionExport.nothingPicked }
        if seen.matching == nil { return FinalsMatchWords.unknown }
        return nil
    }

    /// DK3: the unedited warning when any pick has no edit, then the question about picks that have one.
    private func exportFinalSelection() {
        guard let matching = seen.matching else { return }
        let (picked, rejected) = (library.picks(.picked, of: shoot), library.flags(of: shoot))
        let originalsFolder = URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true)
        let files = FinalSelectionExport.files(picked: picked, rejected: rejected, in: originalsFolder) {
            FileManager.default.fileExists(atPath: $0.path)
        }
        guard !files.isEmpty else {
            editNotice = EditNotice(title: "Nothing to export", message: "None of the originals picked for Final Selection is in the RAW Workbench now.")
            return
        }
        let split = FinalSelectionExport.split(files, in: originalsFolder,
                                               unedited: UneditedPicks.keys(picked: picked, matching: matching, rejected: rejected))
        finalSelection = FinalSelectionFlow(unedited: split.unedited, edited: split.edited)
    }

    // MARK: Originals

    /// Alpha 48: the Photos tab, laid out as a gallery's: the switch, filters and action bar fixed at the top, the grid
    /// filling the width under them, and the info panel a narrow fixed column at the right (it took about half the width).
    private var originals: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 12) {
                    Spacer(minLength: 8)
                    // 207-B: on Finals the filters sit at the right, level with the other controls.
                    marksFilters.layoutPriority(1).frame(maxWidth: finals ? .infinity : nil, alignment: .trailing)
                }
                // Slice S6: the Originals | Finals switch moved up beside the tabs; this row keeps the height it had with it.
                .frame(minHeight: Self.switchRowHeight)
                // Alpha 41: the filter row and the action bar are always in their place, disabled with nothing to act on.
                controls
                actionBar
            }
            .padding(.horizontal, Self.gutter)
            .padding(.top, Theme.barGap)
            .padding(.bottom, 12)
            HStack(alignment: .top, spacing: 0) {
                ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if let reading = library.picksReadProblem(of: shoot) {
                            Text(reading).font(Theme.TypeScale.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                        }
                        if let saving = library.picksProblem(of: shoot) {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(saving).font(Theme.TypeScale.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                                Button("OK") { library.dismissPicksProblem(shoot) }.controlSize(.small)
                            }
                        }
                        if let problem {
                            Text(problem).font(Theme.TypeScale.caption).foregroundStyle(.secondary)
                        }
                        if let editLandingNote, shown.isEmpty {
                            Text(editLandingNote).font(Theme.TypeScale.caption).foregroundStyle(.secondary)
                        }
                        if finals, finalsSection != .finals {
                            switch finalsSection {
                            case .historical: historicalSection
                            case .collages: collagesSection
                            case .videos: videosLine
                            case .finals: EmptyView()
                            }
                        } else if let listing, let message = listing.message(for: side), !offline {
                            Text(message).font(Theme.TypeScale.body).foregroundStyle(.secondary)
                        } else if listing == nil {
                            ProgressView().controlSize(.small)
                        } else if shown.isEmpty, cullHints, !cullFilter.chips.isEmpty {
                            Text(CullingHintsRun.shared.analysing.contains(cullShoot?.id ?? "") ? "Looking for culling hints. None of these originals has the chosen hints so far."
                                 : "None of these originals has the chosen hints. They come once LightTable has looked at the originals (after an import, while the Mac is idle, or Analyse This Photoshoot Now on Home).")
                                .font(Theme.TypeScale.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        } else if shown.isEmpty, marksFilter != PhotoMarksFilter() {
                            Text("None of these \(side.title.lowercased()) passes the quality and content filters.")
                                .font(Theme.TypeScale.body).foregroundStyle(.secondary)
                        } else if shown.isEmpty, filter == .notExported {
                            Text(finals ? "Not exported yet is for originals only." : seen.matching == nil ? FinalsMatchWords.unknown : "Every original here is exported.")
                                .font(Theme.TypeScale.body).foregroundStyle(.secondary)
                        } else if shown.isEmpty {
                            Text(filter == .flagged
                                ? (finals ? CheckedAction.finalsCannotFlag : "None of these originals is rejected.")
                                : filter == .all ? "No \(side.title.lowercased()) to show."
                                : "None of these \(side.title.lowercased()) is in \(filter.label(flagged: 0, stage: stage)) yet.")
                                .font(Theme.TypeScale.body).foregroundStyle(.secondary)
                        } else {
                            grid
                        }
                        // Alpha 62: always under the Finals grid, so it never moves.
                        if finals, finalsSection == .finals {
                            if showsWebshop {
                                ChannelsOverviewSection(library: library, shoot: shoot, folder: folder, identify: licensing?.identify).id(shoot.id)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Self.gutter)
                    .padding(.top, 4)
                    .padding(.bottom, 32)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // FU1: a photo opened from elsewhere (a licence, a search hit) is scrolled to once it is highlighted.
                .onChange(of: scrolledTo) { if let url = scrolledTo { proxy.scrollTo(url, anchor: .center) } }
                .onChange(of: resumeScroll) { if let url = resumeScroll { proxy.scrollTo(url, anchor: .top) } }
                // RESUME1: the first tile in view, in the grid's own order (whatever the sort), kept for the next save.
                .scrollPosition(id: Binding(get: { gridTop.url }, set: { url in
                    gridTop.url = url
                    gridTop.key = url.map { Originals.key($0, in: folder) }
                    gridTop.index = url.flatMap(shown.firstIndex(of:))
                }), anchor: .top)
                // RESUME1: the top photo in view is saved once scrolling stops (asked then, never per frame).
                .onScrollPhaseChange { _, phase in if phase == .idle { ResumeTracker.shared.changed() } }
                .onChange(of: arrowedTo) { if let url = arrowedTo { proxy.scrollTo(url) } }
                }
                .task(id: library.reveal) { takeReveal() }
                // V3: the culling hints, read again when the run saves more, when the files change or the switch moves.
                .task(id: [String(cullHints), String(CullingHintsRun.shared.revision), String(files.count), shoot.id.path]) {
                    guard cullHints, let cull = cullShoot else { cullMarks = CullMarks(); return }
                    let cache = CullingHintsRun.shared.cache
                    let marks = await Task.detached(priority: .utility) { CullMarks.read(cull, cache: cache) }.value
                    if !Task.isCancelled { cullMarks = marks }
                }
                // V5: Apple's scores, read only while the Apple score sort is chosen.
                .task(id: [photoSort.rawValue, side.rawValue, String(CullingHintsRun.shared.revision), String(FinalsCaptions.shared.revision),
                           String(files.count), shoot.id.path]) {
                    guard photoSort == .appleScore, listedCopy == nil else { appleScores = [:]; return }
                    let (keys, side, shootFolder) = (files.map { Originals.key($0, in: folder) }, side, shoot.folder)
                    let scores = await Task.detached(priority: .utility) {
                        TasteLog.scores(keys, side: side, shootFolder: shootFolder).mapValues(\.overallScore)
                    }.value
                    if !Task.isCancelled { appleScores = scores }
                }
                // Only while a reveal waits, so the grid's files are not compared on every redraw.
                .onChange(of: revealing == nil ? [] : shown) { showReveal() }
                .onChange(of: resumeWaiting) { showResume() }
                // The info panel's column is always there, so a click never narrows the grid (Shift+Tab hides it, SM1).
                // S4: the divider is the drag handle; its wider hit area is an overlay, so nothing beside it moves.
                if !sidePanels.hidden {
                    Rectangle().fill(Theme.hairline).frame(width: 1)
                        // Leading-aligned: the 9 points reach into the info column, never over the grid's own scroller.
                        .overlay(alignment: .leading) {
                            Color.clear.frame(width: 9).contentShape(Rectangle())
                                .pointerStyle(.columnResize)
                                .accessibilityElement()
                                .accessibilityLabel("Info column width")
                                .accessibilityValue("\(Int(InfoColumnWidth.clamped(CGFloat(infoWidth), window: infoWindowWidth))) points")
                                .accessibilityAdjustableAction { direction in
                                    let step: CGFloat = direction == .increment ? InfoColumnWidth.keyStep : -InfoColumnWidth.keyStep
                                    infoWidth = Double(InfoColumnWidth.clamped(CGFloat(infoWidth) + step, window: infoWindowWidth))
                                }
                                .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                                    .onChanged { drag in
                                        let start = infoDragStart ?? infoWidth
                                        infoDragStart = start
                                        infoWidth = Double(InfoColumnWidth.dragged(from: CGFloat(start), translation: drag.translation.width, window: infoWindowWidth))
                                    }
                                    .onEnded { _ in infoDragStart = nil })
                        }
                        .zIndex(1)
                    VStack(spacing: 0) {
                        // Scrolls when the wrapped rows above leave it too little height (Bulk Edit scrolls itself).
                        if bulkFiles == nil {
                            ScrollView { info }.scrollBounceBehavior(.basedOnSize)
                        } else {
                            info
                            Spacer(minLength: 0)
                        }
                        matchingBlock
                        storageBlock
                        previewStatus
                    }
                    .frame(width: InfoColumnWidth.clamped(CGFloat(infoWidth), window: infoWindowWidth)).frame(maxHeight: .infinity, alignment: .top).background(Theme.bar)
                    .modifier(WindowWidthReader(width: $infoWindowWidth))
                }
            }
        }
        // 207-B: kept here, not on the Historical Edits section, so "Move to Historical Edits" asks from every section.
        .onChange(of: seen.matching) { Task { await loadHistorical() } }
        .alert(HistoricalEditsWords.question(retiring?.count ?? 0), isPresented: retiringShown, presenting: retiring) { files in
            Button(HistoricalEditsWords.move) { moveHistorical(files, back: false) }
            Button("Cancel", role: .cancel) { retiring = nil }
        } message: { _ in
            Text(HistoricalEditsWords.explanation)
        }
    }

    /// The page's side margins, as a gallery's Photos tab has them.
    private static let gutter: CGFloat = 28
    /// Slice S6: the Originals | Finals switch's height (two 24-point halves and its 2-point frame), kept by its old row.
    private static let switchRowHeight: CGFloat = 28
    /// 208-D5: the storage block's title and three lines; fixed, never sized to content (Alpha 66's was the Vault block's).
    /// 78, not 88: with an original selected, the info column had 15 points to spare at 64, so more pushed it past
    /// the window's height and moved Settings in the sidebar (caught by --check-navigation at 88 and at 80).
    private static let vaultBlockHeight: CGFloat = 78

    /// One row, or two when the window is too narrow.
    private var controls: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: density.filterSpacing) { showFilter; filterTools }
            VStack(alignment: .trailing, spacing: 8) {
                HStack(spacing: density.filterSpacing) { showFilter }
                HStack(spacing: density.filterSpacing) { filterTools }
            }
        }
        .densityControl()
        .task(id: sweepKey) { await sweepOnOpen() }
    }

    @ViewBuilder private var showFilter: some View {
        // BATCH4: on Ingest the tabs leave no gap; the count moves left into their place.
        if stageHeader.showsFilterTabs {
        Picker("Show", selection: $filter) {
            ForEach(OriginalsFilter.tabs(side), id: \.self) { Text($0.label(flagged: flags.count, stage: stage)).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        // A fixed width, so switching Originals | Edits (different tabs) moves nothing beside it. BUG1 batch (the user,
        // 2026-12-19): the tabs at their own width at the slot's left, never spread or centred in it.
        .fixedSize()
        // BATCH4: Finals has one tab now, so its slot shrinks to it rather than leave a gap before the count.
        .frame(width: finals ? nil : density.width(480), alignment: .leading)
        .help(finals ? "Show every file in the Finals folder; each one is final"
                     : "Show every original but the rejected ones, the Culled Photoshoot (picks or 3 stars and above), Decide Later (1 and 2 stars, not picked), or only the rejected ones")
        .disabled(files.isEmpty)
        }
        Text(files.isEmpty ? "" : finals ? OriginalsFilter.exportedCount(keptFiles)
             : library.picksReady(shoot) ? OriginalsFilter.count(keptFiles, in: folder, picks: picks, rejected: flags, stage: stage)
             : library.picksReadProblem(of: shoot) == nil ? PhotoshootWords.readingPicks
             : library.picksDownloading(shoot) ? PhotoshootWords.picksDownloading : PhotoshootWords.picksUnreadable)
            .font(Theme.TypeScale.caption).foregroundStyle(.secondary).monospacedDigit()
            .lineLimit(1).truncationMode(.tail)
            // A set ideal width, so the count's words (they differ by side) never decide how the row wraps.
            .frame(minWidth: 0, idealWidth: 130, maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var filterTools: some View {
        updateFinalsButton
        editInMenu
        // The photo size, last and in a fixed slot at the far right, so nothing beside it moves.
        Slider(value: Binding(get: { GridSize.clamped(photoSize) }, set: { photoSize = GridSize.clamped($0) }), in: GridSize.range)
            .labelsHidden()
            .frame(width: 96)
            .controlSize(.small)
            .help("Photo size")
            .accessibilityLabel("Photo size")
    }

    /// SCAN1: what makes the first-open sweep look again: the side, the picks read, the originals listed.
    private var sweepKey: String { "\(side.rawValue)|\(library.picksReady(shoot))|\(files.count)" }

    /// REJ-2: the side's files less the Rejected originals: what is counted and swept.
    private var keptFiles: [URL] { Rejects.visible(files, in: folder, rejected: flags, filter: .all) }

    private func sweepOnOpen() async {
        await RatedForEditingGlue.sweepOnOpen(library: library, shoot: shoot, side: side, keys: keptFiles.map { Originals.key($0, in: folder) },
                                              isCopyOrOffline: offline, undoManager: undoManager)
    }

    /// Alpha 57: quality stars and the content flag filter, in fixed slots at the right of the switch's row, the same
    /// on both sides and always there (dimmed with nothing listed).
    private var marksFilters: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: density.filterSpacing) { marksFilterItems }
            FlowLayout(spacing: 8) { marksFilterItems }
        }
        .densityControl()
        .disabled(files.isEmpty)
        .navigationTag("photoshoot.marksFilters")
    }

    @ViewBuilder private var marksFilterItems: some View {
        HiddenByFilterNote(hidden: PhotoMarksFilter.hiddenCount(total: Rejects.visible(files, in: folder, rejected: flags, filter: filter).count, shown: shown.count)) {
            marksFilter = PhotoMarksFilter()
            cullFilter = CullFilter()
            filter = .all
        }
        if stageHeader.showsMarksFilters {
        RatingFilter(minRating: $marksFilter.minRating, match: $marksFilter.ratingMatch, noun: "quality").frame(width: 210, alignment: .leading)
        Picker("Content", selection: $marksFilter.content) {
            ForEach(PhotoMarksFilter.Content.offered(finals: finals, webshop: showsWebshop), id: \.self) { Text($0.label).tag($0) }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .frame(width: density.width(150))
        .help("Show only images with this content flag, or with none (safe for work). Content flags stay inside LightTable and PhotoBomb.")
        .onChange(of: showsWebshop) { _, shown in if !shown { marksFilter = marksFilter.withoutWebshop() } }
        }
        // DK3: in a fixed slot on both sides; picks for Final Selection are originals, so it is dimmed on Edits.
        // FIN2: hidden (UneditedPicks.offered).
        if UneditedPicks.offered {
            Toggle(UneditedPicks.label(uneditedPicks.count), isOn: $marksFilter.uneditedPicks)
                .toggleStyle(.glitchButton)
                .disabled(finals)
                .help(UneditedPicks.help)
        }
        // SG2: in a fixed slot on both sides; only Finals have suggestions, so it is dimmed on Originals.
        Toggle("Has suggestions", isOn: $marksFilter.hasSuggestions)
            .toggleStyle(.glitchButton)
            .disabled(!finals)
            .help("Show only finals with an analysis suggestion waiting for your answer in Info")
        if stageHeader.showsMarksFilters {
        // V5: off by default and never saved; the score is Apple's generic taste, not a pick.
        Picker("Sort", selection: $photoSort) {
            ForEach(PhotoSort.allCases, id: \.self) { Text($0.label).tag($0) }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .frame(width: density.width(130))
        .help("Order the photos as listed, or by Apple's aesthetics score (generic taste, not yours; photos with no score last)")
        }
        // V3: the culling hint chips, in fixed slots kept on both sides (hidden on Finals, so nothing moves); none at
        // all with Culling Hints off.
        ForEach(CullChip.offered(enabled: cullHintsOn), id: \.self) { chip in
            Toggle(isOn: Binding(get: { cullFilter.chips.contains(chip) },
                                 set: { on in if on { cullFilter.chips.insert(chip) } else { cullFilter.chips.remove(chip) } })) {
                Label(chip.label, systemImage: chip.symbol)
            }
            .toggleStyle(.glitchButton)
            .help(chip.help)
            .opacity(cullHints ? 1 : 0)
            .disabled(!cullHints)
            .accessibilityHidden(!cullHints)
        }
    }

    /// VERSIONS-VIEW-MODE: the version bar's Main / Alt mode for this photoshoot, in memory only (this view is made once
    /// per photoshoot, so the mode lasts through the arrows, the filmstrip and the loupe closing, and goes with the
    /// photoshoot). Off on Finals, the example photoshoot, a temporary copy and offline. Never written to versions.json.
    @State private var versionModeChoice: VersionMode?
    /// Read by the editor at each resolve, so a flip reaches a loupe that is already open.
    @State private var versionModeHolder = VersionModeHolder()

    private var versionModeOffered: Bool { !finals && !shoot.isDemo && listedCopy == nil && !offline }
    private var versionMode: VersionMode? { versionModeOffered ? versionModeChoice : nil }

    /// The holder first, so the editor's next resolve reads the new mode; then the grid's cards redraw (display only).
    private func setVersionMode(_ mode: VersionMode?, refresh: Bool = true) {
        guard versionModeOffered, mode != versionModeChoice else { return }
        versionModeChoice = mode
        versionModeHolder.mode = mode
        guard refresh else { return }
        let refreshed = refreshDeveloped
        Task { await refreshed() }
    }

    private var finalsPlace: FinalsExport.Place {
        FinalsExport.Place(shootFolder: shoot.folder, workingCopy: URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true),
                           photoshoot: shoot.record.id, shootName: shoot.record.name)
    }

    /// The finals Update finals looks at: those of the checked files (finals by name, originals by the final each makes),
    /// or every final when nothing is checked (the highlight does not narrow it).
    private var updateTargets: Set<String>? {
        guard let scope = selection.updateScope else { return nil }
        if finals { return Set(scope.map(\.lastPathComponent)) }
        return Set(finalsStatus.filter { $0.value.original.map(checked.contains) ?? false }.keys)
    }

    /// The originals whose final is out of date, for their tiles' mark.
    private var staleOriginals: Set<URL> {
        Set(finalsStatus.values.filter { $0.state == .stale }.compactMap(\.original))
    }

    /// Alpha 46: the one new control, in a fixed slot left of Edit in…, on both sides; disabled when nothing is out of date.
    private var updateFinalsButton: some View {
        let stale = FinalsSync.staleCount(finalsStatus, only: updateTargets)
        return Button { exporting = ExportRequest(files: [], update: updateTargets) } label: {
            Text("Update finals").frame(width: density.width(92))
        }
        .disabled(shoot.isDemo || offline || stale == 0 || showingV1)
        .help(showingV1 ? "V1's finals are kept as they are; Update finals works on V2" : stale == 0 ? (checked.isEmpty ? "Every final is up to date" : "The checked files' finals are up to date")
                         : "Export again the \(stale) final\(stale == 1 ? "" : "s") out of date, from the original, with the app that holds the edits")
        .navigationTag("photoshoot.updateFinals")
    }

    /// Alpha 41: the one action bar. What its buttons act on (the checked photos, else the highlighted one), Select
    /// Photos, Select All and Clear, then every action, each
    /// in a fixed-width slot that holds the same place on both sides (docs/UI-STABILITY.md).
    private var actionBar: some View {
        // Two rows when the window is too narrow for one.
        ViewThatFits(in: .horizontal) {
            // BATCH4: in the Finals view the remaining buttons move left into the hidden ones' place.
            if CheckedAction.offeredInBar(on: side) {
                HStack(spacing: 8) { selectionControls; Spacer(minLength: 8); actionButtons }
            } else {
                HStack(spacing: 8) { selectionControls; actionButtons; Spacer(minLength: 8) }
            }
            VStack(alignment: .trailing, spacing: 8) {
                HStack(spacing: 8) { selectionControls; Spacer(minLength: 8) }
                HStack(spacing: 8) { actionButtons }
            }
        }
        .controlSize(.small)
    }

    @ViewBuilder private var selectionControls: some View {
        Text(CheckedSet.summary(count: checked.count, hidden: checked.hidden(shown: shown), highlighted: !actionFiles.isEmpty))
            .font(Theme.TypeScale.caption).foregroundStyle(actionFiles.isEmpty ? .tertiary : .secondary).monospacedDigit()
            .lineLimit(1).truncationMode(.tail)
            .frame(minWidth: 0, maxWidth: 150, alignment: .leading).layoutPriority(-1)
        // Click model: Select Photos starts multi-selection (Done leaves it); Select All and Clear show only in it,
        // in a slot of their own so nothing else moves.
        Button(selection.selecting ? "Done" : "Select Photos") {
            focused = true
            if selection.selecting {
                selection.finishSelecting()
            } else {
                selectedVideo = nil
                collageSelection.clear()
                selection.startSelecting()
            }
        }
        .frame(width: 92)
        .help(selection.selecting ? "Leave Select Photos and uncheck everything (Esc)" : "Check several photos to act on them together")
        .navigationTag("photoshoot.select")
        Group {
            if selection.selecting {
                HStack(spacing: 8) {
                    Button("Select All") { checkAll() }
                        .disabled(shown.isEmpty || Set(shown).isSubset(of: checked.files))
                        .help("Check every \(side.title.lowercased().dropLast()) shown (⌘A)")
                    Button("Clear") { clearChecked() }
                        .disabled(checked.isEmpty)
                        .help("Clear selection: uncheck every \(side.title.lowercased().dropLast())")
                        .navigationTag("photoshoot.clear")
                }
            }
        }
        .frame(width: 128, alignment: .leading)
    }

    @ViewBuilder private var actionButtons: some View {
        let keys = actionKeys
        // BATCH4: not in the layout at all in the Finals view, so they leave no gap.
        if CheckedAction.offeredInBar(on: side) {
        ForEach(CheckedAction.allCases, id: \.self) { action in
            Button { act(action, on: keys) } label: { Text(action.label(side)).frame(width: Self.slot[action]) }
                .disabled(!library.picksReady(shoot) || listedCopy != nil || !action.applies(to: keys, side: side, picks: picks, flags: flags, picked: finalPicked))
                .help(action.help(count: keys.count, side: side, checked: !checked.isEmpty))
                .navigationTag(action == .flag ? "photoshoot.flag" : "photoshoot.action")
        }
        }
        // Alpha 48: the checked originals to the Trash, after one confirmation; last, in a slot of its own, dimmed
        // with nothing checked, under Finals and for an example.
        Button(role: .destructive) { askDelete() } label: { Text(PhotoshootWords.delete).frame(width: 48) }
            .disabled(offline || !CheckedDelete.available(side: side, checked: selection.deleteTargets.count, isExample: shoot.isDemo))
            .help(offline ? PreviewCache.offlineNote : finals ? "Delete is for originals only" : checked.isEmpty ? "Use Select Photos and check originals to move them to the Trash"
                         : "Move the checked originals, with their sidecars, to the Trash (asks first)")
            .navigationTag("photoshoot.delete")
        // FIN2: last, in a slot kept on both sides (UI-STABILITY) but shown only in the Finals view.
        let historical = HistoricalEditsWords.offered(on: side)
        Button { retiring = HistoricalEditsWords.targets(actionFiles, missing: missing) } label: {
            Text(HistoricalEditsWords.menuItem).frame(width: 168)
        }
        .disabled(!historical || shoot.isDemo || listedCopy != nil || HistoricalEditsWords.targets(actionFiles, missing: missing).isEmpty)
        .help(HistoricalEditsWords.help)
        .opacity(historical ? 1 : 0)
        .accessibilityHidden(!historical)
        .navigationTag("photoshoot.moveToHistorical")
    }

    private func askDelete() {
        guard !offline, CheckedDelete.available(side: side, checked: selection.deleteTargets.count, isExample: shoot.isDemo) else { return }
        // Alpha 51: a relinked originals location is read only.
        if let refusal = library.deleteRefusal(of: shoot) { editNotice = EditNotice(title: "Nothing was deleted", message: refusal); return }
        let keys = deleteKeys
        Task {
            deleting = await library.deletePlan(keys, of: shoot)
            // Review fix 2.3: picks.json can't be read, so nothing is offered for deletion. Alpha 54: or Delete's own
            // read was overtaken, and it says it is waiting.
            if deleting == nil, let reading = library.deleteProblem(of: shoot) {
                editNotice = EditNotice(title: "Nothing was deleted", message: reading)
            }
        }
    }

    private func runDelete(_ group: BatchDelete.Group) {
        deleting = nil
        Task {
            let outcome = await library.runDelete(group)
            selection.clearChecks()
            let failures = outcome.failures.map { "\($0.path): \($0.reason)" }.joined(separator: "\n")
            editNotice = EditNotice(title: outcome.title, message: outcome.summary + (failures.isEmpty ? "" : "\n" + failures))
            await reload()
        }
    }

    /// Alpha 48: the card's image (FeaturedImage); nil goes back to the default.
    private func useAsFeatured(_ choice: FeaturedImage.Choice?) {
        if let problem = library.setFeatured(choice, of: shoot) {
            editNotice = EditNotice(title: "Couldn't set the featured image", message: problem)
        }
    }

    /// Alpha 42: one fixed slot at the right of the filter row, directly over the action bar's actions (the bar itself
    /// is full at 960 points wide), on both sides; disabled with nothing checked, under Finals and for an example.
    private var editInMenu: some View {
        Menu {
            // Alpha 51 review: LightCraft writes XMP files beside the originals, so not in a relinked location (the
            // Lightroom hand-off and Export to Finals only read them).
            Button("Add Selection to LightCraft") { editInLightCraft() }
                .disabled(!EditIn.available(side: side, checked: actionFiles.count, isExample: shoot.isDemo, relinked: shoot.record.originalsRelinked))
                .help(EditIn.help(side: side, checked: actionFiles.count, isExample: shoot.isDemo, relinked: shoot.record.originalsRelinked))
            Button("Lightroom Classic") { editInLightroom() }
            Divider()
            Button("Export to Finals with LightCraft…") { exporting = ExportRequest(files: checkedOriginals) }
        } label: {
            Text("Edit in…")
        }
        .fixedSize()
        .frame(width: density.width(84), alignment: .trailing)
        .disabled(offline || !EditIn.available(side: side, checked: actionFiles.count, isExample: shoot.isDemo))
        .help(offline ? PreviewCache.offlineNote : EditIn.help(side: side, checked: actionFiles.count, isExample: shoot.isDemo))
        .navigationTag("photoshoot.editIn")
    }

    /// The file picker for a Lightroom catalog. Only the path is kept; the file is never opened. The navigation check
    /// never opens the menu, so never this picker.
    static var chooseCatalog: @MainActor (String?) -> URL? = { current in
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "lrcat") ?? .data]
        panel.directoryURL = current.map { URL(fileURLWithPath: $0).deletingLastPathComponent() }
        panel.message = "Choose the Lightroom catalog this photoshoot belongs to. LightTable keeps only its path and never opens it."
        panel.prompt = "Link"
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// Alpha 47: counts the finals to adopt off the main thread, then asks; nothing is written until confirmed.
    private func planAdoption() {
        let place = finalsPlace, finalsFolder = URL(fileURLWithPath: shoot.record.finalsPath, isDirectory: true)
        Task {
            let (records, newer) = await Task.detached(priority: .userInitiated) {
                (FinalsAdoption.plan(finalsFolder: finalsFolder, workingCopy: place.workingCopy, shootFolder: place.shootFolder),
                 FinalsRecord.read(in: place.shootFolder, finals: finalsFolder).newer)
            }.value
            adoptionNewer = newer
            adoption = records
        }
    }

    private func adopt(_ records: [String: FinalRecord]) {
        adoption = nil
        do {
            try FinalsAdoption.adopt(records, in: shoot.folder, finals: URL(fileURLWithPath: shoot.record.finalsPath, isDirectory: true), photoshoot: shoot.record.id)
        } catch {
            editNotice = EditNotice(title: "Couldn't adopt the finals", message: "\(error.localizedDescription). No final was changed.")
        }
        Task { await reload() }
    }

    private func linkCatalog(_ path: String?) {
        if let problem = library.linkLightroomCatalog(path, of: shoot) {
            editNotice = EditNotice(title: "Couldn't link the Lightroom catalog", message: problem)
        }
    }

    /// The checked originals that are in the working copy now, in the grid's order (a missing pick has no file to edit).
    private var checkedOriginals: [URL] {
        actionFiles.filter { FileManager.default.fileExists(atPath: $0.path) }
            .sorted { Originals.key($0, in: folder).localizedStandardCompare(Originals.key($1, in: folder)) == .orderedAscending }
    }

    /// Opens the checked originals in LightCraft on this photoshoot's own library.
    private func editInLightCraft() {
        let (files, settings, workingCopy) = (checkedOriginals, library.places.lightCraft, folder)
        let lightCraftLibrary = LightCraft.library(in: shoot.folder)
        Task {
            let problem = await LightCraft.edit(files, workingCopy: workingCopy, library: lightCraftLibrary, settings: settings,
                                                running: LightCraft.isRunning(settings.app), relinked: shoot.record.originalsRelinked, runner: LightCraft.runner,
                                                exists: { FileManager.default.fileExists(atPath: $0) })
            editNotice = problem.map { EditNotice(title: "Nothing was added to LightCraft", message: $0) }
        }
    }

    /// Hands the checked originals to Lightroom Classic through the LightTable plugin.
    private func editInLightroom() {
        let record = shoot.record
        let photoshoot = Lightroom.Photoshoot(name: record.name, id: record.id, finals: record.finalsPath, folder: shoot.folder,
                                              catalog: record.lightroomCatalog ?? "")
        let (files, app, workingCopy) = (checkedOriginals, library.places.lightCraft.lightroom, folder)
        Task {
            switch await Lightroom.send(files, workingCopy: workingCopy, photoshoot: photoshoot, pointer: Lightroom.pointer, app: app,
                                        runner: LightCraft.runner, exists: { FileManager.default.fileExists(atPath: $0) }) {
            case let .sent(message): editNotice = EditNotice(title: "Sent to Lightroom Classic", message: message)
            case let .refused(message): editNotice = EditNotice(title: "Couldn't send the files to Lightroom Classic", message: message)
            }
        }
    }

    /// Alpha 51: the relink question, the Lightroom catalog offer and the backup line, apart so the body type-checks.
    private func alpha51(_ content: some View) -> some View {
        alpha52(content)
            .alert(RelinkWords.prompt, isPresented: $askRelink) {
                Button("Link") { library.relinkRequested = shoot.id; tab = .settings }
                Button("Not now", role: .cancel) { library.dismissRelinkOffer(shoot) }
            }
            .alert(catalogOffer.map(LightroomCatalogue.offer) ?? "", isPresented: Binding(get: { catalogOffer != nil }, set: { if !$0 { catalogOffer = nil } }),
                   presenting: catalogOffer) { catalog in
                Button("Link") { linkCatalog(catalog.path); catalogOffer = nil }
                Button("Not now", role: .cancel) { library.dismissCatalogueOffer(catalog); catalogOffer = nil }
            }
            // A catalog made in Catalogue/Lightroom is offered on opening and when LightTable comes back to the front.
            .task { lookForCatalog() }
            // Combined pass G: and when an ingest ends, for Back Up Now's count of what is left.
            .task(id: [library.backupJob(for: shoot)?.running ?? false, library.ingestJob(for: shoot)?.running ?? false]) { await readBackupLine() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                lookForCatalog()
                // Alpha 52 review fix 1: a drive may have gone while LightTable was in the background; check again.
                library.expireCleanupPlans()
            }
    }

    /// Alpha 52: Clean Up RAW Workbench's sheet, its question after the finals, and the File menu's request.
    private func alpha52(_ content: some View) -> some View {
        content
            .sheet(isPresented: $cleaningUp) {
                CleanupSheet(library: library, shoot: shoot, openRelink: { library.relinkRequested = shoot.id; tab = .settings })
            }
            .alert(CleanupWords.prompt, isPresented: $askCleanup) {
                Button(CleanupWords.cleanUp) { library.dismissCleanupOffer(shoot); cleaningUp = true }
                Button(CleanupWords.notNow, role: .cancel) { library.dismissCleanupOffer(shoot) }
            }
            .onChange(of: library.cleanupRequested) { takeCleanupRequest() }
            .task(id: shoot.id) { library.photoshootOnScreen = shoot.id; takeCleanupRequest() }
            .onDisappear { if library.photoshootOnScreen == shoot.id { library.photoshootOnScreen = nil } }
    }

    private func takeCleanupRequest() {
        guard library.cleanupRequested == shoot.id else { return }
        library.cleanupRequested = nil
        cleaningUp = true
    }

    /// Alpha 52: after Export to Finals or Update finals, Clean Up is asked first (once a session, only with finals and
    /// a RAW Workbench copy); the relink question only when it isn't.
    private func offerAfterFinals() async {
        let finalsPath = shoot.record.finalsPath, shoot = shoot
        // Review fix 9: not asked once the workbench is cleaned (cleanedAt, and nothing of it left there).
        let (count, cleaned) = await Task.detached(priority: .utility) { (Originals.list(finalsPath).files.count, Cleanup.alreadyCleaned(shoot)) }.value
        if library.offersCleanup(shoot, finals: count, cleaned: cleaned) { askCleanup = true } else { offerRelink() }
    }

    /// Alpha 51: asked once the finals are all up to date, only when the photoshoot is backed up and not yet relinked.
    private func offerRelink() {
        guard library.offersRelink(shoot), FinalsSync.staleCount(finalsStatus, only: nil) == 0 else { return }
        askRelink = true
    }

    private func readBackupLine() async {
        let shoot = library.photoshoot(shoot.id) ?? shoot
        let vault = library.places.backups.first { $0.id == PhotographyVault.destinationID }
        let counts = shoot.isDemo || vault == nil ? nil
            : await Task.detached(priority: .utility) { vault.flatMap { Backup.counts(of: shoot, destination: $0) } }.value
        vaultLeft = counts.map { $0.total - $0.verified }
        vaultTotal = counts?.total
        guard !shoot.isDemo, let d = library.places.backups.first(where: \.enabled) else { backupLine = nil; return }
        backupLine = await Task.detached(priority: .utility) { Backup.status(of: shoot, destination: d) }.value
    }

    /// FBB1: why the header's catalog button is dimmed, or nil. Linking stays in Settings and in the offer on opening.
    private var catalogueRefusal: String? {
        if shoot.isDemo { return "Not for the example photoshoot" }
        if let linked = shoot.record.lightroomCatalog { return "Linked to \((linked as NSString).lastPathComponent); change it in this photoshoot's Settings" }
        if LightroomCatalogue.folder(for: shoot) == nil { return "This photoshoot has no RAW Workbench folder for a Lightroom catalog" }
        return nil
    }

    /// FBB1: makes Catalogue/Lightroom off the main thread (the folder may be on a drive); refused, with its reason, when
    /// the folder can't be reached. A catalog made there is offered for linking when LightTable comes back to the front.
    private func makeCatalogueFolder() {
        let shoot = shoot
        Task {
            let problem = await Task.detached(priority: .userInitiated) { LightroomCatalogue.make(for: shoot) }.value
            if let problem {
                editNotice = EditNotice(title: "Couldn't make the folder for the Lightroom catalog", message: problem)
            } else if let folder = LightroomCatalogue.folder(for: shoot) {
                editNotice = EditNotice(title: "Ready for the Lightroom catalog", message: LightroomCatalogue.made(for: folder)
                                        + " Make the Lightroom catalog there (File › New Catalog); LightTable then offers to link it.")
            }
        }
    }

    /// Off the main thread: the folder is listed by name in a detached task (review fix 11).
    private func lookForCatalog() {
        guard catalogOffer == nil, !shoot.isDemo else { return }
        let shoot = shoot
        Task {
            let found = await Task.detached(priority: .utility) { LightroomCatalogue.found(for: shoot) }.value
            if catalogOffer == nil { catalogOffer = library.catalogueOffer(for: shoot, found: found) }
        }
    }

    /// Review fix 5 and 11: the backup's own fixed slot in the header: the last notice for this photoshoot with OK, else
    /// empty. JOBS1: a running backup or clean-up shows in the top bar's jobs pill instead; the slot stays empty meanwhile.
    private var backupSlot: some View {
        HStack(spacing: 6) {
            if library.cleanupJob(for: shoot)?.running == true || library.backupJob(for: shoot)?.running == true {
                EmptyView()
            } else if let notice = library.cleanupNotice(for: shoot) {
                Text(notice).lineLimit(1).truncationMode(.middle).help(notice)
                Button("OK") { library.dismissCleanupNotice(shoot) }.buttonStyle(.link)
            } else if let notice = library.backupNotice(for: shoot) {
                Text(notice).lineLimit(1).truncationMode(.middle).help(notice)
                Button("OK") { library.dismissBackupNotice(shoot) }.buttonStyle(.link)
            } else if let swept = library.sweepNotice(for: shoot) {
                Text(RatedForEditing.notice(swept.count)).lineLimit(1).truncationMode(.middle)
                Button(RatedForEditing.undo) { library.undoSweep(in: shoot) }.buttonStyle(.link)
                Button("OK") { library.dismissSweepNotice(shoot) }.buttonStyle(.link)
            }
        }
        .font(Theme.TypeScale.caption).foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, minHeight: 16, maxHeight: 16, alignment: .leading)
    }

    /// PASTE-LOG: a dropped paste, said over the grid or the loupe without blocking; gone after a few seconds or on OK.
    @ViewBuilder private var pasteDropNote: some View {
        if let note = EditCopyPaste.shared.dropNote {
            HStack(spacing: 8) {
                Text(note).lineLimit(2)
                Button("OK") { EditCopyPaste.shared.dismissDropNote() }.buttonStyle(.link)
            }
            .font(Theme.TypeScale.caption)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .padding(.bottom, 24)
            .task(id: note) {
                try? await Task.sleep(for: .seconds(6))
                if EditCopyPaste.shared.dropNote == note { EditCopyPaste.shared.dismissDropNote() }
            }
        }
    }

    private struct EditNotice {
        var title: String
        var message: String
    }

    /// Each action's slot, wide enough for the longer of its two sides' words.
    private static let slot: [CheckedAction: CGFloat] = [.pick: 104, .unpick: 112, .flag: 56, .unflag: 72]

    private var grid: some View {
        let tile = GridSize.tile(photoSize, gridWidth: gridWidth)
        let decode = GridSize.pixelSize(forTile: tile.max)
        let suggested = suggestionsPending
        let shown = shown
        let pass = GridPass(shown: shown, folder: folder, checked: checked, picks: picks, flags: flags, finalPicked: finalPicked, ratings: ratings,
                            content: content, missing: missing, staleOriginals: finals ? [] : staleOriginals)
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: tile.min, maximum: tile.max), spacing: GridSize.gap, alignment: .top)], spacing: GridSize.gap) {
            ForEach(shown, id: \.self) { url in
                let key = Originals.key(url, in: folder)
                let edits = side == .originals ? developed : nil
                // A button, not a tap gesture: alpha 37's harness never saw a tap on a tile land, and a button's click does.
                // VC1e: the version badge lies over the button, not in its label, so its click never reaches the tile.
                let names = edits?.versions[key].map { image in image.ids.compactMap { image.name(of: $0) } } ?? []
                VersionBadgedTile(action: { click(url) }, pictureRatio: Theme.tilePictureRatio, versions: names,
                                  currentVersion: edits?.shownID(key).flatMap { edits?.versions[key]?.name(of: $0) },
                                  shownName: VersionStripWords.shownName(edits?.versions[key], mode: edits?.mode),
                                  cycleVersion: { cycleVersion(url) }) {
                    // Highlight ring always; check circles only in Select Photos mode.
                    OriginalTile(name: url.lastPathComponent, path: key, image: edits?.images[key] ?? image(for: url, key: key),
                                 edited: edits?.owners[key], editedMark: edits?.editMarker(key),
                                 noPreview: job.failed.contains(key) || !job.running, notDownloaded: job.notDownloaded.contains(key), offline: offline,
                                 picked: pass.picks.contains(key), flagged: pass.flags.contains(key),
                                 stale: finals ? finalsStatus[key]?.state == .stale : pass.staleOriginals.contains(url), missing: pass.missing.contains(url),
                                 checked: checked.contains(url), selecting: selection.selecting, highlighted: selection.highlighted == url,
                                 stage: stage, folderTitle: side.title,
                                 quality: pass.ratings[key] ?? 0, content: pass.content[key] ?? [], hidden: publicHidden(key), pixelSize: decode,
                                 unreachableDrive: reachability.unreachableDrive(for: url.path, guard: Self.driveGuard),
                                 versionLabel: finals ? finalVersionNames[key].map(VersionStripWords.finalLabel) : nil,
                                 suggestions: suggested.contains(url),
                                 cull: cullHints ? cullMarks.badges(key) : CullBadges())
                }
                .navigationTag("original")
                .onAppear { job.visible.insert(key) }
                .onDisappear { job.visible.remove(key) }
                // S1: only tiles on screen ask, one render at a time; one scrolled away before its turn is skipped.
                // S1c: none ask while the loupe is open, so its own original is never queued behind the grid's.
                .task(id: originalLoupe == nil ? edits?.wanted[key] : nil) {
                    guard let edits, let target = edits.wanted[key] else { return }
                    await edits.render(key, original: url, to: target)
                }
                .contextMenu {
                    // On every checked file when this one is checked, else on this one alone.
                    let keys = pass.menuKeys(url, key: key)
                    // BATCH4: not offered in the Finals view.
                    if CheckedAction.offered(on: side) {
                        ForEach(CheckedAction.allCases, id: \.self) { action in
                            Button(action.label(side)) { act(action, on: keys) }
                                .disabled(!library.picksReady(shoot) || listedCopy != nil || !action.applies(to: keys, side: side, picks: pass.picks, flags: pass.flags, picked: pass.finalPicked))
                        }
                        Divider()
                    }
                    Menu("Quality") {
                        ForEach(0...5, id: \.self) { stars in
                            Button(stars == 0 ? "No Quality Rating" : String(repeating: "★", count: stars)) { mark(keys, .rating(stars)) }
                        }
                    }
                    .disabled(!library.picksReady(shoot) || listedCopy != nil)
                    Menu("Content") {
                        ForEach(ContentFlag.allCases, id: \.self) { flag in
                            let change = PhotoChange.toggle(flag, names: keys, content: pass.content)
                            Toggle(flag.label, isOn: Binding(get: { change == .content(flag, false) }, set: { _ in mark(keys, change) }))
                        }
                    }
                    .disabled(!library.picksReady(shoot) || listedCopy != nil)
                    Divider()
                    Button(PhotoshootWords.useAsFeatured) { useAsFeatured(finals ? .finals(key) : .originals(key)) }
                        .disabled(shoot.isDemo || pass.missing.contains(url))
                    // S1c: last, so the items above keep their places. S2: opens a final's JPEG on the Finals side too.
                    Divider()
                    Button("Open Photo") { openLoupe(at: url) }
                    // E2: after the items above, so none of them moves; off on the Finals side and for a missing file.
                    Button(ExportWords.menuItem) { askExport(Array(checked.menuTargets(url))) }
                        .disabled(finals || pass.missing.contains(url))
                    // PRE1a: last, so nothing above moves; on the checked photos when this one is checked, else on this one.
                    Button(EditWords.pasteSettings) { pasteSettings(to: Array(checked.menuTargets(url))) }
                        .disabled(!canPasteSettings || pass.missing.contains(url))
                    // HE1: only when the user picks it, asked first. FIN2: only in the Finals view, not on any other side.
                    historicalMenuItem(url, gone: pass.missing.contains(url))
                    // COL-M3: last, so nothing above moves; the checked JPEG finals when this one is checked, else this one.
                    Button(CollageTrayWords.add) { addToCollage(checked.menuTargets(url)) }
                        .disabled(!finals || shoot.isDemo || listedCopy != nil || pass.missing.contains(url) || !CollageFiles.isFinal(url))
                    // LL-b: last, so nothing above moves; two or more checked originals, written beside the first.
                    Button(StackWords.menuItem(.lighten)) { stack(checked.menuTargets(url), mode: .lighten) }
                        .disabled(finals || shoot.isDemo || listedCopy != nil || StackRun.shared.isRunning || !pass.canStack(url))
                    // LL-g: the mean instead of the maximum, written as `<first>-Average.dng`.
                    Button(StackWords.menuItem(.average)) { stack(checked.menuTargets(url), mode: .average) }
                        .disabled(finals || shoot.isDemo || listedCopy != nil || StackRun.shared.isRunning || !pass.canStack(url))
                    // LL-f: last, so nothing above moves; two or more checked originals, in capture-time order.
                    Button(TrailWords.menuItem) { TrailRun.shared.asking = stackable(checked.menuTargets(url)) }
                        .disabled(finals || shoot.isDemo || listedCopy != nil || TrailRun.shared.isRunning || !pass.canStack(url))
                    // LL-e: last, so nothing above moves; Classic Denoise from the rules, on the checked originals or this one.
                    Button(DenoiseRuleWords.apply) { applyDenoiseRule(checked.menuTargets(url)) }
                        .disabled(finals || shoot.isDemo || listedCopy != nil || pass.missing.contains(url) || DenoiseRules.shared.rules.isEmpty)
                    // MATCH1: last, so nothing above moves; this photo is the frame, the other checked photos (or all) match it.
                    Button(MatchFrameWords.menuItem(url.lastPathComponent)) { askMatch(frame: url) }
                        .disabled(!canMatchToFrame || pass.missing.contains(url) || pass.flags.contains(key))
                    // REEL-1: last, so nothing above moves; two or more checked JPEG finals, in the grid's order.
                    Button(ReelWords.menuItem) { askReel(checked.menuTargets(url)) }
                        .disabled(!finals || shoot.isDemo || listedCopy != nil || library.isArchived(shoot) || ReelRun.shared.isRunning || !pass.canReel(url))
                }
                .onHover { inside in
                    if inside { pointer = url } else if pointer == url { pointer = nil }
                }
            }
        }
        // RESUME1: the tiles are what the grid's scroll position names.
        .scrollTargetLayout()
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { gridWidth = $0 }
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(.escape) {
            if photoOnly.isShown { photoOnly.leave()?.apply(); return .handled }
            selection.finishSelecting()
            return .handled
        }
        .onKeyPress(phases: .down) { press in key(press) }
        // ARROWFIX1: the arrows get their own key handler, as the loupe's filmstrip has, on the first press and on a held key.
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow], phases: [.down, .repeat]) { press in
            if photoOnly.isShown { return .handled }
            return ArrowKeyGlue.handle(press.key, modifiers: press.modifiers, selection: &selection, pointer: &pointer, arrowedTo: &arrowedTo,
                                       shown: shown, photoSize: photoSize, gridWidth: gridWidth) ? .handled : .ignored
        }
        .overlay {
            if !photoOnly.bare, let url = photoOnly.shown {
                photoOnlyView(url)
            }
        }
        .onChange(of: photoOnly.shown) {
            compare.reset()
            if !photoOnly.isShown { photoOnlyHeld = PhotoOnlyHeld() }
        }
        // The grid has the keys, so the photo never outlives it (the last photo marked out of the filter, another screen).
        .onDisappear {
            photoOnly.leave()?.apply()
            photoOnlyHeld = PhotoOnlyHeld()
        }
        .onAppear { focused = true }
        #if DEBUG
        .onChange(of: selection.checked.count, initial: true) { _, count in if NavigationCheck.isRunning { NavigationCheck.checkedCount = count } }
        .onChange(of: selection.highlighted, initial: true) { _, url in if NavigationCheck.isRunning { NavigationCheck.highlighted = url?.path } }
        .onChange(of: selection.selecting, initial: true) { _, on in if NavigationCheck.isRunning { NavigationCheck.selecting = on } }
        #endif
    }

    private func key(_ press: KeyPress) -> KeyPress.Result {
        let key = press.characters.lowercased()
        let otherModifiers = !press.modifiers.subtracting([.shift, .numericPad]).isEmpty
        // F shows the photo alone, over the grid; while it is up no other key reaches the grid (PhotoOnlyModel).
        if let action = photoOnly.key(key, otherModifiers: otherModifiers, typing: false) {
            if action == .swallow, BeforeAfterModel.isTheKey(key, otherModifiers: otherModifiers, typing: false) { compare.toggle() }
            if action == .zoom { photoOnly.askZoom() }
            if action == .magnifier { UISettings.shared.superLoupe.toggle() }
            // 212-P1: full screen marks the photo on show.
            if action == .mark, let url = photoOnly.shown { _ = markKey(key, on: [Originals.key(url, in: folder)]) }
            if action == .togglePhoto {
                photoOnly.toggle([pointer, inspected].lazy.compactMap { $0 }.first { shown.contains($0) },
                                 windowFullScreen: PhotoOnlyModel.windowFullScreen)?.apply()
            }
            return .handled
        }
        // ARROWS1: with no modifier, the arrows move the selection by one photo (Left, Right) or one row (Up, Down).
        if ArrowKeyGlue.handle(press.key, modifiers: press.modifiers, selection: &selection, pointer: &pointer, arrowedTo: &arrowedTo,
                               shown: shown, photoSize: photoSize, gridWidth: gridWidth) {
            return .handled
        }
        if SidePanels.isToggle(characters: press.characters, shift: press.modifiers.contains(.shift)) {
            sidePanels.toggle()
            return .handled
        }
        if press.modifiers.contains(.command) {
            // PRE1a: ⇧⌘V pastes the copied settings onto the checked photos, else the highlighted one.
            if key == "v", press.modifiers.contains(.shift), canPasteSettings, !actionFiles.isEmpty {
                pasteSettings(to: Array(actionFiles))
                return .handled
            }
            guard key == "a" else { return .ignored }
            checkAll()
            return .handled
        }
        guard press.modifiers.subtracting([.shift, .numericPad]).isEmpty else { return .ignored }
        if markKey(key, on: keyTargets) { return .handled }
        // SM1: the selected photo, else the one under the pointer.
        guard key == " " else { return .ignored }
        openLoupe(at: selection.spaceTarget(pointer: pointer, shown: shown))
        return .handled
    }

    /// P, U, X and 0 to 5 on `targets`; false for any other key.
    private func markKey(_ key: String, on targets: Set<String>) -> Bool {
        switch key {
        // BATCH4: P, U and X do nothing in the Finals view.
        case LoupeShortcut.pick.key where !finals: act(.pick, on: targets)
        case LoupeShortcut.unpick.key where !finals: act(.unpick, on: targets)
        // Decision mode: X rejects, and X again un-rejects.
        case LoupeShortcut.flag.key where !finals: act(CheckedAction.flagToggle(targets, flags: flags), on: targets)
        // Alpha 57: 0 to 5 give quality stars, as in a gallery.
        case "0", "1", "2", "3", "4", "5": mark(targets, .rating(Int(key) ?? 0))
        default: return false
        }
        return true
    }

    /// Slice B: the switch was flipped while a loupe was open, so the grid's engine is not the one chosen any more.
    private var engineMoved: Bool { developed.map { $0.engine.key != EngineChoice.key(cli: library.places.lightCraft.cli) } ?? false }

    private func openLoupe(at url: URL?) {
        // A new loupe starts on the engine chosen now: the pictures and the editor are built from the same one.
        if engineMoved, !finals {
            developed = DevelopedOriginals(engine: EngineChoice.engine(cli: library.places.lightCraft.cli))
            let versions = gridVersions
            Task { await developed?.refresh(shown.map { (Originals.key($0, in: folder), $0) }, in: PreviewCache.folder(for: shoot), versions: versions) }
        }
        originalLoupe = OriginalLoupeModel.open(shown: shown, pointer: url, inspected: inspected, folder: folder)
        // S2: a final is a finished JPEG, never edited here: no editor, no developed previews, its own file is drawn.
        loupeEditor = originalLoupe == nil || shoot.isDemo || finals ? nil
            : Self.editor(cli: library.places.lightCraft.cli, history: historyLocator, version: versionLookup.resolver)
        // A save changes a sidecar: the developed previews read them again (the digest in PreviewKey names the new picture).
        loupeEditor?.onSaved = refreshDeveloped
        // PRE1a: in the loupe, Paste goes to every checked photo when several are checked and the one on screen is among them.
        loupeEditor?.pasteToMany = {
            guard let current = originalLoupe?.current, checked.files.count > 1, checked.contains(current) else { return false }
            pasteSettings(to: Array(checked.files))
            return true
        }
    }

    private var refreshDeveloped: () async -> Void {
        let versions = gridVersions
        return { await developed?.refresh(shown.map { (Originals.key($0, in: folder), $0) }, in: PreviewCache.folder(for: shoot), versions: versions) }
    }

    /// VC1c: this photoshoot's versions, for its originals (the strip, the panel, the grid's cards, the exports).
    /// VERSIONS-VIEW-MODE: with the view mode's holder wherever the mode is offered.
    private var versionLookup: VersionLookup {
        VersionLookup.photoshoot((listedCopy ?? shoot).folder, workingCopy: folder, index: index,
                                 viewMode: versionModeOffered ? versionModeHolder : nil)
    }

    /// The grid's cards follow each original's current version; finals and the example photoshoot have none.
    private var gridVersions: VersionLookup? { finals || shoot.isDemo ? nil : versionLookup }

    /// VC1c: the badge's click: the card shows the next version (its current version, as the loupe's strip sets it).
    /// VERSIONS-VIEW-MODE: the next after the one on screen; a pick the mode would hide turns the mode off.
    private func cycleVersion(_ url: URL) {
        guard let place = versionLookup.place(url) else { return }
        let refresh = refreshDeveloped
        let mode = versionMode
        Task {
            let picked = try? await Task.detached(priority: .userInitiated) { () throws -> String? in
                let image = place.store.image(place.photo)
                let ids = image.ids
                guard let at = ids.firstIndex(of: image.effectiveID(mode)) else { return nil }
                let next = ids[(at + 1) % ids.count]
                try place.store.setCurrent(place.photo, next)
                return next
            }.value
            if let picked { setVersionMode(VersionMode.after(picking: picked, in: mode), refresh: false) }
            await refresh()
        }
    }

    /// RST1: originals of a real photoshoot that can be reached, as Paste Settings.
    private var canResetToOriginal: Bool { !finals && !shoot.isDemo && !offline }

    /// RST1: the Develop menu's photos: the loupe's (the whole selection when it holds several including it), else the
    /// selection, in the grid's order.
    private var resetFiles: [URL] {
        guard tab == .photos else { return [] }
        return resetFiles(from: originalLoupe?.current)
    }

    private func resetFiles(from loupe: URL?) -> [URL] {
        let targets = ResetToOriginal.targets(loupe: loupe, editable: canResetToOriginal, selected: actionFiles)
        return shown.filter(targets.contains)
    }

    /// RST1: each photo back to its Original as its own undo step, saved as the loupe saves it; the previews follow.
    private func resetToOriginal(_ files: [URL]) {
        guard ResetToOriginal.shared.canRun(files) else { return }
        let context = Self.editorContext(cli: library.places.lightCraft.cli, history: historyLocator, version: versionLookup.resolver)
        let refresh = refreshDeveloped
        Task {
            let changed = await ResetToOriginal.shared.reset(files, context: context, sessions: .shared)
            await refresh()
            // ALT-PASTE-TARGET: several photos say which version of each was reset (one is the version on screen).
            if files.count > 1 {
                editNotice = EditNotice(title: EditWords.resetToOriginal, message: EditWords.resetSummary(changed.count, ResetToOriginal.shared.lastVersions))
            }
        }
    }

    /// PRE1a: Paste Settings can go to these photos: originals of a real photoshoot, with something copied.
    private var canPasteSettings: Bool { !finals && !shoot.isDemo && !offline && EditCopyPaste.shared.canPaste && !BatchPaste.shared.isRunning }

    /// The filmstrip's Paste Settings: the one photo being edited takes it as one undo step, as ⇧⌘V does; else a batch.
    private func pasteFromStrip(_ file: URL) {
        let targets = checked.menuTargets(file)
        if targets == [file], loupeEditor?.phase == .editing, let session = loupeEditor?.session, session.original == file {
            Task { _ = try? await EditCopyPaste.shared.paste(into: session) }
        } else {
            pasteSettings(to: Array(targets))
        }
    }

    /// PRE1a: the copied settings onto these photos (only these), in the grid's order, each saved as the loupe saves it.
    private func pasteSettings(to files: [URL]) {
        guard canPasteSettings, let clip = EditCopyPaste.shared.clipboard else { return }
        let ordered = shown.filter(Set(files).contains)
        guard !ordered.isEmpty else { return }
        let context = Self.editorContext(cli: library.places.lightCraft.cli, history: historyLocator, version: versionLookup.resolver)
        let refresh = refreshDeveloped
        Task { await BatchPaste.shared.paste(clip, to: ordered, context: context, saved: refresh) }
    }

    /// MATCH1: originals of a real photoshoot, its own (not a temporary copy), while no paste or match runs.
    private var canMatchToFrame: Bool { !finals && !shoot.isDemo && !offline && listedCopy == nil && !BatchPaste.shared.isRunning }

    /// MATCH1: the other checked photos are matched at once; with none, every photo in the photoshoot, asked first.
    private func askMatch(frame: URL) {
        guard canMatchToFrame else { return }
        let rejected = Set(files.filter { flags.contains(Originals.key($0, in: folder)) })
        let plan = MatchFrame.plan(reference: frame, checked: selection.checked.files, shown: shown, photoshoot: files, rejected: rejected)
        if plan.files.isEmpty {
            editNotice = EditNotice(title: MatchFrameWords.title, message: MatchFrameWords.nothingToMatch)
        } else if plan.asksFirst {
            matchAsk = (frame, plan.files)
        } else {
            matchToFrame(frame, plan.files)
        }
    }

    private func matchToFrame(_ frame: URL, _ files: [URL]) {
        let context = Self.editorContext(cli: library.places.lightCraft.cli, history: historyLocator, version: versionLookup.resolver)
        let refresh = refreshDeveloped
        Task {
            if let problem = await MatchFrame.run(reference: frame, targets: files, context: context, saved: refresh) {
                editNotice = EditNotice(title: MatchFrameWords.title, message: problem)
            }
        }
    }

    /// S3a step 4: the loupe's editing panel, on the CLI set in Settings (its control list asked once). S3b-1: on the
    /// linked-in engine instead when EngineChoice says so (its control list, base values, saved settings and presets).
    private static func editor(cli: String, history: @escaping @Sendable (URL) async -> EditHistoryLocation?,
                               version: @escaping @Sendable (URL) async -> VersionTarget?) -> LoupeEditor {
        LoupeEditor(sessions: .shared, context: editorContext(cli: cli, history: history, version: version), presets: EditPresetPanel(browse: .shared))
    }

    /// HIST2: where an original of this photoshoot keeps its edit history: by its sha256 from originals.json (else its
    /// path, moved under the hash once known), under the photoshoot's id.
    private var historyLocator: @Sendable (URL) async -> EditHistoryLocation? {
        let source = listedCopy ?? shoot
        let (id, shootFolder, workingCopy, known) = (source.record.id, source.folder, folder, index)
        return { original in
            await Task.detached(priority: .userInitiated) {
                let photo = LicencePhoto.identify(original, original: original, workingCopy: workingCopy, shootFolder: shootFolder, index: known)
                return EditHistoryLocation.photoshoot(id, photo: photo)
            }.value
        }
    }

    /// HIST2: the history is kept on the linked-in engine only (the CLI path keeps it in memory, as before).
    private static func editorContext(cli: String, history: @escaping @Sendable (URL) async -> EditHistoryLocation?,
                                      version: @escaping @Sendable (URL) async -> VersionTarget?) -> LoupeEditor.Context {
        .chosen(cli: cli, history: history, version: version,
                confirmLightroom: { await EditPrompt.ask(EditWords.lightroomTitle, EditWords.lightroomMessage, EditWords.lightroomEdit) })
    }

    /// ED1, F over the grid: an original with edits is the engine's render at screen size, its developed preview standing
    /// in (none while that is still to render: the tile's own preview is the unedited look); one without keeps the fast
    /// decode of its file.
    private func photoOnlyView(_ url: URL) -> PhotoOnlyView {
        let key = Originals.key(url, in: folder)
        let source = OriginalLoupeModel.source(on: side, key: key, offline: offline, missing: missing.contains(url), developed: finals ? nil : developed)
        let preview = image(for: url, key: key).flatMap { Thumbnails.cached($0) }
        let engine = developed?.engine
        let document = finals ? nil : developed?.shownDocument(key)
        let grain = finals ? nil : developed?.shownGrain(key)
        let render: ((FitRenderSize.Box) async -> NSImage?)? = engine.map { engine in
            { box in await FullSizePictures.screenSized(url, engine: engine, box: box, document: document, grain: grain) }
        }
        let editedFull: (() async -> NSImage?)? = engine.map { engine in
            { await FullSizePictures.load(url, engine: engine, document: document, grain: grain) }
        }
        let (asks, hidden, bare) = (photoOnly.zoomAsks, publicHidden(key), photoOnly.bare)
        switch source {
        case let .developed(developedURL):
            return PhotoOnlyView(file: url, stand: Thumbnails.cached(developedURL), edited: render, compare: $compare, zoomAsks: asks, fullSize: editedFull,
                                 hidden: hidden, bare: bare, held: photoOnlyHeld)
        case .developing:
            return PhotoOnlyView(file: url, stand: nil, edited: render, compare: $compare, zoomAsks: asks, fullSize: editedFull, hidden: hidden, bare: bare,
                                 held: photoOnlyHeld)
        case .original:
            return PhotoOnlyView(file: url, stand: preview, compare: $compare, zoomAsks: asks,
                                 fullSize: { await FullSizePictures.load(url, engine: nil) }, hidden: hidden, bare: bare, held: photoOnlyHeld)
        case .offline, .missing:
            return PhotoOnlyView(file: url, stand: preview, compare: $compare, zoomAsks: asks, hidden: hidden, bare: bare, held: photoOnlyHeld)
        }
    }

    /// The loupe's marks go through `act` and `mark`, the grid's own calls behind the same picksReady guard.
    private func loupe(_ model: OriginalLoupeModel) -> some View {
        let (edits, gone, offline) = (finals ? nil : developed, Set(missing.map { Originals.key($0, in: folder) }), offline)
        let (ratings, notExported, unedited) = (self.ratings, seen.matching?.notExported(side) ?? [], uneditedPicks)
        // Keyed per mark, not on every redraw (PERF-G: keying a big photoshoot's files is not free).
        let listed = { Set((files + missing).map { Originals.key($0, in: folder) }) }
        let shootID = shoot.record.id
        let command: (OriginalLoupeModel.Command, String) -> Void = { change, key in
            // Review fix: a file that left the photoshoot while the loupe was open (a reload, an ingest) takes no mark.
            // BUG-EDITOR-FLAG: the photoshoot's files, never the filtered grid list a mark can take the photo out of.
            guard OriginalLoupeModel.acceptsMark(key: key, listed: listed()) else { return }
            switch change {
            case let .rate(stars): mark([key], .rating(stars))
            case let .apply(action): markAll(action, on: [key])
            case let .content(flag, on): mark([key], .content(flag, on))
            case let .preset(preset): mark([key], .preset(preset))
            case let .print(layer): mark([key], .print(layer))
            }
        }
        return OriginalLoupe(
            model: model, stage: stage,
            source: { key in OriginalLoupeModel.source(on: side, key: key, offline: offline, missing: gone.contains(key), developed: edits) },
            preview: { url, key in image(for: url, key: key) },
            marks: { key in
                OriginalLoupeModel.Marks(picked: picks.contains(key), flagged: flags.contains(key), quality: ratings[key] ?? 0,
                                         content: content[key] ?? [], edited: edits?.owners[key], preset: library.presets(side, of: shoot)[key],
                                         print: library.prints(side, of: shoot)[key])
            },
            command: command,
            keyCommand: { pressed, key in
                // BATCH4: the editor's P, U and X do nothing in the Finals view either.
                if case .apply = pressed, !CheckedAction.offered(on: side) { return }
                let inShoot = listed()
                guard OriginalLoupeModel.acceptsMark(key: key, listed: inShoot) else { return }
                let checked = Set(selection.checked.files.map { Originals.key($0, in: folder) }).intersection(inShoot)
                switch OriginalLoupeModel.markTargets(pressed, current: key, checked: checked,
                                                         noAsk: UISettings.shared.multiFlagNoAsk.contains(shootID), side: side) {
                case let .all(keys): markChecked(pressed, on: keys)
                case let .ask(keys):
                    multiMarkNoAsk = false
                    if case .apply(.flag) = pressed {
                        multiMark = (.apply(CheckedAction.flagToggle(keys, flags: flags)), keys)
                    } else {
                        multiMark = (pressed, keys)
                    }
                case .current: command(pressed, key)
                }
            },
            exportPhoto: { askExport(exportPhotos(from: $0)) },
            resetToOriginal: canResetToOriginal ? { resetToOriginal(resetFiles(from: $0)) } : nil,
            checkedPhotos: selection.checked.files,
            isEdited: { key in edits?.edited.contains(key) ?? false },
            isPicked: { key in picks.contains(key) },
            hasCopies: { key in edits?.versions[key] != nil },
            shownName: { key in VersionStripWords.shownName(edits?.versions[key], mode: edits?.mode) },
            pasteSettings: finals || shoot.isDemo || offline ? nil : { pasteFromStrip($0) },
            matchToFrame: canMatchToFrame ? { askMatch(frame: $0) } : nil,
            stripSelect: { click, url, strip, current in selection.stripClick(click, on: url, shown: strip, current: current) },
            keepSelected: { visible in selection.keepChecked(visible: visible) },
            selectAll: { strip in selection.checkAll(strip) },
            stripFilter: $stripFilter,
            versionMode: versionModeOffered ? Binding(get: { versionMode }, set: { setVersionMode($0) }) : nil,
            filterFacts: { key in
                FilmstripFilter.Facts(picked: picks.contains(key), quality: ratings[key] ?? 0, edited: edits?.edited.contains(key) ?? false,
                                      notExported: notExported.contains(key), uneditedPick: unedited.contains(key),
                                      undecided: !finals && !library.decisionMarks(key, of: shoot)
                                          .isDecided(picked: library.picks(.picked, of: shoot).contains(key)))
            },
            offersExport: OriginalLoupeModel.offersExport(on: side), side: side,
            render: { key, original, target in await edits?.render(key, original: original, to: target) },
            fullSize: { file, key in
                await FullSizePictures.load(file, engine: edits?.owners[key] != nil ? edits?.engine : nil, document: edits?.shownDocument(key),
                                            grain: edits?.shownGrain(key))
            },
            shownDocument: { key in edits?.shownDocument(key) },
            shownGrain: { key in edits?.shownGrain(key) },
            publicHidden: { key in publicHidden(key) },
            close: {
                if deciding, !decidingShown, let key = originalLoupe?.currentKey { library.setDecisionPosition(key, in: shoot) }
                originalLoupe = nil
                focused = true
                if engineMoved, !finals { Task { await reload() } }
            },
            // The panel's pictures share the developed previews' engine, ahead of them in its one CLI slot.
            editor: edits == nil ? nil : loupeEditor, engine: edits?.engine, photoshootName: library.summary(of: shoot).name,
            licensing: licensing, versions: gridVersions, cropHints: cropHints, decision: deciding ? decisionHooks : nil)
        .alert(MultiFlag.title(count: multiMark?.keys.count ?? 0), isPresented: Binding(get: { multiMark != nil }, set: { if !$0 { multiMark = nil } }),
               presenting: multiMark) { asked in
            Button(MultiFlag.label(asked.command, side: side)) {
                if multiMarkNoAsk { UISettings.shared.multiFlagNoAsk = MultiFlag.remembering(shoot.record.id, in: UISettings.shared.multiFlagNoAsk) }
                markChecked(asked.command, on: asked.keys)
            }
            // The toggle belongs on a view inside the dialog; on the loupe it would never show.
            Button(MultiFlag.cancel, role: .cancel) {}
                .dialogSuppressionToggle(Text(MultiFlag.dontAsk), isSuppressed: $multiMarkNoAsk)
        } message: { asked in
            Text(MultiFlag.message(label: MultiFlag.label(asked.command, side: side), count: asked.keys.count))
        }
        // REJ-2: a photo Rejected while the loupe is open leaves its strip at once (the Rejected filter keeps them all).
        .onChange(of: filter == .flagged ? [] : flags, initial: true) { _, rejected in model.sync(rejected: rejected) }
    }

    // MARK: Decision mode

    private var shownKeys: [String] { shown.map { Originals.key($0, in: folder) } }

    /// Originals only, with picks.json read, outside a temporary copy and the example photoshoot, and something shown.
    private var canDecide: Bool {
        tab == .photos && !finals && listedCopy == nil && !shoot.isDemo && library.picksReady(shoot) && !files.isEmpty && !deciding
    }

    /// Opens the loupe in decision mode where it was left, else on the first undecided original, in the grid's order.
    private func startDecisionMode() {
        let (library, shoot, folder) = (library, shoot, folder)
        guard canDecide, let start = DecisionMode.start(shownKeys, last: library.decisionPosition(of: shoot),
                                                         marks: { library.decisionMarks($0, of: shoot) },
                                                         picked: { library.picks(.picked, of: shoot).contains($0) }),
              let url = shown.first(where: { Originals.key($0, in: folder) == start }) else { return }
        deciding = true
        openLoupe(at: url)
    }

    /// REJ-2: progress and the next photo go by the loupe's list as it opened, so a Rejected photo (gone from the grid)
    /// still counts as decided and an undo finds it there again.
    private var decisionHooks: DecisionHooks {
        let (library, shoot, keys, undoManager) = (library, shoot, originalLoupe?.keys ?? shownKeys, undoManager)
        let listed = Set((files + missing).map { Originals.key($0, in: folder) }).union(flags)
        let marks = { (key: String) in library.decisionMarks(key, of: shoot) }
        let picked = { (key: String) in library.picks(.picked, of: shoot).contains(key) }
        let matched = seen.matching?.matched ?? [:]
        return DecisionHooks(
            progress: DecisionMode.progress(keys, marks: marks, picked: picked),
            marks: marks,
            picked: picked,
            decide: { action, current, targets in
                // A photo that left the list while the loupe was open takes no decision, as with every other mark.
                let taken = DecisionMode.taken(targets, photoshoot: listed)
                guard !taken.isEmpty else { return }
                let finals = Dictionary(taken.map { key in
                    let photo = FinalsMatching.photo(key)
                    return (key, Set(matched.filter { FinalsMatching.photo($0.value) == photo }.keys))
                }, uniquingKeysWith: { first, _ in first })
                DecisionGlue.decide(action, keys: taken, shoot: shoot, library: library, undoManager: undoManager, finals: finals)
                let resume = action.movesOn ? DecisionMode.next(after: current, in: keys, marks: marks, picked: picked) : nil
                library.setDecisionPosition(resume ?? current, in: shoot)
            })
    }

    /// V6: the crop tool's hints for an original: the subject from its V3 record when there is one, the rest (and the
    /// horizon, which V3 does not keep) read from its thumbnail on demand.
    private var cropHints: ((URL) async -> CropSuggestion.Hints?)? {
        guard !finals, let cull = cullShoot else { return nil }
        let folder = folder
        return CropSuggestion.offered { url in
            let key = Originals.key(url, in: folder)
            return await Task.detached(priority: .userInitiated) {
                let row = OriginalsIndex.read(in: cull.folder).values.first { $0.path == key && $0.removed == nil }
                let record = row.flatMap { (ShootAnalysis.load(cull.analysisFile) ?? ShootAnalysis()).original(RawIdentity(name: $0.name, captured: $0.captured)) }
                return await CropSuggestion.hints(url, record: record)
            }.value
        }
    }

    /// LIC1a: licensing for the loupe's Photo panel. A photo is known by its original's hash in originals.json: on the
    /// originals side the photo itself, on the finals side the original the final was made from, when found.
    private var licensing: PhotoLicensing? {
        guard !shoot.isDemo else { return nil }
        let originals = side == .originals
        let (statuses, known, folder) = (finalsStatus, originals ? index : [:], folder)
        let source = originals ? (listedCopy ?? shoot) : shoot
        let shootFolder = source.folder
        let workingCopy = originals ? folder : URL(fileURLWithPath: shoot.record.photoDumpPath, isDirectory: true)
        let library = library
        let shoot = shoot
        let versionsFolder = (listedCopy ?? shoot).folder
        let viewMode = versionModeOffered ? versionModeHolder : nil
        let links = LicenceLinks(shoot: LicenceLink.Shoot(folder: shootFolder, workingCopy: workingCopy, finalsFolders: FinalsVersions.folders(of: shoot.record)),
                                 photoshoot: shoot.record.id, index: known)
        let contents = library.licences
        var licensing = PhotoLicensing(contents: contents, clients: library.allClients, identify: { file in
            // LNK1: the photo's linked group (the RAW, its camera JPEG and every final made from it) shares its licences;
            // LNK6: a final linked by hand, its original's.
            contents.linked(await Task.detached(priority: .utility) { links.group(file) }.value.photo)
        }, apply: { await library.changeLicences($0, exclusivity: $1) }, channels: { file, photo in
            // EX1: channel records are kept per final; LNK2: a photo's are those of every final of its linked group.
            let records = library.channels(of: shoot)
            let finalsFolder = shoot.record.finalsPath.isEmpty ? nil : URL(fileURLWithPath: shoot.record.finalsPath, isDirectory: true)
            let linked = LicenceLink.channels(of: photo, records: records, finalsFolder: finalsFolder)
            guard linked.isEmpty else { return linked }
            guard originals else { return records[Originals.key(file, in: folder)] ?? [] }
            let path = file.standardizedFileURL.path
            return statuses.filter { $0.value.original?.standardizedFileURL.path == path }.keys.sorted().flatMap { records[$0] ?? [] }
        }, list: SalesChannel.list(), documents: { library.documents(for: $0) }, versions: { file, photo in
            // VC1d: an original shows its version on screen (VERSIONS-VIEW-MODE: the view mode's); a final, the version
            // it was made from.
            guard let store = try? VersionStore.forPhotoshoot(versionsFolder) else { return nil }
            let image = store.image(photo)
            return LicenceVersions(image: image, shown: originals ? image.effectiveID(viewMode?.mode) : statuses[file.lastPathComponent]?.version ?? VersionFile.mainID)
        }, editions: PhotoEditions(contents: library.editions, apply: { await library.changeEditions($0) }, limited: { file in
            // EDN1b: Limited edition is ticked per final; an original is limited when a final made from it is.
            let webshop = library.webshop(of: shoot)
            guard originals else { return webshop[Originals.key(file, in: folder)]?.rights.limited == true }
            let path = file.standardizedFileURL.path
            return statuses.contains { $0.value.original?.standardizedFileURL.path == path && webshop[$0.key]?.rights.limited == true }
        }, list: SalesChannel.list(), allocations: { file in
            // EDN1c: allocations are kept per final, as Limited edition is; an original takes the largest per channel.
            let records = library.channels(of: shoot)
            let path = file.standardizedFileURL.path
            let keys = originals ? statuses.filter { $0.value.original?.standardizedFileURL.path == path }.keys.sorted()
                                 : [Originals.key(file, in: folder)]
            var out: [String: Int] = [:]
            for record in keys.flatMap({ records[$0] ?? [] }) {
                if let channel = record.channel, let cap = record.editionAllocation { out[channel] = max(out[channel] ?? 0, cap) }
            }
            return out
        }))
        licensing.links = links
        return licensing
    }

    /// S3 click model: a click highlights; in Select Photos it checks or unchecks, ⇧-click checks the range; a double-click
    /// on an original opens the loupe (the tile stays a Button, so the click count is read from the current event).
    private func click(_ url: URL) {
        let event = NSApp.currentEvent
        // Combined pass review: a pinch or scroll ending over a tile is not a click.
        if EventClicks.isGesture(event) { return }
        focused = true
        selectedVideo = nil
        collageSelection.clear()
        let flags = event?.modifierFlags ?? NSEvent.modifierFlags
        let rule = TileClick.resolve(clickCount: EventClicks.count(event), selecting: selection.selecting,
                                     shift: flags.contains(.shift), command: flags.contains(.command))
        selection.apply(rule, on: url, shown: shown)
        if rule == .open { openLoupe(at: url) }
    }

    private func checkAll() {
        focused = true
        selectedVideo = nil
        collageSelection.clear()
        selection.checkAll(shown)
    }

    private func clearChecked() { selection.clearChecks() }

    /// COL-M3: into the collage tray, in the grid's order; a file that has gone is left out.
    private func addToCollage(_ urls: Set<URL>) {
        let files = shown.filter { urls.contains($0) && !missing.contains($0) }
        CollageTray.shared.add(CollageTray.sources(files, photoshoot: shoot.record.id, finalsFolder: folder))
    }

    /// REEL-1: the checked JPEG finals, in the grid's order, for the reel's sheet.
    private func askReel(_ urls: Set<URL>) {
        ReelRun.shared.ask(stackable(urls).filter(CollageFiles.isFinal),
                           place: ReelPlace(shootFolder: shoot.folder, record: shoot.record, isDemo: shoot.isDemo, isArchived: library.isArchived(shoot)))
    }

    /// LL-b: the originals a stack would take, in the grid's order (a file that has gone is left out).
    private func stackable(_ urls: Set<URL>) -> [URL] { shown.filter { urls.contains($0) && !missing.contains($0) } }

    private func stack(_ urls: Set<URL>, mode: StackMode) {
        let files = stackable(urls)
        let index = OriginalsIndex.workingCopy(of: shoot).map { StackRun.Index(shootFolder: shoot.folder, photoshoot: shoot.record.id, workingCopy: $0) }
        Task { await StackRun.shared.start(files, mode: mode, index: index) }
    }

    /// LL-e: Classic Denoise from the rules on these originals (each saved); what was skipped is listed with why.
    private func applyDenoiseRule(_ urls: Set<URL>) {
        let files = stackable(urls)
        guard !files.isEmpty else { return }
        let context = Self.editorContext(cli: library.places.lightCraft.cli, history: historyLocator, version: versionLookup.resolver)
        let rules = DenoiseRules.shared.rules
        let refresh = refreshDeveloped
        Task {
            let summary = await DenoiseRuleApply.apply(to: files, rules: rules, context: context)
            await refresh()
            editNotice = EditNotice(title: DenoiseRuleWords.apply, message: summary.text)
        }
    }

    /// P, U, X and the stars: the checked files, else the one under the pointer, else the highlighted photo.
    private var keyTargets: Set<String> { Set(selection.keyTargets(pointer: pointer).intersection(shown).map { Originals.key($0, in: folder) }) }

    private func act(_ action: CheckedAction, on names: Set<String>) {
        guard library.picksReady(shoot), listedCopy == nil, action.applies(to: names, side: side, picks: picks, flags: flags, picked: finalPicked) else { return }
        // Alpha 53: the marks change at once; picks.json is written off the main thread. A failure is kept by the library
        // (picksProblem) and shown until dismissed, so a later success never hides it (review fix 4).
        CheckedActionGlue.act(action, on: names, side: side, shoot: shoot, library: library, undoManager: undoManager)
    }

    /// The editor's P, U and X: X rejects, or un-rejects when every one is rejected already.
    private func markAll(_ action: CheckedAction, on names: Set<String>) {
        act(action == .flag ? CheckedAction.flagToggle(names, flags: flags) : action, on: names)
    }

    /// MULTI-FLAG, BATCH5: the editor's key on every checked photo: P, U, X as `markAll`, a star as the grid's star keys.
    private func markChecked(_ command: OriginalLoupeModel.Command, on names: Set<String>) {
        switch command {
        case let .apply(action): markAll(action, on: names)
        case let .rate(stars): mark(names, .rating(stars))
        case .content, .preset, .print: break
        }
    }

    /// Alpha 57: quality stars or a content flag on the files, saved as picks are (a failure is kept as picksProblem).
    private func mark(_ names: Set<String>, _ change: PhotoChange) {
        RatedForEditingGlue.mark(names, change, side: side, shoot: shoot, library: library, ratings: ratings, picks: picks,
                                 isCopy: listedCopy != nil, undoManager: undoManager)
    }

    /// BE2: the photos the Info panel edits together, 2 or more checked in Select Photos; nil keeps the panel as it was.
    private var bulkFiles: Set<URL>? {
        guard selection.selecting, listedCopy == nil, !shoot.isDemo, library.picksReady(shoot), actionFiles.count >= 2 else { return nil }
        return actionFiles
    }

    private func bulkEditor(_ files: Set<URL>) -> some View {
        let (library, shoot, side, folder) = (library, shoot, side, folder)
        // A star key, a flag or an analysis landing while the panel is open shows there when no edit is waiting.
        var marks = Hasher()
        marks.combine(ratings)
        marks.combine(content)
        marks.combine(FinalsCaptions.shared.revision)
        return BulkEditView(marks: marks.finalize()) {
            BulkEditSession(photos: Array(files), in: folder, side: side, shoot: shoot, library: library,
                            analysis: BulkCaptionAdapter(captions: FinalsCaptions.shared))
        }
        .id(files)
    }

    /// The info panel: the last file clicked, read only, with its marks. Its column is always there.
    private var info: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let video = selectedVideoItem {
                videoInfo(video)
            } else if let collage = selectedCollageItem {
                collageInfo(collage)
            } else if let files = bulkFiles {
                ScrollView { bulkEditor(files) }.scrollIndicators(.automatic)
            } else if let url = inspected {
                let key = Originals.key(url, in: folder)
                let entry = index[key]
                Text(url.lastPathComponent).font(Theme.TypeScale.headline).lineLimit(2).truncationMode(.middle)
                Group {
                    Text(key)
                    if let entry {
                        Text(ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file))
                        if let captured = entry.captured { Text("Taken \(captured.replacingOccurrences(of: "T", with: " "))") }
                        if let serial = entry.bodySerial { Text("Camera \(serial)") }
                    }
                    if missing.contains(url) { Text(finals ? "Not in the Finals folder now." : "Not in the RAW Workbench now.") }
                    // Alpha 61: its final, or its original.
                    if let m = seen.matching { Text(finals ? FinalsMatchWords.detail(final: key, m) : FinalsMatchWords.detail(original: key, m)) }
                }
                .font(Theme.TypeScale.caption).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
                Divider()
                Group {
                    Label(picks.contains(key) ? stage.label : "Not \(stage.label.lowercased())", systemImage: stage.mark)
                    if !finals {
                        Label(flags.contains(key) ? PhotoshootPicks.rejectedLabel : "Not rejected", systemImage: "trash")
                    }
                    let quality = ratings[key] ?? 0
                    Label(quality == 0 ? "No quality rating" : "Quality \(quality) of 5", systemImage: "star")
                    let flags = content[key] ?? []
                    Label(flags.isEmpty ? "No content flags" : ContentFlag.labels(flags).joined(separator: ", "), systemImage: "eye.trianglebadge.exclamationmark")
                    if let preset = library.presets(side, of: shoot)[key] {
                        Label("\(EditWords.lastPresetInfo): \(preset.name)", systemImage: "camera.filters")
                    }
                    if selection.selecting {
                        Label(checked.contains(url) ? "Checked" : "Not checked", systemImage: "checkmark.circle")
                    }
                }
                .font(Theme.TypeScale.caption).foregroundStyle(.secondary).labelStyle(.titleAndIcon)
                // LNK4: the photo's licences, as in the editor's Photo panel, with the files they cover.
                if let licensing {
                    Divider()
                    Text("Licensing").font(Theme.TypeScale.caption.weight(.semibold)).foregroundStyle(.secondary)
                    LicensingSection(licensing: licensing, url: url, showsHolder: !(finals && showsWebshop)).id(key)
                }
                if finals, showsWebshop {
                    FinalsLicensingPanel(library: library, shoot: shoot, key: key, url: url, licensing: licensing,
                                         refocusGrid: { focused = true }).id(key)
                }
            } else {
                Text("Click \(finals ? "a final" : "an original") to see its details here.")
                    .font(Theme.TypeScale.caption).foregroundStyle(.tertiary)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.bar)
        .navigationTag("photoshoot.info")
    }
}

/// Reads the Collages tiles, and lists them again when the watcher's look found the folder's files or recipes changed
/// (a modifier of its own for the same reason as AwayWatch).
private struct CollagesWatch: ViewModifier {
    let items: [CollageItem]
    let folder: [[String]?]
    let read: () async -> Void
    let load: () async -> Void

    func body(content: Content) -> some View {
        content
            .task(id: items) { await read() }
            .onChange(of: folder) { Task { await load() } }
    }
}

/// Runs `reload` when the Workbench goes or comes back (a modifier of its own: chained on the screen's body it was too much to type-check).
private struct AwayWatch: ViewModifier {
    let away: Bool
    let reload: () async -> Void

    func body(content: Content) -> some View {
        content.onChange(of: away) { Task { await reload() } }
    }
}

/// Runs `refresh` when the shoot's folder changes, a drive mounts or unmounts, and when the app comes forward.
private struct DriveWatch: ViewModifier {
    let id: String
    let refresh: () async -> Void

    func body(content: Content) -> some View {
        content
            .task(id: id) { await refresh() }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in Task { await refresh() } }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in Task { await refresh() } }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in Task { await refresh() } }
    }
}

/// One file in the photoshoot's grid: its preview (or the file itself) and its name. Alpha 41: the check at the top
/// right is the selection, drawn in the accent; the marks at the top left are data (selected for editing or as final, a
/// pencil or a star; flagged for deletion, a trash can), neutral grey and never a circle that could pass for the check.
private struct OriginalTile: View {
    let name: String
    let path: String
    /// Nil while its preview is not made yet (or can't be).
    let image: URL?
    /// S1: who made the original's edits, for its marker; nil when it has none.
    var edited: EditApp?
    /// FILTER1: the pencil's owner: set only while an edit stands (`edited` stays after a reset and keeps the preview shown).
    var editedMark: EditApp?
    let noPreview: Bool
    /// Review fix: an iCloud placeholder, never read; its preview comes once it is downloaded.
    let notDownloaded: Bool
    /// Alpha 49: the side's folder is offline; this is the cache's preview only.
    let offline: Bool
    let picked: Bool
    let flagged: Bool
    /// Alpha 46: the final is out of date (its original or edits changed since it was exported).
    let stale: Bool
    let missing: Bool
    let checked: Bool
    /// S3 click model: Select Photos is on (check circles show) and this is the highlighted photo (a ring).
    let selecting: Bool
    let highlighted: Bool
    let stage: PickStage
    let folderTitle: String
    /// Alpha 57: quality stars (0 for none) and content flags.
    let quality: Int
    let content: Set<String>
    /// PUBLIC-BLUR: blurred on screen (the picture only; the marks stay readable).
    var hidden = false
    var pixelSize = Thumbnails.pixelSize
    /// Slice 1: the name of the drive holding this photo when it is not connected, else nil.
    var unreachableDrive: String?
    /// VC1c, Finals: "<name> version" when the final was made from a version 2+.
    var versionLabel: String?
    /// SG2: an analysis suggestion waits for his answer in Info.
    var suggestions = false
    /// V3: the culling hints' badges (Originals only; none with Culling Hints off).
    var cull = CullBadges()
    @State private var hovering = false

    var body: some View {
        VStack(spacing: 0) {
            Color.clear
                .aspectRatio(Theme.tilePictureRatio, contentMode: .fit)
                .overlay {
                    Group {
                        if let image {
                            // S1: an edited original's preview stays until its developed one has decoded, never a blank.
                            Thumbnail(url: image, unreadable: missing ? "Missing" : "No preview", keepsShown: edited != nil, pixelSize: pixelSize,
                                      hidden: hidden)
                        } else {
                            Rectangle().fill(Theme.raised.opacity(0.6)).overlay {
                                if missing || noPreview || notDownloaded {
                                    Text(missing ? "Missing" : notDownloaded ? "No preview yet" : "No preview").font(.system(size: 10.5)).foregroundStyle(.tertiary)
                                }
                            }
                        }
                    }
                    .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
                    .padding(Theme.tilePictureInset)
                    .opacity(flagged ? 0.45 : 1)
                }
                .overlay(alignment: .topLeading) {
                    HStack(spacing: 3) {
                        if let unreachableDrive { glassWarning(unreachableDrive) }
                        if picked { mark(stage.mark, stage.label) }
                        if flagged { mark("trash", "Rejected: in the next Batch delete run") }
                        if !content.isEmpty { mark("eye.trianglebadge.exclamationmark", "Content: " + ContentFlag.labels(content).joined(separator: ", ")) }
                        // Last, in the tile's own mark row (an overlay), so nothing else moves.
                        if stale { mark("arrow.triangle.2.circlepath", "Final out of date: its original or edits changed since it was exported") }
                        if offline { mark(PreviewCache.offlineSymbol, PreviewCache.offlineNote) }
                        if let editedMark { mark("pencil", DevelopedOriginals.help(editedMark), tint: Theme.edited) }
                        if let versionLabel { mark("square.stack", versionLabel) }
                        // V3: hints, never verdicts; last in the row so nothing else moves.
                        if cull.soft { mark(CullChip.soft.symbol, "Maybe soft or out of focus (a hint)") }
                        if cull.eyes { mark(CullChip.eyes.symbol, "Someone's eyes may be closed (a hint)") }
                        if let group = cull.similarGroup { mark(CullChip.similar.symbol, "Similar to other originals here (group \(group))") }
                    }
                    .padding(6)
                }
                .overlay(alignment: .bottomTrailing) {
                    if suggestions {
                        Circle().fill(Theme.accent).frame(width: 6, height: 6)
                            .padding(Theme.tilePictureInset + 5)
                            .help("Analysis suggestions are waiting in Info")
                            .accessibilityLabel("Has suggestions")
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if selecting && (checked || hovering) {
                        Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 17, weight: .medium))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(checked ? Color.white : Color.secondary.opacity(0.6), checked ? Theme.accent : Color.clear)
                            .background(Circle().fill(checked ? Theme.accent : Color.clear).padding(2))
                            .padding(6)
                            .accessibilityLabel(checked ? "Checked" : "Not checked")
                    }
                }
            HStack(spacing: 6) {
                if missing {
                    Text("missing").font(.system(size: 10.5, weight: .medium)).foregroundStyle(.secondary)
                }
                // Alpha 57: the row's height is fixed and the name truncates, so stars never move anything else.
                // Decision mode: the rating control's X, left of where the stars sit (a flagged original has none).
                if flagged {
                    Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.reject.opacity(0.85))
                        .help(PhotoshootPicks.rejectedLabel)
                }
                if quality > 0 { Stars(rating: quality, size: 8, colour: .secondary).help("Quality \(quality) of 5") }
                Spacer(minLength: 4)
                Text(name)
                    .font(.system(size: 10.5))
                    .foregroundStyle(hovering || checked ? .secondary : .tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(height: Theme.tileNameRow)
            .padding(.horizontal, 10)
        }
        .background(RoundedRectangle(cornerRadius: Theme.tileCorner, style: .continuous)
            .fill(checked ? Theme.accent.opacity(0.14) : (hovering ? Theme.tileHover : Theme.tile)))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.tileCorner, style: .continuous)
                // SEL-OUTLINE: every checked card outlined, the highlighted one at full strength.
                .strokeBorder(highlighted ? Theme.accent : checked ? Theme.accent.opacity(0.6) : Theme.hairline,
                              lineWidth: checked || highlighted ? 1.5 : 1)
        }
        .contentShape(RoundedRectangle(cornerRadius: Theme.tileCorner, style: .continuous))
        .onHover { hovering = $0 }
        .help(notDownloaded && !missing ? "\(path): \(PreviewCache.notDownloadedNote)" : missing ? "\(path) is \(picked ? stage.label.lowercased() : "rejected") but is not in the \(folderTitle) folder now" : path)
    }

    /// Slice 1: first in the corner row, glassy, for a photo whose drive is not connected.
    private func glassWarning(_ drive: String) -> some View {
        let help = "\(drive) is not connected, so this photo can't be opened"
        return Image(systemName: "exclamationmark.triangle.fill")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(Theme.warning.opacity(0.9))
            .padding(5)
            .background(.ultraThinMaterial, in: Circle())
            .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
            .help(help)
            .accessibilityLabel(help)
    }

    private func mark(_ symbol: String, _ help: String, tint: Color? = nil) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(tint.map(AnyShapeStyle.init) ?? AnyShapeStyle(.secondary))
            .padding(5)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .help(help)
            .accessibilityLabel(help)
    }
}


/// 207-B: the height of the photoshoot's banners and header, read for the stage timeline.
private struct HeaderHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
