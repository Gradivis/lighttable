//
//  ToneCurveView.swift
//  LightTable
//
//  The Tone Curve panel's point-curve editor: channel tabs (RGB, R, G, B), a square plot with quarter guides, the
//  diagonal and the curve, and hollow ring nodes. Drag a node to move it, click the curve to add one, double-click a
//  node to remove it (not the ends), double-click empty plot to reset the channel. The decisions are in `ToneCurve`.
//

import SwiftUI

struct ToneCurveView: View {
    let curve: (ToneCurve.Channel) -> ToneCurve
    /// Sends one channel's curve: true while the pointer is still down.
    let set: (ToneCurve.Channel, ToneCurve, Bool) -> Void
    let reset: (ToneCurve.Channel) -> Void

    @State private var channel = ToneCurve.Channel.rgb
    @State private var selected: Int?
    @State private var dragging: ToneCurve?
    @State private var dragIndex: Int?
    @State private var dragBegan = false

    private let plotSide: CGFloat = 200
    private let nodeSize: CGFloat = 9
    /// How near (in plot units) a pointer must be to a node or the curve to take it.
    private var hitTolerance: Double { 9 / Double(plotSide) }

    private var shown: ToneCurve { dragging ?? curve(channel) }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            tabs
            VStack(spacing: 4) {
                plot
                zoneLabels
            }
            .frame(width: plotSide)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Tone curve, \(channel.title) channel")
    }

    // MARK: Tabs

    private var tabs: some View {
        VStack(spacing: 4) {
            ForEach(ToneCurve.Channel.allCases, id: \.self) { tab in
                let active = tab == channel
                Button {
                    channel = tab
                    selected = nil
                } label: {
                    Text(tab.title)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(active ? 0.9 : (curve(tab).isIdentity ? 0.5 : 0.75)))
                        .frame(width: 30, height: 20)
                        .modifier(GlitchHighlight(active: active && tab == .rgb, cornerRadius: ChromeStyle.chipCorner))
                        .background(RoundedRectangle(cornerRadius: ChromeStyle.chipCorner)
                            .fill(active ? Theme.panelShade(0.5) : Color.clear))
                        .overlay(alignment: .leading) {
                            Rectangle().fill(active ? Color.accentColor : Color.clear).frame(width: 1)
                        }
                }
                .buttonStyle(.plain)
                .focusable(false)
                .accessibilityLabel(tab == .rgb ? "RGB" : "\(tab.rawValue.capitalized) channel")
            }
            Spacer(minLength: 0)
            Button {
                selected = nil
                reset(channel)
            } label: {
                Image(systemName: "arrow.counterclockwise")
                    .font(.system(size: 11, weight: .light))
                    .foregroundStyle(Color.white.opacity(curve(channel).isIdentity ? 0.3 : 0.8))
                    .frame(width: 30, height: 20)
            }
            .buttonStyle(.plain)
            .focusable(false)
            .disabled(curve(channel).isIdentity)
            .hoverMessage(EditWords.curveResetHelp(channel.title))
            .accessibilityLabel("Reset \(channel.title) curve")
        }
        .frame(height: plotSide)
    }

    private var zoneLabels: some View {
        HStack {
            ForEach(["Blacks", "Midtones", "Whites"], id: \.self) { zone in
                Text(zone).frame(maxWidth: .infinity)
            }
        }
        .font(.system(size: 9))
        .foregroundStyle(Color.white.opacity(0.45))
    }

    // MARK: Plot

    private var plot: some View {
        let side = plotSide
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: ChromeStyle.chipCorner).fill(Theme.panelShade(0.35))
            guides(side)
            Path { path in
                path.move(to: CGPoint(x: 0, y: side))
                path.addLine(to: CGPoint(x: side, y: 0))
            }
            .stroke(Theme.panelRule(0.18), style: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
            Path { path in
                for (index, node) in shown.samples().enumerated() {
                    let point = CGPoint(x: node.x * Double(side), y: (1 - node.y) * Double(side))
                    if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
                }
            }
            .stroke(lineColour, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            ForEach(Array(shown.nodes.enumerated()), id: \.offset) { index, node in
                Circle()
                    .strokeBorder(Color.white, lineWidth: 1.5)
                    .background(Circle().fill(selected == index ? Color.white : Color.black.opacity(0.25)))
                    .frame(width: nodeSize, height: nodeSize)
                    .position(x: node.x * Double(side), y: (1 - node.y) * Double(side))
                    .allowsHitTesting(false)
            }
            RoundedRectangle(cornerRadius: ChromeStyle.chipCorner)
                .strokeBorder(Theme.panelRule(), lineWidth: 0.5)
        }
        .frame(width: side, height: side)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { drag in dragChanged(drag) }
            .onEnded { drag in dragEnded(drag) })
        .simultaneousGesture(SpatialTapGesture(count: 2, coordinateSpace: .local).onEnded { tap in doubleClick(at: tap.location) })
    }

    private func guides(_ side: CGFloat) -> some View {
        ZStack {
            Path { path in
                for fraction in [0.25, 0.5, 0.75] {
                    let offset = side * CGFloat(fraction)
                    path.move(to: CGPoint(x: 0, y: offset)); path.addLine(to: CGPoint(x: side, y: offset))
                }
            }
            .stroke(Theme.panelRule(0.08), lineWidth: 0.5)
            Path { path in
                for fraction in [0.25, 0.5, 0.75] {
                    let offset = side * CGFloat(fraction)
                    path.move(to: CGPoint(x: offset, y: 0)); path.addLine(to: CGPoint(x: offset, y: side))
                }
            }
            .stroke(lineColour.opacity(0.22), lineWidth: 0.5)
        }
    }

    private var lineColour: Color {
        switch channel {
        case .rgb: Color.white.opacity(0.9)
        case .red: Color(red: 1, green: 0.35, blue: 0.35)
        case .green: Color(red: 0.4, green: 0.85, blue: 0.45)
        case .blue: Color(red: 0.4, green: 0.6, blue: 1)
        }
    }

    // MARK: Gestures

    private func plotPoint(_ location: CGPoint) -> (x: Double, y: Double) {
        (Double(location.x / plotSide), 1 - Double(location.y / plotSide))
    }

    private func dragChanged(_ drag: DragGesture.Value) {
        let now = plotPoint(drag.location)
        if !dragBegan {
            dragBegan = true
            let start = plotPoint(drag.startLocation)
            let current = curve(channel)
            if let index = current.nodeIndex(near: start.x, start.y, tolerance: hitTolerance) {
                dragIndex = index
            } else if abs(current.value(at: start.x) - start.y) <= hitTolerance,
                      let added = current.adding(x: start.x) {
                dragIndex = added.index
                dragging = added.curve
            }
            selected = dragIndex
        }
        guard let index = dragIndex else { return }
        let next = (dragging ?? curve(channel)).moving(index, toX: now.x, y: now.y)
        guard next != dragging else { return }
        dragging = next
        set(channel, next, true)
    }

    private func dragEnded(_ drag: DragGesture.Value) {
        defer { dragBegan = false; dragIndex = nil; dragging = nil }
        guard dragIndex != nil, let final = dragging else { return }
        set(channel, final, false)
    }

    private func doubleClick(at location: CGPoint) {
        let point = plotPoint(location)
        let current = curve(channel)
        if let index = current.nodeIndex(near: point.x, point.y, tolerance: hitTolerance) {
            let next = current.removing(index)
            if next != current {
                selected = nil
                set(channel, next, false)
            }
        } else if !current.isIdentity {
            selected = nil
            reset(channel)
        }
    }
}

/// Sends the editor's curves through `develop.curve` as one undo step per drag: one command in flight at a time, the
/// newest curve wins while the pointer is down, and the curve shown stays the sent one until the engine answers.
@MainActor @Observable
final class ToneCurveDriver {
    private(set) var pending: [ToneCurve.Channel: ToneCurve] = [:]
    private var gesture: EditSession.CommandGesture?
    private var latest: (channel: ToneCurve.Channel, curve: ToneCurve)?
    private var sending = false
    private var released = false

    func send(_ channel: ToneCurve.Channel, _ curve: ToneCurve, dragging: Bool, session: EditSession) {
        pending[channel] = curve
        if gesture == nil { gesture = session.beginCommandGesture() }
        latest = (channel, curve)
        released = !dragging
        pump(session)
    }

    private func pump(_ session: EditSession) {
        guard !sending, let next = latest else {
            if !sending, released { finish(session) }
            return
        }
        latest = nil
        sending = true
        let open = gesture
        Task {
            _ = try? await session.perform("develop.curve", params: next.curve.commandParams(next.channel), in: open)
            sending = false
            pump(session)
        }
    }

    private func finish(_ session: EditSession) {
        if let gesture { session.endCommandGesture(gesture) }
        gesture = nil
        pending.removeAll()
        released = false
    }
}
