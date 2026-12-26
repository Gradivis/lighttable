//
//  VectorscopePanel.swift
//  LightTable
//
//  VEC1: the Vectorscope, a dockable panel (DockSidebar.swift): the photo's chroma as the loupe shows it at fit, density
//  shaded, with the six colour targets and the skin-tone line, live while a slider moves. Same picture and pipeline as the
//  Histogram (counted off the main thread, latest wins, only while open and unfolded). Logic: Vectorscope.swift.
//

import AppKit
import SwiftUI

struct VectorscopePanel: View {
    /// The picture the loupe shows for this photo; nil while there is none.
    let image: NSImage?

    @State private var model = PictureCounter<Vectorscope> { Vectorscope.sampled($0) }

    var body: some View {
        VStack(spacing: 4) {
        GeometryReader { geometry in
            let side = min(geometry.size.width, geometry.size.height)
            Group {
                if let scope = model.value {
                    Canvas { context, size in Self.draw(scope, in: &context, size: size) }
                } else {
                    Text(VectorscopeWords.empty).font(.system(size: 11)).foregroundStyle(.white.opacity(0.4))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(width: side, height: side)
            .frame(width: geometry.size.width, height: side)
        }
        .frame(minHeight: 60)
        if let scope = model.value {
            Text(VectorscopeWords.skin(scope.skin)).font(.system(size: 11)).foregroundStyle(.white.opacity(0.7))
                .hoverMessage(VectorscopeWords.skinHelp)
        }
        }
        .hoverMessage(VectorscopeWords.help)
        .accessibilityLabel(VectorscopeWords.help)
        .onChange(of: image.map(ObjectIdentifier.init), initial: true) { _, _ in
            model.show(image?.cgImage(forProposedRect: nil, context: nil, hints: nil))
        }
    }

    private static func draw(_ scope: Vectorscope, in context: inout GraphicsContext, size: CGSize) {
        let disc = Path(ellipseIn: CGRect(origin: .zero, size: size))
        let at = { (unit: CGPoint) in CGPoint(x: unit.x * size.width, y: unit.y * size.height) }
        context.fill(disc, with: .color(.black.opacity(0.3)))
        if let density = scope.densityImage() {
            var inside = context
            inside.clip(to: disc)
            inside.blendMode = .plusLighter
            inside.draw(Image(decorative: density, scale: 1), in: CGRect(origin: .zero, size: size))
        }
        let faint = GraphicsContext.Shading.color(.white.opacity(0.18))
        context.stroke(disc, with: faint, lineWidth: 1)
        context.stroke(Path { path in
            path.move(to: at(CGPoint(x: 0.5, y: 0))); path.addLine(to: at(CGPoint(x: 0.5, y: 1)))
            path.move(to: at(CGPoint(x: 0, y: 0.5))); path.addLine(to: at(CGPoint(x: 1, y: 0.5)))
        }, with: faint, lineWidth: 0.5)
        context.stroke(Path { path in
            path.move(to: at(CGPoint(x: 0.5, y: 0.5))); path.addLine(to: at(Vectorscope.skinLineEnd))
        }, with: .color(Color(red: 1, green: 0.75, blue: 0.55).opacity(0.6)), lineWidth: 1)
        for target in Vectorscope.Target.allCases {
            let centre = at(target.point)
            let rgb = target.rgb.map { Double($0) / 255 }
            let colour = Color(red: rgb[0], green: rgb[1], blue: rgb[2]).opacity(0.8)
            context.stroke(Path(CGRect(x: centre.x - 4, y: centre.y - 4, width: 8, height: 8)), with: .color(colour), lineWidth: 1)
            let outward = CGPoint(x: centre.x + (centre.x - size.width / 2) * 0.12, y: centre.y + (centre.y - size.height / 2) * 0.12)
            context.draw(Text(target.label).font(.system(size: 9, weight: .medium)).foregroundStyle(colour), at: outward)
        }
    }
}
