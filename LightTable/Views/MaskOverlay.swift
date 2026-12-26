//
//  MaskOverlay.swift
//  LightTable
//
//  Masks step 2C: the chosen linear or radial mask's outline and handles over the loupe's picture
//  where it is drawn, small pins for the others, and the drag that draws a new one. The sums are in MaskHandles.swift, the
//  drag and its undo step in MaskTool. Only the handles, the pins and the inside of an oval take the pointer, so everywhere
//  else a click still zooms and a drag still moves the zoomed picture; scroll and pinch work throughout. Compiled into the
//  tests too, which draw it off screen and send it real clicks and drags.
//

import AppKit
import SwiftUI

struct MaskOverlay: View {
    let session: EditSession
    let tool: MaskTool
    /// Where the picture is drawn in this view, and the view's size.
    let imageRect: CGRect
    let view: CGSize
    /// The pointer took something: the loupe takes its keys back from a number being typed.
    var pressed: () -> Void = {}

    /// A press under way, here rather than in the tool: after Esc the same drag goes on sending moves, which count for nothing.
    @State private var holding = false
    @State private var last: CGPoint?

    var body: some View {
        let canvas = tool.map.map { MaskCanvas(map: $0, image: imageRect, view: view) }
        let drawing = canvas.flatMap { canvas in tool.shown(in: session).map { MaskDrawing($0, on: canvas, turnEdge: tool.heldTurnEdge) } }
        let pins = canvas.map { canvas in tool.pins(in: session).compactMap { mask in Self.pin(mask, on: canvas).map { (mask: mask, at: $0) } } } ?? []
        ZStack {
            Canvas { context, _ in
                for pin in pins { Self.draw(pin.mask, at: pin.at, in: context) }
                if let drawing { Self.draw(drawing, inverted: tool.selected(in: session)?.invert == true, handles: tool.drawing == nil, picture: imageRect, in: context) }
            }
            .allowsHitTesting(false)
            if tool.drawing == nil {
                // The inside waits for a drag, so a click there still zooms; the handles and lines take the press at once.
                area(drawing?.inside ?? Path(), MaskWords.handles)
                    .gesture(drag(from: 4, drawing, canvas))
                    .pointerStyle(.grabIdle)
                    .allowsHitTesting(!tool.mapIsOld)
                area(Self.circles(pins.map(\.at), 11), MaskWords.pins)
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local).onEnded { press in
                        let at = press.startLocation
                        guard Self.distance(at, press.location) < 4,
                              let pin = pins.min(by: { Self.distance($0.at, at) < Self.distance($1.at, at) }) else { return }
                        pressed()
                        tool.select(pin.mask.id, in: session)
                    })
                    .pointerStyle(.link)
                area(drawing.map(grips) ?? Path(), MaskWords.handles)
                    .gesture(drag(from: 0, drawing, canvas))
                    .pointerStyle(tool.isDragging ? .grabActive : .grabIdle)
                    .allowsHitTesting(!tool.mapIsOld)
            } else {
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(drag(from: 0, nil, canvas))
                    .pointerStyle(.rectSelection)
                    .accessibilityLabel(tool.drawing.map(MaskWords.draw) ?? "")
            }
        }
        .frame(width: view.width, height: view.height)
        .clipped()
        // Shift pressed or let go in the middle of a drag counts at once.
        .onModifierKeysChanged(mask: .shift, initial: false) { _, keys in
            if holding, let last { tool.move(to: last, even: keys.contains(.shift), on: canvas, in: session) }
        }
        // The overlay can go in the middle of a drag (another photo's picture): no release arrives, so the drag ends where it is.
        .onDisappear {
            if holding { tool.focusLost() }
            holding = false
        }
    }

    // MARK: The pointer

    /// Invisible, taking the pointer only over `shape`, and never outside this view (a big oval would reach over the panels).
    private func area(_ shape: Path, _ label: String) -> some View {
        Color.clear
            .contentShape(Self.cut(shape, to: CGRect(origin: .zero, size: view)))
            .accessibilityLabel(label)
            .accessibilityHidden(shape.isEmpty)
    }

    /// The handles, and a linear mask's lines over the picture.
    private func grips(_ drawing: MaskDrawing) -> Path {
        let lines = MaskDrawing.path(drawing.full + drawing.middle + drawing.none).strokedPath(StrokeStyle(lineWidth: 2 * MaskGeometry.lineReach))
        return Self.cut(lines, to: imageRect).union(Self.circles(drawing.knobs.map(\.at), MaskGeometry.reach))
    }

    /// An empty path stays empty: cut to a rectangle by SwiftUI it would take the pointer everywhere.
    private static func cut(_ shape: Path, to rect: CGRect) -> Path { shape.isEmpty ? Path() : shape.intersection(Path(rect)) }

    private func drag(from distance: CGFloat, _ drawing: MaskDrawing?, _ canvas: MaskCanvas?) -> some Gesture {
        DragGesture(minimumDistance: distance, coordinateSpace: .local)
            .onChanged { value in
                if !holding {
                    holding = true
                    pressed()
                    if tool.drawing != nil { tool.pressToDraw(at: value.startLocation, on: canvas) } else if let drawing, let canvas, let handle = drawing.hit(value.startLocation) {
                        tool.press(distance > 0 ? .inside : handle, at: value.startLocation, on: canvas, turnEdge: drawing.turnEdge, in: session)
                    }
                }
                last = value.location
                tool.move(to: value.location, even: NSEvent.modifierFlags.contains(.shift), on: canvas, in: session)
            }
            .onEnded { value in
                (holding, last) = (false, nil)
                tool.release(at: value.location, even: NSEvent.modifierFlags.contains(.shift), on: canvas, in: session)
            }
    }

    // MARK: Drawing

    private static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }

    private static func circles(_ centres: [CGPoint], _ radius: CGFloat) -> Path {
        Path { path in for centre in centres { path.addEllipse(in: box(centre, radius)) } }
    }

    private static func box(_ centre: CGPoint, _ radius: CGFloat) -> CGRect {
        CGRect(x: centre.x - radius, y: centre.y - radius, width: 2 * radius, height: 2 * radius)
    }

    /// Where a mask's pin is: a radial's centre, the middle of a linear one.
    static func pin(_ mask: PhotoMask, on canvas: MaskCanvas) -> CGPoint? {
        switch mask.shape {
        case let .linear(start, end): canvas.screen(CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2))
        case let .radial(center, _, _, _, _, _): canvas.screen(center)
        case nil: nil
        }
    }

    private static func draw(_ mask: PhotoMask, at place: CGPoint, in context: GraphicsContext) {
        let circle = Path(ellipseIn: box(place, 8))
        context.fill(circle, with: .color(.black.opacity(0.55)))
        context.stroke(circle, with: .color(.white.opacity(0.85)), lineWidth: 1)
        context.draw(Text(Image(systemName: mask.kind.symbol)).font(.system(size: 8, weight: .semibold)).foregroundStyle(.white), at: place)
    }

    /// White on a soft dark edge, so it reads on a light photo and a dark one, and on the red. The line where all of the mask
    /// ends is whole, the one where none is left is dashed (the other way round for an inverted mask).
    private static func draw(_ drawing: MaskDrawing, inverted: Bool, handles: Bool, picture: CGRect, in context: GraphicsContext) {
        func line(_ path: Path, _ width: CGFloat, _ opacity: Double, dash: [CGFloat] = [], in context: GraphicsContext) {
            context.stroke(path, with: .color(.black.opacity(0.6 * opacity)), style: StrokeStyle(lineWidth: width + 2, lineJoin: .round))
            context.stroke(path, with: .color(.white.opacity(opacity)), style: StrokeStyle(lineWidth: width, lineJoin: .round, dash: dash))
        }
        var onPicture = context
        onPicture.clip(to: Path(picture))
        line(MaskDrawing.path(drawing.full), 1.5, 0.95, dash: inverted ? [6, 5] : [], in: onPicture)
        line(MaskDrawing.path(drawing.none), 1.5, 0.95, dash: inverted ? [] : [6, 5], in: onPicture)
        line(MaskDrawing.path(drawing.middle), 1, 0.6, in: onPicture)
        line(MaskDrawing.path(drawing.outer), 1.5, 0.95, in: context)
        line(MaskDrawing.path(drawing.inner), 1, 0.8, dash: [4, 4], in: context)
        guard handles else { return }
        line(MaskDrawing.path([drawing.stem]), 1, 0.6, in: context)
        for knob in drawing.knobs {
            switch knob.handle {
            case .turn: dot(knob.at, 8, symbol: "arrow.clockwise", in: context)
            case .feather: diamond(knob.at, in: context)
            case .middle, .centre: dot(knob.at, 6, core: true, in: context)
            default: dot(knob.at, 5, in: context)
            }
        }
    }

    private static func dot(_ place: CGPoint, _ radius: CGFloat, core: Bool = false, symbol: String? = nil, in context: GraphicsContext) {
        context.fill(Path(ellipseIn: box(place, radius + 1)), with: .color(.black.opacity(0.55)))
        context.fill(Path(ellipseIn: box(place, radius)), with: .color(.white))
        if core { context.fill(Path(ellipseIn: box(place, radius / 2.5)), with: .color(.black.opacity(0.75))) }
        if let symbol { context.draw(Text(Image(systemName: symbol)).font(.system(size: 9, weight: .bold)).foregroundStyle(.black.opacity(0.8)), at: place) }
    }

    private static func diamond(_ place: CGPoint, in context: GraphicsContext) {
        func shape(_ r: CGFloat) -> Path {
            Path { path in
                path.addLines([CGPoint(x: place.x, y: place.y - r), CGPoint(x: place.x + r, y: place.y), CGPoint(x: place.x, y: place.y + r), CGPoint(x: place.x - r, y: place.y)])
                path.closeSubpath()
            }
        }
        context.fill(shape(7.5), with: .color(.black.opacity(0.55)))
        context.fill(shape(6), with: .color(.white))
    }
}

/// The Masks panel's model follows the photo and its edits, so a mask that has gone is no longer chosen, the red goes with the
/// panel or the photo, and the handles' map is asked for again when the framing changes. The panel and the tools that work on
/// the picture give way to each other. Decision mode's rail has no Masks, so its dock never opens on them.
struct MaskFollow: ViewModifier {
    let editor: LoupeEditor?
    let tools: PictureTools
    let shown: Bool
    /// The handles are over the photo (the panel is shown and nothing hides them).
    let onPhoto: Bool
    let deciding: Bool
    /// Add Linear or Add Radial was switched on: whatever hides the photo's own picture goes.
    let clearPhoto: () -> Void

    private struct Seen: Equatable {
        var session: ObjectIdentifier?
        var revision: Int?
        var interacting = false
    }

    func body(content: Content) -> some View {
        let session: EditSession? = shown ? editor?.session : nil
        let seen = Seen(session: session.map(ObjectIdentifier.init), revision: session?.revision)
        content
            .onChange(of: seen, initial: true) { editor?.maskTool.follow(session) }
            .task(id: Seen(session: seen.session, revision: seen.revision, interacting: session?.interacting == true)) {
                if let session { await editor?.maskTool.refreshMap(for: session) }
            }
            .onChange(of: deciding, initial: true) { _, on in if on, editor?.showingMasks == true { editor?.dockView = .develop } }
            .onChange(of: shown, initial: true) { _, open in if open { tools.close() } }
            .onChange(of: tools.isOpen) { _, open in if open { tools.closeMasks() } }
            .onChange(of: onPhoto) { _, on in if !on { editor?.maskTool.putAway() } }
            .onChange(of: editor?.maskTool.drawing) { _, shape in if shape != nil { clearPhoto() } }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in editor?.maskTool.focusLost() }
            .onDisappear { editor?.maskTool.follow(nil) }
    }
}
