//
//  SuperDenoiseExport.swift
//  LightTable
//
//  Slice RF2b: export honours Super Denoise. With it on, an Amount above 0 and a fresh derived DNG, the final is the
//  mix the loupe shows, A * (1 - t) + B * t: A the original exported held (as E1m), B the derived DNG exported held with
//  A's settings document (it has no sidecar), at the same size, colour space and bit depth. B's picture is mixed into
//  A's temp in the file's own colour space and bit depth (8 or 16), then the neural heals are drawn over the mix, in one
//  rewrite that keeps the file's metadata; B's temp goes to the Trash. Off, or Amount 0, the export is today's, with no
//  extra work. A B that fails exports A alone with a note; never a failure.
//  DENOISE-EXPORT: a missing or stale derived file is made first (`make`), on the runner the editor's row uses. Only when
//  that fails does A go out alone, with a note saying why. ExportRun carries the progress and the cancel.
//  The CLI exporter (Update finals) is unchanged.
//

import CoreGraphics
import Foundation
import ImageIO
import LightTableKit
import UniformTypeIdentifiers

/// What an export does about Super Denoise for one photo.
enum SuperDenoiseExportPlan: Equatable, Sendable {
    /// Off or Amount 0: today's export.
    case plain
    /// Mix in the derived picture at `t` (0...1).
    case blend(derived: URL, t: Double)
    /// On, with nothing fresh to mix in yet, and why: the derived file is made first.
    case make(String)
    /// On, and it could not be made: exported as `.plain`, with this note.
    case without(String)

    static func plan(_ settings: SuperDenoiseSettings, derived: URL, exists: Bool, fresh: Bool) -> Self {
        guard settings.blends else { return .plain }
        guard exists else { return .make("its denoised file isn't there") }
        guard fresh else { return .make("its denoised file is out of date") }
        return .blend(derived: derived, t: settings.t)
    }

    /// The photo's sidecar `lt:superDenoise` and its derived file, read off the caller's actor.
    nonisolated static func live(_ original: URL) async -> Self {
        await Task.detached {
            await live(original, text: LightCraft.sidecar(of: original).flatMap { SidecarReader.read($0)?.ltSuperDenoise })
        }.value
    }

    /// EXPORT-SCREEN: one file of an export: a version 2+'s own setting, else the sidecar's.
    nonisolated static func live(_ item: ExportItem) async -> Self {
        guard let version = item.version else { return await live(item.original) }
        return await live(item.original, text: version.edit.superDenoise)
    }

    /// VC1b: from a version's own `superDenoise` text instead of the sidecar's.
    nonisolated static func live(_ original: URL, text: String?) async -> Self {
        await Task.detached {
            let settings = SuperDenoiseSettings.read(text).settings
            guard settings.blends else { return .plain }
            let derived = SuperDenoisePaths.derived(for: original)
            return plan(settings, derived: derived, exists: FileManager.default.fileExists(atPath: derived.path),
                        fresh: SuperDenoiseRunner.isFresh(derived, for: original))
        }.value
    }
}

/// One export run (a sheet's whole list): what it is denoising, for its progress line, and a stop that ends its own
/// denoise at once. The exporter under it finds it in `current`; without one, exports still denoise, unreported.
final class ExportRun: @unchecked Sendable {
    @TaskLocal static var current: ExportRun?

    private let lock = NSLock()
    /// Called, from any thread, when `words` changed.
    private let changed: @Sendable () -> Void
    private var shown: String?
    private var denoise: Task<Void, Error>?
    private var stopped = false
    private var gaveUp = false
    private var replaces = false
    private var failures: [URL: String] = [:]

    init(changed: @escaping @Sendable () -> Void = {}) { self.changed = changed }

    /// "Denoising IMG_1.CR2… 40%" while it does, else nil.
    var words: String? { lock.withLock { shown } }
    var isStopped: Bool { lock.withLock { stopped } }
    /// The stop ended a denoise, so the photo it was for was not exported.
    var stoppedDenoising: Bool { lock.withLock { gaveUp } }

    /// The photo under way will take the place of a file that is there, although it is rendered somewhere else first
    /// (Artemis's export over finals).
    var replacing: Bool {
        get { lock.withLock { replaces } }
        set { lock.withLock { replaces = newValue } }
    }

    func stop() {
        let job = lock.withLock { () -> Task<Void, Error>? in
            stopped = true
            return denoise
        }
        job?.cancel()
    }

    fileprivate func say(_ words: String?) {
        let new = lock.withLock { () -> Bool in
            defer { shown = words }
            return shown != words
        }
        if new { changed() }
    }

    fileprivate func hold(_ job: Task<Void, Error>) {
        let late = lock.withLock { () -> Bool in
            denoise = job
            return stopped
        }
        if late { job.cancel() }
    }

    fileprivate func noteStoppedDenoise() { lock.withLock { gaveUp = true } }

    /// A photo that failed once is not tried again for its other versions or its low-res copy.
    fileprivate func failure(_ raw: URL) -> String? { lock.withLock { failures[raw] } }
    fileprivate func remember(_ why: String, for raw: URL) { lock.withLock { failures[raw] = why } }
}

/// Rewrites an exported file in place: its picture changed, written back as the same type with its own metadata.
enum ExportRewrite {
    struct Problem: Error, Equatable {
        var words: String
    }

    enum Outcome: Equatable {
        case written
        /// Nothing was written: the file is as it was.
        case untouched(String)
        /// Writing failed part way: the file can't be trusted.
        case broken(String)
    }

    /// Reads `file` whole, hands its one picture to `change`, and writes the result back as the same type: its metadata
    /// (EXIF, IPTC, XMP; GPS left out) copied over, the picture's colour space embedded, JPEG at the settings' quality,
    /// a TIFF only when it keeps how it is stored.
    static func rewrite(_ file: URL, settings: ExportSettings, change: (CGImage) -> Result<CGImage, Problem>) -> Outcome {
        // Read whole first: the same file is written below.
        guard let bytes = try? Data(contentsOf: file),
              let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let type = CGImageSourceGetType(source), CGImageSourceGetCount(source) == 1,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return .untouched("it is not a picture ImageIO can read") }
        let drawn: CGImage
        switch change(image) {
        case let .success(picture): drawn = picture
        case let .failure(problem): return .untouched(problem.words)
        }
        let metadata = CGImageSourceCopyMetadataAtIndex(source, 0, nil).flatMap { CGImageMetadataCreateMutableCopy($0) } ?? CGImageMetadataCreateMutable()
        restoreTIFFTags(in: metadata)
        let kind = UTType(type as String)
        let out: NSMutableData
        if kind == .png || kind == .tiff {
            let before = kind == .tiff ? ExportCreditWriter.storage(source) : nil
            if kind == .tiff, before == nil { return .untouched("how the TIFF is stored could not be read") }
            guard let made = ExportCreditWriter.rewritten(drawn, metadata, type) else { return .untouched("the \(type) could not be written") }
            if kind == .tiff, CGImageSourceCreateWithData(made, nil).flatMap(ExportCreditWriter.storage) != before {
                return .untouched("the TIFF's compression, bit depth, channels or colour model would change")
            }
            out = made
        } else {
            out = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(out, type, 1, nil) else { return .untouched("ImageIO can't write \(type)") }
            let options = [kCGImageDestinationLossyCompressionQuality: Double(settings.quality) / 100,
                           kCGImageMetadataShouldExcludeGPS: true] as CFDictionary
            CGImageDestinationAddImageAndMetadata(destination, drawn, metadata, options)
            guard CGImageDestinationFinalize(destination) else { return .untouched("the \(type) could not be written") }
        }
        do {
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            try handle.truncate(atOffset: 0)
            try withExtendedLifetime(out) {
                try handle.write(contentsOf: Data(bytesNoCopy: out.mutableBytes, count: out.length, deallocator: .none))
            }
            try handle.synchronize()
        } catch {
            return .broken(error.localizedDescription)
        }
        return .written
    }

    /// ImageIO reads a JPEG's or PNG's EXIF Artist and ImageDescription only as dc:creator and dc:description, and a
    /// rewrite from that metadata would leave both out of the EXIF (macOS 26, checked with exiftool). The TIFF tags are
    /// put back from those fields, as the credit writer sets tiff:Artist; a TIFF tag already there is left alone.
    static func restoreTIFFTags(in metadata: CGMutableImageMetadata) {
        for (name, path) in [("Artist", "dc:creator[0]"), ("ImageDescription", "dc:description[x-default]")] {
            let tiff = "\(kCGImageMetadataPrefixTIFF):\(name)" as CFString
            guard CGImageMetadataCopyTagWithPath(metadata, nil, tiff) == nil,
                  let value = CGImageMetadataCopyStringValueWithPath(metadata, nil, path as CFString),
                  let tag = CGImageMetadataTagCreate(kCGImageMetadataNamespaceTIFF, kCGImageMetadataPrefixTIFF, name as CFString, .string, value)
            else { continue }
            CGImageMetadataSetTagWithPath(metadata, nil, tiff, tag)
        }
    }
}

extension PixelBlend {
    /// An opaque RGBA picture, 8 or 16 bits a channel (16: host order), `stride` bytes a row.
    struct Buffer: Equatable, Sendable {
        var width: Int
        var height: Int
        var depth: Int
        var stride: Int
        var bytes: Data
    }

    /// A * (1 - t) + B * t on every channel, 8 or 16-bit. The 8-bit mix is the loupe's own (`lerp(a:b:t:)`). t at or
    /// below 0 is A, at or above 1 is B; buffers that differ in size, depth or layout give A.
    static func lerp(a: Buffer, b: Buffer, t: Double) -> Buffer {
        guard t > 0, a.width == b.width, a.height == b.height, a.depth == b.depth, a.stride == b.stride, [8, 16].contains(a.depth),
              a.bytes.count >= a.stride * a.height, b.bytes.count >= a.stride * a.height else { return a }
        guard t < 1 else { return b }
        if a.depth == 8 {
            let mixed = lerp(a: RenderedImage(width: a.width, height: a.height, stride: a.stride, rgba: a.bytes, requestID: 0),
                             b: RenderedImage(width: b.width, height: b.height, stride: b.stride, rgba: b.bytes, requestID: 0), t: t)
            return Buffer(width: a.width, height: a.height, depth: 8, stride: a.stride, bytes: mixed.rgba)
        }
        let weight = Int((t * 65536).rounded())
        let rowValues = a.width * 4
        var mixed = a.bytes
        mixed.withUnsafeMutableBytes { (out: UnsafeMutableRawBufferPointer) in
            b.bytes.withUnsafeBytes { (other: UnsafeRawBufferPointer) in
                for row in 0..<a.height {
                    let start = row * a.stride
                    for index in 0..<rowValues {
                        let offset = start + index * 2
                        let from = Int(out.load(fromByteOffset: offset, as: UInt16.self))
                        let to = Int(other.load(fromByteOffset: offset, as: UInt16.self))
                        out.storeBytes(of: UInt16(truncatingIfNeeded: from + (((to - from) * weight + 32768) >> 16)),
                                       toByteOffset: offset, as: UInt16.self)
                    }
                }
            }
        }
        return Buffer(width: a.width, height: a.height, depth: 16, stride: a.stride, bytes: mixed)
    }

    /// Export: A and B mixed in A's own colour space and bit depth, as an opaque picture of the same kind.
    static func mixed(_ a: CGImage, with b: CGImage, t: Double) -> Result<CGImage, ExportRewrite.Problem> {
        guard a.width == b.width, a.height == b.height else {
            return .failure(.init(words: "its denoised picture is \(b.width) by \(b.height), not \(a.width) by \(a.height)"))
        }
        let depth = a.bitsPerComponent
        guard [8, 16].contains(depth), let space = a.colorSpace, space.model == .rgb else {
            return .failure(.init(words: "the final is not 8 or 16-bit RGB"))
        }
        guard let one = buffer(a, depth: depth, space: space), let other = buffer(b, depth: depth, space: space),
              let image = image(lerp(a: one, b: other, t: t), space: space) else {
            return .failure(.init(words: "the two pictures could not be mixed"))
        }
        return .success(image)
    }

    private static func info(_ depth: Int, _ alpha: CGImageAlphaInfo) -> UInt32 {
        alpha.rawValue | (depth == 16 ? CGBitmapInfo.byteOrder16Little.rawValue : 0)
    }

    /// `image` drawn into `space` at `depth`; opaque, so its premultiplied bytes are its colour.
    static func buffer(_ image: CGImage, depth: Int, space: CGColorSpace) -> Buffer? {
        let (width, height) = (image.width, image.height)
        let stride = width * 4 * depth / 8
        guard width > 0, height > 0 else { return nil }
        var data = Data(count: stride * height)
        let drawn = data.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: depth, bytesPerRow: stride,
                                          space: space, bitmapInfo: info(depth, .premultipliedLast)) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? Buffer(width: width, height: height, depth: depth, stride: stride, bytes: data) : nil
    }

    /// The buffer as an opaque picture (no alpha channel written), in `space`.
    static func image(_ buffer: Buffer, space: CGColorSpace) -> CGImage? {
        guard let provider = CGDataProvider(data: buffer.bytes as CFData) else { return nil }
        return CGImage(width: buffer.width, height: buffer.height, bitsPerComponent: buffer.depth, bitsPerPixel: buffer.depth * 4,
                       bytesPerRow: buffer.stride, space: space, bitmapInfo: CGBitmapInfo(rawValue: info(buffer.depth, .noneSkipLast)),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

enum SuperDenoiseExport {
    /// Exports the derived DNG held to `target` with `document`, as `EmbeddedRenderEngine.export(... hold: true, document:)`.
    typealias Render = @Sendable (_ derived: URL, _ target: URL, _ document: String?) async throws -> EmbeddedRenderEngine.ExportReply

    static func note(_ name: String, _ why: String) -> String {
        "\(name) \(ExportWords.withoutDenoise): \(why.hasSuffix(".") ? String(why.dropLast()) : why)."
    }

    /// The same note for an export that would have replaced a file: that file is kept instead.
    static func keptOld(_ note: String) -> String {
        ExportWords.keptOldFinal(note.range(of: ExportWords.withoutDenoise + ": ").map { String(note[$0.upperBound...]) } ?? note)
    }

    static func isNote(_ words: String) -> Bool { words.contains(ExportWords.withoutDenoise) }

    enum Made: Equatable, Sendable {
        case made
        case failed(String)
        /// The export was cancelled meanwhile.
        case stopped
    }

    typealias Make = @Sendable (URL) async -> Made

    /// Makes the photo's derived file, setting Neural Denoise up first if need be, as the editor's row does. It waits for
    /// a denoise under way, and shares the one already asked for on this photo.
    static func make(_ raw: URL, runner: any SuperDenoiseRunning = SuperDenoiseRow.sharedRunner,
                     size: @escaping @Sendable (URL) async -> (width: Int, height: Int)? = { await SuperDenoiseRow.sensorSize($0) }) async -> Made {
        let run = ExportRun.current
        if let why = run?.failure(raw) { return .failed(why) }
        let name = raw.lastPathComponent
        let heard: SuperDenoiseRunner.Progress = { run?.say(ExportWords.denoising(name, $0)) }
        run?.say(ExportWords.denoising(name, nil))
        defer { run?.say(nil) }
        let job: Task<Void, Error> = Task {
            if !(await runner.isSetUp) { try await runner.setUp(progress: heard) }
            _ = try await runner.run(raw: raw, quality: .light, size: await size(raw), progress: heard)
        }
        run?.hold(job)
        do {
            try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
            return .made
        } catch {
            if error is CancellationError, run?.isStopped == true || Task.isCancelled {
                run?.noteStoppedDenoise()
                return .stopped
            }
            // Cancelled by nobody here: its process was ended from outside.
            let why = error is CancellationError ? ExportWords.denoiseEnded : error.localizedDescription
            run?.remember(why, for: raw)
            return .failed(why)
        }
    }

    /// B's asked-for name beside the final: only its hidden temp is ever written, and that goes to the Trash.
    static func pictureTarget(for target: URL) -> URL {
        target.deletingLastPathComponent()
            .appending(path: target.deletingPathExtension().lastPathComponent + ".superdenoise." + target.pathExtension)
    }

    /// The Super Denoise picture for the final at `target`, read from its held temp, which is then moved to the Trash
    /// (as is any temp a failed export left). Nil with a note when it could not be made.
    static func picture(derived: URL, for target: URL, document: String?, name: String,
                        render: Render) async -> (image: CGImage?, notes: [String]) {
        let held = pictureTarget(for: target)
        let reply: EmbeddedRenderEngine.ExportReply
        do {
            reply = try await render(derived, held, document)
        } catch {
            return (nil, [note(name, error.localizedDescription)])
        }
        guard let temp = reply.temp, ExportWriteGuard.isOwnTemp(temp, of: held) else {
            return (nil, [note(name, reply.error ?? "its picture could not be made")] + trash(reply.leftover, of: held))
        }
        let image = (try? Data(contentsOf: temp)).flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }
            .flatMap { CGImageSourceCreateImageAtIndex($0, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) }
        let left = trash(temp, of: held)
        guard let image else { return (nil, [note(name, "its picture could not be read")] + left) }
        return (image, left)
    }

    /// One rewrite of A's held temp: the mix first, then the neural heals over it. Nil when done; otherwise the words the
    /// export fails with. A mix that can't be made leaves the picture plain and says so in `notes`.
    /// SP4: `forPrint` draws the heals into the print's 16-bit render.
    static func finish(_ temp: URL, mix: (picture: CGImage, t: Double)?, layer: NeuralComposite.Layer?, settings: ExportSettings,
                       name: String, notes: inout [String], forPrint: Bool = false,
                       read: NeuralComposite.Reader = NeuralComposite.storeRead) -> String? {
        let healWords = { (problem: String) in "The neural heals could not be drawn: \(problem)." }
        guard let mix else {
            guard let layer else { return nil }
            return NeuralExportComposite.draw(layer, into: temp, settings: settings, forPrint: forPrint, read: read).map(healWords)
        }
        if layer != nil, let problem = NeuralExportComposite.problem(settings, forPrint: forPrint) { return healWords(problem) }
        var mixProblem: String?
        let outcome = ExportRewrite.rewrite(temp, settings: settings) { a in
            var picture = a
            switch PixelBlend.mixed(a, with: mix.picture, t: mix.t) {
            case let .success(mixed): picture = mixed
            case let .failure(problem): mixProblem = problem.words
            }
            guard let layer else {
                if let mixProblem { return .failure(ExportRewrite.Problem(words: mixProblem)) }
                return .success(picture)
            }
            return NeuralExportComposite.composite(layer, over: picture, read: read)
        }
        switch outcome {
        case .written:
            if let mixProblem { notes.append(note(name, mixProblem)) }
            return nil
        case let .untouched(words):
            guard layer == nil else { return healWords(words) }
            notes.append(note(name, mixProblem ?? words))
            return nil
        case let .broken(words):
            return "The final could not be written: \(words)."
        }
    }

    /// Moves `leftover` to the Trash when it is the engine's own hidden temp for `target`; a note when it could not be.
    static func trash(_ leftover: URL?, of target: URL) -> [String] {
        guard let leftover, ExportWriteGuard.isOwnTemp(leftover, of: target) else { return [] }
        do {
            try FileManager.default.trashItem(at: leftover, resultingItemURL: nil)
            return []
        } catch {
            return ["The hidden file \(leftover.lastPathComponent) could not be moved to the Trash."]
        }
    }
}
