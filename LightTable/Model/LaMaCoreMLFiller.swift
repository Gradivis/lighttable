//
//  LaMaCoreMLFiller.swift
//  LightTable
//
//  Neural brush, slice 1: the LaMa inpainting model on Core ML, behind InpaintFiller. The only file that names
//  LaMa. The caller passes the model's URL and a caches folder; the model is compiled into that folder (never next
//  to the model), loaded on the first fill and kept loaded for the life of the filler (quality and speed over memory).
//  The spike's model takes a fixed 800 x 800 picture and mask; fp32 on .cpuAndGPU fills in about 0.3 s.
//

import CoreGraphics
import CoreML
import CoreVideo
import Foundation

/// Loads a value once, on first use, however many callers ask at the same time; a failed load is retried next time.
actor LazyLoad<Value: Sendable> {
    private let loader: @Sendable () async throws -> Value
    private var task: Task<Value, Error>?
    private(set) var loadCount = 0

    init(_ loader: @escaping @Sendable () async throws -> Value) {
        self.loader = loader
    }

    func value() async throws -> Value {
        if let task { return try await task.value }
        loadCount += 1
        let loader = loader
        let started = Task { try await loader() }
        task = started
        do {
            return try await started.value
        } catch {
            task = nil
            throw error
        }
    }
}

/// LaMa on Core ML as an InpaintFiller: resizes the crop and mask to the model's size, fills, resizes back.
final class LaMaCoreMLFiller: InpaintFiller {
    /// Bump when this adapter's pre- or post-processing changes, so cached fills made by the old one are redone.
    static let adapterVersion = "1"
    static let modelID = "lama"

    /// The version a fill with the model at `modelURL` is kept under; read from the URL only, so nothing is loaded.
    static func version(modelURL: URL) -> String { "\(adapterVersion)+\(modelURL.lastPathComponent)" }

    let id = LaMaCoreMLFiller.modelID
    let version: String
    let maxCropEdge = NeuralBrushTuning.maxCropEdge
    var adapter: String { Self.adapterVersion }
    let computeUnits: MLComputeUnits
    private let loaded: LazyLoad<LoadedModel>

    init(modelURL: URL, cacheDirectory: URL, computeUnits: MLComputeUnits = .cpuAndGPU) {
        version = Self.version(modelURL: modelURL)
        self.computeUnits = computeUnits
        loaded = LazyLoad { try await LoadedModel.load(modelURL: modelURL, cacheDirectory: cacheDirectory, computeUnits: computeUnits) }
    }

    /// How many times the model has been loaded (1 after any number of successful fills).
    var loadCount: Int {
        get async { await loaded.loadCount }
    }

    /// HEAL-UX-f: loads the model and makes one throwaway fill (Core ML's first prediction is the slow one: about
    /// 1.3 s to load and 1.5 s for the first fill, 0.5 s after; measured 2026-12-10), so the first stroke doesn't wait.
    func warmUp() async {
        let side = 16
        let crop = PixelCrop(width: side, height: side, rgb: [UInt8](repeating: 128, count: side * side * 3))
        var coverage = [UInt8](repeating: 0, count: side * side)
        coverage[side * side / 2 + side / 2] = 255
        _ = try? await fill(crop, mask: MaskCrop(width: side, height: side, coverage: coverage))
    }

    func fill(_ crop: PixelCrop, mask: MaskCrop) async throws -> PixelCrop {
        guard crop.width == mask.width, crop.height == mask.height else { throw InpaintFillError.cropAndMaskDiffer }
        guard crop.width > 0, crop.height > 0 else { throw InpaintFillError.badFillSize }
        try Task.checkCancellation()
        let model = try await loaded.value()
        try Task.checkCancellation()
        return try await model.fill(crop, mask: mask)
    }
}

/// The compiled, loaded model and the names and sizes of its inputs and output.
private struct LoadedModel: @unchecked Sendable {
    // @unchecked: MLModel is not marked Sendable, but it is only read after loading and Core ML allows
    // predictions from any thread.
    let model: MLModel
    let imageInput: String
    let maskInput: String
    let output: String
    let imageConstraint: MLImageConstraint
    let maskConstraint: MLImageConstraint

    static func load(modelURL: URL, cacheDirectory: URL, computeUnits: MLComputeUnits) async throws -> LoadedModel {
        guard FileManager.default.fileExists(atPath: modelURL.path) else { throw InpaintFillError.modelMissing(path: modelURL.path) }
        let compiled = try await compiledURL(for: modelURL, cacheDirectory: cacheDirectory)
        let configuration = MLModelConfiguration()
        configuration.computeUnits = computeUnits
        let model = try await MLModel.load(contentsOf: compiled, configuration: configuration)
        let description = model.modelDescription
        let inputs = description.inputDescriptionsByName
        let names = inputs.keys.sorted()
        guard let imageName = names.first(where: { !$0.lowercased().contains("mask") }),
              let maskName = names.first(where: { $0.lowercased().contains("mask") }),
              let imageConstraint = inputs[imageName]?.imageConstraint,
              let maskConstraint = inputs[maskName]?.imageConstraint else {
            throw InpaintFillError.badModelShape("expected an image input and a mask image input, found \(names)")
        }
        guard let outputName = description.outputDescriptionsByName.keys.sorted().first(where: { description.outputDescriptionsByName[$0]?.type == .image }) else {
            throw InpaintFillError.badModelShape("expected an image output")
        }
        guard imageConstraint.pixelsWide > 0, imageConstraint.pixelsHigh > 0,
              maskConstraint.pixelsWide == imageConstraint.pixelsWide, maskConstraint.pixelsHigh == imageConstraint.pixelsHigh else {
            throw InpaintFillError.badModelShape("image \(imageConstraint.pixelsWide)x\(imageConstraint.pixelsHigh), mask \(maskConstraint.pixelsWide)x\(maskConstraint.pixelsHigh)")
        }
        return LoadedModel(model: model, imageInput: imageName, maskInput: maskName, output: outputName,
                           imageConstraint: imageConstraint, maskConstraint: maskConstraint)
    }

    /// A compiled model in `cacheDirectory`, keyed by the model's name and modification date; compiled on a miss.
    private static func compiledURL(for modelURL: URL, cacheDirectory: URL) async throws -> URL {
        if modelURL.pathExtension == "mlmodelc" { return modelURL }
        let manager = FileManager.default
        try manager.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        let modified = (try? modelURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        let name = "\(modelURL.deletingPathExtension().lastPathComponent)-\(Int(modified.timeIntervalSince1970))-a\(LaMaCoreMLFiller.adapterVersion).mlmodelc"
        let destination = cacheDirectory.appendingPathComponent(name, isDirectory: true)
        if manager.fileExists(atPath: destination.path) { return destination }
        let temporary = try await MLModel.compileModel(at: modelURL)
        do {
            try manager.moveItem(at: temporary, to: destination)
        } catch {
            // Another filler compiled the same model first; its copy is identical.
            guard manager.fileExists(atPath: destination.path) else { throw error }
        }
        return destination
    }

    func fill(_ crop: PixelCrop, mask: MaskCrop) async throws -> PixelCrop {
        let side = (imageConstraint.pixelsWide, imageConstraint.pixelsHigh)
        let image = try ModelPixels.colourImage(crop, width: side.0, height: side.1)
        let maskImage = try ModelPixels.maskImage(mask, width: side.0, height: side.1)
        let provider = try MLDictionaryFeatureProvider(dictionary: [
            imageInput: try MLFeatureValue(cgImage: image, constraint: imageConstraint, options: nil),
            maskInput: try MLFeatureValue(cgImage: maskImage, constraint: maskConstraint, options: nil),
        ])
        let result = try await model.prediction(from: provider)
        try Task.checkCancellation()
        guard let buffer = result.featureValue(for: output)?.imageBufferValue else {
            throw InpaintFillError.badModelShape("no image in the model's output")
        }
        return try ModelPixels.crop(from: buffer, width: crop.width, height: crop.height)
    }
}

/// Conversions between PixelCrop and the CGImage and CVPixelBuffer forms the model uses, all in sRGB.
private enum ModelPixels {
    static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    static func colourImage(_ crop: PixelCrop, width: Int, height: Int) throws -> CGImage {
        var rgbx = [UInt8](repeating: 255, count: crop.width * crop.height * 4)
        for i in 0..<(crop.width * crop.height) {
            rgbx[i * 4] = crop.rgb[i * 3]
            rgbx[i * 4 + 1] = crop.rgb[i * 3 + 1]
            rgbx[i * 4 + 2] = crop.rgb[i * 3 + 2]
        }
        let source = try image(bytes: rgbx, width: crop.width, height: crop.height, components: 4)
        return try resized(source, width: width, height: height, components: 4, quality: .high)
    }

    /// The mask resized bilinearly, then made hard: any coverage becomes 255, as the spike fed it.
    static func maskImage(_ mask: MaskCrop, width: Int, height: Int) throws -> CGImage {
        let source = try image(bytes: mask.coverage, width: mask.width, height: mask.height, components: 1)
        let soft = try resized(source, width: width, height: height, components: 1, quality: .low)
        guard let data = soft.dataProvider?.data as Data? else { throw InpaintFillError.badFillSize }
        let rowBytes = soft.bytesPerRow
        var hard = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width where data[y * rowBytes + x] > 0 { hard[y * width + x] = 255 }
        }
        return try image(bytes: hard, width: width, height: height, components: 1)
    }

    static func crop(from buffer: CVPixelBuffer, width: Int, height: Int) throws -> PixelCrop {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let format = CVPixelBufferGetPixelFormatType(buffer)
        let info: UInt32
        switch format {
        case kCVPixelFormatType_32BGRA: info = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        case kCVPixelFormatType_32ARGB: info = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        case kCVPixelFormatType_32RGBA: info = CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        default: throw InpaintFillError.badModelShape("output pixel format \(format)")
        }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { throw InpaintFillError.badModelShape("empty output buffer") }
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer), rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        let data = Data(bytes: base, count: rowBytes * h) as CFData
        guard let provider = CGDataProvider(data: data),
              let output = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: rowBytes, space: sRGB,
                                   bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else {
            throw InpaintFillError.badModelShape("unreadable output buffer")
        }
        let back = try resized(output, width: width, height: height, components: 4, quality: .high)
        guard let bytes = back.dataProvider?.data as Data? else { throw InpaintFillError.badFillSize }
        let backRow = back.bytesPerRow
        var rgb = [UInt8](repeating: 0, count: width * height * 3)
        for y in 0..<height {
            for x in 0..<width {
                let from = y * backRow + x * 4, to = (y * width + x) * 3
                rgb[to] = bytes[from]
                rgb[to + 1] = bytes[from + 1]
                rgb[to + 2] = bytes[from + 2]
            }
        }
        return PixelCrop(width: width, height: height, rgb: rgb)
    }

    /// An image over `bytes`: RGBX (alpha byte ignored) when `components` is 4, grey when 1.
    private static func image(bytes: [UInt8], width: Int, height: Int, components: Int) throws -> CGImage {
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let made = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8 * components, bytesPerRow: width * components,
                                 space: components == 4 ? sRGB : CGColorSpaceCreateDeviceGray(),
                                 bitmapInfo: CGBitmapInfo(rawValue: components == 4 ? CGImageAlphaInfo.noneSkipLast.rawValue : CGImageAlphaInfo.none.rawValue),
                                 provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else {
            throw InpaintFillError.badFillSize
        }
        return made
    }

    /// `source` drawn at the given size into an RGBX (4) or grey (1) bitmap with the same colour space, so the
    /// bytes are not colour converted, only resampled.
    private static func resized(_ source: CGImage, width: Int, height: Int, components: Int, quality: CGInterpolationQuality) throws -> CGImage {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * components,
                                      space: components == 4 ? sRGB : CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: components == 4 ? CGImageAlphaInfo.noneSkipLast.rawValue : CGImageAlphaInfo.none.rawValue) else {
            throw InpaintFillError.badFillSize
        }
        context.interpolationQuality = quality
        context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let made = context.makeImage() else { throw InpaintFillError.badFillSize }
        return made
    }
}
