//
//  PrintExport.swift
//  LightTable
//
//  SP3: Export for Print. The photo is rendered as its saved edit with its print layer over it
//  (SP2) at 16 bits in Adobe RGB, wider than sRGB, into the export's own hidden temp; the temp is then converted straight
//  through ColorSync to the printer profile Soft Proof uses (SP1's profile, intent and black point compensation, the same
//  steps as SoftProofTransform but per pixel, not through its 33³ preview table), written again as a 16-bit TIFF in the
//  printer's own channels (CMYK for a CMYK profile, RGB for an RGB one) with that profile embedded and the file's
//  metadata kept, and only then given its name. Never the edit, the sidecar or picks.json. Wording is PLACEHOLDER.
//

import ColorSync
import CoreGraphics
import Foundation
import ImageIO
import LightTableKit
import UniformTypeIdentifiers

/// What Export for Print converts with, and the photo's print layer (nil or empty: the edit alone).
struct PrintJob: Equatable, Sendable {
    var proof: SoftProofSettings
    var layer: PrintLayer?

    /// The render before the conversion: the sheet's size and compression, always a 16-bit Adobe RGB TIFF.
    static func renderSettings(_ settings: ExportSettings) -> ExportSettings {
        ExportSettings(format: .tiff, quality: settings.quality, longEdge: settings.longEdge, colourSpace: .adobeRGB, bitDepth: 16,
                       compression: settings.compression, namePrefix: settings.namePrefix, nameSuffix: settings.nameSuffix)
    }
}

enum PrintConversion {
    /// Rows converted at a time, so the conversion's own buffers stay small beside the picture.
    private static let band = 64

    /// The printer profile, its channels and the colour space the TIFF is written in; or why it can't be printed to.
    static func destination(_ proof: SoftProofSettings) -> Result<(ColorSyncProfile, Int, CGColorSpace), SoftProofError> {
        let printer: ColorSyncProfile, channels: Int
        do {
            printer = try SoftProofTransform.printerProfile(proof.profile)
            channels = try SoftProofTransform.channels(of: printer)
        } catch {
            return .failure(error as? SoftProofError ?? SoftProofError(message: SoftProofWords.notAPrinterProfile))
        }
        guard let icc = ColorSyncProfileCopyData(printer, nil)?.takeRetainedValue(), let space = CGColorSpace(iccData: icc),
              [.cmyk, .rgb, .monochrome].contains(space.model), space.numberOfComponents == channels
        else { return .failure(SoftProofError(message: PrintWords.notWritable(proof.profile.lastPathComponent))) }
        return .success((printer, channels, space))
    }

    /// Why nothing can be printed to `proof`'s profile, or nil.
    static func problem(_ proof: SoftProofSettings) -> String? {
        if case let .failure(refusal) = destination(proof) { refusal.message } else { nil }
    }

    /// Converts the 16-bit RGB TIFF `temp` (the export's own hidden temp) to `proof`'s printer profile, in place. Nil when
    /// done, else why not; on a failure the temp may be left part written, and the caller moves it to the Trash.
    static func convert(_ temp: URL, to proof: SoftProofSettings) -> String? {
        // Read whole first: the same file is written again below.
        guard let bytes = try? Data(contentsOf: temp), let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let type = CGImageSourceGetType(source), UTType(type as String) == .tiff,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil), let space = image.colorSpace, space.model == .rgb,
              let sourceICC = space.copyICCData(), let sourceProfile = ColorSyncProfileCreate(sourceICC, nil)?.takeRetainedValue()
        else { return PrintWords.unreadableRender }
        let printer: ColorSyncProfile, channels: Int, outSpace: CGColorSpace
        switch destination(proof) {
        case let .success(made): (printer, channels, outSpace) = made
        case let .failure(refusal): return refusal.message
        }

        let (width, height) = (image.width, image.height)
        let inRow = width * 8, outRow = width * channels * 2
        var input = [UInt16](repeating: 0, count: width * height * 4)
        let little = CGBitmapInfo.byteOrder16Little.rawValue
        let drawn = input.withUnsafeMutableBytes { raw -> Bool in
            // The picture's own colour space, so drawing it converts nothing.
            guard let context = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 16, bytesPerRow: inRow,
                                          space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | little) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return PrintWords.unreadableRender }

        var output = Data(count: height * outRow)
        do {
            let xyz = try SoftProofTransform.named(kColorSyncGenericXYZProfile)
            let relative = SoftProofTransform.constant(kColorSyncRenderingIntentRelative)
            let intent = proof.intent == .relative ? relative : SoftProofTransform.constant(kColorSyncRenderingIntentPerceptual)
            let toXYZ = try SoftProofTransform.transform(from: sourceProfile, to: xyz, intent: relative)
            let toPrinter = try SoftProofTransform.transform(from: xyz, to: printer, intent: intent)
            // As SoftProofTransform: Adobe's black point compensation done by hand in XYZ, the photo's black onto the ink's.
            let white = SIMD3(try SoftProofTransform.convert(toXYZ, [1, 1, 1], from: 3, to: 3))
            let deviceOfBlack = try SoftProofTransform.convert(try SoftProofTransform.transform(from: sourceProfile, to: printer, intent: relative),
                                                               [0, 0, 0], from: 3, to: channels)
            let inkBlack = SIMD3(try SoftProofTransform.convert(try SoftProofTransform.transform(from: printer, to: xyz, intent: relative),
                                                                deviceOfBlack, from: channels, to: 3))
            let compensate = proof.usesBlackPointCompensation
            let inLayout = ColorSyncDataLayout(kColorSyncAlphaNoneSkipLast.rawValue) | ColorSyncDataLayout(kColorSyncByteOrder16Little)
            let outLayout = ColorSyncDataLayout(kColorSyncAlphaNone.rawValue) | ColorSyncDataLayout(kColorSyncByteOrder16Little)
            let floats = ColorSyncDataLayout(kColorSyncAlphaNone.rawValue)
            var middle = [Float](repeating: 0, count: width * band * 3)
            for top in stride(from: 0, to: height, by: band) {
                let rows = min(band, height - top)
                let done = input.withUnsafeBytes { inBytes in
                    middle.withUnsafeMutableBytes { mid in
                        output.withUnsafeMutableBytes { out -> Bool in
                            guard ColorSyncTransformConvert(toXYZ, width, rows, mid.baseAddress!, kColorSync32BitFloat, floats, width * 12,
                                                            inBytes.baseAddress! + top * inRow, kColorSync16BitInteger, inLayout, inRow, nil)
                            else { return false }
                            if compensate {
                                let xyzs = mid.bindMemory(to: Float.self)
                                for i in stride(from: 0, to: width * rows * 3, by: 3) {
                                    let v = inkBlack + SIMD3(xyzs[i], xyzs[i + 1], xyzs[i + 2]) * (white - inkBlack) / white
                                    (xyzs[i], xyzs[i + 1], xyzs[i + 2]) = (v.x, v.y, v.z)
                                }
                            }
                            return ColorSyncTransformConvert(toPrinter, width, rows, out.baseAddress! + top * outRow, kColorSync16BitInteger,
                                                             outLayout, outRow, mid.baseAddress!, kColorSync32BitFloat, floats, width * 12, nil)
                        }
                    }
                }
                guard done else { return PrintWords.conversionFailed }
            }
        } catch {
            return (error as? SoftProofError)?.message ?? PrintWords.conversionFailed
        }
        input = []

        guard let provider = CGDataProvider(data: output as CFData),
              let printed = CGImage(width: width, height: height, bitsPerComponent: 16, bitsPerPixel: 16 * channels, bytesPerRow: outRow,
                                    space: outSpace, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue | little),
                                    provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { return PrintWords.conversionFailed }
        // The file's own metadata (the credit already written into it, EXIF and XMP), less the name of the profile it had.
        let metadata = CGImageSourceCopyMetadataAtIndex(source, 0, nil).flatMap { CGImageMetadataCreateMutableCopy($0) } ?? CGImageMetadataCreateMutable()
        CGImageMetadataRemoveTagWithPath(metadata, nil, "photoshop:ICCProfile" as CFString)
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, type, 1, nil) else { return PrintWords.conversionFailed }
        CGImageDestinationAddImageAndMetadata(destination, printed, metadata, [kCGImageMetadataShouldExcludeGPS: true] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return PrintWords.conversionFailed }
        do {
            // On disk before it is renamed into place, as ExportCreditWriter writes the same temp.
            let handle = try FileHandle(forWritingTo: temp)
            defer { try? handle.close() }
            try handle.truncate(atOffset: 0)
            try withExtendedLifetime(out) {
                try handle.write(contentsOf: Data(bytesNoCopy: out.mutableBytes, count: out.length, deallocator: .none))
            }
            try handle.synchronize()
        } catch {
            return error.localizedDescription
        }
        return nil
    }
}

/// SP4: a print with a print layer fills the photo's neural heals again, in painting order, on the crop-off picture
/// rendered with that layer (`EmbeddedRenderEngine.printHealPicture`), so each patch matches the print and not the edit.
/// The new patches live only for the export; the saved ones, the strokes and the sidecar are never touched.
enum PrintHeals {
    typealias Strokes = @Sendable (_ original: URL) async -> [NeuralStroke]
    typealias Filler = @Sendable () throws -> any InpaintFiller

    /// The photo's saved strokes, read as NeuralExportCheck.live reads them.
    static let savedStrokes: Strokes = { original in
        NeuralStrokesFile.read(LightCraft.sidecar(of: original).flatMap { SidecarReader.read($0)?.ltNeural }).strokes
    }

    struct Failure: Error, Equatable {
        var words: String
    }

    /// `layer`'s patches filled again on `picture`, each over the ones before it, by stroke id; and the layer with each
    /// patch at the rect its new fill has (the same as the saved one unless the fill moved it).
    static func remade(_ layer: NeuralComposite.Layer, strokes: [NeuralStroke], on picture: CGImage,
                       filler: any InpaintFiller) async throws -> (layer: NeuralComposite.Layer, patches: [String: NeuralPatch]) {
        guard var source = NeuralFillInput.pixels(of: picture) else { throw Failure(words: PrintWords.healPictureUnreadable) }
        let basis = NeuralStroke.Size(w: source.width, h: source.height)
        var out = layer
        var patches: [String: NeuralPatch] = [:]
        for (at, patch) in layer.patches.enumerated() {
            guard let stroke = strokes.first(where: { $0.id == patch.id }), stroke.basis == basis,
                  stroke.points.allSatisfy({ $0.count >= 2 }) else { throw Failure(words: PrintWords.healNotRemade) }
            let brush = NeuralFillInput.stroke(points: stroke.points.map { CGPoint(x: $0[0], y: $0[1]) }, size: stroke.size,
                                               width: source.width, height: source.height)
            let filled = try await NeuralBrushPipeline.fillStrokeWithCoverage(image: source, stroke: brush, filler: filler)
            let rect = PixelRect(x: Int(filled.rect.minX), y: Int(filled.rect.minY), width: Int(filled.rect.width), height: Int(filled.rect.height))
            NeuralFillInput.over(filled.patch, atX: rect.x, y: rect.y, onto: &source)
            out.patches[at].rect = rect
            patches[patch.id] = filled.patch
        }
        return (out, patches)
    }
}

// PLACEHOLDER WORDING: The user to change.
enum PrintWords {
    static let healPictureUnreadable = "the picture to heal on could not be read"
    static let healModelMissing = "the neural heal model is not installed"
    static let healNotRemade = "a heal's stroke was made on a picture of another size, or can't be read"
    static func healsNotRemade(_ why: String) -> String { "Its neural heals could not be made again with the print adjustments: \(why)." }
    static let menuItem = "Export for Print…"
    static func heading(_ count: Int) -> String { count == 1 ? "Export 1 photo for print" : "Export \(count) photos for print" }
    static let explainer = "A 16-bit TIFF of the edit with its print adjustments, converted to the printer profile below and with it embedded. The edit, its sidecar and its print adjustments are not changed."
    static let profile = "Printer profile"
    static let intent = "Intent"
    static let unreadableRender = "The 16-bit render could not be read back for the print conversion."
    static let conversionFailed = "The conversion to the printer profile failed."
    static func notWritable(_ name: String) -> String { "“\(name)” is not a CMYK, RGB or grey profile, so no TIFF can be written in it." }
}
