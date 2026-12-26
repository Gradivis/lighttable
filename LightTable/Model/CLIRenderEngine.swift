//
//  CLIRenderEngine.swift
//  LightTable
//
//  S1: the RenderEngine behind "see edits" until the engine is embedded. It runs lightcraft-cli
//  render exactly as Export to Finals does (LightCraft.renderArguments, the same Runner seam), so the CLI reads the
//  sidecar itself, and reads the JPEG back. S3a: the editor's edits are held in memory (setEdits: `--set id=value`
//  arguments; setSettings: a partial settings JSON passed as a hidden `--settings` file) and rendered without ever
//  writing a sidecar; the editor's renders go ahead of the background ones. Nothing here writes a sidecar.
//

import CoreGraphics
import Foundation
import ImageIO
import LightTableKit
import UniformTypeIdentifiers

actor CLIRenderEngine: RenderEngine {
    nonisolated let info: LightTableKit.EngineInfo
    nonisolated let cli: String
    private let runner: LightCraft.Runner
    /// Where `render` has the CLI write its JPEG (a hidden file, gone once read).
    private let temporary: URL
    private var originals: [PhotoID: URL] = [:]
    private var nextPhoto = 1
    /// One render in flight: a full-size develop is heavy, and the CLI has no cancellation.
    private var busy = false
    private var waiting: [(editor: Bool, continuation: CheckedContinuation<Void, Never>)] = []
    /// S3a: the open photos' unsaved edits, as the CLI takes them. Never written anywhere by the engine.
    private var edits: [PhotoID: [String]] = [:]
    private var partialSettings: [PhotoID: String] = [:]

    /// Who is waiting for the one CLI slot: the editor goes ahead of the background developed previews.
    typealias Priority = RenderPriority

    /// FIN1: LightTable's own start for a photo with no `lc:settings` (CLIUntouched); nil: the CLI's own reading of the
    /// original alone.
    private let start: CLIUntouched.Start?

    init(cli: String, runner: @escaping LightCraft.Runner, temporary: URL = FileManager.default.runTemporaryDirectory,
         info: LightTableKit.EngineInfo = LightTableKit.EngineInfo(version: "lightcraft-cli", process: 8), start: CLIUntouched.Start? = nil) {
        self.cli = cli
        self.runner = runner
        self.temporary = temporary
        self.info = info
        self.start = start
    }

    // MARK: RenderEngine

    func open(_ original: URL) async throws -> PhotoID {
        try Self.reachable(original)
        let id = PhotoID("cli-\(nextPhoto)")
        nextPhoto += 1
        originals[id] = original
        return id
    }

    func settings(of photo: PhotoID) async throws -> String {
        guard let original = originals[photo] else { throw RenderEngineError.unknownPhoto(photo) }
        return LightCraft.sidecar(of: original).flatMap { SidecarReader.read($0)?.lcSettings } ?? FakeEngine.defaultSettings
    }

    /// Holds a partial develop-settings JSON (the CLI merges it over the photo's own) for this photo's renders; `{}` or
    /// empty clears it. Never writes a sidecar.
    func setSettings(_ json: String, of photo: PhotoID) async throws {
        guard originals[photo] != nil else { throw RenderEngineError.unknownPhoto(photo) }
        let trimmed = json.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "{}" { partialSettings[photo] = nil; return }
        guard let data = trimmed.data(using: .utf8), (try? JSONSerialization.jsonObject(with: data)) is [String: Any] else {
            throw RenderEngineError.badSettings(trimmed)
        }
        partialSettings[photo] = trimmed
    }

    /// Holds the editor's edits for this photo as `--set id=value` arguments (EditSettings.cliArguments); empty clears them.
    func setEdits(_ arguments: [String], of photo: PhotoID) throws {
        guard originals[photo] != nil else { throw RenderEngineError.unknownPhoto(photo) }
        edits[photo] = arguments.isEmpty ? nil : arguments
    }

    /// The edits as CLI arguments. `--profile ID` is not an option of `render`: it goes into the partial settings file
    /// (`{"profile":{"id":ID}}`, merged with any partial settings held), which the CLI merges before the `--set` values.
    /// E0: a settings document (`EditSession.documentFlag`) is the start of that file, with any partial settings over it;
    /// the editor's CLI path never names one, as it holds none, but the arguments are honoured the same on both engines.
    func extraArguments(for photo: PhotoID, settingsFile: URL) throws -> [String] {
        var extra = edits[photo] ?? []
        // G1c: the CLI draws no Film Grain (as AI Defringe); its flag is not an option of `render`.
        while let index = extra.firstIndex(of: EditSession.grainFlag) { extra.removeSubrange(index..<min(index + 2, extra.count)) }
        var json = partialSettings[photo]
        if let index = extra.firstIndex(of: EditSession.documentFlag), index + 1 < extra.count {
            let document = extra[index + 1]
            extra.removeSubrange(index...index + 1)
            guard let merged = json.map({ EditState.merging($0, over: document) }) ?? EditState.canonical(document) else {
                throw RenderEngineError.badSettings(document)
            }
            json = merged
        }
        if let index = extra.firstIndex(of: "--profile"), index + 1 < extra.count {
            let id = extra[index + 1]
            extra.removeSubrange(index...index + 1)
            var object = json.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] } ?? [:]
            var profile = object["profile"] as? [String: Any] ?? [:]
            profile["id"] = id
            object["profile"] = profile
            json = String(data: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), encoding: .utf8)
        }
        if let json {
            try Data(json.utf8).write(to: settingsFile)
            extra += ["--settings", settingsFile.path]
        }
        return extra
    }

    func closePhoto(_ photo: PhotoID) {
        originals[photo] = nil
        edits[photo] = nil
        partialSettings[photo] = nil
    }

    func render(_ request: RenderRequest) async throws -> RenderedImage {
        try await render(request, priority: .background)
    }

    /// The editor asks with `.editor`: its render takes the next turn of the CLI slot ahead of the background ones.
    func render(_ request: RenderRequest, priority: Priority) async throws -> RenderedImage {
        guard let original = originals[request.photo] else { throw RenderEngineError.unknownPhoto(request.photo) }
        let output = temporary.appending(path: ".lighttable-render-\(UUID().uuidString.prefix(8)).jpg")
        let settingsFile = temporary.appending(path: ".lighttable-settings-\(UUID().uuidString.prefix(8)).json")
        // Only the hidden files this render was given, never anything else.
        defer {
            try? FileManager.default.removeItem(at: output)
            try? FileManager.default.removeItem(at: settingsFile)
        }
        let extra = try extraArguments(for: request.photo, settingsFile: settingsFile)
        try await run(original, into: output, longEdge: max(request.width, request.height), extra: extra, priority: priority)
        guard let image = Self.rgba(output, width: request.width, height: request.height, requestID: request.requestID) else {
            throw RenderEngineError.other("lightcraft-cli wrote a file that can't be read")
        }
        return image
    }

    // MARK: The developed cache

    /// Renders the original into `target` (a JPEG no larger than `maxPixelSize` on its long edge), through a hidden file
    /// beside it, as LightCraft.exportOne does, so a failed render never leaves half a file where the target goes.
    func develop(_ original: URL, to target: URL, maxPixelSize: Int = Thumbnails.loupePixelSize) async throws {
        let folder = target.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let output = folder.appending(path: ".\(target.deletingPathExtension().lastPathComponent)-lighttable-\(UUID().uuidString.prefix(8)).jpg")
        defer { try? FileManager.default.removeItem(at: output) }
        try await run(original, into: output, longEdge: maxPixelSize)
        guard let data = Self.smaller(output, maxPixelSize: maxPixelSize) else {
            throw RenderEngineError.other("lightcraft-cli wrote a file that can't be read")
        }
        try data.write(to: target, options: .atomic)
    }

    /// Click to zoom: the whole picture at its own size (no `--size`), through a hidden file that is gone once read.
    /// One render at a time, like every other (the CLI has no cancellation); the caller puts a time limit on waiting.
    func fullSize(_ original: URL) async throws -> CGImage {
        try await fullSize(original, extra: [], priority: .background)
    }

    /// S3a: the open photo at its own size with the edits in progress (click to zoom on an edit being made), at editor priority.
    func fullSize(of photo: PhotoID) async throws -> CGImage {
        guard let original = originals[photo] else { throw RenderEngineError.unknownPhoto(photo) }
        let settingsFile = temporary.appending(path: ".lighttable-settings-\(UUID().uuidString.prefix(8)).json")
        defer { try? FileManager.default.removeItem(at: settingsFile) }
        let extra = try extraArguments(for: photo, settingsFile: settingsFile)
        return try await fullSize(original, extra: extra, priority: .editor)
    }

    private func fullSize(_ original: URL, extra: [String], priority: Priority) async throws -> CGImage {
        let output = temporary.appending(path: ".lighttable-full-\(UUID().uuidString.prefix(8)).jpg")
        defer { try? FileManager.default.removeItem(at: output) }
        try await run(original, into: output, longEdge: 0, extra: extra, priority: priority)
        guard let image = Self.image(output, maxPixelSize: 100_000) else {
            throw RenderEngineError.other("lightcraft-cli wrote a file that can't be read")
        }
        return image
    }

    // MARK: Running the CLI

    /// Refuses an original that is not a plain file where it was (a missing RAW Workbench, a link, a folder): never guesses.
    nonisolated static func reachable(_ original: URL) throws {
        let type = (try? FileManager.default.attributesOfItem(atPath: original.path))?[.type] as? FileAttributeType
        guard type == .typeRegular else { throw RenderEngineError.originalUnreachable(original.path) }
    }

    /// One CLI render at a time, into `output`; throws its first line when it fails or writes nothing. The CLI's own
    /// `--size` (long edge, checked against lightcraft-cli 0.21.1) so a preview is not rendered at full size first;
    /// the export preset itself stays full size (LightCraft.renderArguments).
    private func run(_ original: URL, into output: URL, longEdge: Int, extra: [String] = [], priority: Priority = .background) async throws {
        await enter(priority)
        defer { leave() }
        try Task.checkCancellation()
        try Self.reachable(original)
        // FIN1: never a sidecar's `crs:` (CLIUntouched), and LightTable's own start under the edits of an untouched photo.
        var extra = extra
        let startFile = temporary.appending(path: ".lighttable-start-\(UUID().uuidString.prefix(8)).json")
        defer { try? FileManager.default.removeItem(at: startFile) }
        if CLIUntouched.opensUntouched(original), let start, let document = await start(original) {
            extra = try Self.laying(document, under: extra, file: startFile)
        }
        let result = await runner(cli, LightCraft.renderArguments(CLIUntouched.path(original), to: output) + (longEdge > 0 ? ["--size", String(longEdge)] : []) + extra)
        guard result.status == 0 else { throw RenderEngineError.other(LightCraft.firstLine(result)) }
        guard FileManager.default.fileExists(atPath: output.path) else { throw RenderEngineError.other("lightcraft-cli wrote no file") }
    }

    /// FIN1: `document` (a whole settings document) as the bottom layer of a render's `--settings`: merged under the
    /// settings file the arguments already name, else written to `file` and named.
    nonisolated static func laying(_ document: String, under extra: [String], file: URL) throws -> [String] {
        if let index = extra.firstIndex(of: "--settings"), index + 1 < extra.count {
            let named = URL(fileURLWithPath: extra[index + 1])
            let partial = try String(contentsOf: named, encoding: .utf8)
            guard let merged = EditState.merging(partial, over: document) else { throw RenderEngineError.badSettings(partial) }
            try Data(merged.utf8).write(to: named)
            return extra
        }
        try Data(document.utf8).write(to: file)
        return extra + ["--settings", file.path]
    }

    private func enter(_ priority: Priority) async {
        guard busy else { busy = true; return }
        await withCheckedContinuation { waiting.append((priority == .editor, $0)) }
    }

    /// The next turn goes to the first editor request waiting, else to the first of the others.
    private func leave() {
        if waiting.isEmpty { busy = false; return }
        let next = waiting.firstIndex { $0.editor } ?? 0
        waiting.remove(at: next).continuation.resume()
    }

    // MARK: Decoding

    private nonisolated static func image(_ url: URL, maxPixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(maxPixelSize, 1),
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private nonisolated static func pixelSize(_ url: URL) -> (Int, Int)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue, width > 0, height > 0 else { return nil }
        return (width, height)
    }

    /// The JPEG fitted into the box, as tightly packed 8-bit sRGB RGBA.
    nonisolated static func rgba(_ url: URL, width boxWidth: Int, height boxHeight: Int, requestID: UInt64) -> RenderedImage? {
        guard let (sourceWidth, sourceHeight) = pixelSize(url), boxWidth > 0, boxHeight > 0 else { return nil }
        let scale = min(Double(boxWidth) / Double(sourceWidth), Double(boxHeight) / Double(sourceHeight))
        let width = max(Int((Double(sourceWidth) * scale).rounded()), 1), height = max(Int((Double(sourceHeight) * scale).rounded()), 1)
        guard let decoded = image(url, maxPixelSize: max(width, height)),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(decoded, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let bytes = context.data else { return nil }
        return RenderedImage(width: width, height: height, stride: width * 4, rgba: Data(bytes: bytes, count: width * 4 * height), requestID: requestID)
    }

    /// The JPEG again, no larger than `maxPixelSize` on its long edge.
    nonisolated static func smaller(_ url: URL, maxPixelSize: Int) -> Data? {
        guard let decoded = image(url, maxPixelSize: maxPixelSize) else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, decoded, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
