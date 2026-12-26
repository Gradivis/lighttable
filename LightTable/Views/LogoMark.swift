//
//  LogoMark.swift
//  LightTable
//
//  The LightTable mark: a softly lit panel on a neutral grey tile, with a two-by-two contact sheet of teal frames,
//  one lighter as a pick. Drawn as vectors so it stays sharp at any size. Fixed colours, the same in light and dark
//  mode. The app icon draws the same idea (`tools/make-app-icon.swift`).
//

import SwiftUI

struct LogoMark: View {
    static let teal = Color(.sRGB, red: 0.184, green: 0.490, blue: 0.471)
    static let pick = Color(.sRGB, red: 0.420, green: 0.745, blue: 0.710)

    var body: some View {
        Canvas { ctx, size in
            let s = min(size.width, size.height)
            let origin = CGPoint(x: (size.width - s) / 2, y: (size.height - s) / 2)
            func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
                CGRect(x: origin.x + x * s, y: origin.y + y * s, width: w * s, height: h * s)
            }
            let tile = Path(roundedRect: rect(0, 0, 1, 1), cornerRadius: 0.225 * s, style: .continuous)
            ctx.fill(tile, with: .linearGradient(Gradient(colors: [Color(white: 0.975), Color(white: 0.855)]),
                                                 startPoint: CGPoint(x: origin.x, y: origin.y), endPoint: CGPoint(x: origin.x, y: origin.y + s)))
            ctx.stroke(tile, with: .color(.black.opacity(0.08)), lineWidth: max(0.5, 0.008 * s))

            let panel = Path(roundedRect: rect(0.15, 0.15, 0.7, 0.7), cornerRadius: 0.12 * s, style: .continuous)
            let centre = CGPoint(x: origin.x + s / 2, y: origin.y + s * 0.45)
            ctx.fill(panel, with: .radialGradient(Gradient(colors: [.white, Color(.sRGB, red: 0.86, green: 0.94, blue: 0.93)]),
                                                  center: centre, startRadius: 0, endRadius: 0.5 * s))
            ctx.stroke(panel, with: .color(Self.teal.opacity(0.22)), lineWidth: max(0.5, 0.012 * s))

            let cell: CGFloat = 0.215, gap: CGFloat = 0.06
            let start = 0.5 - cell - gap / 2
            for column in 0..<2 {
                for row in 0..<2 {
                    let frame = rect(start + CGFloat(column) * (cell + gap), start + CGFloat(row) * (cell + gap), cell, cell)
                    ctx.fill(Path(roundedRect: frame, cornerRadius: 0.045 * s, style: .continuous),
                             with: .color(column == 1 && row == 1 ? Self.pick : Self.teal))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// The mark and the word, for the home screen's top bar and its welcome.
struct Wordmark: View {
    var size: CGFloat = 20

    var body: some View {
        HStack(spacing: size * 0.4) {
            LogoMark().frame(width: size, height: size)
            Text("LightTable").font(.system(size: size * 0.72, weight: .semibold))
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("LightTable")
    }
}
