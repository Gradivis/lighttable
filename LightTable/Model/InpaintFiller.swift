//
//  InpaintFiller.swift
//  LightTable
//
//  Neural brush, slice 1: the one seam between LightTable and an inpainting model. A filler sees only pixels and a
//  mask, never a photo, a sidecar or a stroke, so a different model drops in without any UI or sidecar change.
//  Only LaMaCoreMLFiller.swift may name a particular model.
//

import CoreGraphics
import Foundation

/// A whole-pixel rectangle in picture coordinates (origin top left, y down).
struct FillRect: Equatable, Hashable, Sendable {
    var x: Int
    var y: Int
    var width: Int
    var height: Int

    var maxX: Int { x + width }
    var maxY: Int { y + height }
    var isEmpty: Bool { width <= 0 || height <= 0 }
    var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }

    func intersection(_ other: FillRect) -> FillRect? {
        let x0 = max(x, other.x), y0 = max(y, other.y)
        let x1 = min(maxX, other.maxX), y1 = min(maxY, other.maxY)
        guard x1 > x0, y1 > y0 else { return nil }
        return FillRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    func union(_ other: FillRect) -> FillRect {
        let x0 = min(x, other.x), y0 = min(y, other.y)
        return FillRect(x: x0, y: y0, width: max(maxX, other.maxX) - x0, height: max(maxY, other.maxY) - y0)
    }

    func contains(_ other: FillRect) -> Bool {
        other.x >= x && other.y >= y && other.maxX <= maxX && other.maxY <= maxY
    }
}

/// An 8-bit sRGB picture or a piece of one: three bytes per pixel (R, G, B), rows top to bottom, no padding.
struct PixelCrop: Equatable, Sendable {
    let width: Int
    let height: Int
    var rgb: [UInt8]

    init(width: Int, height: Int, rgb: [UInt8]) {
        precondition(width >= 0 && height >= 0 && rgb.count == width * height * 3, "PixelCrop size does not match its bytes")
        self.width = width
        self.height = height
        self.rgb = rgb
    }

    init(width: Int, height: Int, red: UInt8, green: UInt8, blue: UInt8) {
        var bytes = [UInt8](repeating: 0, count: width * height * 3)
        for i in stride(from: 0, to: bytes.count, by: 3) {
            bytes[i] = red
            bytes[i + 1] = green
            bytes[i + 2] = blue
        }
        self.init(width: width, height: height, rgb: bytes)
    }

    var bounds: FillRect { FillRect(x: 0, y: 0, width: width, height: height) }

    /// The pixels under `rect`, which must lie inside this crop.
    func cropped(to rect: FillRect) -> PixelCrop {
        precondition(bounds.contains(rect), "crop rectangle outside the picture")
        var bytes = [UInt8](repeating: 0, count: rect.width * rect.height * 3)
        let rowBytes = rect.width * 3
        for row in 0..<rect.height {
            let from = ((rect.y + row) * width + rect.x) * 3
            bytes.replaceSubrange(row * rowBytes..<(row + 1) * rowBytes, with: rgb[from..<from + rowBytes])
        }
        return PixelCrop(width: rect.width, height: rect.height, rgb: bytes)
    }

    /// Writes `piece` with its top left corner at (`x`, `y`); the piece must fit inside this crop.
    mutating func paste(_ piece: PixelCrop, atX x: Int, y: Int) {
        precondition(bounds.contains(FillRect(x: x, y: y, width: piece.width, height: piece.height)), "paste outside the picture")
        let rowBytes = piece.width * 3
        for row in 0..<piece.height {
            let to = ((y + row) * width + x) * 3
            rgb.replaceSubrange(to..<to + rowBytes, with: piece.rgb[row * rowBytes..<(row + 1) * rowBytes])
        }
    }
}

/// How much of each pixel a fill may replace, 0 (keep) to 255 (replace); one byte per pixel, rows top to bottom.
struct MaskCrop: Equatable, Sendable {
    let width: Int
    let height: Int
    var coverage: [UInt8]

    init(width: Int, height: Int, coverage: [UInt8]) {
        precondition(width >= 0 && height >= 0 && coverage.count == width * height, "MaskCrop size does not match its bytes")
        self.width = width
        self.height = height
        self.coverage = coverage
    }

    /// Coverage at or above this counts as inside the mask wherever a yes or no is needed.
    static let insideThreshold: UInt8 = 128

    var inside: [Bool] { coverage.map { $0 >= Self.insideThreshold } }
    var isEmpty: Bool { !coverage.contains { $0 >= Self.insideThreshold } }
}

/// Why a neural fill could not be made.
enum InpaintFillError: Error, Equatable, LocalizedError {
    case modelMissing(path: String)
    case badModelShape(String)
    case cropAndMaskDiffer
    case badFillSize
    case emptyStroke
    case strokeTooWide

    var errorDescription: String? {
        switch self {
        case .modelMissing(let path): return "The fill model is missing at \(path)."
        case .badModelShape(let detail): return "The fill model has an unexpected shape: \(detail)."
        case .cropAndMaskDiffer: return "The picture and its mask are different sizes."
        case .badFillSize: return "The fill came back at a different size from the picture it was given."
        case .emptyStroke: return "The stroke does not touch the picture."
        case .strokeTooWide: return "The brush is too wide for the fill model."
        }
    }
}

/// An inpainting model: given a crop and the part of it to replace, returns the crop with that part filled.
/// The returned crop must be the same size as `crop`; pixels outside the mask may differ (the blend keeps the
/// originals there). `maxCropEdge` is the largest crop edge, in source pixels, the model still fills well.
protocol InpaintFiller: Sendable {
    var id: String { get }
    var version: String { get }
    var maxCropEdge: Int { get }
    /// The version of the code around the model (pre- and post-processing), kept with each neural stroke (3c).
    var adapter: String { get }
    func fill(_ crop: PixelCrop, mask: MaskCrop) async throws -> PixelCrop
    /// HEAL-UX-f: gets the model ready (loaded, first prediction made) before the first stroke needs it.
    func warmUp() async
}

extension InpaintFiller {
    var adapter: String { "" }
    func warmUp() async {}
}
