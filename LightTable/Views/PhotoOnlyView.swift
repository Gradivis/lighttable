import LightTableKit
import SwiftUI

/// F: the photo alone on black, edge to edge; no bars or panels. The view underneath stays in place behind it. Click or
/// Space zooms and a drag pans, with the loupe's own zoom rules (LoupeZoom).
struct PhotoOnlyView: View {
    let file: URL
    /// What the caller already has on screen, shown until the large picture lands.
    let stand: NSImage?
    /// ED1: a photo with edits is rendered by the engine to fit this box (the screen's pixels, Q1b2); nil for one without
    /// edits, whose original is decoded to fit the same box instead.
    var edited: ((FitRenderSize.Box) async -> NSImage?)?
    /// BA2: before and after, the caller's own value, so a latched original carries in and out of full screen.
    @Binding var compare: BeforeAfterModel
    /// PhotoOnlyModel.zoomAsks: each change is a Space press.
    let zoomAsks: Int
    /// The picture at its own size with the same look as the one at fit; nil when the file can't be read.
    var fullSize: (() async -> NSImage?)?
    /// PUBLIC-BLUR: the photo is blurred, and the magnifier not shown.
    var hidden = false
    /// PhotoOnlyModel.bare: no before and after button or label over the photo (\ still swaps).
    var bare = false
    /// The caller's own when the view changes place while shown (the grid's), so the zoom and pictures go with it.
    @State var held = PhotoOnlyHeld()
    @State private var lastDrag = CGSize.zero
    @State private var panning = false
    /// Q1b2: the view's size (points) and the box its pictures are made for, as the loupe's (FitRenderSize.box): its exact
    /// pixels on this display, so a picture made for it is drawn 1:1.
    @State private var view: CGSize = .zero
    @Environment(\.displayScale) private var displayScale

    private var zoom: LoupeZoom { get { held.zoom } nonmutating set { held.zoom = newValue } }
    // This photo's own, except `large`: the photo before stays on screen until this one's picture lands.
    private var sharp: NSImage? { held.sharp.image(of: file) }
    private var filePixels: CGSize? { held.filePixels?.file == file ? held.filePixels?.size : nil }
    private var original: NSImage? { held.original.image(of: file) }
    @Environment(Library.self) private var library: Library?

    private var box: FitRenderSize.Box? { view.width > 0 && view.height > 0 ? FitRenderSize.box(view: view, scale: displayScale) : nil }

    var body: some View {
        let showsOriginal = compare.showsOriginal
        let decodedOriginal = edited == nil || showsOriginal ? original ?? Thumbnails.cachedLarge(file) : nil
        let large = held.large
        let image = PhotoOnlyModel.picture(landed: large?.image, decodedOriginal: decodedOriginal, stand: stand,
                                           edits: edited != nil, original: showsOriginal)
        // PUBLIC-BLUR: by the photo the picture is of.
        let drawnFile = if let large, let image, image === large.image { large.file } else { file }
        let blurred = library?.hidesPicture(of: drawnFile, on: file, hidden: hidden) ?? hidden
        // As the loupe's: 1:1 once the file's size (or the sharp picture) is known, modest until then.
        let fit = image.map { LoupeZoom.fit($0.size, in: view) } ?? .zero
        let known = sharp?.size ?? filePixels
        let factor = image.map {
            LoupeZoom.factor(tier: fullSize != nil && known != nil ? .full : .preview,
                             pixels: fullSize != nil ? known ?? $0.size : $0.size, fit: fit, backing: displayScale)
        } ?? 1
        let drawn = zoom.zoomed ? zoom.zoomedSize(fit: fit, factor: zoom.magnification(limit: factor)) : fit
        let shift = zoom.zoomed ? zoom.offset(fit: fit, factor: zoom.magnification(limit: factor), view: view) : .zero
        ZStack {
            Color.black
            if let image {
                if zoom.zoomed {
                    Image(nsImage: PhotoOnlyModel.zoomPicture(sharp: sharp, onScreen: image, original: showsOriginal))
                        .resizable().interpolation(.high)
                        .frame(width: drawn.width, height: drawn.height)
                        .offset(shift)
                        .frame(width: view.width, height: view.height)
                        .clipped()
                } else if let native = FitRenderSize.nativeRect(pixels: Thumbnails.pixels(of: image), view: view, scale: displayScale) {
                    Image(nsImage: image).resizable().interpolation(.high)
                        .frame(width: native.width, height: native.height)
                        .offset(x: native.minX, y: native.minY)
                        .frame(width: view.width, height: view.height, alignment: .topLeading)
                } else {
                    Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                }
            } else if showsOriginal, !bare {
                ProgressView().controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .publicBlur(hidden: blurred)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { view = $0 }
        .contentShape(Rectangle())
        .pointerStyle(LoupeCursor.of(zoomed: zoom.zoomed, canZoom: LoupeZoom.canZoom(factor: factor), toolShown: false,
                                     dragging: panning).style)
        .gesture(SpatialTapGesture().onEnded { tap in
            zoom.click(at: CGPoint(x: tap.location.x - view.width / 2, y: tap.location.y - view.height / 2),
                       fit: fit, view: view, factor: factor)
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
        .overlay {
            if UISettings.shared.superLoupe, !blurred, let image, fit.width > 0 {
                SuperLoupeLens(image: zoom.zoomed ? PhotoOnlyModel.zoomPicture(sharp: sharp, onScreen: image, original: showsOriginal) : image,
                               drawn: drawn,
                               origin: CGPoint(x: (view.width - drawn.width) / 2 + shift.width, y: (view.height - drawn.height) / 2 + shift.height),
                               zoomed: zoom.zoomed, dragging: panning, toolShown: false)
            }
        }
        .onChange(of: PhotoOnlyHeld.Place(fit: fit, view: view, factor: factor), initial: true) { _, now in held.place = now }
        .onChange(of: zoomAsks) {
            if OriginalLoupeModel.keyAction(nil, space: true, zoomed: zoom.zoomed) == .zoomOut {
                zoom.reset()
            } else {
                zoom.oneToOne(fit: fit, view: view, limit: factor)
            }
        }
        .task(id: ZoomAsk(file: file, zoomed: zoom.zoomed)) {
            guard zoom.zoomed, sharp == nil, let fullSize else { return }
            let (file, picture) = (file, await fullSize())
            held.sharp = .landed(picture, for: file, over: held.sharp, cancelled: Task.isCancelled)
        }
        .task(id: file) {
            guard fullSize != nil else { return }
            let file = file
            let size = await Task.detached { FullSizePictures.pixelSize(of: file) }.value
            if !Task.isCancelled { held.filePixels = size.map { (file, $0) } }
        }
        .ignoresSafeArea()
        .overlay(alignment: .top) { if showsOriginal && !bare { BeforeAfterLabel() } }
        // As the loupe's: bottom-left over the photo.
        .overlay(alignment: .bottomLeading) { if !bare { BeforeAfterButton(model: $compare).padding(16) } }
        .task(id: Ask(file: file, box: box)) {
            guard let box else { return }
            let file = file
            let picture = if let edited { await edited(box) } else { await Thumbnails.large(for: file, box: box) }
            held.large = .landed(picture, for: file, over: held.large, cancelled: Task.isCancelled)
        }
        .task(id: edited != nil && showsOriginal ? Ask(file: file, box: box) : nil) {
            guard edited != nil, showsOriginal, let box else { return }
            let (file, picture) = (file, await Thumbnails.large(for: file, box: box))
            held.original = .landed(picture, for: file, over: held.original, cancelled: Task.isCancelled)
        }
    }

    private struct ZoomAsk: Equatable {
        var file: URL
        var zoomed: Bool
    }

    private struct Ask: Equatable {
        var file: URL
        var box: FitRenderSize.Box?
    }
}

/// The zoom and pictures of one visit to PhotoOnlyView.
@Observable
final class PhotoOnlyHeld {
    var zoom = LoupeZoom()
    var sharp: FilePicture?
    var filePixels: (file: URL, size: CGSize)?
    var large: FilePicture?
    /// BA2: the original decoded large (Thumbnails' cache), for an edited photo while its original is asked for.
    var original: FilePicture?

    /// EXPORT-SCREEN: where the picture is drawn, kept by the view for zoom buttons outside it.
    struct Place: Equatable {
        var fit: CGSize
        var view: CGSize
        var factor: CGFloat
    }
    var place: Place?

    var canZoom: Bool { place.map { LoupeZoom.canZoom(factor: $0.factor) } ?? false }

    func zoomOneToOne() {
        guard let place else { return }
        zoom.oneToOne(fit: place.fit, view: place.view, limit: place.factor)
    }

    /// `times` larger or smaller about the middle of the view, held between fit and 1:1.
    func magnify(times: CGFloat) {
        guard let place else { return }
        zoom.zoom(toward: zoom.magnification(limit: place.factor) * times, at: .zero, fit: place.fit, view: place.view, limit: place.factor)
    }
}

extension EnvironmentValues {
    /// Whether the main window is in macOS full screen (WindowChrome).
    @Entry var windowFullScreen = false
}

/// The window out of macOS full screen, or no longer filling the display, whoever did it: the bars come back.
/// The photo goes when something opens under it in the window, as a menu can do.
struct PhotoOnlyFollowsWindow: ViewModifier {
    @Binding var photoOnly: PhotoOnlyModel
    /// What can open behind the photo, each true while it is open.
    let behind: [Bool]
    @Environment(\.windowFullScreen) private var windowFullScreen

    func body(content: Content) -> some View {
        content
            .onChange(of: windowFullScreen) { _, full in if !full { photoOnly.windowLeftFullScreen()?.apply() } }
            .onChange(of: DisplayFill.shared.isActive) { _, fills in
                if !fills, photoOnly.fillsDisplay { photoOnly.windowLeftFullScreen()?.apply() }
            }
            .onChange(of: behind) { old, new in
                if zip(old, new).contains(where: { !$0 && $1 }) { photoOnly.leave()?.apply() }
            }
    }
}

extension View {
    /// Out of sight past `edge`, taking no room, while only a photo is on show. Never taken out of the view tree, so scroll
    /// positions, a draft and the keyboard focus stay as they were. The stack round it takes `.animation(nil, value:)`, so
    /// neither the bars nor the photo's place ever slide.
    func steppedAside(_ away: Bool, past edge: Edge) -> some View {
        let sideways = edge == .leading || edge == .trailing
        let alignment: Alignment = switch edge {
        case .top: .bottom
        case .bottom: .top
        case .leading: .trailing
        case .trailing: .leading
        }
        return frame(width: away && sideways ? 0 : nil, height: away && !sideways ? 0 : nil, alignment: alignment)
            .opacity(away ? 0 : 1)
            .allowsHitTesting(!away)
            .accessibilityHidden(away)
    }
}
