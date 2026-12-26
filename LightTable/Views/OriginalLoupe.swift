//
//  OriginalLoupe.swift
//  LightTable
//
//  S1c: one original at a time over the Originals grid, in the gallery loupe's look (Loupe.swift,
//  which is left as it is). Opened with Space or Open Photo; the arrows step through the grid's list as it was when it
//  opened; 0 to 5 give Quality stars, P selects for editing, U removes, X flags for deletion, all through the grid's own
//  calls; Esc, Space and Return close; Delete does nothing. The testable part is OriginalLoupeModel.
//  S3a step 4: the editing panel (EditInspector), shown or hidden with E or the slider button, docks flush at the right
//  between the header and footer at a fixed width and slides in and out; the picture narrows and the right arrow sits
//  left of it. Shown or hidden is a preference (EditPanelPreference): it stays across photos, loupe closes and launches.
//  Esc lets go of a number being typed first, else closes the loupe and leaves the panel's preference alone
//  (OriginalLoupeModel.escape). Stepping saves first and is held only while a conflict waits (LoupeEditor); with
//  the panel open and edits made, the picture is the edit's own render (EditRenderQueue, at editor priority).
//  S3b-2, the linked-in engine only (EditorEngine.draftsAndRegions): drafts while a control moves (EditSession.interacting)
//  and one full render when it stops; zoomed, only the window on screen is rendered at the zoom (renderRegion).
//

import LightTableKit
import SwiftUI

extension LoupeCursor {
    var style: PointerStyle {
        switch self {
        case .zoomIn: .zoomIn
        case .zoomOut: .zoomOut
        case .normal: .default
        }
    }
}

struct OriginalLoupe: View {
    let model: OriginalLoupeModel
    let stage: PickStage
    /// Which picture applies to an original, by key (the grid's developed previews, offline and missing state).
    let source: (String) -> OriginalLoupeModel.Source
    /// The cache's tile preview of an original, the stand-in when nothing better can be read.
    let preview: (URL, String) -> URL?
    let marks: (String) -> OriginalLoupeModel.Marks
    let command: (OriginalLoupeModel.Command, String) -> Void
    /// MULTI-FLAG: a mark from the keyboard (P, U, X, 0 to 5), which with several checked marks them all; nil: `command`.
    var keyCommand: ((OriginalLoupeModel.Command, String) -> Void)?
    /// E2: Export Photo… for one original, from the rail's last icon and the filmstrip's right-click.
    var exportPhoto: (URL) -> Void = { _ in }
    /// RST1: Reset to Original from this photo (the whole selection when it holds several including it), from the
    /// filmstrip's right-click and the Reset button under the Presets; nil where photos are not edited here.
    var resetToOriginal: ((URL) -> Void)?
    /// The shoot's checked photos (its one GridSelection), marked in the filmstrip; ⌘-click and ⇧-click there feed it
    /// through `stripSelect` instead of moving the loupe.
    var checkedPhotos: Set<URL> = []
    /// EDITED1: whether a photo (by key) has a non-default edit in any version, for the filmstrip's icon; a lookup in the
    /// grid's already-read index, never a file read.
    var isEdited: (String) -> Bool = { _ in false }
    /// The photo is selected on this side (P: Selected for editing on Originals, the final pick on Finals), read from the
    /// same picks the P/U keys and the grid use, so the strip's mark follows them at once.
    var isPicked: (String) -> Bool = { _ in false }
    /// Whether a photo (by key) is a main with at least one copy, for the filmstrip's badge.
    var hasCopies: (String) -> Bool = { _ in false }
    /// ALT-TILE-NAME: the shown version's short name on that badge, nil while main is shown.
    var shownName: (String) -> String? = { _ in nil }
    /// The filmstrip's Paste Settings: this photo, or the checked ones when it is among them; nil where not offered.
    var pasteSettings: ((URL) -> Void)?
    /// MATCH1: Match to This Frame with this photo as the frame; nil where not offered.
    var matchToFrame: ((URL) -> Void)?
    /// FILTER1: a click on a strip tile or an arrow, for the shoot's one selection (the `checkedPhotos`): the click, the
    /// photo, the photos the strip shows (in order) and the one on screen. `keepSelected`: the strip's filter changed.
    var stripSelect: (StripClick, URL, [URL], URL) -> Void = { _, _, _, _ in }
    var keepSelected: ([URL]) -> Void = { _ in }
    /// FILMSTRIP-SELECT-ALL: ⌘A, with the photos the strip shows, for the shoot's one selection.
    var selectAll: ([URL]) -> Void = { _ in }
    /// FILTER1: the filmstrip's filter (held by the photoshoot, so it lasts while the shoot's view does) and the facts it
    /// reads for a photo, all from the grid's in-memory state.
    var stripFilter: Binding<FilmstripFilter> = .constant(FilmstripFilter())
    /// VERSIONS-VIEW-MODE: the photoshoot's Main / Alt mode (nil is off), held by the photoshoot so it outlasts this loupe;
    /// the version bar shows and flips it. Nil: no switch (a temporary copy, offline).
    var versionMode: Binding<VersionMode?>?
    var filterFacts: (String) -> FilmstripFilter.Facts = { _ in FilmstripFilter.Facts() }
    /// S2: false for a final (already an export); the controls stay in place, disabled.
    var offersExport = true
    /// S2: the side on screen; a final's pick means "Select as Final" and it cannot be flagged for deletion.
    var side: PhotoshootSide = .originals
    /// Asks DevelopedOriginals for an original's developed preview (one CLI render at a time).
    let render: (String, URL, URL) async -> Void
    /// Click to zoom: the picture at its own size (an edited original's developed look), nil when it can't be had.
    let fullSize: (URL, String) async -> NSImage?
    /// VC1e: the document of the version 2+ a photo shows (by key), for F with the panel shut; nil for version 1.
    var shownDocument: (String) -> String? = { _ in nil }
    /// G1d: the shown version's Film Grain text, drawn with its document.
    var shownGrain: (String) -> String? = { _ in nil }
    /// PUBLIC-BLUR: whether a photo (by key) is blurred on screen: the picture, the filmstrip tile, the Navigator, the
    /// Histogram and Vectorscope, and the photo-only view; the magnifier is not shown over it.
    var publicHidden: (String) -> Bool = { _ in false }
    let close: () -> Void
    /// S3a step 4: the editing panel and the engine its pictures come from; nil where editing is not offered.
    var editor: LoupeEditor?
    var engine: (any EditorEngine)?
    /// The photoshoot's name, for the top bar's second line (layout slice).
    var photoshootName = ""
    /// LIC1a: the Photo panel's licensing (nil for the example photoshoot).
    var licensing: PhotoLicensing?
    /// VC1c: the photoshoot's versions, for the strip over the photo; nil where versions are not offered (finals, the
    /// example photoshoot).
    var versions: VersionLookup?
    /// V6: what Vision found on an original for the crop tool's suggestions; nil where none are offered.
    var cropHints: ((URL) async -> CropSuggestion.Hints?)?
    /// Decision mode: its keys, progress bar and next photo; nil in the plain loupe.
    var decision: DecisionHooks?
    /// V6: the hints for the original the crop tool last opened on (nil inside: none found).
    @State private var framing: (key: String, hints: CropSuggestion.Hints?)?
    @State private var strip = VersionStrip()
    /// EDG1: the picture and filmstrip, or the gallery in their place.
    @State private var centre = EditorCentre()
    /// The filmstrip's Copy Settings, while its sheet asks which groups.
    @State private var stripCopy: (snapshot: EditClipboard, catalogue: ControlCatalogue)?
    /// The photo's own facts for the top bar, read off the main thread for the original on screen.
    @State private var info: (key: String, info: PhotoInfo)?
    @FocusState private var focused: Bool
    /// BATCH3A: the window's undo manager, where decision mode's steps are kept.
    @Environment(\.undoManager) private var undoManager
    /// The control whose number is being typed: the loupe's keys stand back while it is.
    @State private var typing: String?
    @State private var stepping = false
    /// The newest render of the edits for the original on screen, and the queue its pictures come through.
    /// Keyed by the crop tool too: the crop-off picture and the cropped one are never taken for each other. `mask`: the one
    /// drawn in red over it (step 2B); such a picture goes nowhere but the picture area.
    @State private var edited: (key: String, cropTool: Bool, mask: UInt32?, image: NSImage)?
    /// PERF1: each photo's last full render, painted on the first frame of a step back to it while it still applies.
    @State private var lastRenders = LastRenders<NSImage>()
    /// DN2: the photo (key) whose picture with Classic Denoise on has landed, so its badge stops saying "Denoising…".
    @State private var classicShown: String?
    @State private var cropTool = CropToolModel()
    @State private var healTool = HealToolModel()
    @State private var redEyeTool = RedEyeToolModel()
    /// Q1b: the picture area's size, and the box its pictures are made for (FitRenderSize.box at this display's scale), so
    /// they are drawn 1:1. The first box applies at once; a later one (a window drag, a panel, another screen's scale)
    /// once the size has held for FitRenderSize.settle, so a drag asks for one new picture at its end.
    @State private var pictureArea: CGSize = .zero
    @State private var fitBox: FitRenderSize.Box?
    /// The box the source picture on screen was decoded for (Thumbnails.large), so a new box decodes it again.
    @State private var decodedBox: (key: String, box: FitRenderSize.Box)?
    /// The key whose engine render failed: its picture falls back to the source's own.
    @State private var renderFailure = OriginalLoupeModel.RenderFailure()
    @State private var renderQueue: (key: String, queue: EditRenderQueue)?
    /// S3b-2, engines with region renders: zoomed with edits shown, the window on screen rendered at the zoom (its own
    /// queue, so it and the fit picture never supersede each other), drawn over the soft picture where it belongs.
    @State private var regionQueue: (key: String, queue: EditRenderQueue)?
    /// SPEED-DRAG: the zoomed window last asked for, so an edit in it does not wait for it to hold still again.
    @State private var regionAsked: (key: String, region: LoupeZoom.Region)?
    /// UI polish: the bottom bar's message line (the help of the control under the pointer) and the filmstrip's hover.
    @State private var hover = HoverMessage()
    @State private var filmstripHovered = false
    @State private var filmstripDragStart: Double?
    /// FILTER1: the keys that matched when the filter last changed or the loupe opened; nil while the filter is off.
    @State private var stripMatching: Set<String>?
    @State private var tile: (key: String, cropTool: Bool, region: LoupeZoom.Region, revision: Int?, mask: UInt32?, at: PixelRect, image: NSImage)?
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var zoom = LoupeZoom()
    @State private var requests = FullSizeRequests()
    @State private var pictures = FullSizePictures()
    @State private var photoOnly = PhotoOnlyModel()
    /// BA2: before and after, shared with full screen; and the original's large decode once asked for (Thumbnails' cache
    /// keeps only a few, so the one on screen is held here too).
    @State private var compare = BeforeAfterModel()
    @State private var originalPicture: (key: String, image: NSImage)?
    /// The sharp picture for the original on screen, once it has landed, and the size its file says it has.
    @State private var sharp: (id: String, image: NSImage)?
    @State private var fullPixels: CGSize?
    @State private var loadingFull = false
    @State private var fullFailed = false
    @State private var lastDrag = CGSize.zero
    /// The zoom bar's text and whether there is anything to zoom into, published by `zoomable` (which has the geometry).
    @State private var readout = LoupeZoom.Readout()
    /// A Fit or Click 1:1 asked for from the bottom bar; `zoomable` answers it, as it holds the picture's size and the view's.
    @State private var zoomRequest: ZoomRequest?
    /// NAV1: what `zoomable` last published for the Navigator panel, and whether its switch (the rail's) is on.
    @State private var navigatorInfo: LoupeNavigatorInfo?
    @SceneStorage("loupe.navigatorShown") private var navigatorOpen = true
    /// HIST1: the Histogram panel's switch (the rail's); it counts the picture published for the Navigator.
    @SceneStorage("loupe.histogramShown") private var histogramOpen = true
    /// VEC1: the Vectorscope panel's switch (the rail's); it reads the same picture.
    @SceneStorage("loupe.vectorscopeShown") private var vectorscopeOpen = true
    /// The level a pinch began at, so the whole pinch scales from it.
    @State private var pinchBase: CGFloat?
    /// Settings › Test Features: on unless switched off (SuperLoupePreference).
    /// SET1: kept in preferences.json (UISettings).
    private var superLoupe: Bool {
        get { UISettings.shared.superLoupe }
        nonmutating set { UISettings.shared.superLoupe = newValue }
    }
    /// A pan of the zoomed picture is under way: the plain pointer, and no lens.
    @State private var panning = false
    /// SP1: Soft Proof (view only), and the proofs of the fit picture and of the sharp one, each with what it was made from.
    @State private var softProof = SoftProofModel.shared
    @State private var proofedFit: Proofed?
    @State private var proofedSharp: Proofed?
    /// FP1: the original on screen's focus points, read only while the switch is on.
    @State private var focusLoad: FocusPointsLoad?
    private var focusPointsOn: Bool { UISettings.shared.focusPoints }

    private struct FocusAsk: Equatable {
        var key: String
        var on: Bool
        var source: OriginalLoupeModel.Source
    }

    /// SP2: the print layer while a print slider moves or since it was let go (picks.json's otherwise), and the render of
    /// the edit with it (nil image: that render failed, and the edit alone stands in).
    @State private var printDraft: (key: String, layer: PrintLayer)?
    @State private var printed: (key: String, image: NSImage?)?
    @State private var printQueue: (key: String, queue: EditRenderQueue)?

    private func printLayer(_ key: String) -> PrintLayer {
        if let printDraft, printDraft.key == key { return printDraft.layer }
        return marks(key).print ?? PrintLayer()
    }

    /// The render Soft Proof shows for the print: the edits as they are with the print layer over them. Nil while Soft Proof
    /// is off, the layer is empty, the crop tool is open, or the editor holds no session for this photo.
    private func printJob(file: URL, key: String) -> EditRenderQueue.Job? {
        guard proofing != nil, showsEdits, !cropToolActive, editor?.original == file, let session = editor?.session else { return nil }
        let layer = printLayer(key)
        guard !layer.isEmpty else { return nil }
        var job = EditRenderQueue.Job.of(session, drafts: false, fitBox: renderBox)
        job.arguments = layer.arguments(over: job.arguments, edits: session.edits, in: session.catalogue)
        job.blend = superDenoiseBlend(file)
        return job
    }

    private func renderPrint(_ job: EditRenderQueue.Job?, file: URL, key: String) async {
        guard let job, let engine else { return }
        let queue: EditRenderQueue
        if let kept = printQueue, kept.key == key { queue = kept.queue } else {
            queue = Self.queue(for: file, engine: engine)
            printQueue = (key, queue)
        }
        let outcome = await queue.submit(job)
        guard key == model.currentKey, !Task.isCancelled else { return }
        switch outcome {
        case let .picture(rendered):
            printed = (key, EditPanel.image(rendered).map { NSImage(cgImage: $0, size: NSSize(width: rendered.width, height: rendered.height)) })
        case .failed, .timedOut: printed = (key, nil)
        case .superseded: break
        }
    }

    private func printPanel(file: URL, key: String) -> some View {
        let session = editor?.original == file && showsEdits ? editor?.session : nil
        let content: PrintLayerPanel.Content = if side == .finals { .note(PrintLayerWords.notOnFinals) }
            else if let session { .controls(PrintLayer.controls.compactMap { session.catalogue[$0] }) }
            else { .note(PrintLayerWords.needsEditor) }
        return PrintLayerPanel(content: content, layer: printLayer(key),
                               change: { printDraft = (key, $0) },
                               commit: { let layer = printLayer(key); command(.print(layer.isEmpty ? nil : layer), key) },
                               reset: { printDraft = (key, PrintLayer()); command(.print(nil), key) })
    }

    private struct Proofed {
        let source: NSImage
        let settings: SoftProofSettings
        let image: NSImage
    }

    private struct ProofAsk: Equatable {
        var source: ObjectIdentifier?
        var settings: SoftProofSettings?
    }

    /// The proof to show, nil while Soft Proof is off or its profile cannot be used.
    private var proofing: SoftProofTransform? { softProof.isOn ? softProof.transform : nil }

    /// `image` proofed when its proof has landed; nil while it is still being made.
    private func proofed(_ image: NSImage, _ slot: Proofed?) -> NSImage? {
        guard let proofing else { return image }
        guard let slot, slot.source === image, slot.settings == proofing.settings else { return nil }
        return slot.image
    }

    private func makeProof(of image: NSImage?) async -> Proofed? {
        guard let proofing, let image, let made = await SoftProofModel.proofed(image, with: proofing), !Task.isCancelled else { return nil }
        return Proofed(source: image, settings: proofing.settings, image: made)
    }


    private struct ZoomRequest: Equatable {
        typealias Ask = LoupeZoomAsk
        var ask: Ask
        var number: Int
    }

    /// ED1, F: the loupe's own render of the edits stands in until the screen-sized one lands (the crop tool's picture
    /// is the whole photo, so it never does). An edited photo whose developed preview is not ready has only its unedited
    /// look in hand: black until the render lands.
    private func photoOnlyStand(key: String, source: OriginalLoupeModel.Source) -> NSImage? {
        if showsEdits, edited?.key == key, edited?.cropTool == false, edited?.mask == nil, let image = edited?.image { return image }
        if case .developing = source { return nil }
        return model.picture?.image
    }

    /// ED1, F on an edited photo: the engine's render at screen size, of the edits on screen when the editor has them
    /// (unsaved ones too, with their neural strokes and Super Denoise mix), else of the saved ones. Nil for a photo
    /// without edits, which keeps the fast decode of its original.
    private func photoOnlyRender(file: URL, key: String, source: OriginalLoupeModel.Source) -> ((FitRenderSize.Box) async -> NSImage?)? {
        guard let engine, source != .offline, source != .missing else { return nil }
        if showsEdits, editor?.original == file, let session = editor?.session {
            var job = EditRenderQueue.Job.of(session, drafts: false)
            job.blend = superDenoiseBlend(file)
            let base = job
            return { box in
                var job = base
                job.fitBox = box
                guard case let .picture(rendered) = await Self.queue(for: file, engine: engine).submit(job),
                      let image = EditPanel.image(rendered) else { return nil }
                return NSImage(cgImage: image, size: NSSize(width: rendered.width, height: rendered.height))
            }
        }
        switch source {
        case .developed, .developing:
            let (document, grain) = (shownDocument(key), shownGrain(key))
            return { await FullSizePictures.screenSized(file, engine: engine, box: $0, document: document, grain: grain) }
        case .original, .offline, .missing: return nil
        }
    }

    /// F zoomed: the picture at its own size with the same edits as `photoOnlyRender`'s.
    private func photoOnlyFull(file: URL, key: String, source: OriginalLoupeModel.Source) -> (() async -> NSImage?)? {
        guard source != .offline, source != .missing else { return nil }
        if engine != nil, showsEdits, editor?.original == file, editor?.session != nil { return { await editedFullSize(file) } }
        switch source {
        case .developed, .developing:
            guard let engine else { return nil }
            let (document, grain) = (shownDocument(key), shownGrain(key))
            return { await FullSizePictures.load(file, engine: engine, document: document, grain: grain) }
        case .original, .offline, .missing:
            return { await FullSizePictures.load(file, engine: nil) }
        }
    }

    private func requestZoom(_ ask: ZoomRequest.Ask) { zoomRequest = ZoomRequest(ask: ask, number: (zoomRequest?.number ?? 0) + 1) }

    /// What a full-size picture belongs to: the original and the source it is shown from (so its edits, too).
    /// While edits are shown the editor's revision is part of it, so a sharp picture of older edits is never shown for newer ones.
    private func fullID(_ key: String, _ source: OriginalLoupeModel.Source) -> String {
        guard showsEdits else { return "\(key)|\(source)" }
        // RF2: a picture with another Super Denoise mix (or of an older derived file) is never taken for this one.
        let blend = editor?.original.flatMap(superDenoiseBlend).map { "|sd\($0.amount)@\($0.stamp?.timeIntervalSince1970 ?? 0)" } ?? ""
        return "\(key)|\(source)|r\(editor?.session?.revision ?? 0)\(blend)"
    }

    /// RF2: what the edits' picture mixes in from Super Denoise; nil (today's picture alone) when it is off, at 0, not
    /// ready, or while the crop or heal tool is open (their pictures stay the plain render).
    private func superDenoiseBlend(_ file: URL) -> PictureBlend? {
        guard showsEdits, !cropToolActive, let editor, editor.original == file, let session = editor.session else { return nil }
        return editor.superDenoise.blend(for: file, settings: session.superDenoise)
    }

    /// DN2: the badge for the photo on screen while its edits are shown.
    private func denoiseBadge(file: URL, key: String) -> String? {
        guard showsEdits, !showsOriginal(source(key)), let editor, editor.original == file, let session = editor.session else { return nil }
        let classic = session.catalogue[DenoiseWords.classicID].map { session.edits.value($0) } ?? 0
        let state = editor.superDenoise.photo == file ? editor.superDenoise.state : .idle
        return DenoiseBadge.text(neural: session.superDenoise, neuralState: state, classic: classic, classicShown: classicShown == key)
    }

    private struct Load: Equatable {
        var key: String
        var source: OriginalLoupeModel.Source
        /// Q1b: the picture area's size is known. (Defaulted: without it `body` no longer type-checks in time, Swift 6.4.)
        var sized = true
    }

    private struct EditFollow: Equatable {
        var key: String
        var open: Bool
    }

    /// PERF2: the moment the photo's own full picture is on screen with nothing moving; any change ends the wait.
    private struct PrefetchAsk: Equatable {
        var key: String
        var revision: Int?
        var landed: Bool
        var quiet: Bool
        var fitBox: FitRenderSize.Box
    }

    private struct EditPicture: Equatable {
        var key: String
        /// VC1d: the version edited (nil for version 1): each session counts its own revisions, so another version's
        /// edit is asked for even at the same revision.
        var version: String?
        var revision: Int?
        var shows: Bool
        /// A control is moving: drafts until it stops, then one full render (only for an engine that drafts).
        var draft = false
        /// The crop tool is open (the picture is the whole photo, unturned), and a crop drag is going (the picture does not
        /// change with the frame, so it is not asked for again until the drag ends).
        var cropTool = false
        var cropDragging = false
        /// Q1b: the box the fit picture is made for (the view's own pixels), changed only once a resize has settled.
        var fitBox = FitRenderSize.Box(square: EditPanel.renderLongEdge)
        /// RF2: the Super Denoise mix; a new Amount asks again (the queue mixes the pictures it kept, nothing re-renders).
        var blend: PictureBlend?
        /// Step 2B: the mask drawn in red.
        var mask: UInt32?
    }

    private struct RegionAsk: Equatable {
        var key: String
        var revision: Int?
        var region: LoupeZoom.Region
        var draft: Bool
        var blend: PictureBlend?
        var mask: UInt32?
    }

    private var panelOpen: Bool { editor?.isOpen == true }

    // MARK: PNL1: the docked panels

    @SceneStorage("loupe.photoPanel") private var photoPanelStored = ""
    @State private var dock = DockLayoutStore.shared
    @State private var sidePanels = SidePanels.shared
    @State private var dockDrag = DockDragState()

    /// The Photo panel's open switch, sections and folds (it was PhotoPanelHost's own; the key is unchanged).
    private var photoPanel: Binding<PhotoPanelModel> {
        Binding(get: { PhotoPanelModel(decoding: photoPanelStored) }, set: { photoPanelStored = $0.encoded })
    }

    private var dockContext: DockContext {
        let open = photoPanel.wrappedValue.isOpen
        let shown = Dictionary(uniqueKeysWithValues: DockSide.allCases.map { side in
            (side, dock.layout.shown(side, photoOpen: open, editorOpen: panelOpen && editor != nil, navigatorOpen: navigatorOpen,
                                 histogramOpen: histogramOpen, vectorscopeOpen: vectorscopeOpen))
        })
        return DockContext(store: dock, drag: dockDrag, reordering: editor?.reordering == true, shown: shown)
    }

    @ViewBuilder
    private func dockPanel(_ panel: DockPanel, file: URL, key: String, context: DockContext) -> some View {
        switch panel {
        case .photo:
            DockPanelFrame(panel: .photo, context: context) {
                PhotoPanel(panel: photoPanel, marks: marks(key), command: { markCommand($0, key) }, deciding: decision != nil, url: file, reordering: editor?.reordering == true,
                           licensing: licensing, describes: side == .finals && licensing != nil, typing: $typing,
                           versionsSeen: strip.original == file ? strip.image.map { image in
                               // VERSIONS-VIEW-MODE: only the licensing panel's "look again" key; the shown version in
                               // it, so a Main / Alt flip is looked at again too.
                               var seen = image
                               seen.current = strip.currentID
                               return seen
                           } : nil, canFlag: OriginalLoupeModel.canFlag(on: side))
            }
        case .presets:
            if let editor {
                DockPanelFrame(panel: .presets, context: context,
                               appliedPreset: editor.phase == .editing ? editor.session?.lastPreset?.name : nil,
                               applyingPreset: editor.presets.applying != nil,
                               menu: editor.presets.menu { NSWorkspace.shared.activateFileViewerSelecting($0) }) {
                    PresetsView(presets: editor.presets, session: editor.phase == .editing ? editor.session : nil,
                                catalogue: editor.catalogue, typing: $typing, reset: resetToOriginal.map { reset in { reset(model.current) } },
                                copyEdits: { copySettings(of: model.current) }, pasteEdits: { pasteIntoCurrent() })
                }
                .hoverMessagesMuted()
                .disabled(stepping)
            }
        case .edit:
            if let editor {
                DockPanelFrame(panel: .edit, context: context) {
                    EditInspector(editor: editor, typing: $typing, confirmLoadTheirs: {
                        await EditPrompt.ask(EditWords.loadTheirsTitle, EditWords.loadTheirsMessage, EditWords.loadTheirs)
                    }, dock: context)
                }
                .hoverMessagesMuted()
                .disabled(stepping)
            }
        case .navigator:
            DockPanelFrame(panel: .navigator, context: context) {
                NavigatorPanel(info: navigatorInfo?.key == key ? navigatorInfo : nil, readout: readout, typing: $typing,
                               ask: { requestZoom($0) }, hidden: publicHidden(key))
            }
            .hoverMessagesMuted()
        case .histogram:
            DockPanelFrame(panel: .histogram, context: context) {
                HistogramPanel(image: navigatorInfo?.key == key ? navigatorInfo?.image : nil,
                               session: editor?.phase == .editing && !stepping ? editor?.session : nil)
                    .publicBlur(hidden: publicHidden(key))
            }
            .hoverMessagesMuted()
        case .vectorscope:
            DockPanelFrame(panel: .vectorscope, context: context) {
                VectorscopePanel(image: navigatorInfo?.key == key ? navigatorInfo?.image : nil)
                    .publicBlur(hidden: publicHidden(key))
            }
            .hoverMessagesMuted()
        }
    }

    /// H1: the dock shows History in place of the Develop panels.
    private var historyShown: Bool { panelOpen && editor?.showingHistory == true }
    /// Step 2B: the dock shows the Masks panel there.
    private var masksShown: Bool { panelOpen && editor?.showingMasks == true }
    /// The mask drawn in red over the picture: none under a tool or Soft Proof, which work on the picture itself.
    private var shownMask: UInt32? {
        guard masksShown, liveEdits, !toolShown, !softProof.isOn, let editor, let session = editor.session else { return nil }
        return editor.maskTool.overlay(in: session)
    }
    /// CRASH-UNDO's ⌘Z while the panel is open: its edits, then the decisions (BATCH3A, decision mode); BATCH5: then the
    /// plain loupe's marks too (stars, P, U, X on one photo or the checked ones), kept on the same window undo manager.
    private var undoHistory: (any EditorHistory)? {
        guard panelOpen else { return nil }
        return DecisionUndoHistory(edits: editor?.session, decisions: undoManager)
    }
    private var showsEdits: Bool { editor?.showsEdits == true }
    /// The edits are on screen and the engine renders drafts and windows (the linked-in one; never the CLI).
    private var liveEdits: Bool { showsEdits && engine?.draftsAndRegions == true }
    private var drafting: Bool { liveEdits && editor?.session?.interacting == true }
    /// The crop tool or the heal tool is open and may be used on this photo: the picture is the engine's crop-off render
    /// (the whole oriented photo, unturned), which is also the frame the spots live in.
    private var cropToolActive: Bool {
        guard showsEdits, let session = editor?.session else { return false }
        if cropTool.wanted { return CropToolState.of(session) == .ready }
        // HEAL-UX Q5: the heal tool works on the cropped loupe picture, so it is not here.
        return (redEyeTool.wanted || lensBlurBrushing || dodgeBurnBrushing) && HealToolState.of(session) == .ready
    }
    /// LB2: a Lens Blur refine brush is chosen in the panel: it paints over the crop-off picture, as the heal brush does.
    private var lensBlurBrushing: Bool { editor?.lensBlurBrush.isPainting == true && !cropTool.wanted && !healTool.wanted && !redEyeTool.wanted }
    /// DB-c: Dodge or Burn is chosen in the panel: it paints over the crop-off picture, as a Lens Blur brush does.
    private var dodgeBurnBrushing: Bool { editor?.dodgeBurnBrush.isPainting == true && !cropTool.wanted && !healTool.wanted && !redEyeTool.wanted && !lensBlurBrushing }
    private var cropToolShown: Bool { cropTool.wanted && showsEdits }
    private var healToolShown: Bool { healTool.wanted && showsEdits }
    private var redEyeToolShown: Bool { redEyeTool.wanted && showsEdits }
    /// RET-a: the Retouch palette's tools and the ones it puts away; the palette is open while Heal or Dodge and Burn is.
    private var retouchTools: RetouchTools {
        RetouchTools(heal: healTool, dodgeBurn: editor?.dodgeBurnBrush, crop: cropTool, redEye: redEyeTool, lensBlurBrush: editor?.lensBlurBrush)
    }
    private var retouchShown: Bool { RetouchPalette.isOpen(retouchTools) && showsEdits }
    private var toolDragging: Bool {
        cropTool.isDragging || healTool.isDragging || redEyeTool.isDragging || editor?.lensBlurBrush.stroke != nil || editor?.dodgeBurnBrush.stroke != nil
    }
    /// HEAL-UX-b: [ ] and { } size and soften the brush on screen (heal, a Lens Blur brush, or Dodge and Burn); false when none is.
    private func brushKey(_ key: BrushKey) -> Bool {
        if healToolShown, let session = editor?.session {
            switch key {
            case .smaller, .larger: healTool.setSize(key.size(healTool.size, in: HealToolModel.sizeRange), in: session)
            case .harder, .softer: healTool.setFeather(key.feather(healTool.feather), in: session)
            }
            return true
        }
        if lensBlurBrushing, let brush = editor?.lensBlurBrush {
            brush.size = key.size(brush.size, in: LensBlurBrush.sizeRange)
            brush.feather = key.feather(brush.feather)
            return true
        }
        if dodgeBurnBrushing, let brush = editor?.dodgeBurnBrush {
            brush.press(key)
            return true
        }
        return false
    }
    private func brushEscape() -> Bool {
        maskEscape() || (editor?.lensBlurBrush.escape() ?? false) || (editor?.dodgeBurnBrush.escape() ?? false) || (editor?.lensBlurDepth.escape() ?? false)
    }
    private var pictureTools: PictureTools { PictureTools(crop: cropTool, heal: healTool, redEye: redEyeTool, editor: editor) }
    private func closeTools() { pictureTools.close() }
    /// Step 2C: the masks' handles are over the picture: the panel is open and the edits' own picture is what is shown.
    private var maskHandles: Bool {
        masksShown && liveEdits && !toolShown && !softProof.isOn && !compare.showsOriginal && !photoOnly.isShown && !centre.showsGallery
    }
    /// Esc with the Masks panel open: a drag is cancelled, else Add is switched off, else the panel closes, as any tool.
    private func maskEscape() -> Bool {
        guard masksShown, let editor else { return false }
        if !editor.maskTool.escape() { editor.dockView = .develop }
        return true
    }
    private func maskKey(_ characters: String) -> Bool {
        guard MaskTool.isOverlayKey(characters, open: masksShown && !photoOnly.isShown), let session = editor?.session else { return false }
        editor?.maskTool.toggleOverlay(in: session)
        return true
    }
    /// The magnifier stays away under a tool, while a mask waits to be drawn and while one is dragged.
    private var lensAway: Bool { cropToolShown || healToolShown || redEyeToolShown || editor?.maskTool.isBusy == true }
    private var toolShown: Bool { cropToolShown || healToolShown || redEyeToolShown || ((lensBlurBrushing || dodgeBurnBrushing) && showsEdits) }
    /// BA2: the original can be shown for a photo whose file can be read, and never under the crop, heal or red-eye tool.
    private func comparable(_ source: OriginalLoupeModel.Source) -> Bool { source != .offline && source != .missing && !toolShown }
    private func showsOriginal(_ source: OriginalLoupeModel.Source) -> Bool { compare.showsOriginal && comparable(source) }
    /// BA2: the file's own large decode (as the loupe shows a photo without edits, and as Mobile's original), never re-rendered.
    private func originalImage(file: URL, key: String) -> NSImage? {
        originalPicture?.key == key ? originalPicture?.image : Thumbnails.cachedLarge(file)
    }
    /// Q1b: the box this view's pictures are wanted at now, and the settled one they are made for (the old square 2048
    /// until the view is first measured); the source decode's box is the settled one, or before that the area as first
    /// measured.
    private var wantedBox: FitRenderSize.Box { FitRenderSize.box(view: pictureArea, scale: displayScale) }
    private var areaKnown: Bool { pictureArea.width > 0 && pictureArea.height > 0 }
    private var renderBox: FitRenderSize.Box { fitBox ?? wantedBox }
    private var sourceBox: FitRenderSize.Box { fitBox ?? wantedBox }
    private func editable(_ source: OriginalLoupeModel.Source) -> Bool { editor != nil && source != .offline && source != .missing }

    /// The picture with everything drawn over it, apart from `body` so that stays within the type checker.
    @ViewBuilder
    private func photoColumn(file: URL, key: String, source: OriginalLoupeModel.Source, context: DockContext) -> some View {
        picture(file: file, key: key, source: source)
            // OPEN1: the same list as the filmstrip's menu and the Photo menu.
            .contextMenu { PhotoMenuItems(entries: photoActions(file: file, key: key).entries) }
            .padding(16)
            // SP1: the notice and the proof's settings, over the picture so nothing moves.
            .overlay(alignment: .top) {
                VStack(spacing: 0) {
                    if softProof.isOn { SoftProofBar(model: softProof) }
                    if showsOriginal(source) { BeforeAfterLabel() }
                }
            }
            // DN2: which denoise the picture shows, top-left over the photo.
            .overlay(alignment: .topLeading) {
                if let text = denoiseBadge(file: file, key: key) {
                    Text(text)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .glassEffect(.regular, in: Capsule())
                        .padding(10)
                        .allowsHitTesting(false)
                }
            }
            // BA2: before and after, bottom-left over the photo as on Mobile (the print panel is bottom-right).
            .overlay(alignment: .bottomLeading) {
                // 208-E1: not in decision mode.
                if LoupeBars.showsBeforeAfter(deciding: decision != nil) { BeforeAfterButton(model: $compare, enabled: comparable(source)).padding(10) }
            }
            // VC1c: the version strip, bottom centre over the photo (before/after left, print right). BATCH3A (the user,
            // 2026-12-19): decision mode's progress bar in the same place and style, just above the filmstrip, over the
            // version strip when both show.
            .overlay(alignment: .bottom) {
                let versionStrip = versions != nil && editor != nil && (strip.barShown || strip.mode != nil) && strip.original == file
                VStack(spacing: 0) {
                    if let decision { DecisionBar(hooks: decision, key: key).padding(.bottom, versionStrip ? 0 : 10) }
                    if versionStrip {
                        VersionStripView(strip: strip, editor: editor, mainLastPreset: marks(key).preset, typing: $typing)
                    }
                }
            }
            // SP2: the print layer, only while Soft Proof is on.
            .overlay(alignment: .bottomTrailing) { if softProof.isOn { printPanel(file: file, key: key) } }
            .overlay { if let side = dockDrag.target?.side, context.shown[side]?.isEmpty != false { DockEdgeHint(side: side) } }
    }

    var body: some View {
        let key = model.currentKey
        let file = model.current
        let source = source(key)
        // Layout slice: bars flush to the edges, nothing floating. Top bar, then the picture with the docked panel and the
        // tool rail at the right, then the filmstrip and the bottom bar.
        let keyed = GlassEffectContainer(spacing: 0) {
        VStack(spacing: 0) {
            header(file: file, key: key, source: source)
            // PNL1: the left rail, the left sidebar, the picture, the right sidebar, the tool rail. Each sidebar shows the
            // panels docked in it whose switch is on (DockSidebar.swift); with none it is not there at all.
            let context = dockContext
            HStack(spacing: 0) {
                PhotoRail(panel: photoPanel, navigatorOpen: $navigatorOpen, histogramOpen: $histogramOpen, vectorscopeOpen: $vectorscopeOpen)
                if !sidePanels.hidden, let left = context.shown[.left], !left.isEmpty {
                    DockSidebar(side: .left, panels: left, context: context) { dockPanel($0, file: file, key: key, context: context) }
                        .modifier(ResizableLeadingPanel(key: "loupe.leftPanelWidth"))
                        .background(Theme.sidebarTint)
                        .glassEffect(.regular, in: Rectangle())
                        .transition(.move(edge: .leading))
                }
                if centre.showsGallery { galleryColumn(key: key) } else { photoColumn(file: file, key: key, source: source, context: context) }
                if !sidePanels.hidden, let right = context.shown[.right], !right.isEmpty {
                    DockSidebar(side: .right, panels: right, context: context) { dockPanel($0, file: file, key: key, context: context) }
                        .modifier(ResizableEdge(key: "loupe.editPanelWidth"))
                        .background(Theme.sidebarTint)
                        .glassEffect(.regular, in: Rectangle())
                        .transition(.move(edge: .trailing))
                }
                toolRail(source: source)
            }
            .onGeometryChange(for: CGFloat.self, of: { $0.frame(in: .global).midX }, action: { dockDrag.splitX = $0 })
            .frame(maxHeight: .infinity)
            if !centre.showsGallery { filmstrip(key: key) }
            footer(key: key, source: source)
        }
        }
        .background(Theme.loupe.ignoresSafeArea())
        .overlay { if photoOnly.isShown { PhotoOnlyView(file: file, stand: photoOnlyStand(key: key, source: source), edited: photoOnlyRender(file: file, key: key, source: source),
                                                     compare: $compare, zoomAsks: photoOnly.zoomAsks,
                                                     fullSize: photoOnlyFull(file: file, key: key, source: source), hidden: publicHidden(key), bare: photoOnly.bare)
                                            .modifier(PhotoOnlyFollowsWindow(photoOnly: $photoOnly, behind: [strip.renaming != nil, softProof.isOn])) } }
        .preference(key: BarePhotoKey.self, value: photoOnly.bare)
        .animation(reduceMotion ? nil : .easeInOut(duration: EditPanel.slideSeconds), value: panelOpen)
        .animation(reduceMotion ? nil : .easeInOut(duration: EditPanel.slideSeconds), value: photoPanel.wrappedValue.isOpen)
        .animation(reduceMotion ? nil : .easeInOut(duration: EditPanel.slideSeconds), value: [dock.layout.left, dock.layout.right])
        .animation(reduceMotion ? nil : .easeInOut(duration: EditPanel.slideSeconds), value: sidePanels.hidden)
        .environment(\.colorScheme, .dark)
        .environment(hover)
        .modifier(StripCopySheet(copying: $stripCopy))
        .modifier(VersionBarYields(strip: strip, healTool: healTool, redEyeTool: redEyeTool, dodgeBurn: editor?.dodgeBurnBrush,
                                   depth: editor?.lensBlurDepth))
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onAppear {
            focused = true
            // The panel was left shown: it opens with the loupe, on this photo.
            // 208-E1: decision mode opens without the editor panels; its Develop and History icons still show them.
            if let editor, LoupeBars.opensWithEditor(deciding: decision != nil) { let ok = editable(source); Task { await editor.appear(file, editable: ok) } }
        }
        // A number typed and done with: the loupe takes its keys back.
        .onChange(of: typing) { _, now in if now == nil { focused = true } }
        // A slider dragged, a preset applied: the loupe takes Esc, E and the arrows back unless a number is being typed.
        .onChange(of: editor?.session?.revision) { _, _ in if typing == nil { focused = true } }
        // Another original, or a change of its source or edits: back to fit, the full-size ask withdrawn.
        .onChange(of: Load(key: key, source: source)) { leaveZoom(); fullPixels = nil }
        .focusedSceneValue(\.softProofCommand, SoftProofCommand(toggle: { softProof.toggle() }, isOn: softProof.isOn))
        .focusedSceneValue(\.newVersionCommand, versions == nil ? nil
                           : NewVersionCommand.make(strip: strip, file: file, editor: editor, mainLastPreset: marks(key).preset))
        .focusedSceneValue(\.loupeCommands, stepCommands)
        .focusedSceneValue(\.photoMenuCommands, photoActions(file: file, key: key))
        .background(EditorUndoHook(history: undoHistory))
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
            guard typing == nil else { return .ignored }
            if let offset = stripOffset(press.key == .leftArrow || press.key == .upArrow ? -1 : 1) { go(offset) }
            return .handled
        }
        // Esc: the number being typed, else the loupe; the docked panel stays as it is.
        .onKeyPress(.escape, phases: .down) { _ in
            if photoOnly.isShown { photoOnly.leave()?.apply(); return .handled }
            if centre.showsGallery, typing == nil { centre.showPhoto(); return .handled }
            // A crop drag going is cancelled; else an open crop tool closes; only then the loupe.
            if typing == nil, cropTool.escape() || healTool.escape() || redEyeTool.escape() || brushEscape() { return .handled }
            switch OriginalLoupeModel.escape(typing: typing != nil, panelShown: panelOpen) {
            case .stopTyping: typing = nil
            case .closeLoupe: close()
            }
            return .handled
        }
        // Down only: the auto-repeat of the Space that opened it must not act again.
        .onKeyPress(keys: [.space, .return], phases: .down) { press in
            guard typing == nil else { return .ignored }
            if photoOnly.isShown {
                if press.key == .space { photoOnly.askZoom() }
                return .handled
            }
            if centre.showsGallery { centre.showPhoto(); return .handled }
            // Space zooms in and out as a click does and never leaves the photo; Esc is the way back.
            if press.key == .space {
                requestZoom(OriginalLoupeModel.keyAction(nil, space: true, zoomed: zoom.zoomed) == .zoomOut ? .fit : .oneToOne)
                return .handled
            }
            // Return applies an open crop, else is Done for an open heal tool (the photo stays open), else closes the loupe.
            switch OriginalLoupeModel.returnAction(cropApplied: cropTool.apply(), healToolOpen: healTool.wanted || redEyeTool.wanted,
                                                   brushOpen: dodgeBurnBrushing) {
            case .cropApplied: break
            case .closeHealTool: healTool.close(); redEyeTool.close(); editor?.dodgeBurnBrush.close()
            case .closeLoupe: close()
            }
            return .handled
        }
        // As in the gallery loupe: taken, so it neither closes the loupe nor goes Back from under it.
        // With the heal tool open it takes the selected spot or neural stroke off.
        .onKeyPress(keys: [.delete, .deleteForward]) { _ in
            switch OriginalLoupeModel.deleteKey(typing: typing != nil, healToolShown: healToolShown || redEyeToolShown, masksShown: masksShown) {
            case .leaveToTyping: return .ignored
            case .deleteHealSelection:
                if let session = editor?.session {
                    if redEyeTool.wanted { Task { await redEyeTool.deleteSelected(in: session) } } else { Task { await healTool.deleteSelected(in: session) } }
                }
            case .deleteMask: if let session = editor?.session { editor?.maskTool.deleteSelected(in: session) }
            case .swallow: break
            }
            return .handled
        }
        .onChange(of: OriginalLoupeModel.healSelectionTakesKeys(selectedSpot: healTool.selected ?? redEyeTool.selected,
                                                                 selectedStroke: healTool.selectedStroke)) { _, takes in
            if takes { typing = nil; focused = true }
        }
        .onKeyPress(phases: .down) { press in
            // FILMSTRIP-SELECT-ALL: ⌘A checks every photo the strip shows, ahead of the guard that lets every ⌘ key pass.
            if typing == nil, press.modifiers.subtracting(.numericPad) == .command, press.characters.lowercased() == "a" {
                selectAll(stripFiles)
                return .handled
            }
            guard typing == nil, press.modifiers.subtracting([.shift, .numericPad]).isEmpty else { return .ignored }
            if let key = BrushKey.of(press.characters), brushKey(key) { return .handled }
            if let tool = RetouchPalette.key(press.characters, open: retouchShown, typing: typing != nil,
                                             otherModifiers: !press.modifiers.subtracting([.shift, .numericPad]).isEmpty) {
                RetouchPalette.session.select(tool, in: retouchTools)
                return .handled
            }
            if maskKey(press.characters) || decide(press.characters) { return .handled }
            if !photoOnly.isShown, SidePanels.isToggle(characters: press.characters, shift: press.modifiers.contains(.shift)) {
                sidePanels.toggle()
                return .handled
            }
            // BA2: \ as in Lightroom, in the loupe and in full screen alike.
            if BeforeAfterModel.isTheKey(press.characters, otherModifiers: false, typing: false) {
                if comparable(source) { compare.toggle() }
                return .handled
            }
            if photoOnly.isShown {
                switch photoOnly.key(press.characters, otherModifiers: false, typing: false) {
                case .togglePhoto: photoOnly.toggle(file, windowFullScreen: PhotoOnlyModel.windowFullScreen)?.apply()
                case .magnifier: superLoupe.toggle()
                // 212-P1: full screen marks the photo on show, as the loupe does.
                case .mark: if let action = OriginalLoupeModel.command(press.characters) { (keyCommand ?? command)(action, model.currentKey) }
                default: break
                }
                return .handled
            }
            if decision == nil, press.characters.lowercased() == EditorCentre.shortcut {
                centre.toggle(current: model.currentKey)
                return .handled
            }
            // With the crop tool open X swaps the shape's width and height, not the flag (LoupeShortcut).
            switch LoupeShortcut.inLoupe(press.characters, cropToolOpen: cropToolShown) {
            case .editingPanel:
                toggleEditor(source: source)
                return .handled
            case .swapCropShape:
                if cropToolActive, let session = editor?.session { CropToolModel.swapShape(session) }
                return .handled
            case .cropTool:
                // Opens only, as Photoshop's C; the same gate as the rail's Crop button.
                if !cropTool.wanted, editable(source) || showsEdits { toggleCrop(source: source) }
                return .handled
            case .healTool:
                if !RetouchPalette.isOpen(retouchTools), editable(source) || showsEdits { toggleRetouch(source: source) }
                return .handled
            case .magnifier:
                superLoupe.toggle()
                return .handled
            case .fullScreen:
                photoOnly.toggle(file, windowFullScreen: PhotoOnlyModel.windowFullScreen)?.apply()
                return .handled
            default: break
            }
            guard let action = OriginalLoupeModel.command(press.characters) else { return .ignored }
            (keyCommand ?? command)(action, model.currentKey)
            return .handled
        }
        loupeTasks(keyed, file: file, key: key, source: source)
    }

    /// The loupe's tasks and follow-ups, apart from `body` so its long chain stays within the type checker.
    private func loupeTasks(_ content: some View, file: URL, key: String, source: OriginalLoupeModel.Source) -> some View {
        content
        // The panel follows the loupe to the original on screen.
        .task(id: EditFollow(key: key, open: panelOpen)) {
            guard let editor, editor.isOpen, editor.original != file else { return }
            await editor.follow(file)
        }
        // P0-FIX: the panel's edits of the photo on screen were closed under it (a save on leaving that ended after the
        // photo came back): it opens the photo again at once, so no slider, preset or paste lands on a closed one.
        .onChange(of: editor?.original == file && editor?.session?.isClosed == true, initial: true) { _, closedUnderUs in
            guard closedUnderUs, let editor else { return }
            Task { _ = await editor.liveSession() }
        }
        // ED1: a new session learns the photo's recorded last Preset, and each change an apply, undo or redo makes to it
        // is recorded in picks.json for that photo.
        .task(id: editor?.session.map(ObjectIdentifier.init)) {
            guard let session = editor?.session, session.original == file else { return }
            // VC1c: a version 2+ keeps its own last Preset in versions.json.
            if let version = session.version {
                let recorded = try? await version.read().lastPreset
                session.seedLastPreset(recorded) { preset in
                    Task.detached(priority: .utility) { try? version.store.setLastPreset(version.photo, version.id, preset) }
                }
                return
            }
            let command = command
            session.seedLastPreset(marks(key).preset) { command(.preset($0), key) }
        }
        // VC1c: the strip follows the photo on screen.
        .task(id: file) {
            guard let versions, editor != nil else { return }
            let place = await Task.detached(priority: .userInitiated) { versions.place(file) }.value
            strip.changed = editor?.onSaved
            let mode = versionMode
            strip.modeOffered = mode != nil
            strip.mode = mode?.wrappedValue
            strip.modeChanged = { next in if let mode { mode.wrappedValue = next } }
            strip.show(file, place: place, refusal: versions.refusal)
        }
        .onChange(of: versionMode?.wrappedValue) { _, mode in strip.mode = mode }
        // Slice 2b: the Presets list's hover preview renders through this engine (nothing is asked without one).
        .task(id: engine?.key) {
            guard let preview = editor?.presets.preview else { return }
            preview.reset()
            let thumbnails = editor?.presets.thumbnails
            thumbnails?.reset()
            if let engine {
                let renderer = EditPresetPreviewRenderer(engine: engine)
                preview.box = renderBox
                preview.produce = { [weak preview] session, preset, amount in
                    await renderer.render(session, preset, amount: amount, fitBox: preview?.box)
                }
                // Its own queue, so a thumbnail never supersedes the hover preview (or the other way round).
                let small = EditPresetPreviewRenderer(engine: engine)
                thumbnails?.produce = { session, preset, amount in
                    await small.render(session, preset, amount: amount, fitEdge: EditPresetThumbnails.edge)
                }
            } else { preview.produce = nil; thumbnails?.produce = nil }
        }
        // The edits' own picture, newest wins (EditRenderQueue drops what a newer edit superseded).
        .task(id: EditPicture(key: key, version: editor?.session?.version?.id, revision: editor?.session?.revision, shows: showsEdits, draft: drafting,
                              cropTool: cropToolActive,
                              cropDragging: OriginalLoupeModel.cropDragging(cropTool: cropToolActive, toolDragging: toolDragging), fitBox: renderBox,
                              blend: superDenoiseBlend(file), mask: shownMask)) {
            await renderEdits(file: file, key: key, draft: drafting, cropTool: cropToolActive, fitBox: renderBox, mask: shownMask)
        }
        .modifier(MaskFollow(editor: editor, tools: pictureTools, shown: masksShown, onPhoto: maskHandles, deciding: decision != nil,
                             clearPhoto: { centre.showPhoto(); compare.reset(); softProof.isOn = false }))
        // PERF2: the neighbours rendered ahead, once this photo's own picture has landed and the loupe stays quiet.
        .task(id: PrefetchAsk(key: key, revision: editor?.session?.revision, landed: showsEdits && edited?.key == key && edited?.cropTool == false,
                              quiet: !drafting && !cropToolActive && !zoom.zoomed && !stepping, fitBox: renderBox)) {
            await prefetchNeighbours(of: key, box: renderBox)
        }
        // Edits undone to nothing: the render of the older edits goes, so a redo never shows it before its own render lands.
        .onChange(of: showsEdits) { _, shows in if !shows { edited = nil; tile = nil; renderFailure.reset(); closeTools() } }
        // The crop tool opening or closing: back to fit, no zoomed tile of the other picture, and the render is asked again.
        .onChange(of: cropToolActive) { leaveZoom() }
        // EDG1: a tool works on the picture, so opening one shows it again.
        .onChange(of: toolShown) { _, shown in if shown { centre.showPhoto() } }
        .onChange(of: key) { closeTools(); printDraft = nil }
        // REJ-2: the photo on screen was Rejected (or a step that was saving has ended on one): it is left at once.
        .onChange(of: model.hidden.contains(model.currentKey) && !stepping) { _, leave in if leave, model.takeLeave() { leaveHidden() } }
        // Esc and the tool's own ends are in the model; losing the window's focus ends a drag where it is.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in cropTool.focusLost(); healTool.focusLost(); redEyeTool.focusLost() }
        .modifier(BrushFollow(brush: editor?.lensBlurBrush, closeOthers: { cropTool.close(); healTool.close(); redEyeTool.close(); editor?.dodgeBurnBrush.close() }))
        .modifier(BrushFollow(brush: editor?.dodgeBurnBrush, closeOthers: {
            cropTool.close(); healTool.close(); redEyeTool.close(); editor?.lensBlurBrush.close(); editor?.lensBlurDepth.picking = false
        }))
        // However the loupe goes (closed, a tab or side change, Back), what can be saved is saved.
        .onDisappear {
            // 208-E4: never leave the display filled behind a loupe that has gone.
            if photoOnly.isShown { photoOnly.leave()?.apply() }
            closeTools()
            CropSuggestionLedger.shared.endViewing()
            softProof.isOn = false
            guard let editor else { return }
            let current = model.current
            Task { await editor.close(); await editor.sessions.leave(current); await editor.onSaved?() }
        }
        // Keyed by the original and its source: a picture for another original, or a superseded source, is dropped
        // (the task is cancelled and OriginalLoupeModel.show refuses any key but the current one).
        .task(id: key) {
            guard source != .offline, source != .missing else { return }
            let facts = await Task.detached { PhotoInfo.read(file) }.value
            if !Task.isCancelled { info = (key, facts) }
        }
        // Keyed by the source too, so a sidecar written by an edit is read again.
        .task(id: FocusAsk(key: key, on: focusPointsOn, source: source)) {
            guard focusPointsOn, source != .offline, source != .missing else { focusLoad = nil; return }
            let load = await Task.detached { FocusPointsLoad.read(file, key: key) }.value
            if !Task.isCancelled { focusLoad = load }
        }
    }

    private func loadAsk(key: String, source: OriginalLoupeModel.Source) -> Load { Load(key: key, source: source, sized: areaKnown) }

    private func loadPicture(file: URL, key: String, source: OriginalLoupeModel.Source) async {
        guard areaKnown else { return }
        let box = sourceBox
        let picture = await OriginalLoupeModel.picture(for: source, file: file, preview: preview(file, key), box: box)
        guard !Task.isCancelled else { return }
        model.show(picture, for: key)
        decodedBox = (key, box)
        // The file's own pixel size, so a click can work out 1:1 at once (a small header read, off the main thread).
        if picture.reached, source != .offline, source != .missing {
            let size = await Task.detached { FullSizePictures.pixelSize(of: file) }.value
            if !Task.isCancelled, key == model.currentKey { fullPixels = size }
        }
        if case let .developing(target) = source { await render(key, file, target) }
    }

    /// The neighbours made ready ahead, decoded for the same box as the photo on screen.
    private func decodeAhead() async {
        for (file, key) in model.ahead {
            guard !Task.isCancelled else { return }
            _ = await OriginalLoupeModel.picture(for: source(key), file: file, preview: preview(file, key), box: sourceBox)
        }
    }

    private func redecode(file: URL, key: String, source: OriginalLoupeModel.Source) async {
        guard !panelOpen, let decodedBox, decodedBox.key == key, decodedBox.box != sourceBox, model.picture != nil else { return }
        let box = sourceBox
        let picture = await OriginalLoupeModel.picture(for: source, file: file, preview: preview(file, key), box: box)
        guard !Task.isCancelled, key == model.currentKey else { return }
        model.show(picture, for: key)
        self.decodedBox = (key, box)
    }

    /// The picture that landed for this original, else whatever is already decoded in memory, so never a blank.
    private func picture(file: URL, key: String, source: OriginalLoupeModel.Source) -> some View {
        let developed: URL? = if case let .developed(url) = source { url } else { nil }
        let editedImage = showsEdits && edited?.key == key && edited?.cropTool == cropToolActive ? edited?.image : earlyPicture(file: file, key: key)
        let look = OriginalLoupeModel.look(source: source, panelOpen: panelOpen, phase: editor?.phase ?? .declined,
                                           rendered: editedImage != nil, renderFailed: renderFailure.applies(to: key))
        let sourceImage = model.picture?.image
            ?? developed.flatMap(Thumbnails.cachedLarge)
            ?? (source == .offline || source == .missing ? nil : Thumbnails.cachedLarge(file))
            ?? preview(file, key).flatMap { Thumbnails.cached($0) }
        // Slice 2b: a preset under the pointer is another engine render in the same place; on failure there is none and this
        // is the picture as before. Never over the source's own look (a failed render's fallback).
        let previewed = showsEdits ? editor?.presets.preview.drawn(for: file, revision: editor?.session?.revision ?? -1) : nil
        // SP2: while proofing a print layer, the edit with the layer over it (the edit alone when that render failed).
        let printAsk = printJob(file: file, key: key)
        // Until its first render lands there is none (the spinner); a later one keeps the last on screen, as edits do.
        let printShown = printed?.key == key ? printed?.image ?? editedImage : nil
        let original = showsOriginal(source)
        let unproofed: NSImage? = if original { originalImage(file: file, key: key) } else {
            switch look {
            case .engineRender: previewed ?? (printAsk == nil ? editedImage : printShown)
            case .standIn: previewed ?? preview(file, key).flatMap { Thumbnails.cached($0) }
            case .source: sourceImage
            }
        }
        // SP1: while Soft Proof is on, only the proofed picture is shown (the spinner until it lands, a few milliseconds).
        let image = unproofed.flatMap { proofed($0, proofedFit) }
        // BA2's original is the file's own upright decode, so the camera's framing whatever the edits are.
        let focusFrame: FocusPointsFrame = original ? .camera : FocusPointsDisplay.frame(
            look: look, source: source, sessionDocument: editor?.session?.document,
            sidecar: focusLoad?.sidecar ?? FocusPointsSidecar(), overlaid: previewed != nil || printAsk != nil,
            versionDocument: shownDocument(key))
        return GeometryReader { geometry in
            Group {
                if let image, !original, cropToolActive, look == .engineRender, let session = editor?.session {
                    cropPicture(image, session: session, view: geometry.size)
                } else if let image {
                    // PV1: keyed by whether the render is shown, not by the photo, so only the stand-in giving way to
                    // this photo's own render crossfades.
                    let rendered = look == .engineRender
                    zoomable(image, key: key, source: source, view: geometry.size, focus: focusFrame, original: original,
                             heals: healToolShown && !original && rendered, masks: maskHandles && !original && rendered)
                        // PUBLIC-BLUR: here as well as round it all, so a photo fading out keeps its own blur.
                        .publicBlur(hidden: publicHidden(key))
                        .id(rendered)
                        .transition(.opacity)
                        .animation(RenderFade.loupe(toRender: rendered, reduceMotion: reduceMotion)
                                   ? .easeInOut(duration: RenderFade.seconds) : nil, value: rendered)
                } else if !original, model.picture != nil, look != .standIn, unproofed == nil {
                    Text("No preview").font(.system(size: 12)).foregroundStyle(.white.opacity(0.4))
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            // PUBLIC-BLUR: every picture this area draws (fit, zoomed and its sharp tile, before/after, the edits, a preset's
            // preview, a print proof, the crop and heal pictures) and the overlays drawn on it.
            .publicBlur(hidden: publicHidden(key))
            // The tool's own words and Reset sit over the picture's area (never in the bars), so nothing else moves.
            .overlay {
                if cropToolShown, let session = editor?.session, !(cropToolActive && look == .engineRender) {
                    CropOverlay(session: session, tool: cropTool, picture: nil, imageRect: nil).hoverMessagesMuted()
                } else if healToolShown, let session = editor?.session, original || look != .engineRender {
                    HealOverlay(session: session, tool: healTool, picture: nil, imageRect: nil).hoverMessagesMuted()
                } else if redEyeToolShown, let session = editor?.session, !(cropToolActive && look == .engineRender) {
                    RedEyeOverlay(session: session, tool: redEyeTool, picture: nil, imageRect: nil).hoverMessagesMuted()
                }
            }
            // RET-b: the Retouch palette over the top of the picture, and with Dodge or Burn chosen its brush bar in the
            // heal bar's slot at the foot (the heal tool draws its own bar, unchanged).
            .overlay {
                if retouchShown {
                    RetouchPaletteRow(palette: RetouchPalette.session, tools: retouchTools)
                }
            }
            .overlay {
                if dodgeBurnBrushing, showsEdits, let session = editor?.session, let brush = editor?.dodgeBurnBrush {
                    DodgeBurnBar(session: session, tool: brush)
                }
            }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { pictureArea = $0 }
        .onChange(of: wantedBox, initial: true) { _, wanted in if fitBox == nil, areaKnown { fitBox = wanted } }
        // Behind the photo-only view the box is held, so filling the display asks for no picture nobody sees.
        .task(id: photoOnly.isShown ? nil : wantedBox) {
            let wanted = wantedBox
            guard !photoOnly.isShown, fitBox != nil, fitBox != wanted else { return }
            try? await Task.sleep(for: FitRenderSize.settle)
            if !Task.isCancelled { fitBox = wanted }
        }
        // Q1b2: the Presets list's hover preview is made for the same box as the loupe's own picture.
        .onChange(of: renderBox, initial: true) { _, box in editor?.presets.preview.box = box }
        .task(id: ProofAsk(source: SoftProofAsk.source(proofing: proofing != nil, of: unproofed), settings: proofing?.settings)) {
            if let made = await makeProof(of: unproofed) { proofedFit = made }
        }
        .task(id: printAsk) { await renderPrint(printAsk, file: file, key: key) }
        // Keyed by the original and its source: a picture for another original, or a superseded source, is dropped
        // (the task is cancelled and OriginalLoupeModel.show refuses any key but the current one). Q1b: here, where the
        // picture area is measured, so the decode is made for it (asked once more when it first is).
        .task(id: loadAsk(key: key, source: source)) { await loadPicture(file: file, key: key, source: source) }
        .task(id: key) { await decodeAhead() }
        // OPEN1: another photo, or the crop tool opened or closed: a viewing of suggestions ends, never drawn again for its
        // photo; another LightTable's ledger lines are read in as it opens.
        .onChange(of: cropToolShown ? key : nil) { _, open in
            CropSuggestionLedger.shared.endViewing(keeping: open == nil ? nil : file)
            if open != nil { CropSuggestionLedger.shared.refresh() }
        }
        // V6: read once per original, when the crop tool is first open on it.
        .task(id: cropToolShown ? key : nil) {
            guard cropToolShown, framing?.key != key, let cropHints else { return }
            let hints = await cropHints(file)
            if !Task.isCancelled { framing = (key, hints) }
        }
        // Q1b: a resize settled with the panel closed: the source picture decoded again for the new box (with the panel
        // open the engine's render is what is shown, and closing it is itself a new box).
        .task(id: panelOpen ? nil : fitBox) { await redecode(file: file, key: key, source: source) }
        .modifier(BeforeAfterFollow(compare: $compare, originalPicture: $originalPicture, file: file, key: key, box: sourceBox,
                                    revision: editor?.original == file ? editor?.session?.revision : nil,
                                    version: strip.original == file ? strip.currentID : nil,
                                    toolShown: toolShown, shows: original))
    }

    /// The crop tool: the whole oriented photo, unturned, at fit, with the frame and handles over it.
    private func cropPicture(_ image: NSImage, session: EditSession, view: CGSize) -> some View {
        let fit = LoupeZoom.fit(image.size, in: view)
        // S2: the heal tool's picture pinches and scrolls to zoom as the loupe's does (this path had no zoom gestures, so a
        // pinch did nothing with the tool open); the crop tool stays at fit.
        let zooms = redEyeTool.wanted || lensBlurBrushing || dodgeBurnBrushing
        let factor = zooms ? LoupeZoom.factor(tier: .full, pixels: fullPixels ?? image.size, fit: fit, backing: displayScale) : 1
        let drawn = zoom.magnification(limit: factor)
        let size = CGSize(width: fit.width * drawn, height: fit.height * drawn)
        let shift = zoom.zoomed ? zoom.offset(fit: fit, factor: drawn, view: view) : .zero
        let rect = CGRect(x: (view.width - size.width) / 2 + shift.width, y: (view.height - size.height) / 2 + shift.height,
                          width: size.width, height: size.height)
        return ZStack {
            Image(nsImage: image).resizable().interpolation(.high)
                .frame(width: size.width, height: size.height)
                .shadow(color: .black.opacity(0.5), radius: ChromeStyle.hoverShadowRadius, y: 2)
                .offset(shift)
                .frame(width: view.width, height: view.height)
                .clipped()
            if redEyeTool.wanted {
                RedEyeOverlay(session: session, tool: redEyeTool, picture: image.size, imageRect: rect).hoverMessagesMuted()
            } else if lensBlurBrushing, let brush = editor?.lensBlurBrush {
                LensBlurBrushOverlay(session: session, tool: brush, picture: image.size, imageRect: rect)
            } else if dodgeBurnBrushing, let brush = editor?.dodgeBurnBrush {
                BrushPaintOverlay(session: session, tool: brush, picture: image.size, imageRect: rect)
            } else {
                CropOverlay(session: session, tool: cropTool, picture: image.size, imageRect: rect, sourcePixels: fullPixels,
                            hints: CropSuggestion.offered(framing?.key == model.currentKey ? framing?.hints : nil)).hoverMessagesMuted()
            }
        }
        .frame(width: view.width, height: view.height)
        .simultaneousGesture(MagnifyGesture()
            .onChanged { pinch in
                let base = pinchBase ?? zoom.magnification(limit: factor)
                pinchBase = base
                zoom.zoom(toward: base * pinch.magnification, at: CGPoint(x: pinch.startLocation.x - view.width / 2, y: pinch.startLocation.y - view.height / 2),
                          fit: fit, view: view, limit: factor)
            }
            .onEnded { _ in pinchBase = nil }, including: zooms ? .all : .subviews)
        .overlay {
            if zooms { healScroll(fit: fit, view: view, factor: factor) }
        }
    }

    /// Two-finger scroll over the heal tool's picture, as over the loupe's: up or down zooms at the pointer; with Option
    /// held it moves the zoomed picture (a drag paints there, so it never pans).
    private func healScroll(fit: CGSize, view: CGSize, factor: CGFloat) -> some View {
        ScrollCatcher { scroll in
            guard !photoOnly.isShown else { return false }
            if scroll.option {
                guard zoom.zoomed else { return false }
                zoom.pan(by: CGSize(width: scroll.dx, height: scroll.dy), fit: fit, view: view, factor: zoom.magnification(limit: factor))
                return true
            }
            guard scroll.dy != 0 else { return false }
            zoom.zoom(toward: LoupeZoom.scrolled(zoom.magnification(limit: factor), by: scroll.dy, limit: factor),
                      at: CGPoint(x: scroll.location.x - view.width / 2, y: scroll.location.y - view.height / 2),
                      fit: fit, view: view, limit: factor)
            return true
        }
    }

    /// The sharp tile of these edits over the zoomed picture, where it sits in the picture's points, or nil when it
    /// does not show (another photo or region, an older revision, a preview, a proof, the crop tool changed).
    private func sharpTile(region: LoupeZoom.Region?, drawnWidth: CGFloat, key: String, previewing: Bool) -> (image: NSImage, rect: CGRect)? {
        guard let region, let tile, !previewing, proofing == nil, tile.cropTool == cropToolActive,
              LoupeZoom.showsTile(key: tile.key, frame: tile.region, revision: tile.revision, over: region, of: key,
                                  revision: editor?.session?.revision, interacting: editor?.session?.interacting == true) else { return nil }
        return (tile.image, SuperLoupe.tileRect(tile.at, frameWidth: region.frameWidth, drawnWidth: drawnWidth))
    }

    /// The picture at fit, or zoomed: click to zoom in at the pointer, drag to pan, click again to return to fit.
    @ViewBuilder
    private func zoomable(_ image: NSImage, key: String, source: OriginalLoupeModel.Source, view: CGSize,
                          focus: FocusPointsFrame, original: Bool = false, heals: Bool = false, masks: Bool = false) -> some View {
        // Until the picture has landed (and so is known to be read) only the preview is certain.
        let tier = LoupeZoom.tier(source: source, reached: model.picture?.reached ?? false)
        let id = fullID(key, source)
        // While edits are shown the id carries the edits' revision, so only a sharp picture of these very edits is used.
        let previewing = showsEdits && editor?.presets.preview.image != nil
        // SP2: the sharp picture has no print layer, so while one is proofed the print render is zoomed instead.
        let layered = printJob(file: model.current, key: key) != nil
        // BA2: the original is its own decode, zoomed as it is: no sharp picture or window of the edits over it.
        let sharpUnproofed = !original && !previewing && !layered && sharp?.id == id ? sharp?.image : nil
        // SP1: a sharp picture whose proof has not landed gives way to the proofed fit picture.
        let sharpImage = sharpUnproofed.flatMap { proofed($0, proofedSharp) }
        let shown = zoom.zoomed ? (sharpImage ?? image) : image
        let fit = LoupeZoom.fit(image.size, in: view)
        let pixels = tier == .full ? (sharpImage?.size ?? fullPixels ?? image.size) : image.size
        // Before the file's size is known a click still zooms (modestly); 1:1 follows once it is.
        let factorTier: LoupeZoom.Tier = tier == .full && sharpImage == nil && fullPixels == nil ? .preview : tier
        let factor = LoupeZoom.factor(tier: factorTier, pixels: pixels, fit: fit, backing: displayScale)
        // `factor` is the most it zooms (1:1); `drawn` is where it is now, between fit and that.
        let drawn = zoom.magnification(limit: factor)
        let region = !original && liveEdits && tier == .full ? zoom.region(fit: fit, factor: drawn, view: view, backing: displayScale) : nil
        let shownReadout = LoupeZoom.Readout.of(zoom: zoom, limit: factor, fit: fit, pixels: pixels, backing: displayScale)
        let shownTile = zoom.zoomed ? sharpTile(region: region, drawnWidth: zoom.zoomedSize(fit: fit, factor: drawn).width, key: key, previewing: previewing) : nil
        Group {
            if zoom.zoomed {
                let size = zoom.zoomedSize(fit: fit, factor: drawn)
                let offset = zoom.offset(fit: fit, factor: drawn, view: view)
                ZStack(alignment: .topLeading) {
                    Image(nsImage: shown).resizable().interpolation(.high)
                        .frame(width: size.width, height: size.height)
                    if let shownTile {
                        Image(nsImage: shownTile.image).resizable().interpolation(.high)
                            .frame(width: shownTile.rect.width, height: shownTile.rect.height)
                            .offset(x: shownTile.rect.minX, y: shownTile.rect.minY)
                    }
                }
                .frame(width: size.width, height: size.height, alignment: .topLeading)
                .offset(offset)
                .frame(width: view.width, height: view.height)
                .clipped()
            } else if let native = FitRenderSize.nativeRect(pixels: Thumbnails.pixels(of: image), view: view, scale: displayScale) {
                // Q1b: a picture made for this view is drawn at its own pixels, on the pixel grid: never resampled again.
                Image(nsImage: image).resizable().interpolation(.high)
                    .frame(width: native.width, height: native.height)
                    .shadow(color: .black.opacity(0.5), radius: ChromeStyle.hoverShadowRadius, y: 2)
                    .offset(x: native.minX, y: native.minY)
                    .frame(width: view.width, height: view.height, alignment: .topLeading)
            } else {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                    .shadow(color: .black.opacity(0.5), radius: ChromeStyle.hoverShadowRadius, y: 2)
                    .frame(width: view.width, height: view.height)
            }
        }
        // FP1: over the picture where it is drawn (zoomed or at fit), clipped with it.
        .overlay {
            if focusPointsOn, focus != .hidden, fit.width > 0, focusLoad?.key == key, let points = focusLoad?.points, !points.areas.isEmpty {
                let size = zoom.zoomed ? zoom.zoomedSize(fit: fit, factor: drawn) : fit
                let shift = zoom.zoomed ? zoom.offset(fit: fit, factor: drawn, view: view) : .zero
                FocusPointsOverlay(points: points, frame: focus,
                                   imageRect: CGRect(x: (view.width - size.width) / 2 + shift.width, y: (view.height - size.height) / 2 + shift.height,
                                                     width: size.width, height: size.height))
                    .clipped()
            }
        }
        // LB4: Visualize Depth and the focal-range picker, over the picture where it is drawn, clipped with it.
        .overlay {
            if !original, showsEdits, fit.width > 0, let session = editor?.session, let depth = editor?.lensBlurDepth, depth.visualize || depth.picking {
                let size = zoom.zoomed ? zoom.zoomedSize(fit: fit, factor: drawn) : fit
                let shift = zoom.zoomed ? zoom.offset(fit: fit, factor: drawn, view: view) : .zero
                LensBlurDepthOverlay(session: session, tool: depth,
                                     imageRect: CGRect(x: (view.width - size.width) / 2 + shift.width, y: (view.height - size.height) / 2 + shift.height,
                                                       width: size.width, height: size.height))
                    .clipped()
            }
        }
        // HEAL-UX Q5: the heal tool over the cropped picture where it is drawn (zoomed, native or at fit), so the loupe's
        // own zoom, keys, sharp picture and zoomed window all work while healing. Its gestures win over the loupe's
        // click-to-zoom and drag-to-pan; the scroll still zooms (Option-scroll pans).
        .overlay {
            if heals, fit.width > 0, let session = editor?.session {
                let rect = pictureRect(image, fit: fit, drawn: drawn, view: view)
                HealOverlay(session: session, tool: healTool, picture: image.size, imageRect: rect, cropped: true).hoverMessagesMuted()
            }
        }
        .overlay {
            if masks, fit.width > 0, let session = editor?.session, let tool = editor?.maskTool {
                MaskOverlay(session: session, tool: tool, imageRect: pictureRect(image, fit: fit, drawn: drawn, view: view), view: view,
                            pressed: { typing = nil; focused = true })
            }
        }
        .contentShape(Rectangle())
        .pointerStyle(LoupeCursor.of(zoomed: zoom.zoomed, canZoom: LoupeZoom.canZoom(factor: factor),
                                     toolShown: cropToolShown || healToolShown || redEyeToolShown, dragging: panning).style)
        .gesture(SpatialTapGesture().onEnded { tap in
            click(at: CGPoint(x: tap.location.x - view.width / 2, y: tap.location.y - view.height / 2),
                  key: key, source: source, tier: tier, fit: fit, view: view, factor: factor)
        })
        .gesture(DragGesture(minimumDistance: 4)
            .onChanged { drag in
                let delta = CGSize(width: drag.translation.width - lastDrag.width, height: drag.translation.height - lastDrag.height)
                lastDrag = drag.translation
                panning = true
                zoom.pan(by: delta, fit: fit, view: view, factor: zoom.magnification(limit: factor))
            }
            .onEnded { _ in
                lastDrag = .zero
                panning = false
            })
        // The magnifier at the pointer, only when switched on in Settings › Test Features; it draws the picture already on screen.
        .overlay {
            if superLoupe, !publicHidden(key), fit.width > 0 {
                let size = zoom.zoomed ? zoom.zoomedSize(fit: fit, factor: drawn) : fit
                let shift = zoom.zoomed ? zoom.offset(fit: fit, factor: drawn, view: view) : .zero
                SuperLoupeLens(image: shown, drawn: size,
                               origin: CGPoint(x: (view.width - size.width) / 2 + shift.width, y: (view.height - size.height) / 2 + shift.height),
                               zoomed: zoom.zoomed, dragging: panning, toolShown: lensAway,
                               tile: shownTile)
            }
        }
        // Pinch zooms about where it began.
        .simultaneousGesture(MagnifyGesture()
            .onChanged { pinch in
                let base = pinchBase ?? zoom.magnification(limit: factor)
                pinchBase = base
                let before = zoom.zoomed
                zoom.zoom(toward: base * pinch.magnification, at: CGPoint(x: pinch.startLocation.x - view.width / 2, y: pinch.startLocation.y - view.height / 2),
                          fit: fit, view: view, limit: factor)
                zoomChanged(from: before, key: key, source: source, tier: tier)
            }
            .onEnded { _ in pinchBase = nil })
        // Two-finger scroll over the picture: up or down zooms at the pointer; with Option held it moves the zoomed picture.
        .overlay {
            ScrollCatcher { scroll in
                guard !photoOnly.isShown else { return false }
                let before = zoom.zoomed
                if scroll.option {
                    guard zoom.zoomed else { return false }
                    zoom.pan(by: CGSize(width: scroll.dx, height: scroll.dy), fit: fit, view: view, factor: zoom.magnification(limit: factor))
                    return true
                }
                guard scroll.dy != 0 else { return false }
                zoom.zoom(toward: LoupeZoom.scrolled(zoom.magnification(limit: factor), by: scroll.dy, limit: factor),
                          at: CGPoint(x: scroll.location.x - view.width / 2, y: scroll.location.y - view.height / 2),
                          fit: fit, view: view, limit: factor)
                zoomChanged(from: before, key: key, source: source, tier: tier)
                return true
            }
        }
        .onChange(of: shownReadout, initial: true) { _, now in readout = now }
        .task(id: ProofAsk(source: SoftProofAsk.source(proofing: proofing != nil, of: zoom.zoomed ? sharpUnproofed : nil), settings: proofing?.settings)) {
            if let made = await makeProof(of: zoom.zoomed ? sharpUnproofed : nil) { proofedSharp = made }
        }
        .onChange(of: LoupeNavigatorInfo(key: key, image: untinted(image, key: key), zoom: zoom, fit: fit, view: view, magnification: drawn, limit: factor,
                                         hundredPercent: fit.width > 0 ? pixels.width / displayScale / fit.width : 1),
                  initial: true) { _, now in navigatorInfo = now }
        // Fit and Click 1:1 from the bottom bar: all the way in is about the middle of the view, the pointer being on the button.
        .onChange(of: zoomRequest) { _, request in
            guard let request else { return }
            let before = zoom.zoomed
            switch request.ask {
            case .fit: zoom.reset()
            case .oneToOne: zoom.oneToOne(fit: fit, view: view, limit: factor)
            case .fill: zoom.zoom(toward: NavigatorModel.fillMagnification(fit: fit, view: view, limit: factor), at: .zero, fit: fit,
                                  view: view, limit: factor)
            case let .magnify(level): zoom.zoom(toward: level, at: .zero, fit: fit, view: view, limit: factor)
            case let .focus(spot):
                if zoom.zoomed {
                    zoom.focus = LoupeZoom.clamp(spot, zoomedSize: zoom.zoomedSize(fit: fit, factor: drawn), view: view)
                }
            }
            zoomChanged(from: before, key: key, source: source, tier: tier)
        }
        // Zoomed with the edits shown: only the window on screen, newest wins (a pan or an edit asks again).
        .task(id: region.map { RegionAsk(key: key, revision: editor?.session?.revision, region: $0, draft: drafting,
                                         blend: superDenoiseBlend(model.current), mask: shownMask) }) {
            guard let region else { regionAsked = nil; return }
            // A scroll or pinch changes the region many times a second: only the one that holds still for a moment is asked
            // for (the task is cancelled by the next id, so the others never reach the engine).
            let wait = LoupeZoom.settle(region, after: regionAsked?.key == key ? regionAsked?.region : nil)
            if wait > .zero { try? await Task.sleep(for: wait) }
            guard !Task.isCancelled else { return }
            regionAsked = (key, region)
            await renderRegion(file: model.current, key: key, region: region, draft: drafting, mask: shownMask)
        }
    }

    /// Where the picture is drawn in the view: zoomed, at its own pixels, or at fit.
    private func pictureRect(_ image: NSImage, fit: CGSize, drawn: CGFloat, view: CGSize) -> CGRect {
        if zoom.zoomed {
            let size = zoom.zoomedSize(fit: fit, factor: drawn)
            let shift = zoom.offset(fit: fit, factor: drawn, view: view)
            return CGRect(x: (view.width - size.width) / 2 + shift.width, y: (view.height - size.height) / 2 + shift.height,
                          width: size.width, height: size.height)
        }
        if let native = FitRenderSize.nativeRect(pixels: Thumbnails.pixels(of: image), view: view, scale: displayScale) { return native }
        return CGRect(x: (view.width - fit.width) / 2, y: (view.height - fit.height) / 2, width: fit.width, height: fit.height)
    }

    /// What the Navigator, Histogram and Vectorscope read: never a picture with a mask in red over it, but the last one without.
    private func untinted(_ image: NSImage, key: String) -> NSImage {
        guard edited?.mask != nil, image === edited?.image, let kept = navigatorInfo, kept.key == key else { return image }
        return kept.image
    }

    private func click(at point: CGPoint, key: String, source: OriginalLoupeModel.Source, tier: LoupeZoom.Tier, fit: CGSize, view: CGSize,
                       factor: CGFloat) {
        let before = zoom.zoomed
        zoom.click(at: point, fit: fit, view: view, factor: factor)
        zoomChanged(from: before, key: key, source: source, tier: tier)
    }

    /// Whatever moved the zoom (a click, Fit, Click 1:1, scroll, pinch): out of fit asks for the sharp picture, back to fit
    /// withdraws it. Moving between levels while zoomed changes nothing here.
    private func zoomChanged(from before: Bool, key: String, source: OriginalLoupeModel.Source, tier: LoupeZoom.Tier) {
        guard zoom.zoomed != before else { return }
        guard zoom.zoomed else {
            leaveZoom()
            return
        }
        guard tier == .full else { return }
        // The window on screen is rendered on its own (renderRegion): no whole picture at its own size is needed.
        if liveEdits { return }
        // The soft zoom is on screen already; the sharp picture replaces it when it lands, if it is still wanted.
        let id = fullID(key, source)
        if let hit = pictures.cached(id) {
            sharp = (id, hit)
            return
        }
        let request = requests.begin(for: id)
        let file = model.current
        (loadingFull, fullFailed) = (true, false)
        Task { @MainActor in
            let image = showsEdits ? await editedFullSize(file) : await fullSize(file, key)
            let now = fullID(model.currentKey, self.source(model.currentKey))
            guard requests.accepts(request, for: id, current: now) else {
                // Superseded (another edit, another photo): the newest ask still on screen would stop its own note.
                if requests.number == request { loadingFull = false }
                return
            }
            loadingFull = false
            if let image {
                pictures.keep(image, for: id)
                sharp = (id, image)
            } else {
                fullFailed = true
            }
        }
    }

    /// Back to fit: any full-size ask still running is withdrawn and its note goes.
    private func leaveZoom() {
        zoom.reset()
        requests.cancel()
        (sharp, loadingFull, fullFailed, lastDrag) = (nil, false, false, .zero)
        tile = nil
    }

    private func header(file: URL, key: String, source: OriginalLoupeModel.Source) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                barButton("chevron.left", help: "Previous original (←)", enabled: stripOffset(-1) != nil) { if let offset = stripOffset(-1) { go(offset) } }
                    .navigationTag("originalLoupe.previous")
                barButton("chevron.right", help: "Next original (→)", enabled: stripOffset(1) != nil) { if let offset = stripOffset(1) { go(offset) } }
                    .navigationTag("originalLoupe.next")
            }
            // The photo first; the photoshoot under it, smaller and greyer. Every line is always there (blank when empty),
            // so the bar never changes height.
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 10) {
                    Text(file.lastPathComponent).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    Text(LoupeBars.position(model.shownPosition.index, of: model.shownPosition.count)).font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
                }
                Text(photoInfo(key).isEmpty ? " " : photoInfo(key)).font(.system(size: 11)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                Text(photoshootLine(key)).font(.system(size: 10)).foregroundStyle(.white.opacity(0.58)).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                viewTitle
                undoButtons
                savedLine
                galleryButton(key: key)
                // Always in its slot; dimmed where editing is not offered or the file can't be read.
                Button { toggleEditor(source: source) } label: {
                    Image(systemName: "slider.horizontal.3").font(.system(size: 12, weight: .semibold))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(RoundToolButtonStyle(onLoupe: true, active: panelOpen))
                // A shown panel can always be hidden, even on a photo that can't be edited.
                .disabled(!editable(source) && !panelOpen)
                .opacity(editable(source) || panelOpen ? 1 : 0.35)
                .hoverMessage(editor == nil ? EditWords.notOfferedHelp : panelOpen ? EditWords.closeHelp : editable(source) ? EditWords.openHelp : EditWords.cannotEditHelp)
                .navigationTag("originalLoupe.edit")
                Button(action: close) {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .semibold))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(RoundToolButtonStyle(onLoupe: true))
                .hoverMessage("Back to the Originals (Esc)")
                .navigationTag("originalLoupe.close")
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .frame(height: LoupeBars.barHeight)
        // A double-click on the bar zooms the window to full size (not full screen: the green button keeps that). On the
        // bar itself, in front of its fill; the buttons are children and take their own clicks first.
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { WindowZoom.doubleClick(clickCount: 2, window: NSApp.keyWindow) }
        .background(Theme.loupeBar)
        .navigationTag("originalLoupe.topBar")
    }

    /// EDG1: the Gallery switch, in its own slot left of the edit toggle; off in decision mode.
    private func galleryButton(key: String) -> some View {
        Button { centre.toggle(current: key) } label: {
            Label(EditorCentre.label, systemImage: "square.grid.3x2")
                .labelStyle(.titleAndIcon)
                .font(.system(size: 11, weight: .semibold))
                .frame(height: 28)
        }
        .buttonStyle(.tool)
        .glitchHighlight(centre.showsGallery, cornerRadius: 6)
        .disabled(decision != nil)
        .hoverMessage(centre.showsGallery ? EditorCentre.backHelp : EditorCentre.help)
        .accessibilityLabel(EditorCentre.label)
        .navigationTag("originalLoupe.gallery")
    }

    /// 208-D4: DECISION MODE or RAW EDITOR, at the top left of Undo and Redo, in the RGB glitch split when that option is on.
    @ViewBuilder
    private var viewTitle: some View {
        if let title = LoupeViewTitle.title(deciding: decision != nil, editorOpen: panelOpen) {
            GlitchTitle(title: title, size: 15, glitched: true, weight: .semibold)
                .foregroundStyle(.white.opacity(0.9))
                .fixedSize()
                .padding(.trailing, 4)
        }
    }

    /// Undo and Redo, left of the Saved line, while the panel is open. ⌘Z and ⇧⌘Z are Edit › Undo and Redo, which reach
    /// this session through `EditorUndoBridge` while the panel is open (CRASH-UNDO).
    @ViewBuilder
    private var undoButtons: some View {
        if let editor, panelOpen {
            let session = editor.session
            headerButton("arrow.uturn.backward", help: EditWords.undoHelp, enabled: session?.canUndo == true) { session?.undo() }
                .accessibilityLabel(EditWords.undo)
            headerButton("arrow.uturn.forward", help: EditWords.redoHelp, enabled: session?.canRedo == true) { session?.redo() }
                .accessibilityLabel(EditWords.redo)
        }
    }

    private func headerButton(_ symbol: String, help: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).frame(width: 28, height: 28)
        }
        .buttonStyle(RoundToolButtonStyle(onLoupe: true))
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
        .hoverMessage(help)
    }

    /// The Saved line, left of the edit toggle: only while the panel is open (the toggle and the X keep their places).
    @ViewBuilder
    private var savedLine: some View {
        if let editor, panelOpen {
            let line = EditPanel.statusLine(phase: editor.phase, session: editor.session)
            Label(line.text, systemImage: line.tone == .warning ? "exclamationmark.triangle" : line.tone == .busy ? "arrow.triangle.2.circlepath" : "checkmark.circle")
                .font(.system(size: 11))
                .foregroundStyle(line.tone == .warning ? Color.orange : Color.white.opacity(0.6))
                .lineLimit(1).truncationMode(.tail)
                // A floor, so Undo and Redo to its left stay put as "Saved" and "Saving…" swap.
                .frame(minWidth: 72, maxWidth: 240, alignment: .trailing)
                .fixedSize(horizontal: true, vertical: false)
                .hoverMessage(line.text)
        }
    }

    private func photoInfo(_ key: String) -> String { info?.key == key ? info?.info.line ?? "" : "" }

    private func photoshootLine(_ key: String) -> String {
        let line = [photoshootName, marks(key).edited.map(DevelopedOriginals.help)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        return line.isEmpty ? " " : line
    }

    /// The bottom bar: Quality stars, the marks (select for editing, flag for deletion, content flags read only), the offline
    /// or zoom note, the zoom level in its own slot, then `Click 1:1` and `Fit` (zoom slice). Every
    /// slot is always there, so stepping and zooming never move anything.
    private func footer(key: String, source: OriginalLoupeModel.Source) -> some View {
        let mark = marks(key)
        let offline = OriginalLoupeModel.note(for: source, reached: model.picture?.reached ?? true)
        let zoomNote = loadingFull ? "Loading full size" : (fullFailed ? "Full size isn't available" : nil)
        let note = offline ?? zoomNote
        return HStack(spacing: 10) {
            Text("Rate this photo").font(.system(size: 11)).foregroundStyle(.white.opacity(0.6)).lineLimit(1).fixedSize()
            // Decision mode: one rating control, X (flag for deletion) left of the stars.
            RatingControl(marks: DecisionMarks(stars: mark.quality, flagged: mark.flagged), canFlag: OriginalLoupeModel.canFlag(on: side),
                          deciding: decision != nil, rate: { markCommand(.rate($0), key) }, flag: { markCommand(.apply($0 ? .flag : .unflag), key) })
            Rectangle().fill(Theme.loupeRule(0.15)).frame(width: 1, height: 16)
            // The pick flag (P, and U to clear), through the same command: the box shows the state.
            Toggle(isOn: Binding(get: { mark.picked }, set: { markCommand(OriginalLoupeModel.pickCommand($0), key) })) {
                Text(OriginalLoupeModel.pickLabel(on: side)).font(.system(size: 11))
            }
            .toggleStyle(.checkbox)
            .focusable(false)
            .hoverMessage(OriginalLoupeModel.pickHelp(on: side))
            .accessibilityLabel(OriginalLoupeModel.pickLabel(on: side))
            markLabel("eye.trianglebadge.exclamationmark",
                      mark.content.isEmpty ? "No content flags" : ContentFlag.labels(mark.content).joined(separator: ", "),
                      on: !mark.content.isEmpty)
            // The help of the control under the pointer; the key list when none is.
            Group {
                if let text = hover.text {
                    Text(text).font(Theme.TypeScale.small).foregroundStyle(.white.opacity(0.85)).lineLimit(1).truncationMode(.tail)
                } else {
                    LoupeHintStrip(hints: decision == nil ? OriginalLoupeModel.hints(on: side) : DecisionMode.hints)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipped()
            .padding(.leading, 6)
            .layoutPriority(-1)
            Label(note ?? " ", systemImage: note == nil ? "circle" : (offline == nil ? "magnifyingglass" : (source == .missing ? "questionmark.square.dashed" : PreviewCache.offlineSymbol)))
                .labelStyle(.titleAndIcon)
                .font(.system(size: 11)).foregroundStyle(.white.opacity(0.6))
                .opacity(note == nil ? 0 : 1)
                .hoverMessage(source == .missing ? "" : PreviewCache.offlineNote)
            // The level has its own fixed-width slot, so neither it nor the two buttons beside it ever move.
            Text(readout.text).font(.system(size: 11, weight: .medium)).monospacedDigit().foregroundStyle(.white.opacity(0.6))
                .frame(width: 44, alignment: .trailing)
                .hoverMessage(LoupeBars.zoomHelp)
                .accessibilityLabel("Zoom \(readout.text)")
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .frame(height: LoupeBars.bottomBarHeight)
        .background(Theme.loupeBar)
        .navigationTag("originalLoupe.bottomBar")
    }

    private func markButton(_ symbol: String, _ help: String, on: Bool, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(on ? Color.white : Color.white.opacity(0.35))
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .hoverMessage(help)
        .accessibilityLabel(help)
    }

    /// The right-hand tool rail: Develop shows or hides the editing panel; a tool that is not live is greyed and inert.
    /// The rail icon's tooltip (the reorder switch, a tool not built yet, heal, crop, or just the name).
    private func railHelp(_ tool: LoupeBars.Tool, offered: Bool) -> String {
        if tool.reorderTool { return editor?.reordering == true ? EditWords.reorderDoneHelp : EditWords.reorderHelp }
        if tool.historyTool { return historyShown ? HistoryWords.closeHelp : HistoryWords.openHelp }
        if tool.maskTool { return masksShown ? MaskWords.closeHelp : MaskWords.openHelp }
        if !tool.live { return "\(tool.name): \(LoupeBars.comingLater)" }
        if tool.healTool { return !offered ? EditWords.healToolUnavailableHelp : retouchShown ? RetouchWords.railCloseHelp : RetouchWords.railHelp }
        if tool.redEyeTool { return !offered ? EditWords.redEyeToolUnavailableHelp : redEyeToolShown ? EditWords.redEyeToolCloseHelp : EditWords.redEyeToolHelp }
        if tool.duplicateTool { return !offered ? VersionStripWords.duplicatePhotoUnavailableHelp : strip.barShown ? VersionStripWords.duplicatePhotoHideHelp : VersionStripWords.duplicatePhotoShowHelp }
        if !tool.cropTool { return tool.name }
        return !offered ? EditWords.cropToolUnavailableHelp : cropToolShown ? EditWords.cropToolCloseHelp : EditWords.cropToolHelp
    }

    /// One tool of the rail (Develop to History, and Arrange panels at the foot).
    @ViewBuilder
    private func railButton(_ tool: LoupeBars.Tool, source: OriginalLoupeModel.Source) -> some View {
        let framed = tool.cropTool || tool.healTool || tool.redEyeTool
        let offered = tool.live && (!framed || editable(source) || showsEdits) && (!tool.reorderTool || editor != nil)
            && (!tool.duplicateTool || versions != nil && editor != nil)
        let lit = tool.reorderTool ? editor?.reordering == true : tool.cropTool ? cropToolShown : tool.healTool ? retouchShown : tool.redEyeTool ? redEyeToolShown
            : tool.historyTool ? historyShown : tool.maskTool ? masksShown : tool.duplicateTool ? offered && strip.barShown : tool.live && panelOpen && !historyShown && !masksShown
        Button {
            if tool.duplicateTool { strip.barShown.toggle() } else if tool.reorderTool { editor?.reordering.toggle() } else if tool.cropTool { toggleCrop(source: source) } else if tool.healTool { toggleRetouch(source: source) } else if tool.redEyeTool { toggleRedEye(source: source) } else if tool.historyTool { toggleDock(.history, source: source) } else if tool.maskTool { toggleDock(.masks, source: source) } else if tool.live, historyShown || masksShown { editor?.dockView = .develop } else if tool.live { toggleEditor(source: source) }
        } label: {
            VStack(spacing: 3) {
                Image(systemName: tool.symbol).font(.system(size: 15, weight: .regular))
                Text(tool.name)
                    .font(.system(size: 9.5, weight: lit ? .semibold : .regular))
                    .lineLimit(2).multilineTextAlignment(.center)
                    .minimumScaleFactor(0.85)
            }
            .padding(.horizontal, 2)
            .frame(width: LoupeBars.toolRailWidth - 8, height: LoupeBars.toolRailButtonHeight)
            .glitchHighlight(lit, cornerRadius: ChromeStyle.corner)
            .frame(width: LoupeBars.toolRailWidth)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!offered)
        .foregroundStyle(lit && offered ? Theme.accent : Color.white.opacity(offered ? 0.85 : 0.25))
        .hoverMessage(railHelp(tool, offered: offered))
        .accessibilityLabel(tool.name)
    }

    private func toolRail(source: OriginalLoupeModel.Source) -> some View {
        VStack(spacing: 4) {
            ForEach(LoupeBars.tools(deciding: decision != nil), id: \.name) { tool in railButton(tool, source: source) }
            // FP1: a view option like Soft Proof. 208-E: both sit directly under History, then Export, with Arrange panels
            // alone at the foot. Its word says when the photo on screen has nothing to show (the button's frame is fixed).
            Button { UISettings.shared.focusPoints.toggle() } label: {
                VStack(spacing: 3) {
                    Image(systemName: "viewfinder").font(.system(size: 15, weight: .regular))
                    Text(FocusPointsDisplay.railName(on: focusPointsOn, load: focusLoad?.key == model.currentKey ? focusLoad : nil))
                        .font(.system(size: 9.5, weight: focusPointsOn ? .semibold : .regular))
                        .lineLimit(2).multilineTextAlignment(.center).minimumScaleFactor(0.85)
                }
                .padding(.horizontal, 2)
                .frame(width: LoupeBars.toolRailWidth - 8, height: LoupeBars.toolRailButtonHeight)
                .glitchHighlight(focusPointsOn, cornerRadius: ChromeStyle.corner)
                .frame(width: LoupeBars.toolRailWidth)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(focusPointsOn ? Theme.accent : Color.white.opacity(0.85))
            .hoverMessage(FocusPointsDisplay.help(on: focusPointsOn, load: focusLoad?.key == model.currentKey ? focusLoad : nil))
            .accessibilityLabel(FocusPointsWords.railName)
            .navigationTag("originalLoupe.focusPoints")
            // SP1: above Export at the foot, so no tool above moves; lit while the proof is on.
            Button { softProof.toggle() } label: {
                VStack(spacing: 3) {
                    Image(systemName: softProof.isOn ? "printer.fill" : "printer").font(.system(size: 15, weight: .regular))
                    Text(SoftProofWords.railName).font(.system(size: 9.5, weight: softProof.isOn ? .semibold : .regular))
                        .lineLimit(2).multilineTextAlignment(.center).minimumScaleFactor(0.85)
                }
                .padding(.horizontal, 2)
                .frame(width: LoupeBars.toolRailWidth - 8, height: LoupeBars.toolRailButtonHeight)
                                .frame(width: LoupeBars.toolRailWidth)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(softProof.isOn ? Theme.accent : Color.white.opacity(0.85))
            .hoverMessage(softProof.isOn ? SoftProofWords.railOnHelp : SoftProofWords.railOffHelp)
            .accessibilityLabel(SoftProofWords.railName)
            .navigationTag("originalLoupe.softProof")
            // E2: under Soft Proof (208-E: it used to be last, at the foot, where Arrange panels now is).
            let exportable = offersExport && source != .offline && source != .missing
            Button { exportPhoto(model.current) } label: {
                VStack(spacing: 3) {
                    Image(systemName: LoupeBars.exportSymbol).font(.system(size: 15, weight: .regular))
                    Text(ExportWords.railName).font(.system(size: 9.5, weight: .regular))
                        .lineLimit(2).multilineTextAlignment(.center).minimumScaleFactor(0.85)
                }
                .padding(.horizontal, 2)
                .frame(width: LoupeBars.toolRailWidth - 8, height: LoupeBars.toolRailButtonHeight)
                .frame(width: LoupeBars.toolRailWidth)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!exportable)
            .foregroundStyle(.white.opacity(exportable ? 0.85 : 0.25))
            .hoverMessage(ExportWords.railHelp)
            .accessibilityLabel(ExportWords.railHelp)
            .navigationTag("originalLoupe.export")
            Spacer(minLength: 0)
            railButton(LoupeBars.arrange, source: source)
                .padding(.bottom, 8)
        }
        .padding(.top, 8)
        .frame(width: LoupeBars.toolRailWidth)
        .frame(maxHeight: .infinity)
        .background(Theme.loupeBar)
        .navigationTag("originalLoupe.toolRail")
    }

    private func stripClick(_ file: URL, offset: Int) {
        let flags = NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags
        let click = StripClick.resolve(command: flags.contains(.command), shift: flags.contains(.shift))
        if click == .plain { go(offset) } else { stripSelect(click, file, stripFiles, model.current) }
    }

    /// Every original of the list in a strip, the one on screen marked; a click goes there, saving first as the arrows do.
    private func filmstrip(key: String) -> some View {
        let visible = FilmstripFilter.visible(matching: stripMatching, keys: model.keys, current: model.index, hidden: model.hidden)
        return HStack(spacing: 0) {
            stripFilterControl(shown: visible.count)
            filmstripTiles(key: key, visible: visible)
        }
        .onHover { filmstripHovered = $0 }
        .frame(height: UISettings.shared.filmstripHeight)
        .background(Theme.loupeBar)
        .overlay(alignment: .top) { filmstripHandle }
        // Dimmed and a little see-through until the pointer is over it: the panel and its tiles together.
        .opacity(LoupeBars.filmstripOpacity(hovered: filmstripHovered))
        .animation(reduceMotion ? nil : .easeInOut(duration: LoupeBars.filmstripFadeSeconds), value: filmstripHovered)
        .navigationTag("originalLoupe.filmstrip")
        .onAppear { reevaluateStrip() }
        .onChange(of: stripFilter.wrappedValue) { reevaluateStrip() }
    }

    /// EDG1: the gallery in place of the picture and the strip: the strip's own photos (its filter, the Rejected left out),
    /// with the strip's filter at its start.
    private func galleryColumn(key: String) -> some View {
        let visible = FilmstripFilter.visible(matching: stripMatching, keys: model.keys, current: model.index, hidden: model.hidden)
        let entries = visible.map { EditorGalleryView.Entry(index: $0, file: model.files[$0], key: model.keys[$0], preview: preview(model.files[$0], model.keys[$0])) }
        return HStack(alignment: .top, spacing: 0) {
            stripFilterControl(shown: visible.count)
                .background(Theme.loupeBar)
            EditorGalleryView(entries: entries, currentKey: key, anchor: centre.anchor, checked: checkedPhotos,
                              isEdited: isEdited, isPicked: isPicked, hasCopies: hasCopies, shownName: shownName, publicHidden: publicHidden,
                              offFilter: { !(stripMatching?.contains($0) ?? true) },
                              tap: galleryTap, menu: { photoActions(file: $0.file, key: $0.key) })
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTag("originalLoupe.galleryView")
        .onAppear { reevaluateStrip() }
        .onChange(of: stripFilter.wrappedValue) { reevaluateStrip() }
    }

    /// EDG1: a click is the strip's (a plain one shows the photo, ⌘ and ⇧ check); a double-click opens the photo.
    private func galleryTap(_ entry: EditorGalleryView.Entry, count: Int) {
        let flags = NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags
        switch EditorCentre.Click.resolve(clickCount: count, command: flags.contains(.command), shift: flags.contains(.shift)) {
        case .open:
            if let offset = centre.open(entry.key, keys: model.keys, current: model.index), offset != 0 { go(offset) }
        case .strip(.plain):
            if entry.index == model.index { stripSelect(.plain, entry.file, stripFiles, model.current) } else { go(entry.index - model.index) }
        case .strip(let click):
            stripSelect(click, entry.file, stripFiles, model.current)
        }
    }

    /// FILMH1: the strip's top edge, dragged up to make it taller (down, shorter); a double-click puts it back to 76.
    private var filmstripHandle: some View {
        Capsule().fill(Color.white.opacity(0.35)).frame(width: 36, height: 3)
            .frame(maxWidth: .infinity).frame(height: 10)
            .contentShape(Rectangle())
            .onHover { inside in if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() } }
            .onTapGesture(count: 2) { UISettings.shared.filmstripHeight = Double(LoupeBars.filmstripHeight) }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { drag in
                    let start = filmstripDragStart ?? UISettings.shared.filmstripHeight
                    filmstripDragStart = start
                    UISettings.shared.filmstripHeight = LoupeBars.clampedFilmstripHeight(start - drag.translation.height)
                }
                .onEnded { _ in filmstripDragStart = nil })
            .help("Drag to change the strip's height. Double-click to reset it.")
            .accessibilityLabel("Filmstrip height")
            .navigationTag("originalLoupe.filmstripHandle")
    }

    /// The arrows' step: to the next photo that passes the filter in that direction (any photo with the filter off).
    private func stripOffset(_ direction: Int) -> Int? {
        FilmstripFilter.offset(from: model.index, direction: direction, matching: stripMatching, keys: model.keys, hidden: model.hidden)
    }

    private var stepCommands: StepCommands {
        let (previous, next) = (stripOffset(-1), stripOffset(1))
        return StepCommands(previous: previous.map { offset in { go(offset) } }, next: next.map { offset in { go(offset) } })
    }

    /// The photos the strip shows now, in order.
    private var stripFiles: [URL] {
        FilmstripFilter.visible(matching: stripMatching, keys: model.keys, current: model.index, hidden: model.hidden).map { model.files[$0] }
    }

    private func reevaluateStrip() {
        stripMatching = stripFilter.wrappedValue.matching(keys: model.keys, facts: filterFacts)
        keepSelected(stripFiles)
    }

    /// FILTER1: one small fixed-width menu at the strip's start; its label is always "N of M", so nothing moves.
    private func stripFilterControl(shown: Int) -> some View {
        let filter = stripFilter
        let originals = side == .originals
        return Menu {
            Toggle(OriginalLoupeModel.pickLabel(on: side), isOn: filter.picksOnly)
            // BATCH3A: decision mode's Undecided (and wherever it was left on, so it can be turned off).
            if originals, decision != nil || filter.wrappedValue.undecidedOnly {
                Toggle(DecisionMode.undecidedFilter, isOn: filter.undecidedOnly)
            }
            Picker("Quality", selection: filter.minQuality) {
                Text("Any quality").tag(0)
                ForEach(3...5, id: \.self) { Text($0 == 5 ? "5 stars" : "\($0) stars and above").tag($0) }
            }
            if originals {
                Picker("Edited", selection: filter.edited) {
                    Text("Edited or not").tag(FilmstripFilter.Edited.any)
                    Text("Edited").tag(FilmstripFilter.Edited.edited)
                    Text("Not edited").tag(FilmstripFilter.Edited.notEdited)
                }
                Toggle("Not exported yet", isOn: filter.notExportedOnly)
                // FIN2: hidden (UneditedPicks.offered).
                if UneditedPicks.offered {
                    Toggle(UneditedPicks.label(model.keys.filter { filterFacts($0).uneditedPick }.count), isOn: filter.uneditedPicksOnly)
                }
            }
            Divider()
            Button("Show all") { filter.wrappedValue = FilmstripFilter() }.disabled(!filter.wrappedValue.isActive)
        } label: {
            VStack(spacing: 3) {
                Image(systemName: filter.wrappedValue.isActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    .font(.system(size: 12))
                Text(FilmstripFilter.countText(shown: shown, total: model.shownIndices.count))
                    .font(.system(size: 10)).monospacedDigit().lineLimit(1)
                    .foregroundStyle(Theme.accent)
            }
            .foregroundStyle(filter.wrappedValue.isActive ? Theme.accent : Color.white.opacity(0.6))
            .frame(width: 76, height: UISettings.shared.filmstripHeight)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Filter the strip. The photo on screen always stays in it; the arrows move through what shows.")
        .accessibilityLabel("Filmstrip filter")
        .navigationTag("originalLoupe.filmstripFilter")
    }

    private func filmstripTiles(key: String, visible: [Int]) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 6) {
                    ForEach(visible, id: \.self) { index in
                        let (file, tileKey) = (model.files[index], model.keys[index])
                        FilmstripTile(url: preview(file, tileKey), current: tileKey == key, checked: checkedPhotos.contains(file), edited: isEdited(tileKey), picked: isPicked(tileKey), copies: hasCopies(tileKey), shownName: shownName(tileKey),
                                      offFilter: !(stripMatching?.contains(tileKey) ?? true), stripHeight: UISettings.shared.filmstripHeight,
                                      hidden: publicHidden(tileKey))
                            .onTapGesture { stripClick(file, offset: index - model.index) }
                            // E2: right-click a strip photo to export it. OPEN1: the same list as the Photo menu.
                            .contextMenu { PhotoMenuItems(entries: photoActions(file: file, key: tileKey).entries) }
                            .id(tileKey)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
            }
            .onChange(of: key) { withAnimation(nil) { proxy.scrollTo(key, anchor: .center) } }
            .onAppear { proxy.scrollTo(key, anchor: .center) }
        }
    }

    /// OPEN1: the right-click actions on a photo, for the filmstrip's menu and (the photo on screen) the Photo menu.
    private func photoActions(file: URL, key: String) -> PhotoMenuCommands {
        let unreachable = source(key) == .offline || source(key) == .missing
        return PhotoMenuCommands(
            duplicate: versions == nil || editor == nil || strip.busy || unreachable ? nil : { duplicatePhoto(file, key: key) },
            copySettings: editor == nil || unreachable ? nil : { copySettings(of: file) },
            pasteSettings: pasteSettings == nil || !EditCopyPaste.shared.canPaste || BatchPaste.shared.isRunning || unreachable ? nil : { pasteSettings?(file) },
            matchToFrame: matchToFrame == nil || BatchPaste.shared.isRunning || unreachable ? nil : { matchToFrame?(file) },
            export: !offersExport || unreachable ? nil : { exportPhoto(file) },
            resetToOriginal: resetToOriginal == nil || ResetToOriginal.shared.isRunning || unreachable ? nil : { resetToOriginal?(file) },
            showInFinder: unreachable ? nil : { PhotoMenuCommands.revealInFinder(file) },
            version: versionActions(file: file, key: key),
            photoName: file.lastPathComponent)
    }

    /// OPEN1: the version strip's chip menu for the version shown, when the strip is offered for this photo.
    private func versionActions(file: URL, key: String) -> [PhotoMenuCommands.Entry]? {
        guard versions != nil, strip.offered, strip.original == file, let chip = strip.chips.first(where: \.isCurrent) else { return nil }
        let (strip, editor, preset) = (strip, editor, marks(key).preset)
        let free = !strip.busy
        return PhotoMenuCommands.version(
            duplicate: free ? { _ = Task { @MainActor in await strip.duplicate(chip.id, editor: editor, mainLastPreset: preset) } } : nil,
            rename: free ? { strip.renaming = chip.id } : nil,
            delete: free && chip.canDelete ? { _ = Task { @MainActor in await strip.delete(chip.id, editor: editor) } } : nil,
            newFromOriginal: free ? { _ = Task { @MainActor in await strip.newFromOriginal(editor: editor) } } : nil,
            deleted: strip.deleted.map { version in (version.name, { _ = Task { @MainActor in await strip.restore(version.id) } }) },
            versions: strip.chips.map { other in (other.name, other.isCurrent, free ? { _ = Task { @MainActor in await strip.select(other.id, editor: editor) } } : nil) },
            previous: strip.neighbour(-1).flatMap { id in free ? { _ = Task { @MainActor in await strip.select(id, editor: editor) } } : nil },
            next: strip.neighbour(1).flatMap { id in free ? { _ = Task { @MainActor in await strip.select(id, editor: editor) } } : nil },
            keys: typing == nil)
    }

    /// A copy of this photo, then the loupe is on it with the copies bar shown.
    private func duplicatePhoto(_ file: URL, key: String) {
        guard let versions, let editor else { return }
        let preset = marks(key).preset
        Task { @MainActor in
            if file == model.current, strip.original == file {
                await strip.newVersion(editor: editor, mainLastPreset: preset)
                return
            }
            strip.changed = editor.onSaved
            let place = await Task.detached(priority: .userInitiated) { versions.place(file) }.value
            if await strip.duplicatePhoto(file, place: place, editor: editor, mainLastPreset: preset),
               let index = model.files.firstIndex(of: file) {
                stripClick(file, offset: index - model.index)
            }
        }
    }

    /// The Presets box's Paste: with several photos checked, this one among them, the paste goes to all of them (PRE1a).
    private func pasteIntoCurrent() {
        guard let editor else { return }
        guard editor.phase == .editing, editor.session != nil else {
            // PASTE-LOG: ⇧⌘V while the next photo is still opening used to vanish.
            EditCopyPaste.shared.report(.dropped(PasteWords.stillOpening), target: model.current.lastPathComponent,
                                        groups: EditCopyPaste.shared.clipboard?.groups ?? [])
            return
        }
        guard editor.pasteToMany?() != true else { return }
        // P0-FIX: never onto a closed session; one closed while the paste was worked out is pasted again, once.
        Task { await editor.pasteOntoShown() }
    }

    private func copySettings(of file: URL) {
        guard let editor else { return }
        Task { @MainActor in
            if let (snapshot, catalogue) = try? await editor.copySnapshot(of: file) { stripCopy = (snapshot, catalogue) }
        }
    }

    private func barButton(_ symbol: String, help: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(enabled ? 0.85 : 0.2))
                .frame(width: 30, height: 30)
        }
        .buttonStyle(RoundToolButtonStyle(onLoupe: true))
        .disabled(!enabled)
        .hoverMessage(help)
        .accessibilityLabel(help)
    }

    private func markLabel(_ symbol: String, _ help: String, on: Bool) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(on ? Color.white : Color.white.opacity(0.2))
            .frame(width: 22, height: 22)
            .hoverMessage(help)
            .accessibilityLabel(help)
    }

    // MARK: Editing

    /// Steps, saving the edits first; held only while a conflict waits for Keep Mine or Load Theirs.
    /// Decision mode: X, 0 to 5 and P decide and move on. False for any other key, or outside decision mode, or with the
    /// crop tool open.
    private func decide(_ characters: String) -> Bool {
        guard decision != nil, !cropToolShown, let action = DecisionAction.forKey(characters) else { return false }
        decide(action)
        return true
    }

    /// DK1: every action moves on, to the next undecided photo, else the next photo the strip shows; the last stays.
    /// BATCH3A: with two or more photos checked in the strip (the one on screen among them) it acts on all of them.
    private func decide(_ action: DecisionAction) {
        guard let decision else { return }
        let from = model.currentKey
        let checked = model.keys.indices.filter { checkedPhotos.contains(model.files[$0]) }.map { model.keys[$0] }
        decision.decide(action, from, DecisionMode.targets(current: from, checked: checked))
        guard action.movesOn else { return }
        let shown = { (key: String) in !model.hidden.contains(key) && stripMatching?.contains(key) != false }
        if let next = DecisionMode.next(after: from, in: model.keys, marks: decision.marks, picked: decision.picked, shown: shown),
           let index = model.keys.firstIndex(of: next) { go(index - model.index) }
    }

    /// The rating control's stars and X (bottom bar and Photo panel): in decision mode a decision that moves on (DK1). The
    /// select-for-editing box: in decision mode undoable, and it stays (BATCH3A).
    private func markCommand(_ action: OriginalLoupeModel.Command, _ key: String) {
        if decision != nil, key == model.currentKey, let choice = DecisionAction(action) { decide(choice) } else { command(action, key) }
    }

    /// REJ-2: on from a Rejected photo to the next shown one, else the previous (the strip's filter first); none left, the
    /// loupe closes.
    private func leaveHidden() {
        guard let by = model.stepAway(matching: stripMatching) ?? model.stepAway() else { return close() }
        go(by)
    }

    private func go(_ by: Int) {
        guard model.canStep(by), !stepping else { return }
        // An arrow or a plain click leaves one photo, the one it lands on, as the grid's arrows do.
        stripSelect(.plain, model.files[model.index + by], stripFiles, model.current)
        let from = model.current
        guard let editor, editor.keptSession(for: from) != nil else {
            model.step(by)
            return
        }
        stepping = true
        typing = nil
        let fromKey = model.currentKey
        let leaving = editor.showsEdits && editor.original == from ? editor.session.map { fitJob($0, file: from, draft: false, cropOff: false, fitBox: renderBox) } : nil
        let before = LastRenders<NSImage>.Stamp.of(from, version: shownDocument(fromKey))
        Task { @MainActor in
            let free = await editor.step(from: from)
            if free, let leaving { lastRenders.left(fromKey, job: leaving, before: before, after: .of(from, version: shownDocument(fromKey))) }
            if free, model.current == from { model.step(by) }
            // P0-FIX: still on the photo just left (the step did not move, or came back): its closed edits are opened again.
            if editor.original == model.current { _ = await editor.liveSession() }
            stepping = false
            await editor.onSaved?()
        }
    }

    /// The Crop tool button: opens the editing panel first when it is shut (the tool works on its session), and closes the tool
    /// (ending a drag where it is) when it is open.
    private func toggleCrop(source: OriginalLoupeModel.Source) {
        if cropTool.wanted { cropTool.close(); return }
        editor?.lensBlurBrush.close(); editor?.dodgeBurnBrush.close()
        healTool.close()
        redEyeTool.close()
        cropTool.open()
        if !panelOpen { toggleEditor(source: source) }
    }

    /// RET-a: the Retouch button: the palette opens on its last tool (Heal the first time) and puts Crop, Red Eye and a
    /// Lens Blur brush away (they share the picture), or closes with every retouch tool put down.
    private func toggleRetouch(source: OriginalLoupeModel.Source) {
        let tools = retouchTools
        if RetouchPalette.isOpen(tools) { RetouchPalette.session.close(in: tools); return }
        RetouchPalette.session.open(in: tools)
        if !panelOpen { toggleEditor(source: source) }
    }

    /// RE1: the Red Eye button, the same again.
    private func toggleRedEye(source: OriginalLoupeModel.Source) {
        if redEyeTool.wanted { redEyeTool.close(); return }
        editor?.lensBlurBrush.close(); editor?.dodgeBurnBrush.close()
        cropTool.close()
        healTool.close()
        redEyeTool.open()
        if !panelOpen { toggleEditor(source: source) }
    }

    /// The History and Masks buttons: that view in the dock (opening the dock when it is shut), or back to the Develop panels.
    private func toggleDock(_ view: LoupeEditor.DockView, source: OriginalLoupeModel.Source) {
        guard let editor else { return }
        if panelOpen, editor.dockView == view { editor.dockView = .develop; return }
        editor.dockView = view
        if !panelOpen { toggleEditor(source: source) }
    }

    private func toggleEditor(source: OriginalLoupeModel.Source) {
        guard let editor else { return }
        typing = nil
        guard editor.isOpen || editable(source) else { return }
        let file = model.current
        Task { await editor.toggle(file) }
    }

    /// PERF1: until this photo's own render lands, its last full render when that is still exactly its picture.
    private func earlyPicture(file: URL, key: String) -> NSImage? {
        guard showsEdits, !cropToolActive, let editor else { return nil }
        let session: LastRenders<NSImage>.Session = if editor.original == file, let open = editor.session {
            .open(fitJob(open, file: file, draft: drafting, cropOff: false, fitBox: renderBox), unsaved: open.hasUnsavedEdits)
        } else { .closed }
        return lastRenders.picture(for: key, session: session, stamp: .of(file, version: shownDocument(key)))
    }

    /// PERF2: after `dwell` on this photo's own full picture, the next and the previous photo's saved pictures, one at a
    /// time at the engine's background turn, into `lastRenders`. Cancelled with the ask (a step, an edit, a drag, zoom).
    private func prefetchNeighbours(of key: String, box: FitRenderSize.Box) async {
        guard showsEdits, edited?.key == key, edited?.cropTool == false, !drafting, !cropToolActive, !zoom.zoomed, !stepping,
              let engine = engine as? EmbeddedRenderEngine, let editor, model.currentKey == key else { return }
        guard (try? await Task.sleep(for: NeighbourPrefetch.dwell)) != nil else { return }
        for index in model.neighbours {
            if let skip = NeighbourPrefetch.machine(lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled, memoryShort: MemoryPressure.shared.isShort) {
                Perf.event("prefetch.skip", note: skip.rawValue)
                return
            }
            guard !Task.isCancelled, model.currentKey == key else { return }
            let (file, next) = (model.files[index], model.keys[index])
            let version = shownDocument(next)
            let painted = lastRenders.picture(for: next, session: .closed, stamp: .of(file, version: version)) != nil
            let layered = await Task.detached { NeighbourPrefetch.layered(LightCraft.sidecar(of: file)) }.value
            if let skip = NeighbourPrefetch.photo(painted: painted, unsaved: editor.keptSession(for: file) != nil, version: version, layered: layered) {
                Perf.event("prefetch.skip", note: skip.rawValue)
                continue
            }
            let made = await Perf.measure("prefetch.wait") { await NeighbourPrefetch.make(file, box: box, engine: engine) { !Task.isCancelled } }
            // A step onto it meanwhile: its own render is the newer picture.
            guard let made, model.currentKey != next else { continue }
            lastRenders.prefetched(made.picture, cost: made.cost, for: next, job: made.job, stamp: made.stamp)
            Perf.event("prefetch.done", note: "\(lastRenders.bytes >> 20) MB")
        }
    }

    private func fitJob(_ session: EditSession, file: URL, draft: Bool, cropOff: Bool, fitBox: FitRenderSize.Box) -> EditRenderQueue.Job {
        var job = EditRenderQueue.Job.of(session, drafts: draft, cropTool: cropOff, fitBox: fitBox)
        job.blend = superDenoiseBlend(file)
        return job
    }

    /// One render of the edits for the original on screen at a time; a picture for another original never lands.
    private func renderEdits(file: URL, key: String, draft: Bool, cropTool cropOff: Bool, fitBox: FitRenderSize.Box, mask: UInt32?) async {
        guard let editor, editor.showsEdits, editor.original == file, let session = editor.session, let engine else { return }
        // The crop-off picture does not change while the frame is dragged: it is asked for again when the drag ends.
        if cropOff, toolDragging { return }
        let queue: EditRenderQueue
        if let kept = renderQueue, kept.key == key { queue = kept.queue } else {
            queue = Self.queue(for: file, engine: engine)
            renderQueue = (key, queue)
        }
        if renderFailure.pending { renderFailure.submitted() }
        // Undone to no edits: the older render goes, so it never stays over the neutral one (or over a failure of it).
        // Heal spots and masks live in the document, not the controls, so a photo with only those is not "no edits": its picture
        // (and the rings drawn over it) stays until the new render lands.
        if session.edits.isEmpty && session.spots.isEmpty && session.masks.order.isEmpty && session.neuralStrokes.isEmpty { if edited != nil { edited = nil } }
        var job = fitJob(session, file: file, draft: draft, cropOff: cropOff, fitBox: fitBox)
        job.shownMask = mask
        // PERF1: the sidecar this full render is drawn on top of (a draft, or one with a mask in red, is never kept, so never stamped).
        let base = job.draft || mask != nil ? nil : LastRenders<NSImage>.Stamp.of(file, version: shownDocument(key))
        let classicOn = session.catalogue[DenoiseWords.classicID].map { session.edits.value($0) > 0 } ?? false
        let outcome = await queue.submit(job)
        var picture: NSImage?
        if case let .picture(rendered) = outcome, let image = EditPanel.image(rendered) {
            let drawn = NSImage(cgImage: image, size: NSSize(width: rendered.width, height: rendered.height))
            picture = drawn
            // Kept even when the photo was left meanwhile: the step's save seals the job it was left with.
            if let base { lastRenders.landed(drawn, cost: image.bytesPerRow * image.height, for: key, job: job, base: base) }
        }
        guard key == model.currentKey else { return }
        switch outcome {
        case .failed, .timedOut:
            // A failed render keeps the last good picture of this photo (the ring-less source never flashes in).
            if !OriginalLoupeModel.keepsLastPicture(renderFailed: true, sameOriginal: edited?.key == key && edited?.mask == mask) { edited = nil }
            renderFailure.failed(for: key, draft: draft && session.interacting)
        case .picture, .superseded: break
        }
        guard let picture else { return }
        edited = (key, cropOff, mask, picture)
        if classicOn { classicShown = key }
    }

    /// Zoomed with the edits shown: the window on screen at the zoom; a window for another original, or after a return
    /// to fit, never lands.
    private func renderRegion(file: URL, key: String, region: LoupeZoom.Region, draft: Bool, mask: UInt32?) async {
        guard let editor, editor.showsEdits, editor.original == file, let session = editor.session, let engine else { return }
        let queue: EditRenderQueue
        if let kept = regionQueue, kept.key == key { queue = kept.queue } else {
            queue = Self.queue(for: file, engine: engine)
            regionQueue = (key, queue)
        }
        let revision = session.revision
        var job = EditRenderQueue.Job.of(session, drafts: draft, region: region)
        job.blend = superDenoiseBlend(file)
        job.shownMask = mask
        let outcome = await queue.submit(job)
        if case .failed = outcome, tile?.mask != mask { tile = nil }
        guard key == model.currentKey, zoom.zoomed, case let .picture(rendered) = outcome, let image = EditPanel.image(rendered) else { return }
        tile = (key, false, region, revision, mask, LoupeZoom.placement(width: rendered.width, height: rendered.height, for: region),
                NSImage(cgImage: image, size: NSSize(width: rendered.width, height: rendered.height)))
    }

    /// Click to zoom on an edited original: the whole picture at its own size with the edits in progress, nil when it can't be had.
    private func editedFullSize(_ file: URL) async -> NSImage? {
        guard let engine, editor?.original == file, let session = editor?.session else { return nil }
        return await FullSizePictures.loadEdited(file, arguments: session.renderArguments, engine: engine, neural: NeuralComposite.layer(of: session),
                                                 blend: superDenoiseBlend(file))
    }

    private static func queue(for file: URL, engine: any EditorEngine) -> EditRenderQueue { .editorBlending(for: file, engine: engine) }
}

/// One filmstrip badge: a white symbol on a filled accent circle.
struct StripBadgeView: View {
    let kind: StripBadge
    /// FILMH1: the strip's badges grow with its tiles.
    var scale: CGFloat = 1

    var body: some View {
        Image(systemName: kind.symbol)
            .font(.system(size: (kind == .edited ? 11 : 9) * scale, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 16 * scale, height: 16 * scale)
            .background(Theme.accent, in: Circle())
            .contentShape(Circle())
            .hoverMessage(kind.help)
            .padding(3 * scale)
            .accessibilityLabel(kind.help)
    }
}

/// ALT-TILE-NAME: the filmstrip's copies badge while an alternate is shown: its symbol and short name in one capsule.
struct StripNameBadge: View {
    let name: String
    var scale: CGFloat = 1

    var body: some View {
        HStack(spacing: 2 * scale) {
            Image(systemName: StripBadge.copies.symbol)
            Text(name).lineLimit(1)
        }
        .font(.system(size: 9 * scale, weight: .semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 5 * scale)
        .frame(height: 16 * scale)
        .background(Theme.accent, in: Capsule())
        .hoverMessage(StripBadge.copies.help)
        .padding(3 * scale)
        .accessibilityLabel("\(StripBadge.copies.help): \(name)")
    }
}

/// One original in the filmstrip: its tile preview, outlined while it is the one on screen.
struct FilmstripTile: View {
    let url: URL?
    let current: Bool
    var checked = false
    var edited = false
    var picked = false
    var copies = false
    var shownName: String?
    /// FILTER1: the photo on screen, kept in the strip though the filter would hide it: drawn fainter.
    var offFilter = false
    /// FILMH1: the strip's height; the tile and its marks scale with it.
    var stripHeight: Double = Double(LoupeBars.filmstripHeight)
    /// PUBLIC-BLUR: the tile is blurred.
    var hidden = false
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                Theme.loupeRule(0.06)
            }
        }
        .frame(width: LoupeBars.filmstripTileSize(forHeight: stripHeight).width, height: LoupeBars.filmstripTileSize(forHeight: stripHeight).height)
        .publicBlur(hidden: hidden)
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Color.white.opacity(Self.outline(current: current, checked: checked)), lineWidth: 2))
        .opacity(offFilter ? 0.4 : current || checked ? 1 : 0.7)
        .overlay(alignment: StripBadge.picked.corner) { if picked { badge(.picked) } }
        .overlay(alignment: StripBadge.edited.corner) { if edited { badge(.edited) } }
        .overlay(alignment: StripBadge.copies.corner) {
            if let shownName { StripNameBadge(name: shownName, scale: LoupeBars.filmstripMarkScale(forHeight: stripHeight)) } else if copies { badge(.copies) }
        }
        .contentShape(Rectangle())
        .task(id: url) {
            guard let url else { image = nil; return }
            image = Thumbnails.cached(url)
            if image == nil { image = await Thumbnails.image(for: url) }
        }
    }

    /// SEL-OUTLINE: every checked tile is outlined in white, the one on screen at full strength.
    static func outline(current: Bool, checked: Bool) -> Double { current ? 1 : checked ? 0.6 : 0 }

    private func badge(_ kind: StripBadge) -> StripBadgeView {
        StripBadgeView(kind: kind, scale: LoupeBars.filmstripMarkScale(forHeight: stripHeight))
    }
}

/// The filmstrip's Copy Settings sheet (the editing panel's own may not be on screen), kept out of the loupe's long chain.
/// The versions bar and the Retouch and Red Eye bars share the foot of the picture: whichever opens last shuts the other.
private struct VersionBarYields: ViewModifier {
    let strip: VersionStrip
    let healTool: HealToolModel
    let redEyeTool: RedEyeToolModel
    /// RET-b: the Dodge and Burn bar sits in the heal bar's slot, so it yields the same way.
    let dodgeBurn: DodgeBurnBrushTool?
    /// RET-b: the Lens Blur focal-range picker and Dodge and Burn put each other away (the picker's half was in its panel rows).
    let depth: LensBlurDepthTool?

    func body(content: Content) -> some View {
        content
            .onChange(of: healTool.wanted || redEyeTool.wanted || dodgeBurn?.isPainting == true) { _, open in if open { strip.barShown = false } }
            .onChange(of: strip.barShown) { _, shown in if shown { healTool.close(); redEyeTool.close(); dodgeBurn?.close() } }
            .onChange(of: depth?.picking == true) { _, now in if now { dodgeBurn?.close() } }
    }
}

private struct StripCopySheet: ViewModifier {
    @Binding var copying: (snapshot: EditClipboard, catalogue: ControlCatalogue)?

    func body(content: Content) -> some View {
        content.sheet(isPresented: Binding(get: { copying != nil }, set: { if !$0 { copying = nil } })) {
            if let (snapshot, catalogue) = copying {
                let groups = EditCopyGroups.groups(for: catalogue)
                CopySettingsSheet(groups: groups, unavailable: snapshot.unavailable,
                                  selection: EditCopyPaste.shared.lastSelection(groups, unavailable: snapshot.unavailable),
                                  copy: { ticked in
                                      EditCopyPaste.shared.copy(snapshot, ticked: ticked, groups: groups)
                                      copying = nil
                                  },
                                  cancel: { copying = nil })
            }
        }
    }
}

/// BA2: another photo or an edit made turns the original off, and so does a tool opening (it works on the edits); the
/// original's large decode is read once, when first shown.
private struct BeforeAfterFollow: ViewModifier {
    @Binding var compare: BeforeAfterModel
    @Binding var originalPicture: (key: String, image: NSImage)?
    let file: URL
    let key: String
    /// Q1b: decoded for the loupe's box, as the source picture is (one decode in Thumbnails' cache, not two sizes).
    let box: FitRenderSize.Box
    let revision: Int?
    /// VC1d: the version on screen; its "after" is that version's own edit.
    let version: String?
    let toolShown: Bool
    let shows: Bool

    func body(content: Content) -> some View {
        content
            .onChange(of: BeforeAfterModel.Seen(photo: key, revision: revision, version: version), initial: true) { _, now in
                compare.observe(photo: now.photo, revision: now.revision, version: now.version)
            }
            .onChange(of: toolShown) { _, shown in if shown { compare.reset() } }
            .task(id: shows ? key : nil) {
                guard shows, originalPicture?.key != key, let image = await Thumbnails.large(for: file, box: box), !Task.isCancelled else { return }
                originalPicture = (key, image)
            }
    }
}

/// LB2: choosing a Lens Blur brush (DB-c: or Dodge or Burn) puts the other tools away (they share the crop-off picture),
/// and the window losing focus drops a stroke going. Its own modifier, so the loupe's long chain stays within the type checker.
private struct BrushFollow<Tool: PaintBrushTool>: ViewModifier {
    let brush: Tool?
    let closeOthers: () -> Void

    func body(content: Content) -> some View {
        let painting: Bool = brush?.isPainting ?? false
        content
            .onChange(of: painting) { _, now in if now { closeOthers() } }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in brush?.focusLost() }
    }
}

/// CRASH-UNDO: puts the editor's session on its window's undo path (`EditorUndoBridge`) while the panel is open, and
/// takes it off again when the panel closes or the loupe goes.
private struct EditorUndoHook: NSViewRepresentable {
    let history: (any EditorHistory)?

    final class HookView: NSView {
        let bridge = EditorUndoBridge()
        /// Held here: the bridge's own reference is weak, and decision mode's history is made for it.
        var history: (any EditorHistory)? { didSet { attach() } }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            attach()
        }

        func attach() {
            bridge.history = history
            if let window, history != nil { bridge.install(in: window) } else { bridge.remove() }
        }
    }

    func makeNSView(context: Context) -> HookView { HookView() }
    func updateNSView(_ view: HookView, context: Context) { view.history = history }
    static func dismantleNSView(_ view: HookView, coordinator: ()) { view.bridge.remove() }
}
