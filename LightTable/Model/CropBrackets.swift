//
//  CropBrackets.swift
//  LightTable
//
//  The L-shaped corner brackets the crop frame draws (CropOverlay).
//

import CoreGraphics

enum CropBrackets {
    /// For each corner of the frame, the L: a point along each adjacent edge (at most `arm` away, never past a third
    /// of that edge) with the corner between them. Corners in the quad's order.
    static func of(_ quad: [CGPoint], arm: CGFloat) -> [[CGPoint]] {
        quad.indices.map { i in
            let corner = quad[i]
            func along(_ other: CGPoint) -> CGPoint {
                let (dx, dy) = (other.x - corner.x, other.y - corner.y)
                let length = hypot(dx, dy)
                guard length > 0 else { return corner }
                let reach = min(arm, length / 3)
                return CGPoint(x: corner.x + dx / length * reach, y: corner.y + dy / length * reach)
            }
            return [along(quad[(i + quad.count - 1) % quad.count]), corner, along(quad[(i + 1) % quad.count])]
        }
    }
}
