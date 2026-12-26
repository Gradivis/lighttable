//
//  EmbeddedFinalExporter.swift
//  LightTable
//
//  E1: JPEG and PNG export (TIFF since S-T, JPEG XL since SM1) through the linked-in engine, behind the FinalExporter seam. No
//  UI yet (E2). The write guard is checked here and again in the engine (engine/src/export.rs):
//  - a new file only: a name that is taken (a file, a folder, a link) gets `-2`, `-3`, ...; nothing is ever replaced;
//  - never inside a protected folder (every photoshoot's RAW Workbench Originals folder, given by the caller) nor the
//    original's own folder, never the original or its sidecar, never a hidden name, never a folder that is not there;
//  - S-T: never in a hidden folder (it or any folder above it) nor a Lightroom library's folder; TIFF (8 or 16-bit,
//    none or LZW) goes through the same path as JPEG and PNG;
//  - the engine writes a hidden temp beside the target and renames it only into a free name; if it fails it names that
//    temp, and only that file is moved to the Trash. Nothing is deleted.
//  The edits are the photo's saved ones (its sidecar), read as the loupe opens it. One photo at a time: the engine
//  lets go of each photo's pictures after its export, a photo past 64 Mpx fails alone, and a batch stops between
//  photos when cancelled. Wording is PLACEHOLDER.
//  E1m: a credit (ExportMetadata, not empty) is written into the engine's hidden temp (`hold`) by ExportCreditWriter,
//  then this side gives the temp its free name the same way the engine would (`renamex_np`, RENAME_EXCL). With no
//  credit the engine publishes as in E1. A failure moves only that temp to the Trash.
//  RF2b: Super Denoise on (Amount above 0) also holds, and mixes the derived picture into the temp before the heals
//  (SuperDenoiseExport.swift). DENOISE-EXPORT: a missing or stale derived file is made before anything else is read.
//  Q1c: a JPEG that is mixed or healed is held as a 16-bit TIFF instead (same size and colour
//  space), mixed and drawn on at 16 bits, and only then encoded as the JPEG by the engine from those pixels (`pixels`),
//  so it is one JPEG generation with the engine's YCbCr dither and 4:4:4, never an ImageIO re-encode. The TIFF goes to
//  the Trash; the credit and the name follow on the JPEG as before.
//  FIN1: Export to Finals and Update finals come here too (`finals`): held, checked
//  (FinalCheck), then named, or swapped in place of the old final after it is kept as .bak.
//  G1d: Film Grain is the last change to the pixels of every export, at its final size. A
//  held export renders none (`hold`), so: a held JPEG with Film Grain goes the Q1c way (16-bit TIFF, then the engine's
//  `pixels` encode, which adds it before the JPEG encode); any other held file gets it here (`addGrain`) after the mix
//  and heals, before the credit and a print's conversion. An export that is not held gets it inside the engine.
//

import CoreGraphics
import Foundation
import ImageIO
import LightTableKit

struct EmbeddedFinalExporter: FinalExporter {
    var engine: EmbeddedRenderEngine
    var settings: ExportSettings
    /// Folders an export is never written into, whatever the destination asked for.
    var protectedFolders: [URL]
    /// Neural 3f-A: the photo's saved heals, checked again here (the sheet checks the whole selection first). A blocked
    /// photo is never exported; a current one is held, its patches drawn into the temp, then named.
    var neuralCheck: NeuralExportCheck.Check = NeuralExportCheck.live
    /// RF2b: the photo's Super Denoise, read from its sidecar. Blending, A and B are held and mixed before the heals.
    var superDenoiseCheck: @Sendable (URL) async -> SuperDenoiseExportPlan = { await SuperDenoiseExportPlan.live($0) }
    var superDenoiseMake: SuperDenoiseExport.Make = { await SuperDenoiseExport.make($0) }
    /// G1d: the photo's stored Film Grain text (its sidecar's `lt:grain`; a version's own with `forVersion`).
    var grainCheck: @Sendable (URL) -> String? = { LightCraft.sidecar(of: $0).flatMap { SidecarReader.read($0)?.ltGrain } }
    /// SP3, Export for Print: rendered with the print layer as a 16-bit Adobe RGB TIFF (`PrintJob.renderSettings`), held,
    /// converted to the printer profile (PrintConversion), then named.
    var print: PrintJob?
    /// SP4: a print with a print layer fills the photo's heals again on the print render (PrintHeals): its saved strokes
    /// and the filler they are made with (LaMa, as the heal tool's).
    var printHealStrokes: PrintHeals.Strokes = PrintHeals.savedStrokes
    var printHealFiller: PrintHeals.Filler = NeuralFillService.lama

    /// FIN1: Export to Finals and Update finals. The export sheet's own JPEG (q98, 4:4:4, the
    /// engine's YCbCr dither, ICC, EXIF and XMP kept), with the finals' sidecar rules (`LightCraft.finalsPreflight`).
    /// Always held: the file is checked (`check`) before it gets a name, and with `expecting` it replaces that final
    /// (`LightCraft.replaceFinal`: the old one kept as .bak first, then swapped in one step). A file that fails the check
    /// goes to the Trash and the final is left exactly as it was.
    var finals = false
    var check: @Sendable (_ file: URL, _ width: Int, _ height: Int) -> String? = { FinalCheck.problem($0, width: $1, height: $2) }
    /// Seams for the tests of the swap.
    var rename: @Sendable (String, String, UInt32) -> Int32 = { renamex_np($0, $1, $2) }
    var link: @Sendable (String, String) -> Int32 = { Darwin.link($0, $1) }

    /// VC1b: a version 2+ exported with its own edit (document, heals, Neural Denoise), never the sidecar's; nil for
    /// version 1. Set with `forVersion`.
    private(set) var version: PhotoVersion?
    /// ALT-EXPORT-TIME: how much later the file's capture times are written (0 for Main). Set with `forVersion`.
    private(set) var captureOffsetMs = 0

    /// VC1b: this exporter for a version 2+: its document opens the photo, its strokes are the heals checked and drawn, its
    /// Neural Denoise the one mixed in. The sidecar's settings are never read (nor the finals' sidecar rules applied).
    /// ALT-EXPORT-TIME: `alternate` is its place in the photo's stored order (1 first), which sets its capture-time offset.
    func forVersion(_ version: PhotoVersion, alternate: Int = 1) -> EmbeddedFinalExporter {
        var out = self
        out.version = version
        out.captureOffsetMs = CaptureTimeOffset.milliseconds(forAlternate: max(alternate, 1))
        let (engine, edit) = (engine, version.edit)
        out.neuralCheck = { original in await NeuralExportCheck.version(original, edit: edit, engine: engine) }
        out.superDenoiseCheck = { original in await SuperDenoiseExportPlan.live(original, text: edit.superDenoise) }
        out.printHealStrokes = { _ in NeuralStrokesFile.read(edit.neuralStrokes).strokes }
        out.grainCheck = { _ in edit.grain }
        return out
    }

    /// What finals.json records as the engine of a final this exporter made.
    static let finalsEngine = "lightcraft-engine"

    /// FIN1: the finals' exporter: sRGB, 8-bit, full size, `ExportSettings.defaultQuality`.
    static func forFinals(engine: EmbeddedRenderEngine, protectedFolders: [URL]) -> EmbeddedFinalExporter {
        var exporter = EmbeddedFinalExporter(engine: engine, settings: ExportSettings(format: .jpeg), protectedFolders: protectedFolders)
        exporter.finals = true
        return exporter
    }

    /// What the engine is asked for: `settings`, or for print the 16-bit wide-gamut TIFF.
    var renderSettings: ExportSettings { print == nil ? settings : PrintJob.renderSettings(settings) }

    func export(_ original: URL, to target: URL, expecting: ExpectedFinal?, metadata: ExportMetadata) async -> ExportResult {
        await exportWritten(original, to: target, expecting: expecting, metadata: metadata).result
    }

    func exportWritten(_ original: URL, to target: URL, expecting: ExpectedFinal?, metadata: ExportMetadata) async -> (result: ExportResult, written: URL?) {
        let settings = renderSettings
        // Only a final replaces a file (Update finals); every other export is a new file.
        guard expecting == nil || finals else { return (.failed("This export never replaces a file."), nil) }
        if let problem = settings.problem { return (.failed(problem), nil) }
        if let problem = ExportWriteGuard.problem(target: target, original: original, format: settings.format, protected: protectedFolders) {
            return (.failed(problem), nil)
        }
        var notes: [String] = []
        let document = version?.edit.document
        if finals, version == nil {
            let (failure, said) = LightCraft.finalsPreflight(original)
            if let failure { return (.failed(failure), nil) }
            notes = said
        }
        // First, as it can take minutes: the heals and the edits are then read as they are when the photo is rendered.
        var denoised = await superDenoiseCheck(original)
        if settings.format == .jxl {
            switch denoised {
            case .make, .blend: return (.failed(ExportWords.jpegXLDenoise), nil)
            case .plain, .without: break
            }
        }
        if case .make = denoised {
            let name = original.lastPathComponent
            switch await superDenoiseMake(original) {
            case .made:
                denoised = await superDenoiseCheck(original)
                if case let .make(why) = denoised { denoised = .without(SuperDenoiseExport.note(name, why)) }
            case let .failed(why): denoised = .without(SuperDenoiseExport.note(name, why))
            case .stopped: return (.failed(ExportWords.stoppedDenoising), nil)
            }
        }
        // A plain picture never takes the place of an older file: that one is kept, whatever kept the denoise out.
        let replacing = expecting != nil || ExportRun.current?.replacing == true
        if replacing, case let .without(note) = denoised { return (.failed(SuperDenoiseExport.keptOld(note)), nil) }
        let neural = await neuralCheck(original)
        if let block = NeuralExportCheck.blocking(neural, settings, forPrint: print != nil) { return (.failed(ExportWords.neural(block)), nil) }
        var layer: NeuralComposite.Layer? = if case let .current(current) = neural { current } else { nil }
        var read: NeuralComposite.Reader = NeuralComposite.storeRead
        if let heals = layer, let printLayer = print?.layer, !printLayer.isEmpty {
            do {
                let picture = try await engine.printHealPicture(original, printLayer: printLayer, document: document)
                let remade = try await PrintHeals.remade(heals, strokes: await printHealStrokes(original), on: picture, filler: try printHealFiller())
                layer = remade.layer
                read = { id, _ in remade.patches[id] }
            } catch NeuralFillError.modelMissing {
                return (.failed(PrintWords.healsNotRemade(PrintWords.healModelMissing)), nil)
            } catch let failure as PrintHeals.Failure {
                return (.failed(PrintWords.healsNotRemade(failure.words)), nil)
            } catch {
                return (.failed(PrintWords.healsNotRemade(error.localizedDescription)), nil)
            }
        }
        // Nothing is numbered here first (that would make `a-2-2`): the engine numbers a taken name itself, and a held
        // temp is numbered once, by `publish`, from the asked-for target.
        let credited = !metadata.isEmpty
        let blend: (derived: URL, t: Double)?
        switch denoised {
        case .plain, .make: blend = nil
        case let .without(note): blend = nil; notes.append(note)
        case let .blend(derived, t): blend = (derived, t)
        }
        // ALT-EXPORT-TIME: an alternate's capture times are moved in the held temp. Not for a JPEG XL, which is never held:
        // it keeps Main's times.
        let shifted = captureOffsetMs > 0 && settings.format != .jxl
        let held = credited || shifted || layer != nil || blend != nil || print != nil || finals
        if held, settings.format == .jxl { return (.failed(ExportWords.jpegXLHeld), nil) }
        let protect = protectedFolders + [original.deletingLastPathComponent()]
        let grain = grainCheck(original)
        let grained = (GrainSettings.read(grain).grain?.amount ?? 0) > 0
        // Q1c: a mixed or healed JPEG is drawn on as a 16-bit TIFF, then encoded once (see the file notes). G1d: a held
        // JPEG with Film Grain too, so the engine adds it on the way to the JPEG.
        let deep = print == nil && settings.format == .jpeg && (layer != nil || blend != nil || (held && grained))
        let (drawn, drawnTarget) = deep ? (Self.deepSettings(settings), target.deletingPathExtension().appendingPathExtension("tif"))
                                        : (settings, target)
        let reply: EmbeddedRenderEngine.ExportReply
        do {
            reply = try await engine.export(original, to: drawnTarget, settings: drawn, protect: protect, hold: held, document: document,
                                            grain: version?.edit.grain, printLayer: print?.layer)
        } catch {
            return (.failed(error.localizedDescription), nil)
        }
        let written: URL
        if held {
            guard var temp = reply.temp, ExportWriteGuard.isOwnTemp(temp, of: drawnTarget) else { return (Self.failure(reply, target: drawnTarget), nil) }
            var size = (reply.width, reply.height)
            var mix: (picture: CGImage, t: Double)?
            if let blend {
                let (engine, printLayer) = (engine, print?.layer)
                let picture = await SuperDenoiseExport.picture(derived: blend.derived, for: drawnTarget, document: reply.document,
                                                               name: original.lastPathComponent) { derived, at, document in
                    try await engine.export(derived, to: at, settings: drawn, protect: protect + [derived.deletingLastPathComponent()],
                                            hold: true, document: document, printLayer: printLayer)
                }
                notes += picture.notes
                if let image = picture.image { mix = (image, blend.t) }
            }
            // (a 16-bit TIFF has its heals drawn at 16 bits, as a print's are)
            if let problem = SuperDenoiseExport.finish(temp, mix: mix, layer: layer, settings: drawn,
                                                       name: original.lastPathComponent, notes: &notes, forPrint: print != nil || deep, read: read) {
                return (Self.trashing(temp, of: drawnTarget, problem), nil)
            }
            if replacing, let note = notes.first(where: SuperDenoiseExport.isNote) {
                return (Self.trashing(temp, of: drawnTarget, SuperDenoiseExport.keptOld(note)), nil)
            }
            if grained, !deep {
                let outcome: ExportRewrite.Outcome?
                do {
                    outcome = try await engine.addGrain(grain, of: original, to: temp, settings: drawn)
                } catch {
                    return (Self.trashing(temp, of: drawnTarget, ExportWords.grainFailed(error.localizedDescription)), nil)
                }
                switch outcome {
                case nil, .written?: break
                case let .untouched(words)?, let .broken(words)?:
                    return (Self.trashing(temp, of: drawnTarget, ExportWords.grainFailed(words)), nil)
                }
            }
            if deep {
                let jpeg: EmbeddedRenderEngine.ExportReply
                do {
                    jpeg = try await engine.export(original, to: target, settings: settings, protect: protect, hold: true, document: document,
                                                   grain: version?.edit.grain, pixels: temp)
                } catch {
                    return (Self.trashing(temp, of: drawnTarget, error.localizedDescription), nil)
                }
                notes += SuperDenoiseExport.trash(temp, of: drawnTarget)
                guard let encoded = jpeg.temp, ExportWriteGuard.isOwnTemp(encoded, of: target) else { return (Self.failure(jpeg, target: target), nil) }
                temp = encoded
                size = (jpeg.width, jpeg.height)
            }
            if credited || shifted,
               let problem = ExportCreditWriter.write(credited ? metadata : .none, captureOffsetMs: shifted ? captureOffsetMs : 0, into: temp) {
                let what = credited ? "The credit" : "Its capture time"
                return (Self.trashing(temp, of: target, "\(what) could not be written: \(problem)."), nil)
            }
            // After the credit, which ImageIO writes into the RGB temp; the conversion carries the file's metadata over.
            if let print, let problem = PrintConversion.convert(temp, to: print.proof) {
                return (Self.trashing(temp, of: target, problem), nil)
            }
            // PLACEHOLDER WORDING: The user to change.
            if finals, let problem = check(temp, size.0, size.1) {
                let kept = expecting == nil ? "no final was written" : "\(target.lastPathComponent) was left as it is"
                return (Self.trashing(temp, of: target, "The new file failed its check (\(problem)), so \(kept)."), nil)
            }
            if finals, let expecting {
                // The swap parks the old final in the render's place, so that place is beside the final, never the temp
                // folder (macOS clears TMPDIR): the render is moved there just before the swap.
                switch ExportWriteGuard.beside(temp, of: target) {
                case let .success(moved): temp = moved
                case let .failure(refusal): return (Self.trashing(temp, of: target, "\(target.lastPathComponent) was left as it is: \(refusal.message)"), nil)
                }
                let replaced = LightCraft.replaceFinal(target, with: temp, expect: FileStamp(size: expecting.size, modified: expecting.modified),
                                                       rename: rename, link: link)
                if replaced.renderStillHere, let words = Self.trash(temp, of: target) { notes.append(words) }
                switch replaced.result {
                case .done: return (notes.isEmpty ? .done : .noted(notes), replaced.written)
                case let .noted(more): return (.noted(notes + more), replaced.written)
                case .failed, .left: return (replaced.result, nil)
                }
            }
            switch ExportWriteGuard.publish(temp, as: target) {
            case let .success(url): written = url
            case let .failure(refusal): return (Self.trashing(temp, of: target, refusal.message), nil)
            }
        } else {
            guard let url = reply.written else { return (Self.failure(reply, target: target), nil) }
            written = url
        }
        if written.lastPathComponent != target.lastPathComponent {
            notes.insert("\(original.lastPathComponent) was exported as \(written.lastPathComponent): \(target.lastPathComponent) was taken", at: 0)
        }
        return (notes.isEmpty ? .done : .noted(notes), written)
    }

    /// Q1c: what a mixed or healed JPEG is drawn on: a 16-bit, uncompressed TIFF of the same size and colour space.
    static func deepSettings(_ settings: ExportSettings) -> ExportSettings {
        ExportSettings(format: .tiff, quality: settings.quality, longEdge: settings.longEdge, colourSpace: settings.colourSpace,
                       bitDepth: 16, compression: .none)
    }

    /// One photo's outcome in a batch.
    struct Outcome: Equatable {
        var original: URL
        var result: ExportResult
    }

    /// Exports each original into `folder` (`<stem>.<ext>`, a taken name numbered), one at a time. Cancelled between
    /// photos: the photo under way finishes, the rest are not started (`notStarted`).
    func exportAll(_ originals: [URL], into folder: URL, metadata: ExportMetadata = .none,
                   cancelled: @Sendable () -> Bool = { Task.isCancelled }) async -> (outcomes: [Outcome], notStarted: Int) {
        var outcomes: [Outcome] = []
        for (at, original) in originals.enumerated() {
            if cancelled() { return (outcomes, originals.count - at) }
            let target = folder.appending(path: ExportFileName.name(of: original, versionName: version?.name, settings: renderSettings))
            outcomes.append(Outcome(original: original, result: await export(original, to: target, expecting: nil, metadata: metadata)))
        }
        return (outcomes, 0)
    }

    static func failure(_ reply: EmbeddedRenderEngine.ExportReply, target: URL) -> ExportResult {
        var words: String
        switch reply.kind {
        case "tooLarge": words = "It is too large to export (\(reply.error ?? "over 64 megapixels"))."
        case "guard": words = "It can't be exported there: \(reply.error ?? "the place is protected")."
        default: words = reply.error ?? "The export failed."
        }
        return trashing(reply.leftover, of: target, words)
    }

    /// Fails with `words`, moving `leftover` to the Trash only when it is the engine's own hidden temp for `target`.
    static func trashing(_ leftover: URL?, of target: URL, _ words: String) -> ExportResult {
        guard let leftover, let more = trash(leftover, of: target) else { return .failed(words) }
        return .failed(words + " " + more)
    }

    /// Moves `leftover` to the Trash when it is the engine's own hidden temp for `target`; the sentence when it can't.
    static func trash(_ leftover: URL, of target: URL) -> String? {
        guard ExportWriteGuard.isOwnTemp(leftover, of: target), FileManager.default.fileExists(atPath: leftover.path) else { return nil }
        do {
            try FileManager.default.trashItem(at: leftover, resultingItemURL: nil)
            return nil
        } catch {
            return "Its unfinished hidden file \(leftover.lastPathComponent) could not be moved to the Trash."
        }
    }
}

/// FIN1: a final is named only once its file is checked: a whole baseline JPEG (from its start marker to its end
/// marker) that ImageIO reads completely, at the size the engine made it, carrying a colour profile (APP2
/// `ICC_PROFILE`), EXIF (APP1 `Exif`) and XMP (APP1, Adobe's XMP header), all of which the engine writes for every
/// export of a photo.
enum FinalCheck {
    static func problem(_ file: URL, width: Int, height: Int) -> String? {
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe), data.count > 4 else { return "it can't be read back" }
        guard data.prefix(2) == Data([0xFF, 0xD8]), data.suffix(2) == Data([0xFF, 0xD9]) else { return "it isn't a whole JPEG" }
        guard let segments = segments(data) else { return "its JPEG markers can't be read" }
        if !segments.contains(where: { $0.marker == 0xE2 && $0.starts("ICC_PROFILE\0") }) { return "it has no colour profile" }
        if !segments.contains(where: { $0.marker == 0xE1 && $0.starts("Exif\0\0") }) { return "it has no EXIF" }
        if !segments.contains(where: { $0.marker == 0xE1 && $0.starts("http://ns.adobe.com/xap/1.0/\0") }) { return "it has no XMP" }
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetStatus(source) == .statusComplete, CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = properties[kCGImagePropertyPixelWidth] as? Int, let h = properties[kCGImagePropertyPixelHeight] as? Int
        else { return "ImageIO can't read it" }
        guard w == width, h == height else { return "it is \(w) x \(h), not \(width) x \(height)" }
        // Drawing it small decodes every scan line.
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary),
              image.width == width, image.height == height,
              let context = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return "it doesn't decode" }
        context.draw(image, in: CGRect(x: 0, y: 0, width: 64, height: 64))
        return nil
    }

    struct Segment {
        var marker: UInt8
        var payload: Data
        func starts(_ text: String) -> Bool { payload.starts(with: Data(text.utf8)) }
    }

    /// The marker segments before the first scan; nil when they run past the end or a marker is not where one must be.
    static func segments(_ data: Data) -> [Segment]? {
        let bytes = [UInt8](data.prefix(min(data.count, 4 << 20)))
        var at = 2
        var out: [Segment] = []
        while at + 1 < bytes.count {
            guard bytes[at] == 0xFF else { return nil }
            let marker = bytes[at + 1]
            if marker == 0xFF { at += 1; continue }
            if marker == 0xDA { return out }
            if (0xD0...0xD7).contains(marker) || marker == 0x01 { at += 2; continue }
            guard at + 3 < bytes.count else { return nil }
            let length = Int(bytes[at + 2]) << 8 | Int(bytes[at + 3])
            guard length >= 2, at + 2 + length <= bytes.count else { return nil }
            out.append(Segment(marker: marker, payload: Data(bytes[(at + 4)..<(at + 2 + length)])))
            at += 2 + length
        }
        return nil
    }
}

/// The Swift half of the export write guard (the engine checks again).
enum ExportWriteGuard {
    /// Why `target` may not be written for `original`, or nil.
    static func problem(target: URL, original: URL, format: ExportSettings.Format, protected: [URL]) -> String? {
        guard target.isFileURL, target.path.hasPrefix("/") else { return "The export needs a full file path." }
        let name = target.lastPathComponent
        if name.hasPrefix(".") { return "\(name) would be a hidden file." }
        guard format.fileExtensions.contains(target.pathExtension.lowercased()) else { return "\(name) does not end in .\(format.fileExtension)." }
        let folder = target.deletingLastPathComponent()
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isFolder), isFolder.boolValue else {
            return "The folder \(folder.path) isn't there."
        }
        // S-T: as asked and as resolved, so a link to a hidden folder (or from one) is caught either way.
        if hidden(folder.standardizedFileURL) || hidden(folder.resolvingSymlinksInPath()) {
            return "\(folder.path) is a hidden folder: an export is never written there."
        }
        if let why = lightroomFolder(folder.resolvingSymlinksInPath().standardizedFileURL) {
            return "\(folder.path) \(why): an export is never written there."
        }
        // The original's own folder is always protected, which also keeps the original and its sidecars out of reach.
        // By identity of the folder and every folder above it (a firmlink, a second mount or another spelling of the
        // same folder is caught), and by text for a protected folder that is not there.
        let resolved = resolve(folder)
        let above = identities(above: folder)
        for outer in protected + [original.deletingLastPathComponent()] {
            if inside(resolved, resolve(outer)) || identity(outer).map({ id in above.contains { $0.isEqual(id) } }) == true {
                return "\(folder.path) holds originals: an export is never written there."
            }
        }
        return nil
    }

    /// `target`, or the first of `stem-2.ext`, `stem-3.ext`, ... with nothing there (not a file, folder or link).
    static func freeTarget(for target: URL) -> URL? {
        candidates(for: target).first { !taken($0) }
    }

    struct Refusal: Error, Equatable {
        var message: String
    }

    /// E1m: gives the held temp `temp` the first free name of `target`, `stem-2.ext`, ..., as the engine's publish does:
    /// a name with anything there is skipped, and one that appears meanwhile is never replaced (RENAME_EXCL).
    static func publish(_ temp: URL, as target: URL) -> Result<URL, Refusal> {
        for candidate in candidates(for: target) where !taken(candidate) {
            if renamex_np(temp.path, candidate.path, UInt32(RENAME_EXCL)) == 0 { return .success(candidate) }
            if errno != EEXIST { return .failure(Refusal(message: "\(candidate.path): \(String(cString: strerror(errno)))")) }
        }
        return .failure(Refusal(message: "No free file name for \(target.lastPathComponent)."))
    }

    /// EXPORT-HIDDEN: the held temp `temp` moved beside `target` under its own hidden temp name (`.<name>.lt-export-...`,
    /// never over a file), for Update finals' swap, which leaves the old final in that place; `temp` itself when it is
    /// already there.
    static func beside(_ temp: URL, of target: URL) -> Result<URL, Refusal> {
        let folder = target.deletingLastPathComponent()
        if resolve(temp.deletingLastPathComponent()) == resolve(folder) { return .success(temp) }
        let moved = folder.appending(path: ".\(target.lastPathComponent).lt-export-\(getpid())-swap-\(UUID().uuidString.prefix(8))")
        guard renamex_np(temp.path, moved.path, UInt32(RENAME_EXCL)) == 0 else {
            return .failure(Refusal(message: "the new file couldn't be moved beside it (\(String(cString: strerror(errno))))"))
        }
        return .success(moved)
    }

    /// Lazy: a caller that stops at the first free name builds only the candidates it looks at.
    private static func candidates(for target: URL) -> some Sequence<URL> {
        let folder = target.deletingLastPathComponent()
        let (stem, ext) = (target.deletingPathExtension().lastPathComponent, target.pathExtension)
        return (1..<10_000).lazy.map { $0 == 1 ? target : folder.appending(path: "\(stem)-\($0).\(ext)") }
    }

    /// A file, folder or link is there (a link is not followed).
    private static func taken(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
    }

    /// Whether `leftover` is the engine's hidden temp for `target` (`.<name>.lt-export-...` in `tempFolder` or beside
    /// it): the only file a failed export may move to the Trash.
    static func isOwnTemp(_ leftover: URL, of target: URL) -> Bool {
        let folder = resolve(leftover.deletingLastPathComponent())
        return (folder == resolve(target.deletingLastPathComponent()) || tempFolder.map(resolve) == folder)
            && leftover.lastPathComponent.hasPrefix(".\(target.lastPathComponent).lt-export-")
    }

    /// EXPORT-HIDDEN: where the engine writes an export's temp (`tempFolder` in engine/src/export.rs), outside any synced
    /// folder: iCloud Drive's File Provider marks a finished file hidden (UF_HIDDEN) when it caught its dot-named temp
    /// in the export's own folder (fileproviderd's log, 2026-12-09). On the same volume as most targets, so the temp is
    /// renamed into place; the engine falls back to beside the target when it is not. nil when it can't be made.
    static let tempFolder: URL? = {
        let folder = FileManager.default.temporaryDirectory.appending(path: "LightTable Export", directoryHint: .isDirectory)
        return (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) == nil ? nil : folder
    }()

    /// Whether the folder or any folder above it has a hidden name (starts with `.`).
    private static func hidden(_ folder: URL) -> Bool {
        folder.pathComponents.contains { $0 != "/" && $0.hasPrefix(".") }
    }

    /// Whether `folder` holds a `.lrcat` file; nil when it can't be listed.
    private static func holdsLightroomFile(_ folder: URL) -> Bool? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return nil }
        return names.contains { $0.lowercased().hasSuffix(".lrcat") }
    }

    /// Why `folder` (resolved) belongs to a Lightroom library, or nil, as the engine's own check: it holds a `.lrcat`
    /// file; it or a folder above it is a `.lrdata`, `.lrcat-data` or `.lrlibrary` folder; or it or a folder above it
    /// is a "Previews" or "Smart Previews" folder next to a `.lrcat` file. Only the folder itself is listed for a
    /// `.lrcat`. A folder that can't be listed is refused, not guessed.
    static func lightroomFolder(_ folder: URL) -> String? {
        switch holdsLightroomFile(folder) {
        case nil: return "can't be listed (checked for a Lightroom library)"
        case true?: return "holds a Lightroom library"
        case false?: break
        }
        var at = folder
        for _ in 0..<folder.pathComponents.count {
            let name = at.lastPathComponent.lowercased()
            if [".lrdata", ".lrcat-data", ".lrlibrary"].contains(where: { name.hasSuffix($0) }) { return "is inside a Lightroom library's own folder" }
            if name.hasSuffix("previews"), at.path != "/" {
                switch holdsLightroomFile(at.deletingLastPathComponent()) {
                case nil: return "is a Previews folder whose folder can't be listed (checked for a Lightroom library)"
                case true?: return "is inside a Lightroom library's previews"
                case false?: break
                }
            }
            if at.path == "/" { break }
            at = at.deletingLastPathComponent()
        }
        return nil
    }

    private static func identity(_ url: URL) -> NSObject? {
        (try? url.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier as? NSObject
    }

    /// The identities of `folder` and each folder above it, up to the root.
    private static func identities(above folder: URL) -> [NSObject] {
        var out: [NSObject] = []
        var at = folder.resolvingSymlinksInPath().standardizedFileURL
        for _ in 0..<at.pathComponents.count {
            if let id = identity(at) { out.append(id) }
            if at.path == "/" { break }
            at = at.deletingLastPathComponent()
        }
        return out
    }

    private static func resolve(_ url: URL) -> [String] {
        url.resolvingSymlinksInPath().standardizedFileURL.pathComponents.filter { $0 != "/" }.map { $0.lowercased() }
    }

    /// By whole components, ignoring case (APFS's default).
    private static func inside(_ folder: [String], _ outer: [String]) -> Bool {
        folder.count >= outer.count && Array(folder.prefix(outer.count)) == outer
    }
}
