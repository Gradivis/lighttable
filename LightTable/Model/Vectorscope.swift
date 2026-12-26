//
//  Vectorscope.swift
//  LightTable
//
//  VEC1: the Vectorscope panel's logic. Same picture and sampling as the Histogram (HistogramModel.swift: the loupe's fit
//  picture drawn into 8-bit sRGB, nearest pixel, up to 512 px); each pixel's chroma is Rec. 709 Cb/Cr of the encoded sRGB
//  values, as a video scope reads them, binned on a square grid: Cb across (blue right), Cr up (red up), grey at the
//  centre., Vectorscope (VEC1). The view is VectorscopePanel.swift.
//

import CoreGraphics
import Foundation

struct Vectorscope: Equatable, Sendable {
    /// Bins across and down.
    static let side = 128
    /// The chroma at the rim of the circle. Full primaries and secondaries sit between 0.50 (blue, yellow) and 0.60 (green,
    /// magenta), just inside.
    static let edge = 0.62
    /// The conventional skin-tone (I) line, degrees anticlockwise from the Cb axis.
    static let skinAngle = 123.0

    enum Target: CaseIterable, Sendable {
        case red, yellow, green, cyan, blue, magenta

        var rgb: [UInt8] {
            switch self {
            case .red: [255, 0, 0]
            case .yellow: [255, 255, 0]
            case .green: [0, 255, 0]
            case .cyan: [0, 255, 255]
            case .blue: [0, 0, 255]
            case .magenta: [255, 0, 255]
            }
        }

        var label: String {
            switch self {
            case .red: "R"
            case .yellow: "Y"
            case .green: "G"
            case .cyan: "C"
            case .blue: "B"
            case .magenta: "M"
            }
        }

        /// Where it sits on the plot, in a unit square, y down.
        var point: CGPoint { Vectorscope.point(r: Int(rgb[0]), g: Int(rgb[1]), b: Int(rgb[2])) }
    }

    static var skinLineEnd: CGPoint {
        let radians = skinAngle * .pi / 180
        return CGPoint(x: 0.5 + cos(radians) / 2, y: 0.5 - sin(radians) / 2)
    }

    // SKIN-a: which pixels count as skin. Hue within `skinReach` degrees of the skin line, chroma (Cb/Cr radius, same units
    // as `edge`) between the floor and the ceiling, luma (Rec. 709 Y' of encoded values, 0 to 1) away from black and white.
    static let skinReach = 40.0
    static let skinChromaFloor = 0.04
    static let skinChromaCeiling = 0.30
    static let skinLumaFloor = 0.12
    static let skinLumaCeiling = 0.95
    /// Fewer gated pixels than this share of the picture reads as no skin.
    static let skinMinimumFraction = 0.005

    /// The skin-tone readout of the whole sampled picture; nil when too few pixels pass the gate.
    struct Skin: Equatable, Sendable {
        /// Mean hue angle of the gated pixels, degrees anticlockwise from the Cb axis (the skin line is `skinAngle`).
        let hue: Double
        /// `hue` minus `skinAngle`: positive turns from the line towards yellow, negative towards red.
        let deviation: Double
        let count: Int
        /// Gated pixels as a share of all pixels, 0 to 1.
        let fraction: Double
    }

    var counts = [UInt32](repeating: 0, count: side * side)
    private(set) var skin: Skin?

    /// Counts of 8-bit RGBA pixels, alpha ignored.
    init(rgba: UnsafeRawBufferPointer, width: Int, height: Int, stride: Int) {
        var gated = 0, sumCos = 0.0, sumSin = 0.0
        for y in 0..<height {
            let row = y * stride
            for x in 0..<width {
                let at = row + x * 4
                let r = Int(rgba[at]), g = Int(rgba[at + 1]), b = Int(rgba[at + 2])
                counts[Self.bin(Self.point(r: r, g: g, b: b))] += 1
                if let angle = Self.skinAngleIfGated(r: r, g: g, b: b) {
                    gated += 1
                    sumCos += cos(angle * .pi / 180)
                    sumSin += sin(angle * .pi / 180)
                }
            }
        }
        let total = width * height
        guard total > 0, gated > 0, Double(gated) / Double(total) >= Self.skinMinimumFraction else { return }
        let hue = atan2(sumSin, sumCos) * 180 / .pi
        skin = Skin(hue: hue, deviation: hue - Self.skinAngle, count: gated, fraction: Double(gated) / Double(total))
    }

    /// The pixel's hue angle in degrees (0 to 360) when it passes the skin gate, else nil.
    private static func skinAngleIfGated(r: Int, g: Int, b: Int) -> Double? {
        let (cb, cr) = chroma(r: r, g: g, b: b)
        let radius = hypot(cb, cr)
        guard radius >= skinChromaFloor, radius <= skinChromaCeiling else { return nil }
        let luma = (0.2126 * Double(r) + 0.7152 * Double(g) + 0.0722 * Double(b)) / 255
        guard luma >= skinLumaFloor, luma <= skinLumaCeiling else { return nil }
        let degrees = atan2(cr, cb) * 180 / .pi
        let angle = degrees < 0 ? degrees + 360 : degrees
        let away = abs(angle - skinAngle)
        return min(away, 360 - away) <= skinReach ? angle : nil
    }

    static func sampled(_ image: CGImage, maxSide: Int = 512) -> Vectorscope? {
        SRGBSample.read(image, maxSide: maxSide) { Vectorscope(rgba: $0, width: $1, height: $2, stride: $3) }
    }

    /// Rec. 709 Cb/Cr of encoded 8-bit values, placed in a unit square: the rim of the inscribed circle is `edge`.
    static func point(r: Int, g: Int, b: Int) -> CGPoint {
        let (cb, cr) = chroma(r: r, g: g, b: b)
        return CGPoint(x: 0.5 + cb / (2 * edge), y: 0.5 - cr / (2 * edge))
    }

    static func chroma(r: Int, g: Int, b: Int) -> (cb: Double, cr: Double) {
        // B − Y′ and R − Y′ written as differences, so every grey is exactly zero and lands in the centre bin.
        ((0.2126 * Double(b - r) + 0.7152 * Double(b - g)) / (255 * 1.8556),
         (0.7152 * Double(r - g) + 0.0722 * Double(r - b)) / (255 * 1.5748))
    }

    /// The grid index of a unit-square point, row by row from the top; anything outside is held to the border.
    static func bin(_ point: CGPoint) -> Int {
        let x = min(side - 1, max(0, Int(point.x * Double(side)))), y = min(side - 1, max(0, Int(point.y * Double(side))))
        return y * side + x
    }

    /// Each bin's shade, 0 to 255 on a log scale of the fullest, so a few pixels of a colour still show beside a mass of
    /// another.
    func densities() -> [UInt8] {
        let top = log1p(Double(counts.max() ?? 0))
        guard top > 0 else { return [UInt8](repeating: 0, count: counts.count) }
        return counts.map { UInt8((log1p(Double($0)) / top * 255).rounded()) }
    }

    /// The shades as a grey picture, `side` by `side`, top row first.
    func densityImage() -> CGImage? {
        guard let provider = CGDataProvider(data: Data(densities()) as CFData) else { return nil }
        return CGImage(width: Self.side, height: Self.side, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: Self.side,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

// PLACEHOLDER WORDING: The user to change.
enum VectorscopeWords {
    static let empty = "No picture yet"
    static let help = "Vectorscope of the photo as the loupe shows it: hue around the circle, saturation outwards, with the skin-tone line"
    static let open = "Open the vectorscope"
    static let close = "Close the vectorscope"
    static let openHelp = "Open the vectorscope: the photo's colours as you edit"

    static let noSkin = "No skin found"
    static let skinOnLine = "Skin: on the line"
    static let skinHelp = "Average colour of the skin-like pixels against the skin-tone line, in degrees round the circle: toward red or toward yellow"

    /// "Skin: 4 deg toward red"; a deviation that rounds to 0 reads as on the line. Negative deviation is toward red.
    static func skin(_ skin: Vectorscope.Skin?) -> String {
        guard let skin else { return noSkin }
        let degrees = Int(abs(skin.deviation).rounded())
        guard degrees > 0 else { return skinOnLine }
        return "Skin: \(degrees) deg toward \(skin.deviation < 0 ? "red" : "yellow")"
    }

    static var all: [String] { [empty, help, open, close, openHelp, noSkin, skinOnLine, skinHelp] }
}
