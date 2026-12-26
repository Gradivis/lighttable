//
//  FocusPointsOverlay.swift
//  LightTable
//
//  FP1: the camera's AF areas over the loupe's picture (FocusPointsDisplay decides the framing). In focus: filled red;
//  chosen but not in focus: red outline; Live View: a dashed red outline marked as such (red as in a viewfinder). Never takes a click.
//

import LightTableKit
import SwiftUI

struct FocusPointsOverlay: View {
    let points: FocusPoints
    let frame: FocusPointsFrame
    /// Where the picture is drawn, in this view's space.
    let imageRect: CGRect

    private static let red = Color(.sRGB, red: 1, green: 0.08, blue: 0.05)

    var body: some View {
        let document: String? = if case let .edited(settings) = frame { settings } else { nil }
        let outlines = points.areas.map { area in
            (area.mark, points.corners(of: area, document: document, in: imageRect.size)
                .map { CGPoint(x: imageRect.minX + $0.x, y: imageRect.minY + $0.y) })
        }
        ZStack(alignment: .topLeading) {
            Canvas { context, _ in
                for (mark, corners) in outlines {
                    var path = Path()
                    path.addLines(corners)
                    path.closeSubpath()
                    switch mark {
                    case .inFocus:
                        context.fill(path, with: .color(Self.red.opacity(0.35)))
                        context.stroke(path, with: .color(Self.red), lineWidth: 2)
                    case .selected:
                        context.stroke(path, with: .color(Self.red), lineWidth: 1.5)
                    case .liveView:
                        context.stroke(path, with: .color(Self.red), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                    }
                }
            }
            if let live = outlines.first(where: { $0.0 == .liveView })?.1, let top = live.min(by: { $0.y < $1.y }) {
                Text(FocusPointsWords.liveView)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 3))
                    .fixedSize()
                    .offset(x: live.map(\.x).min() ?? top.x, y: max(top.y - 20, imageRect.minY))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
