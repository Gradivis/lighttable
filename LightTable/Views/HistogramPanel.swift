//
//  HistogramPanel.swift
//  LightTable
//
//  HIST1: the Histogram, a dockable panel (DockSidebar.swift): red, green, blue and luma of the photo as the loupe shows
//  it at fit, live while a slider moves. It takes the picture the loupe already publishes for the Navigator, so nothing
//  is rendered for it; it is counted off the main thread, latest picture wins, and only while the panel is open and
//  unfolded (a folded panel draws no content). Logic: HistogramModel.swift.
//  FB2-HIST: while the photo is open for editing, five zones across it (Blacks, Shadows, Exposure, Highlights, Whites)
//  are lit and named on hover, dragged across to move that slider and double-clicked to reset it, as in Lightroom.
//

import AppKit
import SwiftUI

struct HistogramPanel: View {
    /// The picture the loupe shows for this photo; nil while there is none.
    let image: NSImage?
    /// FB2-HIST: the photo's edit session while it is open for editing; nil leaves the histogram read-only.
    var session: EditSession?

    @State private var model = HistogramModel()
    /// A chart, not a column: alone in a tall sidebar it keeps this shape at the top.
    private static let aspect: CGFloat = 0.55

    var body: some View {
        GeometryReader { geometry in
            let height = min(geometry.size.height, geometry.size.width * Self.aspect)
            Group {
                if let histogram = model.histogram {
                    Canvas { context, size in
                        context.blendMode = .plusLighter
                        for channel in Histogram.Channel.allCases {
                            context.fill(Self.outline(histogram.heights(channel), in: size), with: .color(Self.colour(channel)))
                        }
                    }
                    .background(Color.black.opacity(0.3), in: RoundedRectangle(cornerRadius: 4))
                    .overlay { if let session { HistogramZoneLayer(session: session) } }
                } else {
                    Text(HistogramWords.empty).font(.system(size: 11)).foregroundStyle(.white.opacity(0.4))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(width: geometry.size.width, height: height)
        }
        .frame(minHeight: 40)
        .hoverMessage(session == nil ? HistogramWords.help : HistogramWords.editHelp)
        .accessibilityLabel(session == nil ? HistogramWords.help : HistogramWords.editHelp)
        .onChange(of: image.map(ObjectIdentifier.init), initial: true) { _, _ in
            model.show(image?.cgImage(forProposedRect: nil, context: nil, hints: nil))
        }
    }

    private static func colour(_ channel: Histogram.Channel) -> Color {
        switch channel {
        case .luma: Color.white.opacity(0.28)
        case .red: Color(red: 0.9, green: 0.15, blue: 0.15).opacity(0.6)
        case .green: Color(red: 0.15, green: 0.8, blue: 0.2).opacity(0.6)
        case .blue: Color(red: 0.2, green: 0.4, blue: 1).opacity(0.6)
        }
    }

    /// The filled shape of one channel: a bin per step across, 0 to 1 bottom to top.
    private static func outline(_ heights: [Double], in size: CGSize) -> Path {
        Path { path in
            guard heights.count > 1 else { return }
            let step = size.width / CGFloat(heights.count - 1)
            path.move(to: CGPoint(x: 0, y: size.height))
            for (bin, height) in heights.enumerated() {
                path.addLine(to: CGPoint(x: CGFloat(bin) * step, y: size.height * (1 - CGFloat(height))))
            }
            path.addLine(to: CGPoint(x: size.width, y: size.height))
            path.closeSubpath()
        }
    }
}

/// FB2-HIST: the five tone zones over the histogram (HistogramZone). The zone under the pointer, or the one being dragged,
/// is lit and named with its slider's value; a horizontal drag moves that slider, a double-click resets it.
private struct HistogramZoneLayer: View {
    let session: EditSession

    @State private var hovered: HistogramZone?
    @State private var drag: HistogramZoneDrag?

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let shown = drag?.zone ?? hovered
            ZStack(alignment: .topLeading) {
                if let shown {
                    Rectangle().fill(Color.white.opacity(0.1))
                        .frame(width: width * (shown.span.upperBound - shown.span.lowerBound), height: geometry.size.height)
                        .offset(x: width * shown.span.lowerBound)
                    if let label = HistogramZoneDrag.label(shown, session: session) {
                        Text(label).font(.system(size: 10, weight: .medium)).monospacedDigit()
                            .foregroundStyle(.white.opacity(0.9))
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Color.black.opacity(0.55), in: Capsule())
                            .frame(width: width, alignment: .center)
                            .padding(.top, 3)
                    }
                }
            }
            .frame(width: width, height: geometry.size.height, alignment: .topLeading)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                if case let .active(point) = phase { hovered = HistogramZone.at(point.x / max(width, 1)) } else { hovered = nil }
            }
            .gesture(DragGesture(minimumDistance: 2)
                .onChanged { value in
                    guard let held = drag ?? HistogramZoneDrag(HistogramZone.at(value.startLocation.x / max(width, 1)), session: session)
                    else { return }
                    drag = held
                    held.move(value.translation.width, width: width, session: session)
                }
                .onEnded { _ in
                    drag?.end(session: session)
                    drag = nil
                })
            .onTapGesture(count: 2) { point in
                HistogramZoneDrag.reset(HistogramZone.at(point.x / max(width, 1)), session: session)
            }
            .pointerStyle(.columnResize)
        }
    }
}
