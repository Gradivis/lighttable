//
//  NeuralExport.swift
//  LightTable
//
//  Neural slice 3f-A: export with the neural heals. A photo's SAVED strokes (its sidecar's lt:neuralStrokes) are checked
//  against the edits the export renders (the loupe's opening state, same NeuralSettingsHash rule); the export of the
//  whole selection is blocked, before any file is written, when any photo has a stale stroke, a missing patch, strokes
//  this build can't read (newer format or unreadable), Constrain Crop on (the composite refuses the cropped picture),
//  or settings the composite can't draw into yet (16-bit, or a colour space other than sRGB: the patches are 8-bit sRGB
//  and are drawn exactly as the loupe draws them, so only the 8-bit sRGB final is composited). never a
//  silently wrong picture; Redo fill is the user's fix for a stale stroke.
//

import CoreGraphics
import Foundation
import ImageIO
import LightTableKit
import UniformTypeIdentifiers

enum NeuralExportCheck {
    enum Verdict: Equatable, Sendable {
        /// No strokes: exported as before.
        case none
        /// Every stroke current and its patch there: composited.
        case current(NeuralComposite.Layer)
        case blocked(Block)
    }

    enum Block: Equatable, Sendable {
        case stale(count: Int)
        case missing(count: Int)
        /// Strokes from a newer format, or a property that can't be read.
        case unreadable
        case constrainedCrop
        /// No settings document, so the crop the final is made with is not known.
        case noFraming
        /// The photo's edits could not be read, so staleness can't be told.
        case noState
        case sixteenBit
        case wideColour
        /// SM1: a JPEG XL is written by the engine alone; LightTable can't draw heals into one (ImageIO can't write it).
        case jpegXL
    }

    /// One photo's check, independent of the export settings (those are `blocking`).
    typealias Check = @Sendable (_ original: URL) async -> Verdict

    static func verdict(reading: NeuralStrokesFile.Reading, state: EditState?, sidecar: URL,
                        read: NeuralComposite.Reader = NeuralComposite.storeRead,
                        engineVersion: String = PreviewKey.engineVersion) -> Verdict {
        if reading.writeRefusal != nil { return .blocked(.unreadable) }
        let strokes = reading.strokes
        if strokes.isEmpty { return .none }
        guard let state else { return .blocked(.noState) }
        guard let layer = NeuralComposite.layer(strokes: strokes, state: state, sidecar: sidecar, engineVersion: engineVersion),
              layer.patches.count == strokes.count else { return .blocked(.unreadable) }
        let stale = layer.patches.filter(\.stale).count
        if stale > 0 { return .blocked(.stale(count: stale)) }
        let missing = layer.patches.filter { patch in
            guard let pixels = read(patch.id, sidecar) else { return true }
            return pixels.width <= 0 || pixels.height <= 0 || pixels.rgba.count < pixels.width * pixels.height * 4
        }.count
        if missing > 0 { return .blocked(.missing(count: missing)) }
        switch layer.refusal(for: NeuralComposite.Target(frame: .zero, cropOff: false)) {
        case .constrainedCrop: return .blocked(.constrainedCrop)
        case .noFraming: return .blocked(.noFraming)
        case nil: return .current(layer)
        }
    }

    /// Why this photo is not exported with these settings, or nil. SP4: a print (always a 16-bit TIFF) takes current
    /// heals at 16 bits (`NeuralExportComposite.composited16`).
    static func blocking(_ verdict: Verdict, _ settings: ExportSettings, forPrint: Bool = false) -> Block? {
        switch verdict {
        case .none: return nil
        case let .blocked(block): return block
        case .current:
            if forPrint { return nil }
            if settings.format == .jxl { return .jpegXL }
            if settings.bitDepth != 8 { return .sixteenBit }
            if settings.colourSpace != .sRGB { return .wideColour }
            return nil
        }
    }

    /// The selection's blocked photos, each named, in selection order.
    static func blocked(_ originals: [URL], verdicts: [URL: Verdict], settings: ExportSettings, forPrint: Bool = false) -> [ExportSummary.Item] {
        originals.compactMap { original in
            blocking(verdicts[original] ?? .none, settings, forPrint: forPrint).map { ExportSummary.Item(name: original.lastPathComponent, words: ExportWords.neural($0)) }
        }
    }

    /// The app's check: the saved sidecar's strokes against the edits the export renders, read as the loupe opens them.
    static let live: Check = { original in
        let sidecar = LightCraft.sidecar(of: original)
        let reading = NeuralStrokesFile.read(sidecar.flatMap { SidecarReader.read($0)?.ltNeural })
        if reading == .strokes([]) { return .none }
        let patchSidecar = sidecar ?? original.deletingPathExtension().appendingPathExtension("xmp")
        var state: EditState?
        if reading.writeRefusal == nil, let engine = EmbeddedRenderEngine.shared {
            state = try? await savedState(of: original, sidecar: sidecar, engine: engine)
        }
        return verdict(reading: reading, state: state, sidecar: patchSidecar)
    }

    /// VC1b: a version 2+'s strokes against its own document, read as a session on that version opens it. Its patches
    /// are in the same `.lt-patches` folder beside the photo as version 1's (stroke ids are never reused).
    static func version(_ original: URL, edit: VersionEdit, engine: EmbeddedRenderEngine) async -> Verdict {
        let reading = NeuralStrokesFile.read(edit.neuralStrokes)
        if reading == .strokes([]) { return .none }
        let patchSidecar = LightCraft.sidecar(of: original) ?? original.deletingPathExtension().appendingPathExtension("xmp")
        var state: EditState?
        if reading.writeRefusal == nil, let catalogue = try? await engine.catalogue(),
           let developed = try? await engine.developed(of: original, overrides: [:], profile: nil, document: edit.document, command: nil) {
            let base = developed.controls.filter { id, value in catalogue[id].map { value != $0.defaultValue } ?? false }
            state = EditState(document: edit.document, controls: EditSettings(base: base, baseProfile: EditState.profileID(inSettings: edit.document)))
        }
        return verdict(reading: reading, state: state, sidecar: patchSidecar)
    }

    /// The state the loupe opens with (EditSession.open over the embedded environment): no overrides.
    static func savedState(of original: URL, sidecar: URL?, engine: EmbeddedRenderEngine) async throws -> EditState {
        let catalogue = try await engine.catalogue()
        let base = try await engine.baseValues(of: original, catalogue: catalogue)
        let document = try? await engine.settings(of: original, overrides: [:])
        let profile = await EditSession.ownProfile(read: try? await engine.baseProfile(of: original), document: document, sidecar: sidecar)
        return EditState(document: document, controls: EditSettings(base: base, baseProfile: profile))
    }
}

/// Draws the patches over an exported 8-bit sRGB file in place, exactly as NeuralComposite draws them over the loupe's
/// picture (same placement, same blend), and writes it back as the same type with its own metadata.
enum NeuralExportComposite {
    /// Nil when drawn and written, else why not (the caller moves the temp to the Trash).
    static func draw(_ layer: NeuralComposite.Layer, into file: URL, settings: ExportSettings, forPrint: Bool = false,
                     read: NeuralComposite.Reader = NeuralComposite.storeRead) -> String? {
        if let problem = problem(settings, forPrint: forPrint) { return problem }
        switch ExportRewrite.rewrite(file, settings: settings, change: { composite(layer, over: $0, read: read) }) {
        case .written: return nil
        case let .untouched(words), let .broken(words): return words
        }
    }

    /// Why heals can't be drawn into an export with these settings, or nil. SP4: a print's 16-bit render always can.
    static func problem(_ settings: ExportSettings, forPrint: Bool = false) -> String? {
        if forPrint { return nil }
        return settings.bitDepth == 8 && settings.colourSpace == .sRGB ? nil : "it is not an 8-bit sRGB export"
    }

    /// RF2b: the patches over an export's picture (the Super Denoise mix, when there is one), or why not.
    static func composite(_ layer: NeuralComposite.Layer, over image: CGImage, read: NeuralComposite.Reader) -> Result<CGImage, ExportRewrite.Problem> {
        if image.bitsPerComponent == 16 {
            guard let drawn = composited16(layer, over: image, read: read) else { return .failure(.init(words: "a neural patch could not be drawn")) }
            return .success(drawn)
        }
        guard image.bitsPerComponent == 8 else { return .failure(.init(words: "it is not 8-bit")) }
        guard let drawn = composited(layer, over: image, read: read) else { return .failure(.init(words: "a neural patch could not be drawn")) }
        return .success(drawn)
    }

    /// `image` with every patch drawn (opaque, no alpha channel), or nil when any patch was not drawn.
    static func composited(_ layer: NeuralComposite.Layer, over image: CGImage, read: NeuralComposite.Reader) -> CGImage? {
        guard var pixels = NeuralComposite.rendered(image) else { return nil }
        let target = NeuralComposite.Target(frame: CGSize(width: image.width, height: image.height), cropOff: false)
        let report = NeuralComposite.apply(layer, to: &pixels, target: target, read: read)
        // A patch wholly outside the cropped final is not drawn and is not a failure; a missing or stale one is.
        guard report.refusal == nil, report.missing.isEmpty, report.stale.isEmpty, let provider = CGDataProvider(data: pixels.rgba as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        // The final is opaque, so its premultiplied bytes are its straight colour: the alpha byte is skipped.
        return CGImage(width: pixels.width, height: pixels.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: pixels.stride,
                       space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider,
                       decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// SP4, print only: `image` (16-bit RGB, opaque) with every patch drawn in its own colour space, placed as
    /// `NeuralComposite.draw` places them with the same alpha-weighted bilinear over; nil when any patch was not drawn.
    /// The 8-bit sRGB patches are converted to the picture's space by CoreGraphics first, as premultiplied 16-bit.
    static func composited16(_ layer: NeuralComposite.Layer, over image: CGImage, read: NeuralComposite.Reader) -> CGImage? {
        guard image.bitsPerComponent == 16, let space = image.colorSpace, space.model == .rgb,
              var picture = PixelBlend.buffer(image, depth: 16, space: space) else { return nil }
        let target = NeuralComposite.Target(frame: CGSize(width: image.width, height: image.height), cropOff: false)
        guard layer.refusal(for: target) == nil else { return nil }
        for patch in layer.patches {
            guard let pixels = read(patch.id, layer.sidecar), pixels.width > 0, pixels.height > 0,
                  pixels.rgba.count >= pixels.width * pixels.height * 4, let deep = premultiplied16(pixels, in: space) else { return nil }
            let placed = NeuralComposite.placement(of: patch, width: pixels.width, height: pixels.height, framing: layer.framing, target: target)
            // A patch wholly outside the cropped final is not drawn and is not a failure, as in the 8-bit composite.
            draw16(deep, width: pixels.width, height: pixels.height, placed: placed, into: &picture)
        }
        return PixelBlend.image(picture, space: space)
    }

    /// The patch as premultiplied 16-bit RGBA in `space`, host order.
    static func premultiplied16(_ patch: NeuralPatch, in space: CGColorSpace) -> [UInt16]? {
        let (w, h) = (patch.width, patch.height)
        guard let srgb = CGColorSpace(name: CGColorSpace.sRGB), let provider = CGDataProvider(data: Data(patch.rgba) as CFData),
              let straight = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: srgb,
                                     bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue), provider: provider,
                                     decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return nil }
        var out = [UInt16](repeating: 0, count: w * h * 4)
        let drawn = out.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 16, bytesPerRow: w * 8, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue)
            else { return false }
            context.setBlendMode(.copy)
            context.draw(straight, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return drawn ? out : nil
    }

    /// `NeuralComposite.draw` at 16 bits: premultiplied samples, so the colour is already weighted by alpha.
    @discardableResult
    static func draw16(_ patch: [UInt16], width pw: Int, height ph: Int, placed: CGAffineTransform, into image: inout PixelBlend.Buffer) -> Bool {
        let det = placed.a * placed.d - placed.b * placed.c
        guard det != 0, det.isFinite, image.depth == 16 else { return false }
        let inverse = placed.inverted()
        let box = CGRect(x: 0, y: 0, width: pw, height: ph).applying(placed)
        let x0 = max(0, Int(box.minX.rounded(.down))), x1 = min(image.width, Int(box.maxX.rounded(.up)))
        let y0 = max(0, Int(box.minY.rounded(.down))), y1 = min(image.height, Int(box.maxY.rounded(.up)))
        guard x0 < x1, y0 < y1, image.bytes.count >= image.stride * image.height else { return false }
        let stride = image.stride
        patch.withUnsafeBufferPointer { src in
            image.bytes.withUnsafeMutableBytes { raw in
                for y in y0..<y1 {
                    for x in x0..<x1 {
                        let p = CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5).applying(inverse)
                        let fx = p.x - 0.5, fy = p.y - 0.5
                        let ix = Int(fx.rounded(.down)), iy = Int(fy.rounded(.down))
                        let tx = fx - Double(ix), ty = fy - Double(iy)
                        var sum = SIMD4<Double>.zero
                        func take(_ sx: Int, _ sy: Int, _ weight: Double) {
                            guard weight > 0, sx >= 0, sy >= 0, sx < pw, sy < ph else { return }
                            let o = (sy * pw + sx) * 4
                            sum += SIMD4(Double(src[o]), Double(src[o + 1]), Double(src[o + 2]), Double(src[o + 3])) * weight
                        }
                        take(ix, iy, (1 - tx) * (1 - ty))
                        take(ix + 1, iy, tx * (1 - ty))
                        take(ix, iy + 1, (1 - tx) * ty)
                        take(ix + 1, iy + 1, tx * ty)
                        let a = min(sum[3] / 65535, 1)
                        guard a > 0 else { continue }
                        let keep = 1 - a
                        for c in 0..<4 {
                            let at = y * stride + x * 8 + c * 2
                            let under = Double(UInt16(littleEndian: raw.load(fromByteOffset: at, as: UInt16.self)))
                            let value = c == 3 ? a * 65535 + under * keep : sum[c] + under * keep
                            raw.storeBytes(of: UInt16(min(max(value.rounded(), 0), 65535)).littleEndian, toByteOffset: at, as: UInt16.self)
                        }
                    }
                }
            }
        }
        return true
    }
}
