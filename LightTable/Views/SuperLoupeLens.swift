//
//  SuperLoupeLens.swift
//  LightTable
//
//  Zoom slice: the round magnifier at the pointer, drawn from the picture already on screen (the
//  decoded image the loupe holds, at the zoom it is at): no render, no file read, nothing asked of the engine. It owns
//  the pointer's place, so a move redraws only the lens, never the loupe around it.
//

import SwiftUI

struct SuperLoupeLens: View {
    /// What is already decoded for the picture on screen (the sharp one once zoomed and landed).
    let image: NSImage
    /// The picture as drawn, in points, and where its top left sits in this view.
    let drawn: CGSize
    let origin: CGPoint
    /// What SuperLoupe.isVisible weighs besides the pointer.
    let zoomed: Bool
    let dragging: Bool
    let toolShown: Bool
    /// BUG-LOUPE: the sharp tile the loupe draws over `image` once zoomed with edits (where it sits, in the picture's
    /// points). Without it the lens magnified only the fit-size picture under the tile, which is what looked blocky.
    var tile: (image: NSImage, rect: CGRect)?
    @State private var pointer: CGPoint?

    var body: some View {
        ZStack(alignment: .topLeading) {
            PointerTracker { pointer = $0 }
            if let pointer, drawn.width > 0, drawn.height > 0 {
                let cursor = CGPoint(x: pointer.x - origin.x, y: pointer.y - origin.y)
                let inside = (0...drawn.width).contains(cursor.x) && (0...drawn.height).contains(cursor.y)
                if SuperLoupe.isVisible(zoomed: zoomed, pointerInside: inside, dragging: dragging, toolShown: toolShown) {
                    lens(cursor: cursor, at: pointer).allowsHitTesting(false)
                }
            }
        }
    }

    private func lens(cursor: CGPoint, at pointer: CGPoint) -> some View {
        let diameter = SuperLoupe.diameter
        let magnification = SuperLoupe.magnification
        let source = SuperLoupe.source(cursor: cursor, in: drawn, lens: diameter, magnification: magnification)
        return ZStack(alignment: .topLeading) {
            Image(nsImage: image).resizable().interpolation(.high)
                .frame(width: drawn.width * magnification, height: drawn.height * magnification)
            if let tile {
                Image(nsImage: tile.image).resizable().interpolation(.high)
                    .frame(width: tile.rect.width * magnification, height: tile.rect.height * magnification)
                    .offset(x: tile.rect.minX * magnification, y: tile.rect.minY * magnification)
            }
        }
            .frame(width: drawn.width * magnification, height: drawn.height * magnification, alignment: .topLeading)
            .offset(x: -source.minX * magnification, y: -source.minY * magnification)
            .frame(width: diameter, height: diameter, alignment: .topLeading)
            .clipShape(Circle())
            .overlay(Circle().strokeBorder(Color.white.opacity(0.8), lineWidth: 1.5))
            .shadow(color: .black.opacity(0.5), radius: 6)
            .offset(x: pointer.x - diameter / 2, y: pointer.y - diameter / 2)
    }
}
