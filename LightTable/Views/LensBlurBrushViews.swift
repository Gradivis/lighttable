//
//  LensBlurBrushViews.swift
//  LightTable
//
//  LB2: Lens Blur's Shape picker and refine brushes in the panel (below its sliders, so the Subject row and the sliders
//  never move), and the brush over the loupe's crop-off picture while a brush is chosen. Every row is always there, dimmed
//  when it does not apply (docs/UI-STABILITY.md). The logic is in LensBlurBrush.swift.
//

import SwiftUI

struct LensBlurRefineRows: View {
    let session: EditSession
    let tool: LensBlurBrushTool

    var body: some View {
        let ready = session.document != nil
        let document = session.document
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(LensBlurBrushWords.shape).font(.system(size: 11)).foregroundStyle(.white.opacity(0.85))
                Picker(LensBlurBrushWords.shape, selection: Binding(get: { LensBlurBrush.shape(document) }, set: { shape in
                    Task { _ = try? await session.setLensBlurShape(shape) }
                })) {
                    ForEach(LensBlurShape.allCases, id: \.self) { Text($0.words).tag($0) }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 110)
                .disabled(!ready)
                .hoverMessage(LensBlurBrushWords.shapeHelp)
                Spacer(minLength: 0)
            }
            .frame(height: 22)
            HStack(spacing: 6) {
                Text(LensBlurBrushWords.refine).font(.system(size: 11)).foregroundStyle(.white.opacity(0.85))
                ForEach(LensBlurBrushMode.allCases, id: \.self) { mode in
                    Toggle(isOn: Binding(get: { tool.mode == mode }, set: { _ in tool.choose(mode) })) {
                        Text(mode.words).font(.system(size: 11)).lineLimit(1).fixedSize()
                    }
                    .toggleStyle(.button)
                    .controlSize(.small)
                    .disabled(!ready)
                    .focusable(false)
                    .hoverMessage(mode.help)
                }
                Spacer(minLength: 0)
                Button(LensBlurBrushWords.reset) { Task { _ = try? await session.resetLensBlurBrushes() } }
                    .controlSize(.small)
                    .disabled(!ready || LensBlurBrush.strokeCount(document) == 0)
                    .focusable(false)
                    .hoverMessage(LensBlurBrushWords.resetHelp)
            }
            .frame(height: 22)
            slider(LensBlurBrushWords.size, range: LensBlurBrush.sizeRange, scale: LensBlurBrush.sizeScale, shown: BrushSize.text(tool.size),
                   value: Binding(get: { tool.size }, set: { tool.size = $0 }))
            slider(LensBlurBrushWords.feather, range: 0...100, value: Binding(get: { tool.feather }, set: { tool.feather = $0 }))
            slider(LensBlurBrushWords.flow, range: 1...100, value: Binding(get: { tool.flow }, set: { tool.flow = $0 }))
            Text(tool.notice ?? " ")
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.55))
                .lineLimit(1)
                .frame(height: 14)
        }
        .padding(.vertical, 4)
        // Another photo, or the panel going: the brush is put down.
        .onDisappear { tool.close() }
    }

    private func slider(_ title: String, range: ClosedRange<Double>, scale: SliderScale = .linear, shown: String? = nil,
                        value: Binding<Double>) -> some View {
        HStack(spacing: 6) {
            Text(title).font(.system(size: 11)).foregroundStyle(.white.opacity(tool.isPainting ? 0.85 : 0.5))
                .frame(width: 52, alignment: .leading)
            BasicTrackSlider(label: title, range: range, scale: scale, value: value)
                .disabled(!tool.isPainting)
                .accessibilityLabel(title)
            // Every row keeps the column, so the three tracks stay the same length and nothing moves (UI-STABILITY).
            Text(shown ?? "").font(.system(size: 11).monospacedDigit()).foregroundStyle(.white.opacity(0.85))
                .frame(width: 40, alignment: .trailing)
                .opacity(tool.isPainting ? 1 : 0.4)
                .accessibilityHidden(true)
        }
        .frame(height: 18)
    }
}

/// LB5: Lens Blur's Bokeh, as Lightroom's: the five highlight shapes as icons, the chosen one named beside them. The
/// row has a fixed height, so nothing above it moves.
struct LensBlurBokehRow: View {
    let session: EditSession

    var body: some View {
        let document = session.document
        let bokeh = LensBlurBrush.bokeh(document)
        HStack(spacing: 8) {
            Text(LensBlurBrushWords.bokeh).font(.system(size: 11)).foregroundStyle(.white.opacity(0.85))
            Picker(LensBlurBrushWords.bokeh, selection: Binding(get: { bokeh }, set: { wanted in
                Task { _ = try? await session.setLensBlurBokeh(wanted) }
            })) {
                ForEach(LensBlurBokeh.allCases, id: \.self) { shape in
                    Image(systemName: shape.symbol).accessibilityLabel(shape.words).help(shape.words).tag(shape)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .frame(width: 150)
            .disabled(document == nil)
            .hoverMessage(LensBlurBrushWords.bokehHelp)
            Text(bokeh.words)
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.55))
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .frame(height: 22)
        .padding(.vertical, 4)
    }
}

/// A brush painted over the loupe's crop-off picture, one stroke per press (Lens Blur's refine brushes, Dodge and Burn).
@MainActor
protocol PaintBrushTool: AnyObject {
    var isPainting: Bool { get }
    var size: Double { get }
    var feather: Double { get }
    var stroke: BrushStrokeCapture? { get }
    /// The colour the stroke being painted is drawn in.
    var strokeTint: Color { get }
    var strokeHelp: String { get }
    func begin(at point: CGPoint, picture: CGSize)
    func extend(to point: CGPoint)
    func finish(in session: EditSession) async -> Bool
    func focusLost()
}

extension LensBlurBrushTool: PaintBrushTool {
    var strokeTint: Color { mode == .blur ? Color(red: 0.9, green: 0.27, blue: 0.27) : Color(red: 0.27, green: 0.78, blue: 0.47) }
    var strokeHelp: String { mode?.help ?? "" }
}

typealias LensBlurBrushOverlay = BrushPaintOverlay<LensBlurBrushTool>

/// The chosen brush over the crop-off picture: its ring (size, and feather inside) at the pointer and the stroke being
/// painted (in the brush's tint), sent when the press ends.
struct BrushPaintOverlay<Tool: PaintBrushTool>: View {
    let session: EditSession
    let tool: Tool
    let picture: CGSize
    let imageRect: CGRect

    @State private var hover: CGPoint?

    var body: some View {
        if let document = session.document, let frame = HealFrame(document: document, picture: picture, in: imageRect) {
            ZStack {
                canvas(frame)
                Color.clear
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        if case .active(let at) = phase { hover = at } else { hover = nil }
                    }
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
                        .onChanged { value in
                            if tool.stroke == nil { tool.begin(at: frame.spot(fromScreen: value.startLocation), picture: frame.picture) }
                            tool.extend(to: frame.spot(fromScreen: value.location))
                        }
                        .onEnded { value in
                            guard tool.stroke != nil else { return }
                            tool.extend(to: frame.spot(fromScreen: value.location))
                            Task { _ = await tool.finish(in: session) }
                        })
                    .accessibilityLabel(tool.strokeHelp)
            }
            .onDisappear { tool.focusLost() }
        }
    }

    private func canvas(_ frame: HealFrame) -> some View {
        let live = tool.stroke?.points ?? []
        let r = max(frame.radius(of: tool.size), 3)
        let inner = r * max(1 - tool.feather / 100, 0.05)
        let tint = tool.strokeTint
        let at = hover
        return Canvas { context, _ in
            if !live.isEmpty {
                var path = Path()
                for (i, point) in live.enumerated() {
                    let p = frame.screen(fromSpot: point)
                    if i == 0 { path.move(to: p); path.addLine(to: p) } else { path.addLine(to: p) }
                }
                context.stroke(path, with: .color(tint.opacity(0.45)), style: StrokeStyle(lineWidth: 2 * r, lineCap: .round, lineJoin: .round))
            }
            if let at {
                for (radius, opacity) in [(r, 1.0), (inner, 0.5)] {
                    let box = CGRect(x: at.x - radius, y: at.y - radius, width: 2 * radius, height: 2 * radius)
                    context.stroke(Path(ellipseIn: box), with: .color(.black.opacity(0.6 * opacity)), lineWidth: 2.5)
                    context.stroke(Path(ellipseIn: box), with: .color(.white.opacity(opacity)), lineWidth: 1)
                }
            }
        }
        .allowsHitTesting(false)
    }
}
