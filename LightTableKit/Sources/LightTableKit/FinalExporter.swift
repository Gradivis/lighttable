//
//  FinalExporter.swift
//  LightTableKit
//
//  S2: what LightTable asks of whatever makes a final, beside RenderEngine. The app's
//  CLIFinalExporter makes finals through lightcraft-cli; E1 adds EmbeddedFinalExporter, the
//  linked-in engine's JPEG and PNG export, behind the same protocol. Foundation only.
//

import Foundation

/// How one export ended.
public enum ExportResult: Equatable, Sendable {
    case done
    /// Exported, with things worth saying that are not problems.
    case noted([String])
    case failed(String)
    /// Not exported, and not a failure: the final changed while updating, so it was left as it is.
    case left(String)
}

/// A final as the caller last saw it (size and modification time): with one, the final is replaced only while it is
/// still exactly that.
public struct ExpectedFinal: Equatable, Sendable {
    public var size: Int64
    public var modified: Double
    public init(size: Int64, modified: Double) {
        self.size = size
        self.modified = modified
    }
}

/// E1: who made the photo, for a later slice (E1m) to write into the file. In E1 it is accepted and passed through
/// the seam, and nothing is written from it. No values are built in: the caller supplies them.
public struct ExportMetadata: Equatable, Sendable {
    public var artist: String?
    public var copyright: String?
    public var website: String?
    public init(artist: String? = nil, copyright: String? = nil, website: String? = nil) {
        self.artist = artist
        self.copyright = copyright
        self.website = website
    }
    public static let none = ExportMetadata()
}

/// E1: the choices of an embedded export. sRGB, 8-bit and full size by default; 16-bit is
/// PNG and TIFF only. S-T: a TIFF is 16-bit and LZW by default; its compression is none or LZW, and is not sent for
/// other formats. The colour space is for the exported file only, not a working colour standard (docs/COLOUR.md).
public struct ExportSettings: Equatable, Sendable {
    public enum Format: String, CaseIterable, Sendable {
        /// SM1: JPEG XL (`jxl`), lossy at `quality`, 8 or 16-bit.
        case jpeg, png, tiff, jxl
        /// The extension a new file is given.
        public var fileExtension: String {
            switch self {
            case .jpeg: "jpg"
            case .png: "png"
            case .tiff: "tif"
            case .jxl: "jxl"
            }
        }
        /// Every extension a target of this format may end in (lower case).
        public var fileExtensions: [String] {
            switch self {
            case .jpeg: ["jpg", "jpeg"]
            case .png: ["png"]
            case .tiff: ["tif", "tiff"]
            case .jxl: ["jxl"]
            }
        }
        /// 16 for TIFF, else 8.
        public var defaultBitDepth: Int { self == .tiff ? 16 : 8 }
    }

    /// A TIFF's compression (the engine's names). Lossless both ways; no ZIP, JPEG-in-TIFF or predictor choice.
    public enum Compression: String, CaseIterable, Sendable {
        case none, lzw
    }

    public enum ColourSpace: String, CaseIterable, Sendable {
        /// The engine's names for them.
        case sRGB = "srgb", displayP3, adobeRGB = "adobeRgb"
    }

    public var format: Format
    /// JPEG and JPEG XL only, 1 to 100.
    public var quality: Int
    /// Q1c: the engine's JPEG, dithered in YCbCr at 4:4:4, bands no more at 98 than it did at 100,
    /// at about two thirds of the size. The default for every export that doesn't choose (Marketplace, Agencia and the sheet).
    public static let defaultQuality = 98
    /// nil: full size. Otherwise the long edge in pixels after development, never larger than the photo.
    public var longEdge: Int?
    public var colourSpace: ColourSpace
    /// 8, or 16 for PNG, TIFF and JPEG XL.
    public var bitDepth: Int
    /// TIFF only; ignored for the other formats.
    public var compression: Compression
    /// FNAME1: typed on the export sheet, put before and after the original's stem in every file name (ExportFileName
    /// does the joining and the cleaning). Empty: the name is the stem alone, as before.
    public var namePrefix: String
    public var nameSuffix: String
    /// LT-PNG-DITHER, 8-bit PNG only: rounded to 8 bits with the engine wrapper's noise
    /// instead of the engine's ordered dither, so a smooth gradient still holds once someone resizes the file. Off: the
    /// PNG as before, which is dithered too.
    public var pngDither: Bool

    /// `bitDepth` nil: the format's default (16 for TIFF, else 8).
    public init(format: Format = .jpeg, quality: Int = ExportSettings.defaultQuality, longEdge: Int? = nil, colourSpace: ColourSpace = .sRGB, bitDepth: Int? = nil,
                compression: Compression = .lzw, namePrefix: String = "", nameSuffix: String = "", pngDither: Bool = false) {
        self.pngDither = pngDither
        self.namePrefix = namePrefix
        self.nameSuffix = nameSuffix
        self.format = format
        self.quality = quality
        self.longEdge = longEdge
        self.colourSpace = colourSpace
        self.bitDepth = bitDepth ?? format.defaultBitDepth
        self.compression = compression
    }

    /// Why these settings can't be exported, or nil.
    public var problem: String? {
        if !(1...100).contains(quality) { return "The JPEG quality must be 1 to 100." }
        if let longEdge, longEdge < 1 || longEdge > 65_535 { return "The long edge must be 1 to 65535 pixels." }
        if pngDither, format != .png || bitDepth != 8 { return "The dither is for an 8-bit PNG only." }
        if bitDepth == 16 { return format == .jpeg ? "16-bit is offered for PNG, TIFF and JPEG XL only." : nil }
        return bitDepth == 8 ? nil : "The bit depth must be 8 or 16."
    }
}

public protocol FinalExporter: Sendable {
    /// Makes `target` from `original` (and its sidecar's edits), writing nothing but `target` and its own hidden
    /// temporary file beside it, and never leaving half a file where the final goes. `metadata` is passed through
    /// (E1 writes nothing from it).
    func export(_ original: URL, to target: URL, expecting: ExpectedFinal?, metadata: ExportMetadata) async -> ExportResult
    /// The same export, with the file it actually wrote: nil when it wrote none or can't say which, so nothing is
    /// recorded as made by it.
    func exportWritten(_ original: URL, to target: URL, expecting: ExpectedFinal?, metadata: ExportMetadata) async -> (result: ExportResult, written: URL?)
}

public extension FinalExporter {
    func export(_ original: URL, to target: URL, expecting: ExpectedFinal?) async -> ExportResult {
        await export(original, to: target, expecting: expecting, metadata: .none)
    }

    /// Says nothing was written. An exporter routed through `FinalsExport.exportAndStamp` without its own
    /// `exportWritten` (the embedded one, today) would therefore record no final in finals.json, and Update finals
    /// would then refuse each of them as unrecorded: implement this before routing one there.
    func exportWritten(_ original: URL, to target: URL, expecting: ExpectedFinal?, metadata: ExportMetadata) async -> (result: ExportResult, written: URL?) {
        (await export(original, to: target, expecting: expecting, metadata: metadata), nil)
    }
}

/// A scripted exporter for tests: records each call and answers from a closure.
public final class FakeFinalExporter: FinalExporter, @unchecked Sendable {
    public struct Call: Equatable, Sendable {
        public var original: URL
        public var target: URL
        public var expecting: ExpectedFinal?
        public var metadata: ExportMetadata = .none
    }

    private let lock = NSLock()
    private var recorded: [Call] = []
    private let answer: @Sendable (Call) -> ExportResult

    public init(answer: @escaping @Sendable (Call) -> ExportResult = { _ in .done }) { self.answer = answer }

    public var calls: [Call] { lock.withLock { recorded } }

    public func export(_ original: URL, to target: URL, expecting: ExpectedFinal?, metadata: ExportMetadata) async -> ExportResult {
        let call = Call(original: original, target: target, expecting: expecting, metadata: metadata)
        lock.withLock { recorded.append(call) }
        return answer(call)
    }

    /// A fake that succeeds is taken to have written the target it was given.
    public func exportWritten(_ original: URL, to target: URL, expecting: ExpectedFinal?, metadata: ExportMetadata) async -> (result: ExportResult, written: URL?) {
        let result = await export(original, to: target, expecting: expecting, metadata: metadata)
        switch result {
        case .done, .noted: return (result, target)
        case .failed, .left: return (result, nil)
        }
    }
}
