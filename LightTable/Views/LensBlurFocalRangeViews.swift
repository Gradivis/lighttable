//
//  LensBlurFocalRangeViews.swift
//  LightTable
//
//  LB4: Lens Blur's Focus (Subject / Depth), Focal Range and Visualize Depth rows, below the refine brushes so nothing
//  above them moves; every row is always there at a fixed height, dimmed when it does not apply (docs/UI-STABILITY.md).
//  And the loupe overlay: the depth map coloured over the picture, and the picker's clicks and boxes. The logic is in
//  LensBlurFocalRange.swift.
//

import SwiftUI

/// The top of Lens Blur: what stays sharp (Subject or Depth, with the Subject button), then the focal range.
struct LensBlurFocusRows: View {
    let session: EditSession
    let tool: LensBlurDepthTool
    let brush: LensBlurBrushTool
    private let depthModel = LensBlurDepthDownload.shared

    var body: some View {
        let document = session.document
        let hasMap = LensBlurDepth.hasMap(document)
        let byDepth = LensBlurFocalRange.usesDepth(document)
        let canDepth = document != nil && (hasMap || depthModel.state == .installed || session.hasRecordedLensBlurDepth)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                label(LensBlurFocalRangeWords.focus, on: true)
                Picker(LensBlurFocalRangeWords.focus, selection: Binding(get: { byDepth }, set: { on in
                    Task { _ = try? await session.useLensBlurDepth(on) }
                })) {
                    Text(LensBlurFocalRangeWords.subject).tag(false)
                    Text(LensBlurFocalRangeWords.depth).tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 140)
                .disabled(!canDepth || session.estimatingLensBlurDepth)
                .hoverMessage(LensBlurFocalRangeWords.focusHelp)
                Spacer(minLength: 0)
            }
            .frame(height: 22)
            LensBlurSubjectRow(session: session)
            HStack(spacing: 6) {
                label(LensBlurFocalRangeWords.focalRange, on: byDepth)
                LensBlurFocalRangeSlider(session: session, enabled: byDepth)
                    .hoverMessage(LensBlurFocalRangeWords.focalRangeHelp)
                Toggle(isOn: Binding(get: { tool.picking }, set: { tool.picking = $0 })) {
                    Text(LensBlurFocalRangeWords.pick).font(.system(size: 11)).lineLimit(1).fixedSize()
                }
                .toggleStyle(.button)
                .controlSize(.small)
                .disabled(!hasMap)
                .focusable(false)
                .hoverMessage(LensBlurFocalRangeWords.pickHelp)
            }
            .frame(height: 22)
        }
        .padding(.vertical, 4)
        // One tool on the photo at a time: the picker and the refine brushes put each other down.
        .onChange(of: tool.picking) { _, now in if now { brush.close() } }
        .onChange(of: brush.isPainting) { _, now in if now { tool.picking = false } }
        .onDisappear { tool.close() }
    }

    private func label(_ title: String, on: Bool) -> some View {
        Text(title).font(.system(size: 11)).foregroundStyle(.white.opacity(on ? 0.85 : 0.5))
            .lineLimit(1).fixedSize()
    }
}

/// The foot of Lens Blur: Visualize Depth and the depth's status line.
struct LensBlurDepthViewRows: View {
    let session: EditSession
    let tool: LensBlurDepthTool
    private let depthModel = LensBlurDepthDownload.shared

    var body: some View {
        let document = session.document
        let hasMap = LensBlurDepth.hasMap(document)
        let canDepth = document != nil && (hasMap || depthModel.state == .installed || session.hasRecordedLensBlurDepth)
        let status = session.estimatingLensBlurDepth ? LensBlurFocalRangeWords.estimating
            : !canDepth && document != nil ? LensBlurFocalRangeWords.noModel : tool.notice ?? " "
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Toggle(isOn: Binding(get: { tool.visualize }, set: { tool.visualize = $0 })) {
                    Text(LensBlurFocalRangeWords.visualize).font(.system(size: 11))
                }
                .panelSwitch()
                .disabled(!hasMap)
                .hoverMessage(LensBlurFocalRangeWords.visualizeHelp)
                Spacer(minLength: 0)
            }
            .frame(height: 22)
            Text(status)
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.55))
                .lineLimit(1)
                .frame(height: 14)
        }
        .padding(.vertical, 4)
    }
}

/// The two-thumb Focal Range slider: far on the left, near on the right, over the depth colours. A drag is one undo step
/// (a command gesture), the photo following it.
struct LensBlurFocalRangeSlider: View {
    let session: EditSession
    let enabled: Bool

    @State private var dragging: ClosedRange<Double>?
    @State private var driver: HealGestureDriver?
    @State private var released = false

    private static let thumb: CGFloat = 12

    var body: some View {
        GeometryReader { geometry in
            let span = dragging ?? LensBlurFocalRange.span(session.document)
            let width = max(geometry.size.width - Self.thumb, 1)
            let x = { (v: Double) in Self.thumb / 2 + CGFloat(v / 100) * width }
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(LinearGradient(stops: (0...6).map { i in
                        let c = LensBlurFocalRange.colour(Double(i) / 6)
                        return .init(color: Color(red: c.r, green: c.g, blue: c.b), location: Double(i) / 6)
                    }, startPoint: .leading, endPoint: .trailing))
                    .frame(width: width, height: 4)
                    .offset(x: Self.thumb / 2)
                Rectangle()
                    .fill(.white.opacity(0.7))
                    .frame(width: max(x(span.upperBound) - x(span.lowerBound), 1), height: 2)
                    .offset(x: x(span.lowerBound), y: 4)
                thumb(at: x(span.lowerBound), name: "\(LensBlurFocalRangeWords.focalRange) far", value: span.lowerBound, width: width) { v in
                    min(v, span.upperBound) ... span.upperBound
                }
                thumb(at: x(span.upperBound), name: "\(LensBlurFocalRangeWords.focalRange) near", value: span.upperBound, width: width) { v in
                    span.lowerBound ... max(v, span.lowerBound)
                }
            }
            .frame(height: geometry.size.height)
            .coordinateSpace(.named("focalRange"))
            .opacity(enabled ? 1 : 0.35)
        }
        .frame(height: 18)
        .disabled(!enabled)
        .onChange(of: session.revision) { settle() }
    }

    private func thumb(at x: CGFloat, name: String, value: Double, width: CGFloat,
                       moved: @escaping (Double) -> ClosedRange<Double>) -> some View {
        Circle()
            .fill(.white)
            .overlay(Circle().stroke(.black.opacity(0.5), lineWidth: 0.5))
            .frame(width: Self.thumb, height: Self.thumb)
            .offset(x: x - Self.thumb / 2)
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("focalRange"))
                .onChanged { drag in
                    let v = min(max(Double((drag.location.x - Self.thumb / 2) / width) * 100, 0), 100)
                    send(moved(v))
                }
                .onEnded { _ in
                    released = true
                    driver?.end()
                    Task { try? await Task.sleep(for: .seconds(2)); settle(force: true) }
                })
            .accessibilityLabel(name)
            .accessibilityValue(String(format: "%.0f", value))
    }

    private func send(_ span: ClosedRange<Double>) {
        dragging = span
        released = false
        if driver?.isActive != true {
            let fresh = HealGestureDriver(session: session)
            fresh.begin()
            driver = fresh
        }
        guard let params = LensBlurFocalRange.rangeParams(span, document: session.document) else { return }
        driver?.push { gesture in _ = try await session.perform("develop.merge", params: params, in: gesture) }
    }

    /// After the release, the thumbs follow the document again once the drag's last answer is in.
    private func settle(force: Bool = false) {
        guard released, force || driver?.isActive != true else { return }
        released = false
        dragging = nil
        driver = nil
    }
}

/// Over the developed picture: the depth map coloured (Visualize Depth) and, while picking, a click focuses at that
/// depth and a drag draws the box whose depths stay sharp.
struct LensBlurDepthOverlay: View {
    let session: EditSession
    let tool: LensBlurDepthTool
    let imageRect: CGRect

    var body: some View {
        if let document = session.document, let grid = LensBlurDepthGrid(document: document),
           let frame = LensBlurDepthFrame(document: document, oriented: CGSize(width: grid.width, height: grid.height), in: imageRect) {
            ZStack {
                if tool.visualize, let picture = tool.picture(grid) {
                    Canvas { context, _ in
                        context.clip(to: Path(imageRect))
                        context.concatenate(CGAffineTransform(scaleX: 1 / CGFloat(grid.width), y: 1 / CGFloat(grid.height))
                            .concatenating(frame.maskToScreen))
                        context.draw(Image(decorative: picture, scale: 1), in: CGRect(x: 0, y: 0, width: grid.width, height: grid.height))
                    }
                    .allowsHitTesting(false)
                }
                if let box = tool.box {
                    let rect = CGRect(x: min(box.start.x, box.end.x), y: min(box.start.y, box.end.y),
                                      width: abs(box.start.x - box.end.x), height: abs(box.start.y - box.end.y))
                    Path(rect).stroke(.black.opacity(0.6), lineWidth: 2.5).allowsHitTesting(false)
                    Path(rect).stroke(.white, style: StrokeStyle(lineWidth: 1, dash: [4, 3])).allowsHitTesting(false)
                }
                if tool.picking {
                    Color.clear
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
                            .onChanged { drag in
                                if hypot(drag.translation.width, drag.translation.height) > LensBlurDepthTool.clickSlop {
                                    tool.dragged(from: drag.startLocation, to: drag.location)
                                }
                            }
                            .onEnded { drag in
                                Task { await tool.release(at: drag.location, from: drag.startLocation, frame: frame, in: session) }
                            })
                        .pointerStyle(.rectSelection)
                        .accessibilityLabel(LensBlurFocalRangeWords.pickHelp)
                }
            }
        }
    }
}
