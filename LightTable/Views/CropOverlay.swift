//
//  CropOverlay.swift
//  LightTable
//
//  Crop slice (a) step 2b: the crop tool drawn over the loupe's crop-off picture (CropFrame holds the maths, CropDragDriver
//  the drag). The frame (turned over the unturned picture), eight handles, the rule-of-thirds inside it and the area outside
//  dimmed; drag a handle to resize, inside to move. Everything is an overlay on the picture's own area, so no control or bar
//  moves when the tool opens (docs/UI-STABILITY.md). All wording is PLACEHOLDER (EditWords).
//

import SwiftUI
import LightTableKit

struct CropOverlay: View {
    let session: EditSession
    let tool: CropToolModel
    /// The crop-off picture's size and where it is drawn in this view; nil until that picture is on screen.
    let picture: CGSize?
    let imageRect: CGRect?
    /// SM1: the photo's own pixel size (oriented), for the crop's size while it is dragged; nil hides that readout.
    var sourcePixels: CGSize? = nil
    /// V6: what Vision found on this photo, for the suggested crop and Level; nil offers neither.
    var hints: CropSuggestion.Hints? = nil

    /// Generous: a handle is grabbed from this far away (CropFrame caps it for a small frame).
    private static let reach: CGFloat = 16
    private static let edgeMarkSize: CGFloat = 6
    private static let bracketArm: CGFloat = 16
    private static let cornerNames: Set<String> = ["topLeft", "topRight", "bottomRight", "bottomLeft"]
    @State private var grabbed = false
    /// A crop drag (handle or move) is in progress: the rule-of-thirds shows only then.
    @State private var dragging = false
    /// SM1: the last Auto found nothing to level by; cleared by the next change.
    @State private var autoFoundNothing = false
    /// OPEN1: shown once per photo, ever (CropSuggestionLedger); it outlives this view, made again on a drag or a new picture.
    private var ledger: CropSuggestionLedger { .shared }

    var body: some View {
        let state = CropToolState.of(session)
        ZStack {
            if state == .ready, let document = session.document, let picture, let imageRect,
               let frame = CropFrame(document: document, picture: picture, in: imageRect) {
                frameCanvas(frame)
                if let rect = suggestedCrop { ghostFrame(rect, in: frame) }
                if dragging, let size = sourcePixels.flatMap({ frame.outputPixels(longEdge: max($0.width, $0.height)) }) {
                    sizeReadout(size, in: frame)
                }
                let level = tool.levelDriver(for: session)
                if let line = level.line { levelCanvas(line) }
                if level.isLive, let centre = level.centre { rulerCentre(centre, angle: level.liveAngle) }
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
                        .onChanged { value in dragged(value, in: frame) }
                        .onEnded { value in released(value, in: frame) })
            }
            VStack {
                HStack(alignment: .top) {
                    Spacer(minLength: 0)
                    if let message = state.message ?? tool.turnMessage ?? (autoFoundNothing ? EditWords.cropAutoNothing : nil) {
                        Text(message).font(.system(size: 11)).foregroundStyle(.white.opacity(0.85))
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .toolPanel()
                            .lineLimit(2)
                    }
                    Spacer(minLength: 0)
                }
                Spacer(minLength: 0)
            }
            .padding(8)
            .allowsHitTesting(false)
            if state == .ready { suggestionRow }
            shapeBar(state)
        }
        .onChange(of: session.document) { autoFoundNothing = false }
        // The suggestions drawn for this photo go in the ledger, so they are never drawn for it again after this viewing.
        .task(id: ShownAsk(photo: session.original, crop: suggestedCrop != nil, level: suggestedLevel != nil)) {
            var kinds = Set<CropSuggestionLedger.Kind>()
            if suggestedCrop != nil { kinds.insert(.crop) }
            if suggestedLevel != nil { kinds.insert(.level) }
            ledger.shown(kinds, for: session.original)
        }
    }

    // MARK: V6 suggestions

    private var suggestedCrop: [Double]? {
        guard let hints, ledger.shows(.crop, for: session.original) else { return nil }
        return CropSuggestion.crop(hints, document: session.document)
    }

    private var suggestedLevel: Double? {
        guard let hints, ledger.shows(.level, for: session.original) else { return nil }
        return CropSuggestion.level(hints, document: session.document)
    }

    /// The suggested crop, dashed, so it never reads as the crop itself.
    private func ghostFrame(_ rect: [Double], in frame: CropFrame) -> some View {
        let corners = [CGPoint(x: rect[0], y: rect[1]), CGPoint(x: rect[2], y: rect[1]), CGPoint(x: rect[2], y: rect[3]), CGPoint(x: rect[0], y: rect[3])]
            .map { frame.screen(fromStraightened: $0) }
        return Path { path in
            path.addLines(corners)
            path.closeSubpath()
        }
        .stroke(.white.opacity(0.9), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
        .allowsHitTesting(false)
    }

    /// Under the message line, over the picture: nothing else moves when a suggestion comes or goes. A tick is one crop
    /// command (one undo step), a cross dismisses it for this photo.
    private var suggestionRow: some View {
        VStack {
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                if let rect = suggestedCrop {
                    suggestionPill(EditWords.cropSuggested, help: EditWords.cropSuggestedHelp, accept: {
                        ledger.done(.crop, for: session.original)
                        Task { _ = try? await session.perform("crop.set", params: CropSuggestion.cropParams(rect)) }
                    }, dismiss: { ledger.done(.crop, for: session.original) })
                }
                if let level = suggestedLevel {
                    suggestionPill(EditWords.cropSuggestedLevel(level), help: EditWords.cropSuggestedLevelHelp, accept: {
                        ledger.done(.level, for: session.original)
                        Task { _ = try? await session.straighten(to: level) }
                    }, dismiss: { ledger.done(.level, for: session.original) })
                }
                Spacer(minLength: 0)
            }
            Spacer(minLength: 0)
        }
        .padding(.top, 40)
    }

    private func suggestionPill(_ title: String, help: String, accept: @escaping () -> Void, dismiss: @escaping () -> Void) -> some View {
        HStack(spacing: 4) {
            Text(title).font(.system(size: 11)).foregroundStyle(.white.opacity(0.85))
            Button(action: accept) { Image(systemName: "checkmark").frame(width: 16) }
                .buttonStyle(.tool)
                .accessibilityLabel("\(EditWords.suggestionAccept) \(title)")
            Button(action: dismiss) { Image(systemName: "xmark").frame(width: 16) }
                .buttonStyle(.tool)
                .accessibilityLabel("\(EditWords.suggestionDismiss) \(title)")
        }
        .padding(.leading, 10).padding(.trailing, 4).padding(.vertical, 2)
        .toolPanel()
        .hoverMessage(help)
    }

    /// SM1: the cropped frame's size in output pixels, in the middle of the frame while it is dragged.
    private func sizeReadout(_ size: (width: Int, height: Int), in frame: CropFrame) -> some View {
        let quad = frame.quad
        let centre = CGPoint(x: quad.map(\.x).reduce(0, +) / 4, y: quad.map(\.y).reduce(0, +) / 4)
        return Text(CropFrame.pixelsText(size))
            .font(.system(size: 11).monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(.black.opacity(0.55), in: Capsule())
            .fixedSize()
            .position(centre)
            .allowsHitTesting(false)
    }

    /// Rotate left and right, flip across and down, disabled when they do not apply.
    private func turnButtons(_ state: CropToolState) -> some View {
        let buttons: [(EditSession.Turn, String, String, String)] = [
            (.left, "rotate.left", EditWords.turnLeft, EditWords.turnLeftHelp),
            (.right, "rotate.right", EditWords.turnRight, EditWords.turnRightHelp),
            (.flipHorizontal, "arrow.left.and.right.righttriangle.left.righttriangle.right", EditWords.flipHorizontal, EditWords.flipHorizontalHelp),
            (.flipVertical, "arrow.up.and.down.righttriangle.up.righttriangle.down", EditWords.flipVertical, EditWords.flipVerticalHelp),
        ]
        return HStack(spacing: 6) {
            ForEach(buttons, id: \.0) { turn, symbol, label, help in
                Button { Task { await tool.turn(turn, on: session) } } label: {
                    Image(systemName: symbol).frame(width: 16)
                }
                .buttonStyle(.tool)
                .disabled(state != .ready)
                .accessibilityLabel(label)
                .hoverMessage(help)
            }
        }
    }

    /// Every crop control on one glass bar: turns, aspect menu, lock, swap, level, Reset, Apply: always here, disabled when they do not apply (never removed).
    private func shapeBar(_ state: CropToolState) -> some View {
        let lock = CropFrame.shapeLock(of: session.document)
        let ready = state == .ready
        return GlassBar(spacing: 6) {
            turnButtons(state)
            barRule
            Menu {
                    ForEach(CropShape.allCases, id: \.param) { shape in
                        Button {
                            if CropSuggestionLedger.isEdit(picking: shape, lock: lock) { ledger.done(.crop, for: session.original) }
                            Task { _ = try? await session.pickShape(shape) }
                        } label: {
                            if shape.isShown(for: lock) { Label(shape.words, systemImage: "checkmark") } else { Text(shape.words) }
                        }
                    }
                } label: {
                    Image(systemName: "aspectratio").frame(width: 16)
                }
                .menuStyle(.button)
                .buttonStyle(.tool)
                .fixedSize()
                .disabled(!ready)
                .accessibilityLabel(EditWords.cropShape)
                .hoverMessage(EditWords.cropShapeHelp)
                Text(CropShape.readout(for: lock))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 44, alignment: .leading)
                Button { Task { _ = try? await session.toggleShapeLock() } } label: {
                    Image(systemName: lock == nil ? "lock.open" : "lock.fill").frame(width: 16)
                }
                .buttonStyle(.tool)
                .disabled(!ready)
                .accessibilityLabel(EditWords.cropLock)
                .hoverMessage(lock == nil ? EditWords.cropLockHelp : EditWords.cropUnlockHelp)
                Button { ledger.done(.crop, for: session.original); CropToolModel.swapShape(session) } label: {
                    Image(systemName: "rectangle.landscape.rotate").frame(width: 16)
                }
                    .buttonStyle(.tool)
                    .disabled(!ready)
                    .accessibilityLabel(EditWords.cropTurnShape)
                    .hoverMessage(EditWords.cropTurnShapeHelp)
                barRule
                Toggle(EditWords.cropLevel, isOn: Binding(get: { tool.levelMode }, set: { on in
                    tool.levelDriver?.cancel()
                    tool.levelMode = on
                    if on { tool.rulerMode = false }
                }))
                .toggleStyle(.button)
                .buttonStyle(.tool)
                .disabled(!ready)
                .hoverMessage(tool.levelMode ? EditWords.cropLevelCloseHelp : EditWords.cropLevelHelp)
                Toggle(isOn: Binding(get: { tool.rulerMode }, set: { on in
                    tool.levelDriver?.cancel()
                    tool.rulerMode = on
                    if on { tool.levelMode = false }
                })) {
                    Label(EditWords.cropRuler, systemImage: "ruler").labelStyle(.titleAndIcon)
                }
                .toggleStyle(.button)
                .buttonStyle(.tool)
                .disabled(!ready)
                .hoverMessage(tool.rulerMode ? EditWords.cropRulerCloseHelp : EditWords.cropRulerHelp)
                Button(EditWords.cropAuto) {
                    Task {
                        let changed = (try? await session.autoStraighten()) ?? false
                        autoFoundNothing = !changed
                    }
                }
                .buttonStyle(.tool)
                .disabled(!ready)
                .hoverMessage(EditWords.cropAutoHelp)
            resetButton(state)
            applyButton(state)
        }
    }

    private var barRule: some View {
        Rectangle().fill(Theme.panelRule()).frame(width: 0.5, height: 16)
    }

    private func resetButton(_ state: CropToolState) -> some View {
        Button(EditWords.cropReset) { Task { _ = try? await session.resetCrop() } }
            .buttonStyle(.tool)
            .disabled(state != .ready || !hasCropToReset)
            .hoverMessage(EditWords.cropResetHelp)
    }

    /// Only the highlight colour when it can be clicked.
    private func applyButton(_ state: CropToolState) -> some View {
        Button(EditWords.cropApply) { _ = tool.apply() }
            .buttonStyle(.tool)
            .tint(state == .ready ? Theme.accent : nil)
            .disabled(state != .ready)
            .hoverMessage(EditWords.cropApplyHelp)
    }

    private var hasCropToReset: Bool { !CropFrame.isUncropped(session.document) }

    private func released(_ value: DragGesture.Value, in frame: CropFrame) {
        let framed = dragging
        grabbed = false
        dragging = false
        if tool.levelMode || tool.rulerMode {
            let level = tool.levelDriver(for: session)
            let (from, to) = (frame.straightened(fromScreen: value.startLocation), frame.straightened(fromScreen: value.location))
            if CropSuggestionLedger.isEdit(from: value.startLocation, to: value.location) { ledger.done(.level, for: session.original) }
            Task { await level.end(from: from, to: to, in: frame) }
        } else {
            // OPEN1: his own crop drag takes the crop pill; a click (a grab that never moved) does not.
            if framed, CropSuggestionLedger.isEdit(from: value.startLocation, to: value.location) { ledger.done(.crop, for: session.original) }
            tool.driver?.end()
        }
    }

    private func dragged(_ value: DragGesture.Value, in frame: CropFrame) {
        if tool.levelMode || tool.rulerMode {
            let level = tool.levelDriver(for: session)
            if !grabbed {
                grabbed = true
                level.begin(live: tool.rulerMode)
            }
            level.update(from: value.startLocation, to: value.location, in: frame)
            return
        }
        let driver = tool.driver(for: session)
        if !grabbed {
            grabbed = true
            guard let handle = frame.hit(at: value.startLocation, radius: Self.reach) else { return }
            driver.begin(handle: handle, at: frame.straightened(fromScreen: value.startLocation))
            dragging = true
        }
        driver.move(to: frame.straightened(fromScreen: value.location), keepRatio: NSEvent.modifierFlags.contains(.shift))
    }

    private func levelCanvas(_ line: (from: CGPoint, to: CGPoint)) -> some View {
        Canvas { context, _ in
            var path = Path()
            path.move(to: line.from)
            path.addLine(to: line.to)
            context.stroke(path, with: .color(.black.opacity(0.6)), lineWidth: 3)
            context.stroke(path, with: .color(.white), lineWidth: 1.5)
        }
        .allowsHitTesting(false)
    }

    /// SR1: the ruler's centre marker, with the angle it is turning to just below it.
    private func rulerCentre(_ centre: CGPoint, angle: Double?) -> some View {
        ZStack {
            Circle().stroke(.black.opacity(0.6), lineWidth: 3).frame(width: 9, height: 9)
            Circle().stroke(.white, lineWidth: 1.5).frame(width: 9, height: 9)
            if let angle {
                Text(String(format: "%.2f°", angle))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(.black.opacity(0.55), in: Capsule())
                    .fixedSize()
                    .offset(y: 20)
            }
        }
        .position(centre)
        .allowsHitTesting(false)
    }

    private func frameCanvas(_ frame: CropFrame) -> some View {
        Canvas { context, _ in
            let quad = frame.quad
            var frameShape = Path()
            frameShape.move(to: quad[0])
            quad.dropFirst().forEach { frameShape.addLine(to: $0) }
            frameShape.closeSubpath()
            var dim = Path(frame.image)
            dim.addPath(frameShape)
            context.fill(dim, with: .color(.black.opacity(0.55)), style: FillStyle(eoFill: true))
            if dragging {
                var thirds = Path()
                for (a, b) in frame.thirds { thirds.move(to: a); thirds.addLine(to: b) }
                context.stroke(thirds, with: .color(.white.opacity(0.45)), lineWidth: 0.5)
            }
            context.stroke(frameShape, with: .color(.white.opacity(0.9)), lineWidth: 1)
            for corner in CropBrackets.of(quad, arm: Self.bracketArm) {
                var bracket = Path()
                bracket.move(to: corner[0])
                bracket.addLine(to: corner[1])
                bracket.addLine(to: corner[2])
                context.stroke(bracket, with: .color(.black.opacity(0.5)), style: StrokeStyle(lineWidth: 4, lineCap: .butt, lineJoin: .miter))
                context.stroke(bracket, with: .color(.white), style: StrokeStyle(lineWidth: 2, lineCap: .butt, lineJoin: .miter))
            }
            for handle in frame.handles where !Self.cornerNames.contains(handle.name) {
                let box = CGRect(x: handle.at.x - Self.edgeMarkSize / 2, y: handle.at.y - Self.edgeMarkSize / 2, width: Self.edgeMarkSize, height: Self.edgeMarkSize)
                context.fill(Path(box), with: .color(.white))
                context.stroke(Path(box), with: .color(.black.opacity(0.6)), lineWidth: 0.5)
            }
        }
        .allowsHitTesting(false)
    }
}

/// What the ledger is told about: the photo and which suggestions are drawn for it.
private struct ShownAsk: Equatable {
    let photo: URL
    let crop: Bool
    let level: Bool
}
