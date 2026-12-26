//
//  NeuralFillService.swift
//  LightTable
//
//  Neural brush, slice 3c: the one warm filler the app shares, and one fill running at a time. A fill renders the
//  developed picture with the crop off (the heal tool paints on it), lays the earlier strokes' patches over it so a new
//  stroke sees their repair, and fills the stroke off the main actor in a task that Undo, closing the tool, stepping and
//  closing the photo cancel. Nothing is kept once a fill returns: the full-size picture lives only for the call.
//

import CoreGraphics
import Foundation
import LightTableKit

/// Why a neural fill was not made (other errors are the filler's own).
enum NeuralFillError: Error, Equatable {
    /// The model is not where it is installed: nothing was filled, and the next stroke looks again.
    case modelMissing
    /// Another fill is still running.
    case busy
    /// The developed picture could not be had.
    case noPicture
}

/// HEAL-UX-i2: a region of the developed picture with the crop off: `image` is `at` of the whole `frame`.
struct NeuralRegion: @unchecked Sendable {
    // @unchecked: CGImage is immutable.
    var image: CGImage
    var at: FillRect
    var frame: NeuralStroke.Size
}

/// One finished fill, in the pixels of the picture it was made on (`basis`).
struct NeuralFill: Sendable {
    var patch: NeuralPatch
    var rect: FillRect
    var basis: NeuralStroke.Size
    var model: NeuralStroke.Model
}

/// Settings › Editor Features holds the switch, kept under this key in preferences.json's `ui` map (SET1); an unset key
/// means on.
enum NeuralBrushSwitch {
    static let key = "LightTable.neuralBrush"

    static func on(in store: PreferencesStore) -> Bool { UISettings.bool(key, in: store) ?? true }
}

@MainActor
final class NeuralFillService {
    /// The app's one service: LaMa from where it is installed, compiled into the app's Caches folder.
    static let shared = NeuralFillService(makeFiller: NeuralFillService.lama)

    nonisolated static var modelURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "LightTable/Models/LaMa.mlpackage", directoryHint: .isDirectory)
    }

    nonisolated static func lama() throws -> any InpaintFiller {
        let model = modelURL
        guard FileManager.default.fileExists(atPath: model.path) else { throw NeuralFillError.modelMissing }
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appending(path: "\(Bundle.main.bundleIdentifier ?? "LightTable")/NeuralModels", directoryHint: .isDirectory)
        return LaMaCoreMLFiller(modelURL: model, cacheDirectory: caches)
    }

    /// Neural slice 3e: the model a LaMa fill would be kept under now, nil when it is not installed. Looks at the
    /// file only; the model is never loaded for this.
    nonisolated static func installedLaMa() -> NeuralStroke.Model? {
        let model = modelURL
        guard FileManager.default.fileExists(atPath: model.path) else { return nil }
        return NeuralStroke.Model(id: LaMaCoreMLFiller.modelID, version: LaMaCoreMLFiller.version(modelURL: model),
                                  adapter: LaMaCoreMLFiller.adapterVersion)
    }

    private let makeFiller: () throws -> any InpaintFiller
    private var filler: (any InpaintFiller)?
    private var running: Task<(NeuralFill, PixelCrop?), Error>?
    /// The installed model's id and version, the one place a stroke's status asks (3e); a test gives its fake's.
    let installedModel: () -> NeuralStroke.Model?

    /// `makeFiller` is called once, at the first fill that finds the model; a missing model is looked for again next time.
    init(makeFiller: @escaping () throws -> any InpaintFiller,
         installedModel: @escaping () -> NeuralStroke.Model? = NeuralFillService.installedLaMa) {
        self.makeFiller = makeFiller
        self.installedModel = installedModel
    }

    var isRunning: Bool { running != nil }

    func cancel() { running?.cancel() }

    /// HEAL-UX-f: returns once no fill is running (a stroke painted during a fill waits its turn instead of being refused).
    func idle() async {
        // The finished fill's own caller clears `running` once it resumes; yielding lets it, so the next waiter sees nil.
        while let task = running { _ = try? await task.value; await Task.yield() }
    }

    /// HEAL-UX-f: the model made ready in the background when the heal tool opens with the neural brush, so the first
    /// stroke doesn't pay for the load. A missing model is not an error here: the stroke says so as before.
    func warm() {
        guard warming == nil, let filler = try? warmFiller() else { return }
        warming = Task.detached(priority: .utility) { await filler.warmUp() }
    }
    private var warming: Task<Void, Never>?

    /// HEAL-UX-i: the full-size developed picture of the last fill, before any patch was laid on it, and what it was
    /// developed from (`pictureKey`). The next stroke on the same edits reuses it instead of developing the whole photo
    /// again (0.4 to 0.9 s on a 24 Mpx test photo, plus the conversion). Let go by `forgetPicture` (the tool closing).
    private var kept: (key: String, pixels: PixelCrop)?

    func forgetPicture() { kept = nil }

    /// HEAL-UX-i2: asks for the region of the developed picture that the planner's area names on the whole frame's size.
    typealias Region = @Sendable (_ area: @escaping @Sendable (NeuralStroke.Size) -> FillRect?) async -> NeuralRegion?

    /// Fills the brush stroke `points` (normalised to the picture with the crop off) of radius `size` (a share of its long
    /// edge, as the heal tool's ring) on `picture`, with `earlier`'s patches laid over it first. Throws CancellationError
    /// when cancelled, even if the fill had just finished. `pictureKey` names the edits `picture` develops (nil: never
    /// reused); a fill with the same key as the last one reuses its picture. HEAL-UX-i2: otherwise `region` develops only
    /// the part of the picture the fill reads (the planner's area on the whole frame's size, which stays the basis);
    /// when it can't, the whole picture is developed and kept as before.
    func fill(points: [CGPoint], size: Double, earlier: [NeuralStroke], sidecar: URL, pictureKey: String? = nil,
              region: Region? = nil, picture: @escaping @Sendable () async -> CGImage?) async throws -> NeuralFill {
        guard running == nil else { throw NeuralFillError.busy }
        let filler = try warmFiller()
        let model = NeuralStroke.Model(id: filler.id, version: filler.version, adapter: filler.adapter)
        let reused = pictureKey != nil && kept?.key == pictureKey ? kept?.pixels : nil
        if pictureKey == nil || reused == nil { kept = nil }
        let cap = filler.maxCropEdge
        let task = Task.detached(priority: .userInitiated) { () async throws -> (NeuralFill, PixelCrop?) in
            var developed: PixelCrop?
            var part: (pixels: PixelCrop, at: FillRect, frame: NeuralStroke.Size)?
            if let reused {
                developed = reused
            } else if let region, let got = await region({ frame in NeuralFillInput.area(points: points, size: size, frame: frame, cap: cap) }),
                      got.image.width == got.at.width, got.image.height == got.at.height, let pixels = NeuralFillInput.pixels(of: got.image) {
                part = (pixels, got.at, got.frame)
            } else {
                guard let image = await picture(), let made = NeuralFillInput.pixels(of: image) else { throw NeuralFillError.noPicture }
                developed = made
            }
            try Task.checkCancellation()
            var source = part?.pixels ?? developed!
            let origin = part.map { ($0.at.x, $0.at.y) } ?? (0, 0)
            let basis = part?.frame ?? NeuralStroke.Size(w: source.width, h: source.height)
            NeuralFillInput.lay(earlier, sidecar: sidecar, over: &source, origin: origin, basis: basis)
            let stroke = NeuralFillInput.stroke(points: points, size: size, width: basis.w, height: basis.h)
            let filled = try await NeuralBrushPipeline.fillStrokeWithCoverage(image: source, origin: origin, frame: basis,
                                                                               stroke: stroke, filler: filler)
            let r = filled.rect
            return (NeuralFill(patch: filled.patch, rect: FillRect(x: Int(r.minX), y: Int(r.minY), width: Int(r.width), height: Int(r.height)),
                               basis: basis, model: model), developed)
        }
        running = task
        defer { running = nil }
        do {
            let (filled, developed) = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            if let pictureKey, let developed { kept = (pictureKey, developed) }
            if task.isCancelled { throw CancellationError() }
            return filled
        } catch InpaintFillError.modelMissing(_) {
            throw NeuralFillError.modelMissing
        }
    }

    private func warmFiller() throws -> any InpaintFiller {
        if let filler { return filler }
        let made = try makeFiller()
        filler = made
        return made
    }
}

/// The pure steps of a neural fill's input, off the main actor.
enum NeuralFillInput {
    /// The brush in the picture's pixels. The heal tool's ring has a radius of `size` long edges (HealFrame.radius(of:)),
    /// and BrushStroke's width is a diameter, so the width is 2 x size x long edge: the filled area matches the ring.
    static func stroke(points: [CGPoint], size: Double, width: Int, height: Int) -> BrushStroke {
        BrushStroke(points: points.map { CGPoint(x: $0.x * CGFloat(width), y: $0.y * CGFloat(height)) },
                    width: 2 * size * Double(max(width, height)))
    }

    /// 8-bit sRGB, three bytes a pixel. Drawn as RGBA, then packed down in the same buffer, so the full-size picture is
    /// never held twice over (5760 x 3840: 88.5 MB while drawn, 66.4 MB used).
    static func pixels(of image: CGImage) -> PixelCrop? {
        let (w, h) = (image.width, image.height)
        guard w > 0, h > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        for i in 0..<(w * h) {
            bytes[i * 3] = bytes[i * 4]
            bytes[i * 3 + 1] = bytes[i * 4 + 1]
            bytes[i * 3 + 2] = bytes[i * 4 + 2]
        }
        bytes.removeLast(w * h)
        return PixelCrop(width: w, height: h, rgb: bytes)
    }

    /// HEAL-UX-i2: the part of a `frame`-sized picture a fill of this stroke reads (the planner's tiles and stroke), nil
    /// when the stroke can't be planned (the whole picture is developed then and the fill says why).
    static func area(points: [CGPoint], size: Double, frame: NeuralStroke.Size, cap: Int) -> FillRect? {
        let stroke = stroke(points: points, size: size, width: frame.w, height: frame.h)
        guard let plan = try? NeuralBrushPlanner.plan(stroke, imageWidth: frame.w, imageHeight: frame.h, cap: cap) else { return nil }
        return NeuralBrushPipeline.area(of: plan)
    }

    /// Lays each earlier stroke's patch (straight alpha, over) at its rect, in painting order. A stroke filled on a
    /// picture of another size, or whose patch is missing or the wrong size, is left out. HEAL-UX-i2: `picture` may be a
    /// region of the `basis`-sized frame, its top left at `origin`.
    static func lay(_ strokes: [NeuralStroke], sidecar: URL, over picture: inout PixelCrop, origin: (x: Int, y: Int) = (0, 0),
                    basis: NeuralStroke.Size? = nil) {
        let basis = basis ?? NeuralStroke.Size(w: picture.width, h: picture.height)
        for s in strokes where s.basis == basis && s.rect.count == 4 {
            guard let patch = NeuralPatchStore.read(id: s.id, sidecar: sidecar), patch.width == s.rect[2], patch.height == s.rect[3] else { continue }
            over(patch, atX: s.rect[0] - origin.x, y: s.rect[1] - origin.y, onto: &picture)
        }
    }

    static func over(_ patch: NeuralPatch, atX x0: Int, y y0: Int, onto picture: inout PixelCrop) {
        for row in 0..<patch.height {
            let y = y0 + row
            guard y >= 0, y < picture.height else { continue }
            for col in 0..<patch.width {
                let x = x0 + col
                guard x >= 0, x < picture.width else { continue }
                let p = (row * patch.width + col) * 4, a = Int(patch.rgba[p + 3])
                guard a > 0 else { continue }
                let o = (y * picture.width + x) * 3
                for c in 0..<3 {
                    picture.rgb[o + c] = UInt8((Int(picture.rgb[o + c]) * (255 - a) + Int(patch.rgba[p + c]) * a + 127) / 255)
                }
            }
        }
    }

    /// The ids of the earlier strokes, on the same picture size, whose rects meet `rect`.
    static func under(_ strokes: [NeuralStroke], basis: NeuralStroke.Size, rect: FillRect) -> [String] {
        strokes.filter { s in
            s.basis == basis && s.rect.count == 4
                && FillRect(x: s.rect[0], y: s.rect[1], width: s.rect[2], height: s.rect[3]).intersection(rect) != nil
        }.map(\.id)
    }
}
