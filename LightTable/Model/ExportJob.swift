//
//  ExportJob.swift
//  LightTable
//
//  E2: the model behind the Export sheet. A request (the photos asked for, their persona, the
//  folder the picker starts on, the folders never written into) comes from any of the entry points through one flag on
//  the library (`exportRequest`), so the File menu, the right-click menus and the editor's rail open the same sheet for
//  the same photos. The model turns the sheet's choices into ExportSettings and ExportMetadata, lists what will be made
//  (absolute paths, as ExportWriteGuard.freeTarget would give them), and runs the photos one at a time with progress
//  and a cancel that takes effect between photos. It writes nothing itself: the runner (EmbeddedFinalExporter.exportAll
//  in the app, a fake in tests) does, under E1's write guard. Wording is PLACEHOLDER, all in ExportWords.
//

import Foundation
import ImageIO
import Observation
import LightTableKit

/// The photos asked for, and where they came from.
struct ExportAsk: Equatable, Identifiable {
    /// The originals (or a gallery's photos), in the order they are made.
    var files: [URL]
    /// Persona.id: the credit and the remembered folder belong to it. Nil when the photoshoot's persona is unknown.
    var persona: String?
    /// Where the folder picker starts when nothing is remembered: the photoshoot's Finals folder.
    var startFolder: URL?
    /// Every photoshoot's RAW Workbench Originals folder: never written into.
    var protectedFolders: [URL] = []
    /// SM1: the photoshoot's or the gallery's name, for the subfolder's {album}.
    var album: String?
    /// SP3: Export for Print (a 16-bit TIFF converted to the printer profile) rather than a plain export.
    var forPrint = false
    /// SP3: each original's print layer (SP2, from picks.json), added to its edit only for print.
    var printLayers: [URL: PrintLayer] = [:]
    /// VC1c: each original whose current version is a version 2+, with it: exported with its own edit, named
    /// `<stem>-<name>`, its delivery noting its id. Version 1 originals are not listed.
    var versions: [URL: PhotoVersion] = [:]
    /// EXP-DUPES: each original's versions 2+ in the strip's order. Such an original makes version 1
    /// and every one of these, each its own file (`<stem>`, `<stem>-<name>`), in place of its current version alone.
    var everyVersion: [URL: [PhotoVersion]] = [:]
    /// FV2: the photoshoot's name, put before every file's name; nil for a gallery's photos.
    var shootName: String?
    /// FV2: where the export goes first for a photoshoot with V2 Finals (V2 Finals), ahead of the folder last chosen.
    var finalsDefault: URL?
    /// ALT-EXPORT-TIME: each alternate's place in its photo's stored order (1 first), by version id, for its capture-time
    /// offset; a version not listed counts as 1.
    var alternates: [String: Int] = [:]
    /// LT-EXPORT-ROWS: the photoshoot whose Finals folders a finished export is recorded in (FinalsExportRecord); set
    /// only for a photoshoot's photos, nil for a gallery's.
    var finalsPlace: FinalsPlace?
    /// The photoshoot's folder in the preview cache, for the list's thumbnails; nil for photos of no photoshoot.
    var previews: URL?
    /// QUICK-RAW: a loose RAW's export from its Quick RAW window; the sheet's last choices are kept in preferences.json.
    var quickRaw = false
    var id: [URL] { files }

    /// What the export makes, in order: every version of an original `everyVersion` lists, else its current one.
    var items: [ExportItem] {
        files.flatMap { file -> [ExportItem] in
            guard let all = everyVersion[file], !all.isEmpty else { return [ExportItem(original: file, version: versions[file])] }
            return [ExportItem(original: file, version: nil)] + all.map { ExportItem(original: file, version: $0) }
        }
    }
}

/// One file an export makes: an original as version 1 (`version` nil), or one of its versions 2+.
struct ExportItem: Equatable, Sendable {
    struct Key: Hashable, Sendable {
        var original: URL
        var version: String?
    }

    var original: URL
    var version: PhotoVersion?
    var key: Key { Key(original: original, version: version?.id) }
}

/// PLACEHOLDER WORDING: The user to change. One place, as EditWords is for the editing panel.
enum ExportWords {
    /// FV2: a new final under the photoshoot's name beside the same photo's final under its old name.
    static func oldNameKept(old: String, new: String) -> String {
        "\(new) was made; this photo's earlier final \(old) has the old name, so it was left as it is (nothing was replaced)"
    }
    /// G1d. PLACEHOLDER WORDING.
    static func grainFailed(_ why: String) -> String { "Film Grain could not be added: \(why)." }
    static let menuItem = "Export Photo…"
    static let railHelp = "Export Photo…"
    /// 208-E1: the word under the rail's export icon.
    static let railName = "Export Photo(s)"
    static let title = "Export"
    static let format = "Format"
    static let quality = "Quality"
    static let size = "Size"
    static let fullSize = "Full size"
    static let longEdge = "Longest edge"
    static let pixels = "pixels"
    static let colourSpace = "Colour space"
    static let bitDepth = "Bit depth"
    static let eightBit = "8-bit"
    static let sixteenBit = "16-bit"
    static let credit = "Add artist and copyright"
    static let noCredit = "This persona has none set."
    static let noDestination = "Nowhere chosen yet"
    static let choose = "Choose Folder…"
    static let neverOverwrites = "Never overwrites: a name that exists gets a number."
    static let location = "Location is always left out."
    static let listTitle = "What will be made"
    static let listEmpty = "Choose a folder to see what will be made."
    static let export = "Export"
    static let cancel = "Cancel"
    static let blockedNoDestination = "Export is off: choose a folder to export into."
    static let blockedPending = "Export is off for a moment: the list is being made."
    static let blockedNothing = "Export is off: nothing in the list can be made. Choose another folder."
    static let blockedAllLeftOut = "Export is off: every photo is left out. Tick the ones to export."
    static let blockedAlreadyUsed = "This export has been used. Close this and open Export again to make more."
    /// Neural 3f-A (PLACEHOLDER wording): nothing is exported while any selected photo's heal can't be drawn right.
    static func blockedNeural(_ lines: [String]) -> String {
        "Export is off: nothing is exported until every photo's neural heal is right. " + lines.joined(separator: " ")
    }
    static func neuralLine(_ name: String, _ why: String) -> String { "\(name): \(why)" }
    static func neural(_ block: NeuralExportCheck.Block) -> String {
        switch block {
        case let .stale(count):
            (count == 1 ? "a neural heal was" : "\(count) neural heals were") + " made before later edits. Open it and use Redo fill."
        case let .missing(count):
            (count == 1 ? "a neural heal's saved patch is" : "\(count) neural heals' saved patches are") + " missing, so it would export without that heal."
        case .unreadable: "its neural heals were made by a newer LightTable or can't be read, so they can't be drawn."
        case .constrainedCrop: "it has a neural heal and Constrain Crop is on, which an export can't draw yet. Turn Constrain Crop off."
        case .noFraming: "its crop can't be read, so its neural heal can't be placed."
        case .noState: "its edits can't be read, so its neural heal can't be checked."
        case .sixteenBit: "it has a neural heal, which exports at 8-bit only for now. Choose 8-bit."
        case .wideColour: "it has a neural heal, which exports in sRGB only for now. Choose sRGB."
        case .jpegXL: "it has a neural heal, which a JPEG XL can't carry yet. Choose JPEG, PNG or TIFF."
        }
    }
    static let close = "Close"
    static let cancelling = "Stopping after this photo…"
    static let noEngine = "The editing engine isn't available, so nothing was exported."
    static let notRun = "It was not exported."
    static let pickerMessage = "Choose where the exported photos go"
    static let pickerButton = "Choose"

    static let oneSettingForAll = "One set of export settings applies to every selected photo."
    static func heading(_ count: Int) -> String { count == 1 ? "Export 1 photo" : "Export \(count) photos" }
    static let lowResPNGs = "Also export low-res PNGs"
    static func lowResTooBig(_ bytes: Int) -> String { "its low-res PNG is \(byteSize(bytes)), over 20 MB" }
    // PLACEHOLDER WORDING (EXPORT-SCREEN).
    static let fileSettings = "File settings"
    static let imageSize = "Image size"
    static let metadata = "Metadata"
    static let printing = "Printing"
    static let convertTo = "Convert to"
    static let folder = "Folder"
    static let fileName = "File name"
    /// The folder's last two parts; the whole path is its tooltip.
    static func shortPath(_ folder: URL) -> String { folder.pathComponents.filter { $0 != "/" }.suffix(2).joined(separator: "/") }
    static let width = "Width"
    static let height = "Height"
    static let scale = "Scale"
    static let px = "px"
    static let allPhotos = "All photos"
    static let leftOut = "Left out"
    static let sizeUnknown = "Its size can't be read, so it can't be scaled. Choose full size or a longest edge."
    static let oneSizeForAll = "Photos differ in shape: set a longest edge or a scale."
    static func scaled(_ percent: Int) -> String { percent == 100 ? "100% (full size)" : "\(percent)%" }
    static func pixelSize(_ width: Int, _ height: Int) -> String { "\(width) × \(height)" }
    static func about(_ bytes: Int) -> String { "~" + byteSize(bytes) }
    /// "2 files, about 46 MB, and 2 low-res PNGs."
    static func totals(files: Int, bytes: Int?, lowRes: Bool) -> String {
        let made = count(files, "file") + (bytes.map { ", " + aboutSize($0) } ?? "")
        return made + (lowRes ? (bytes == nil ? " and " : ", and ") + count(files, "low-res PNG") : "") + "."
    }
    static func denoisedFirst(_ count: Int) -> String { count == 1 ? "1 photo will be denoised first." : "\(count) photos will be denoised first." }
    static func exportFiles(_ files: Int) -> String { files == 0 ? export : "Export " + count(files, "file") }
    private static func count(_ count: Int, _ thing: String) -> String { "\(count) \(thing)" + (count == 1 ? "" : "s") }
    static let subfolder = "Subfolder"
    static let subfolderPrompt = "None"
    static let subfolderTokens = "{album} is the photoshoot or gallery, {date} the day taken (2026-12-02), {hour} its hour (14). A / makes a folder inside."
    static func subfolderPreview(_ path: String) -> String { "Goes to " + path }
    static let namePrefix = "Prefix"
    static let nameSuffix = "Suffix"
    static let nameNone = "None"
    static func fileNameExample(_ name: String) -> String { name == " " ? " " : "File name: " + name }
    static let compression = "Compression"
    static let noCompression = "None"
    static let lzw = "LZW"
    static func formatName(_ format: ExportSettings.Format) -> String {
        switch format {
        case .jpeg: "JPEG"
        case .png: "PNG"
        case .tiff: "TIFF"
        case .jxl: "JPEG XL"
        }
    }
    static let noCreditJPEGXL = "A JPEG XL can't carry them yet."
    /// SM1: what EmbeddedFinalExporter says when a JPEG XL would need LightTable to change the file after the engine.
    static let jpegXLHeld = "A JPEG XL can't carry an artist and copyright, neural heals or Neural Denoise yet. Export it as JPEG, PNG or TIFF."
    static func compressionName(_ compression: ExportSettings.Compression) -> String { compression == .lzw ? lzw : noCompression }
    /// PLACEHOLDER: a guess from the picture's size, not a promise.
    static func sizeEstimate(bytes: Int) -> String { "estimate: " + aboutSize(bytes) }
    static func totalEstimate(bytes: Int) -> String { "In all: " + aboutSize(bytes) }
    /// The totals' tooltip, for the formats whose size follows the quality.
    static let estimateBasis = "The size is a guess from each photo's pixels and the quality, at the rate measured on one detailed photo. A smooth photo comes out smaller."
    private static func aboutSize(_ bytes: Int) -> String { "about " + byteSize(bytes) }
    private static func byteSize(_ bytes: Int) -> String {
        let megabytes = Double(bytes) / 1_000_000
        if megabytes < 9.95 { return String(format: "%.1f MB", max(megabytes, 0.1)) }
        return megabytes < 999.5 ? "\(Int(megabytes.rounded())) MB" : String(format: "%.1f GB", megabytes / 1_000)
    }
    /// The size slider (PNG and TIFF): its top, a chosen edge, and the words before any photo's size is known.
    static let sliderFullSize = "full size"
    static func pixelEdge(_ edge: Int) -> String { "\(edge) px" }
    static let sliderWaiting = "Choose a folder to set the size."
    /// After an export: what was really written, read from the files.
    static func writtenSize(_ bytes: Int) -> String { byteSize(bytes) }
    static func colour(_ space: ExportSettings.ColourSpace) -> String {
        switch space {
        case .sRGB: "sRGB"
        case .displayP3: "Display P3"
        case .adobeRGB: "Adobe RGB"
        }
    }
    static func running(_ done: Int, of total: Int) -> String { "Exporting \(done) of \(total)…" }
    // PLACEHOLDER WORDING (DENOISE-EXPORT).
    static let withoutDenoise = "was exported without Neural Denoise"
    static func withoutDenoiseCount(_ count: Int) -> String { "\(count) without Neural Denoise" }
    static func keptOldFinal(_ why: String) -> String { "kept the old final: \(why)" }
    static let jpegXLDenoise = "It has Neural Denoise on, which a JPEG XL can't carry yet. Export it as JPEG, PNG or TIFF, or turn Neural Denoise off."
    static let stoppedDenoising = "It was stopped while denoising, so it was not exported."
    static let denoiseEnded = "denoising was ended by something outside LightTable"
    static func denoising(_ name: String, _ progress: SuperDenoiseProgress?) -> String {
        if progress?.phase == .settingUp { return SuperDenoiseRowState.setupText }
        return "Denoising \(name)…" + (progress?.fraction.map { " \(Int($0 * 100))%" } ?? "")
    }
    static func mayBeTooLarge(_ megapixels: Int) -> String {
        "may be too large to export (about \(megapixels) megapixels; the limit is 64): it will be tried and named if refused"
    }
}

/// The folder last chosen for each persona, in preferences.json (SET1; one UserDefaults key before, imported once):
/// `exportDestinations`, {"<persona id>": "<folder path>"}. The key for no persona is "".
enum ExportDestinations {
    static let key = "exportDestinations"
    /// SP4: Export for Print's own last folder per persona, kept apart from plain exports' by the same rules.
    static let printKey = "printDestinations"

    static func last(for persona: String?, forPrint: Bool = false, in store: PreferencesStore = .shared) -> URL? {
        let key = forPrint ? printKey : key
        guard let path = (store.object(forKey: key) as? [String: Any])?[persona ?? ""] as? String else { return nil }
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    static func remember(_ folder: URL, for persona: String?, forPrint: Bool = false, in store: PreferencesStore = .shared) {
        let key = forPrint ? printKey : key
        // Something else is stored there: it is left as it is, never written over, and nothing is remembered.
        if store.holdsUnreadable(key) { return }
        var all: [String: Any] = [:]
        if let stored = store.object(forKey: key) {
            guard let known = stored as? [String: Any] else { return }
            all = known
        }
        all[persona ?? ""] = folder.path
        store.set(all, forKey: key)
    }
}

/// SM1: the subfolder typed under the export folder, with tokens filled in per photo: {album} (the photoshoot's or the
/// gallery's name), {date} (the day it was taken, 2026-12-02) and {hour} (its hour, 14). A "/" makes a folder inside a
/// folder. Each folder name is made safe for the file system: a token's own "/" or ":" becomes "-", control characters
/// go, spaces and leading dots are trimmed (never a hidden folder), and a name left empty, "." or ".." is dropped, so
/// the subfolder always stays inside the chosen folder. The last one typed is kept in preferences.json
/// (`exportSubfolder`, a string).
enum ExportSubfolder {
    static let key = "exportSubfolder"

    /// When a photo was taken, as its folders name it.
    struct Capture: Equatable, Sendable {
        var day: String
        var hour: String
    }

    /// The folder names under the export folder, in order; empty for no subfolder.
    static func components(_ template: String, album: String?, capture: Capture?) -> [String] {
        func value(_ text: String?) -> String {
            (text ?? "").replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        }
        let filled = template
            .replacingOccurrences(of: "{album}", with: value(album))
            .replacingOccurrences(of: "{date}", with: value(capture?.day))
            .replacingOccurrences(of: "{hour}", with: value(capture?.hour))
        return filled.split(separator: "/", omittingEmptySubsequences: true).compactMap { safeName(String($0)) }
    }

    /// One folder name as the file system takes it, or nil when nothing usable is left.
    static func safeName(_ raw: String) -> String? {
        var name = String(raw.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespaces)
        while name.hasPrefix(".") { name.removeFirst() }
        name = name.trimmingCharacters(in: .whitespaces)
        while name.utf8.count > 255 { name.removeLast() }
        return name.isEmpty ? nil : name
    }

    static func folder(_ base: URL, template: String, album: String?, capture: Capture?) -> URL {
        components(template, album: album, capture: capture).reduce(base) { $0.appending(path: $1, directoryHint: .isDirectory) }
    }

    /// When the photo was taken: its EXIF DateTimeOriginal, else its TIFF DateTime (the camera's own clock, read as it
    /// is), else the file's modification date in this Mac's time zone; nil when none can be read.
    nonisolated static func capture(of url: URL) -> Capture? {
        if let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
           let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
            let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
            for value in [exif[kCGImagePropertyExifDateTimeOriginal], tiff[kCGImagePropertyTIFFDateTime]] {
                if let text = value as? String, let found = capture(exifText: text) { return found }
            }
        }
        guard let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else { return nil }
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour], from: date)
        guard let year = parts.year, let month = parts.month, let day = parts.day, let hour = parts.hour else { return nil }
        return Capture(day: String(format: "%04d-%02d-%02d", year, month, day), hour: String(format: "%02d", hour))
    }

    /// "2026:12:02 14:05:09" (EXIF's form) as a day and an hour.
    static func capture(exifText text: String) -> Capture? {
        let digits = text.split(whereSeparator: { !$0.isNumber }).map(String.init)
        guard digits.count >= 4, digits[0].count == 4, digits[1].count == 2, digits[2].count == 2, digits[3].count == 2,
              Int(digits[0]) ?? 0 > 0 else { return nil }
        return Capture(day: "\(digits[0])-\(digits[1])-\(digits[2])", hour: digits[3])
    }
}

/// One line of "what will be made".
struct ExportPlanLine: Equatable, Identifiable {
    var original: URL
    /// The absolute path that will be made; nil when the photo is refused.
    var target: URL?
    var refusal: String?
    var warning: String?
    /// VC1c: the version 2+ this line makes, nil for version 1.
    var version: PhotoVersion?
    var item: ExportItem { ExportItem(original: original, version: version) }
    var id: ExportItem.Key { item.key }

    var text: String {
        if let target { return target.path + (warning.map { "  (\($0))" } ?? "") }
        return "\(original.lastPathComponent): \(refusal ?? "not exported")"
    }
}

struct ExportSummary: Equatable {
    struct Item: Equatable {
        var name: String
        var words: String
    }

    var exported = 0
    var noted: [Item] = []
    var failed: [Item] = []
    var skipped: [Item] = []
    var notStarted = 0
    /// The bytes of the files really written (read from each target after it is made; 0 when none could be read).
    var bytesWritten = 0

    /// "Exported 5, 140 MB, 1 noted": every file made counts as exported, and a noted one is also counted as noted.
    var line: String {
        var parts = ["Exported \(exported)"]
        if bytesWritten > 0 { parts.append(ExportWords.writtenSize(bytesWritten)) }
        if !noted.isEmpty { parts.append("\(noted.count) noted") }
        if withoutDenoise > 0 { parts.append(ExportWords.withoutDenoiseCount(withoutDenoise)) }
        if !failed.isEmpty { parts.append("\(failed.count) failed") }
        if !skipped.isEmpty { parts.append("\(skipped.count) not allowed") }
        if notStarted > 0 { parts.append("\(notStarted) not started") }
        return parts.joined(separator: ", ")
    }

    /// How many files went out without the Neural Denoise their photo asks for.
    var withoutDenoise: Int { noted.filter { SuperDenoiseExport.isNote($0.words) }.count }

    /// Each photo that needs a word, named once (some words already begin with its name); those without their Neural Denoise first.
    var details: [String] {
        let plain = noted.filter { SuperDenoiseExport.isNote($0.words) }, others = noted.filter { !SuperDenoiseExport.isNote($0.words) }
        return (plain + others + failed + skipped).map { $0.words.hasPrefix($0.name + " ") ? $0.words : "\($0.name): \($0.words)" }
    }
}

@MainActor @Observable
final class ExportSheetModel {
    /// Makes one photo into `folder` and says how it went (EmbeddedFinalExporter.exportAll of one in the app).
    typealias Runner = @Sendable (_ original: URL, _ folder: URL, _ settings: ExportSettings, _ metadata: ExportMetadata,
                                  _ protected: [URL]) async -> ExportResult
    /// Renders one small copy of a photo with these settings somewhere of the app's own and gives its size in bytes
    /// (nil when it could not be made). Used only for the PNG and TIFF size estimate.
    typealias Calibrator = @Sendable (_ original: URL, _ settings: ExportSettings) async -> Int?
    /// SP3: makes one photo for print into `folder` (EmbeddedFinalExporter with a PrintJob in the app).
    typealias PrintRunner = @Sendable (_ original: URL, _ folder: URL, _ settings: ExportSettings, _ metadata: ExportMetadata,
                                       _ protected: [URL], _ job: PrintJob) async -> ExportResult

    enum Phase: Equatable {
        case setting
        case running(done: Int, total: Int)
        case finished(ExportSummary)
    }

    /// The memory guard's frame limit in pixels (the engine refuses past it, per photo).
    static let pixelLimit = 64_000_000

    let request: ExportAsk
    private let preferences: PreferencesStore
    private let runner: Runner
    private let printRunner: PrintRunner
    /// VC1c: makes one version 2+ (its own edit) into `folder`, for print with a job. ALT-EXPORT-TIME: `alternate` is its
    /// place in the photo's stored order (1 first).
    typealias VersionRunner = @Sendable (_ original: URL, _ version: PhotoVersion, _ folder: URL, _ settings: ExportSettings,
                                         _ metadata: ExportMetadata, _ protected: [URL], _ print: PrintJob?, _ alternate: Int) async -> ExportResult
    private let versionRunner: VersionRunner
    /// 208-E6: the photoshoot whose photoshoot.json keeps the last export settings (the sheet passes it; Artemis's exports
    /// and Export for Print do not, so they neither read nor change what the sheet remembers).
    private let photoshoot: URL?
    /// VC1c: a version 2+'s heals checked against its own document.
    private let versionCheck: @Sendable (URL, PhotoVersion) async -> NeuralExportCheck.Verdict
    private let pixels: @Sendable (URL) -> (width: Int, height: Int)?
    private let calibrator: Calibrator
    private let planDelay: Duration
    /// Neural 3f-A: each photo's saved heals against the edits the export renders (NeuralExportCheck.live in the app).
    private let neuralCheck: NeuralExportCheck.Check
    private let captured: @Sendable (URL) -> ExportSubfolder.Capture?
    /// EXP1: a version 1 photo's edit (the sidecar's document), for its crop.
    private let document: @Sendable (URL) -> String?
    /// EXP1: the presets offered (none for print), and the one chosen. Choosing one fills in its settings; its rules are
    /// then checked against the settings as they are.
    private(set) var presets: [ExportPreset]
    var presetID: String? = nil {
        didSet { if presetID != oldValue { applyPreset() } }
    }
    var preset: ExportPreset? { presets.first { $0.id == presetID } }
    /// EXP1: each photo's output before any long edge: its current version's crop (else the sidecar's), else its pixels.
    private(set) var croppedSides: [ExportItem.Key: PixelSize] = [:]
    /// Each listed photo's neural check, read with the list; checked again, fresh, before anything is written.
    private(set) var neuralVerdicts: [ExportItem.Key: NeuralExportCheck.Verdict] = [:]
    private let records: [String: PersonaCredit]
    /// A fixed year (tests) or nil: the year when the export runs, from `now`.
    private let year: Int?
    private let now: @Sendable () -> Date
    /// Whether the persona has a credit at all (the year only fills its text).
    private let creditExists: Bool
    /// LIC4: told once a run ends, with each photo made and its file (never the extra low-res copy), so the delivery
    /// can be noted on its licences (`Library.recordDeliveries` in the app).
    typealias Delivered = @MainActor (_ made: [(file: URL, destination: String, version: String?)], _ forPrint: Bool) async -> Void
    @ObservationIgnored private let delivered: Delivered
    /// LT-EXPORT-ROWS: each file this run made (not print, not the low-res copy) and its finals.json row, taken before
    /// its render; written once the run ends when the destination is in the photoshoot's Finals (and by Artemis's export
    /// over finals after its move). Empty without a photoshoot.
    @ObservationIgnored private(set) var recordable: [URL: FinalRecord] = [:]

    /// SP3: for print, the printer profile, intent and black point compensation (Soft Proof's, kept with it); nil for a
    /// plain export. The format, colour space and bit depth are then fixed (16-bit Adobe RGB TIFF before the conversion).
    var printSettings: SoftProofSettings? {
        didSet {
            guard let printSettings, printSettings != oldValue else { return }
            printProblem = PrintConversion.problem(printSettings)
            saveProof(printSettings)
        }
    }
    /// SP3: why the chosen printer profile can't be printed to (Export stays off), or nil.
    private(set) var printProblem: String?
    /// Keeps a changed print setup as Soft Proof's (SoftProofModel in the app), so the proof and the print agree.
    @ObservationIgnored private let saveProof: (SoftProofSettings) -> Void
    var forPrint: Bool { printSettings != nil }

    var format: ExportSettings.Format = .jpeg {
        didSet {
            bitDepth = Self.sheetBitDepth(for: format)
            compression = .lzw
            refreshPlan()
        }
    }
    /// The depth a format starts at in the sheet: PNG 16-bit (the high-quality PNG), TIFF 16, JPEG 8.
    /// LightTableKit's own default (8 for PNG) is left alone: other callers build ExportSettings without the sheet.
    static func sheetBitDepth(for format: ExportSettings.Format) -> Int { format == .png ? 16 : format.defaultBitDepth }
    var compression: ExportSettings.Compression = .lzw { didSet { calibrate() } }
    /// The sheet offers 50 to 100; the default is 98 (Q1c, his decision 2026-12-03: dithered in
    /// YCbCr at 4:4:4 it bands no more than 100 did, at about two thirds of the size). A value set from outside the
    /// range is brought into it, so the exporter is never given one the slider can't show.
    static let qualityRange = 50.0...100.0
    var quality = Double(ExportSettings.defaultQuality) {
        didSet {
            let kept = min(max(quality.rounded(), Self.qualityRange.lowerBound), Self.qualityRange.upperBound)
            if kept != quality { quality = kept }
        }
    }
    /// Each way of choosing a size ends the one before it, so a scale never outlives a full size or a long edge set after it.
    var fullSize = true { didSet { scale = nil; refreshPlan() } }
    var longEdgeText = "2048" { didSet { scale = nil; refreshPlan() } }
    /// EXPORT-SCREEN: every photo at this percentage of its own size (1 to 99), each given its own long edge; nil for full
    /// size or one long edge. `fullSize` stays true with it, so an older build that reads the kept settings makes nothing small.
    private(set) var scale: Int? { didSet { if scale != oldValue { refreshPlan() } } }
    /// EXPORT-SCREEN: the photos not ticked. They are not made, listed nor numbered.
    private(set) var leftOut: Set<ExportItem.Key> = []
    /// EXPORT-SCREEN: each photo as it comes out at full size, turned and cropped as its edit has it.
    private(set) var frames: [ExportItem.Key: PixelSize] = [:]
    /// EXPORT-SCREEN: the photos whose Neural Denoise file the export has to make first.
    private(set) var denoiseWaiting: Set<ExportItem.Key> = []
    @ObservationIgnored private let shown: @Sendable (URL) -> CGSize?
    @ObservationIgnored private let waitsForDenoise: @Sendable (ExportItem) async -> Bool
    var colourSpace: ExportSettings.ColourSpace = .sRGB
    var bitDepth = 8 { didSet { calibrate() } }
    /// LT-PNG-DITHER: set by export_photos only; the sheet has no switch for it.
    var pngDither = false
    var addCredit: Bool
    /// Off by default: when on, each photo also gets a small PNG copy in the `lowResFolderName` folder of the destination.
    var alsoLowRes = false
    /// SM1: the subfolder under the chosen folder, tokens and all (ExportSubfolder); empty for none.
    var subfolder = "" { didSet { refreshPlan() } }
    /// FNAME1: put before and after every file's name (ExportFileName); the last ones typed are kept.
    var namePrefix = "" { didSet { refreshPlan() } }
    var nameSuffix = "" { didSet { refreshPlan() } }
    /// The long edge of the extra low-res PNG, in pixels (one place to change it).
    static let lowResLongEdge = 3600
    static let lowResFolderName = FinalsExportRecord.lowResFolderName
    /// A low-res PNG over this many bytes is named in the report.
    static let lowResLimitBytes = 20_000_000
    static let lowResSettings = ExportSettings(format: .png, longEdge: lowResLongEdge, colourSpace: .sRGB, bitDepth: 8)
    /// The low-res copy is named as the sheet names the photo's own file (FNAME1).
    static func lowRes(named settings: ExportSettings) -> ExportSettings {
        var low = lowResSettings
        (low.namePrefix, low.nameSuffix) = (settings.namePrefix, settings.nameSuffix)
        return low
    }
    private(set) var destination: URL? { didSet { refreshPlan() } }
    private(set) var plan: [ExportPlanLine] = []
    /// The list is being made (off the main actor, after a short pause for typing); nothing starts until it lands.
    private(set) var planPending = false
    private var began = false
    private(set) var phase: Phase = .setting
    private(set) var cancelling = false
    /// What the photo under way is waiting for ("Denoising IMG_1.CR2… 40%"), nil while it renders.
    private(set) var stage: String?
    @ObservationIgnored private var exportRun: ExportRun?
    /// Where the files made will replace those of the same name once the run ends (Artemis's export over finals).
    @ObservationIgnored var replacesIn: URL?
    @ObservationIgnored private let stop = Stop()
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var planTask: Task<Void, Never>?
    /// Each photo's pixel size, read once (0 by 0: unreadable).
    @ObservationIgnored private var sizes: [URL: PixelSize] = [:]
    /// Measured calibration renders; observed, so an estimate updates when one lands.
    private(set) var calibrations: [CalibrationKey: Calibration] = [:]
    /// Every calibration ever asked for (landed, failed or under way): each is asked once.
    @ObservationIgnored private var calibrationsAsked: Set<CalibrationKey> = []
    /// UR1 #10: a photo's capture time, read once.
    private final class CaptureCache: @unchecked Sendable {
        private let lock = NSLock()
        private var found: [URL: ExportSubfolder.Capture?] = [:]
        func capture(of url: URL, read: (URL) -> ExportSubfolder.Capture?) -> ExportSubfolder.Capture? {
            if let known = lock.withLock({ found[url] }) { return known }
            let value = read(url)
            lock.withLock { found[url] = .some(value) }
            return value
        }
    }
    @ObservationIgnored private let captureCache = CaptureCache()
    @ObservationIgnored private var closed = false
    @ObservationIgnored private var calibrationTasks: [Task<Void, Never>] = []

    init(request: ExportAsk, preferences: PreferencesStore = .shared, records: [String: PersonaCredit]? = nil,
         year: Int? = nil, now: @escaping @Sendable () -> Date = { Date() }, runner: @escaping Runner = ExportSheetModel.liveRunner,
         pixels: @escaping @Sendable (URL) -> (width: Int, height: Int)? = ExportSheetModel.filePixels,
         calibrator: @escaping Calibrator = ExportSheetModel.liveCalibrator,
         planDelay: Duration = .milliseconds(150), neuralCheck: @escaping NeuralExportCheck.Check = NeuralExportCheck.live,
         captured: @escaping @Sendable (URL) -> ExportSubfolder.Capture? = ExportSubfolder.capture(of:),
         proof: SoftProofSettings? = nil, saveProof: @escaping (SoftProofSettings) -> Void = { _ in },
         printRunner: @escaping PrintRunner = ExportSheetModel.livePrintRunner, delivered: @escaping Delivered = { _, _ in },
         versionRunner: @escaping VersionRunner = ExportSheetModel.liveVersionRunner,
         versionCheck: @escaping @Sendable (URL, PhotoVersion) async -> NeuralExportCheck.Verdict = ExportSheetModel.liveVersionCheck,
         presets: [ExportPreset] = [], document: @escaping @Sendable (URL) -> String? = ExportSheetModel.sidecarDocument,
         remembersIn photoshoot: URL? = nil, shown: @escaping @Sendable (URL) -> CGSize? = { FullSizePictures.pixelSize(of: $0) },
         waitsForDenoise: @escaping @Sendable (ExportItem) async -> Bool = ExportSheetModel.liveWaitsForDenoise) {
        self.request = request
        self.shown = shown
        self.waitsForDenoise = waitsForDenoise
        self.photoshoot = request.forPrint ? nil : photoshoot
        self.presets = request.forPrint ? [] : presets
        self.document = document
        self.versionRunner = versionRunner
        self.versionCheck = versionCheck
        self.delivered = delivered
        self.printRunner = printRunner
        self.saveProof = saveProof
        self.neuralCheck = neuralCheck
        self.captured = captured
        self.preferences = preferences
        self.runner = runner
        self.pixels = pixels
        self.calibrator = calibrator
        self.planDelay = planDelay
        self.records = records ?? ExportCredits.records(in: preferences)
        self.year = year
        self.now = now
        creditExists = ExportCredits.metadata(for: request.persona, year: year ?? 2000, in: self.records) != nil
        addCredit = creditExists
        if request.forPrint {
            let proof = proof ?? SoftProofSettings()
            printSettings = proof
            printProblem = PrintConversion.problem(proof)
            format = .tiff
            bitDepth = 16
            colourSpace = .adobeRGB
        }
        // 208-E6: set one by one (a property's own observers do not run in an initializer).
        let remembered = self.photoshoot.flatMap(LastExportSettings.read(in:))
            ?? (request.quickRaw ? LastExportSettings.read(ui: QuickRaw.lastExportSetting, in: preferences) : nil)
        if let last = remembered {
            format = last.format
            quality = Double(min(max(last.quality, Int(Self.qualityRange.lowerBound)), Int(Self.qualityRange.upperBound)))
            fullSize = last.fullSize
            longEdgeText = String(last.longEdge)
            scale = last.scale
            colourSpace = last.colourSpace
            bitDepth = last.bitDepth
            compression = last.compression
            addCredit = last.addCredit && creditExists
            alsoLowRes = last.alsoLowRes
        }
        subfolder = preferences.object(forKey: ExportSubfolder.key) as? String ?? ""
        (namePrefix, nameSuffix) = ExportFileName.last(in: preferences)
        // FV2: a photoshoot with V2 Finals exports there first; a folder remembered before (its old Finals) never wins.
        if let v2 = request.finalsDefault, !request.forPrint, PhotoshootPlan.isFolder(v2) {
            destination = v2
            refreshPlan()
        } else if let last = ExportDestinations.last(for: request.persona, forPrint: request.forPrint, in: preferences) {
            destination = last
            refreshPlan()
        }
    }

    /// SM1: the folder the list's first photo goes into, the subfolder filled in for it; nil with no subfolder typed or
    /// before the list is made.
    var subfolderPreview: String? {
        guard !subfolder.trimmingCharacters(in: .whitespaces).isEmpty, !planPending,
              let folder = plan.first(where: { $0.target != nil })?.target?.deletingLastPathComponent() else { return nil }
        return ExportWords.subfolderPreview(folder.path)
    }

    /// The credit for the year it is now (or the fixed one), so a sheet left open over New Year credits the new year.
    private var credit: ExportMetadata? {
        ExportCredits.metadata(for: request.persona, year: year ?? Calendar.current.component(.year, from: now()), in: records)
    }

    // MARK: What the choices come to

    /// SM1: never for a JPEG XL, which LightTable can't write a credit into (ExportCreditWriter uses ImageIO).
    var creditAvailable: Bool { creditExists && format != .jxl }
    /// The line under the credit box: blank when it applies, else why not.
    var creditNote: String {
        if creditAvailable { return " " }
        return creditExists ? ExportWords.noCreditJPEGXL : ExportWords.noCredit
    }
    var qualityEnabled: Bool { format == .jpeg || format == .jxl }
    var compressionEnabled: Bool { format == .tiff }
    var sixteenBitEnabled: Bool { format == .png || format == .tiff || format == .jxl }
    var longEdge: Int? { fullSize ? nil : Int(longEdgeText.trimmingCharacters(in: .whitespaces)) ?? 0 }

    var settings: ExportSettings {
        ExportSettings(format: format, quality: Int(quality.rounded()), longEdge: longEdge, colourSpace: colourSpace, bitDepth: bitDepth,
                       compression: compression, namePrefix: namePrefix, nameSuffix: nameSuffix, pngDither: pngDither)
    }

    /// FNAME1: the first photo's file name as it will be made, a space when there is none (the line keeps its height).
    var fileNameExample: String {
        let first = kept.first
        return ExportFileName.example(original: first?.original, versionName: first?.version?.name, settings: settings,
                                      shoot: request.shootName) ?? " "
    }

    // MARK: Size estimates (from the pixel sizes the list already holds; nothing is read or rendered here)

    /// Bytes per output pixel, measured on a real photo (slice 2, re-measured on LightCraft 0.22.0 in ENG1; a developed
    /// 21 MP CR2 through `app.export`). Content moves these a lot (a clean, smooth photo is smaller, a grainy one
    /// larger), so the sheet says "about". An uncompressed TIFF is exact apart from its header.
    static func bytesPerPixel(format: ExportSettings.Format, bitDepth: Int, compression: ExportSettings.Compression, quality: Double) -> Double {
        switch (format, bitDepth == 16) {
        case (.tiff, _) where compression == .none: return bitDepth == 16 ? 6 : 3
        case (.tiff, false): return 1.95
        case (.tiff, true): return 6.77
        case (.png, false): return 1.61
        case (.png, true): return 5.02
        case (.jpeg, _): return jpegBytesPerPixel(quality: quality)
        // SM1: NOT measured yet; JPEG's curve at about four fifths (JPEG XL is usually smaller at the same quality).
        case (.jxl, false): return jpegBytesPerPixel(quality: quality) * 0.8
        case (.jxl, true): return jpegBytesPerPixel(quality: quality) * 1.6
        }
    }

    /// The real photo's JPEG sizes at the measured qualities, joined in log space between them.
    private static let jpegCurve: [(quality: Double, bytesPerPixel: Double)] =
        [(50, 0.0497), (70, 0.0859), (85, 0.172), (95, 0.398), (100, 1.130)]

    static func jpegBytesPerPixel(quality: Double) -> Double {
        let q = min(max(quality, qualityRange.lowerBound), qualityRange.upperBound)
        for (low, high) in zip(jpegCurve, jpegCurve.dropFirst()) where q <= high.quality {
            let t = (q - low.quality) / (high.quality - low.quality)
            return exp(log(low.bytesPerPixel) + t * (log(high.bytesPerPixel) - log(low.bytesPerPixel)))
        }
        return jpegCurve[jpegCurve.count - 1].bytesPerPixel
    }

    /// The pixels a photo's file is made from: its crop's as shown (`frames`: a file's header gives a portrait photo's sides
    /// unturned), else the crop's by the header, else the whole photo's.
    private func madeFrom(_ key: ExportItem.Key) -> PixelSize? { frames[key] ?? croppedSides[key] ?? sizes[key.original] }

    /// About how large the file a line will make is, or nil when the photo's pixel size is not known. For PNG and TIFF,
    /// once that photo's calibration render has been measured, its size scaled by pixel count; until then (or when it
    /// failed) the table above.
    func estimatedBytes(for line: ExportPlanLine) -> Int? {
        // SP3: none for print, whose file's size is set by the printer profile's channels, not the render's.
        guard !forPrint, line.target != nil, let size = madeFrom(line.id), size.width > 0, size.height > 0 else { return nil }
        let pixels = Self.outputPixels(size, longEdge: scale.map { Self.scaledEdge(size, percent: $0) } ?? longEdge)
        if sliderEnabled, let calibration = calibrations[calibrationKey(line.original)], calibration.pixels > 0 {
            let growth = Self.sizeGrowth(format: format, bitDepth: bitDepth)
            return Int((Double(calibration.bytes) * pow(pixels / calibration.pixels, growth)).rounded())
        }
        return Int(pixels * Self.bytesPerPixel(format: format, bitDepth: bitDepth, compression: compression, quality: quality))
    }

    // MARK: The size slider (PNG and TIFF): the long edge from full size down to a floor, shown in
    // pixels with an estimate beside it. Nothing is made smaller unless chosen; JPEG keeps its own size controls.

    static let smallestLongEdge = 1000
    var sliderEnabled: Bool { format == .png || format == .tiff }

    /// The long edge of the largest photo in the list whose size is known; nil when none is.
    var largestLongEdge: Int? {
        runnable.compactMap { sizes[$0.original] }.map { max($0.width, $0.height) }.filter { $0 > 0 }.max()
    }

    /// From the floor up to the largest photo's own long edge; nil when no size is known or no photo is above the floor.
    var longEdgeRange: ClosedRange<Int>? {
        guard let top = largestLongEdge, top > Self.smallestLongEdge else { return nil }
        return Self.smallestLongEdge...top
    }

    /// The slider's value, kept in step with `fullSize` and `longEdgeText` (so the settings API is unchanged): the top is full size.
    var sliderEdge: Double {
        get {
            guard let range = longEdgeRange else { return 0 }
            if let scale { return min(max(Double(range.upperBound * scale) / 100, Double(range.lowerBound)), Double(range.upperBound)) }
            guard !fullSize, let edge = longEdge, edge > 0 else { return Double(range.upperBound) }
            return Double(min(max(edge, range.lowerBound), range.upperBound))
        }
        set {
            guard let range = longEdgeRange else { return }
            let edge = max(Int((newValue / 10).rounded()) * 10, range.lowerBound)
            if edge >= range.upperBound {
                if !fullSize || scale != nil { fullSize = true }
                return
            }
            let text = String(edge)
            if longEdgeText != text { longEdgeText = text }
            if fullSize { fullSize = false }
        }
    }

    /// "full size" at the top, else "3000 px".
    var sliderWords: String {
        guard let range = longEdgeRange, Int(sliderEdge) < range.upperBound else { return ExportWords.sliderFullSize }
        return ExportWords.pixelEdge(Int(sliderEdge))
    }

    /// In place of the slider when it has no range: waiting for the list, or every photo already at or below the floor.
    var sliderNote: String { largestLongEdge == nil ? ExportWords.sliderWaiting : ExportWords.sliderFullSize }

    /// Beside the slider: the largest photo's estimate and, for a batch, the total.
    var sliderEstimate: String? {
        let largest = runnable.max { Self.longSide(sizes[$0.original]) < Self.longSide(sizes[$1.original]) }
        guard let one = largest.flatMap({ sizeEstimate(for: $0) }) else { return nil }
        guard runnable.count > 1, let total = totalEstimate else { return one }
        return one + "  " + total
    }

    // MARK: Ticks (EXPORT-SCREEN)

    /// What the export makes, less the photos left out.
    var kept: [ExportItem] { request.items.filter { !leftOut.contains($0.key) } }

    func setKept(_ on: Bool, _ items: [ExportItem]) {
        guard phase == .setting, !began else { return }
        let keys = Set(items.map(\.key))
        let next = on ? leftOut.subtracting(keys) : leftOut.union(keys)
        guard next != leftOut else { return }
        leftOut = next
        refreshPlan()
    }

    /// How many RAWs are denoised before they can be made (one file for all of a photo's versions).
    var denoisedFirst: Int {
        format == .jxl ? 0 : Set(runnable.filter { denoiseWaiting.contains($0.id) }.map(\.original)).count
    }

    // MARK: Width, height and scale, tied (EXPORT-SCREEN)

    enum Side { case width, height }

    /// The one photo a width or a height is for: with several, their shapes differ, so they share a long edge or a scale.
    var sizedItem: ExportItem? {
        let items = kept
        return items.count == 1 ? items[0] : nil
    }

    /// The pixels a photo comes out at with the size chosen; nil while its own size is not known or the size can't be read.
    func outputSize(of key: ExportItem.Key) -> PixelSize? {
        guard let frame = frames[key] else { return nil }
        guard let edge = ownLongEdge(for: key) else { return frame }
        guard edge > 0 else { return nil }
        let long = max(frame.width, frame.height)
        guard edge < long else { return frame }
        let shrink = Double(edge) / Double(long)
        return PixelSize(width: max(1, Int((Double(frame.width) * shrink).rounded())), height: max(1, Int((Double(frame.height) * shrink).rounded())))
    }

    /// A width or height typed for the one photo: its long edge, keeping its shape. At or past its own size it is full
    /// size (nothing is enlarged); text that is no number stops the export, as an unreadable long edge does.
    func setSide(_ side: Side, _ text: String) {
        guard let item = sizedItem, let frame = frames[item.key] else { return }
        guard let asked = Int(text.trimmingCharacters(in: .whitespaces)), asked > 0 else { return setLongEdge("") }
        let own = side == .width ? frame.width : frame.height
        if asked >= own { return setScale(100) }
        setLongEdge(String(Int((Double(asked) * Double(max(frame.width, frame.height)) / Double(own)).rounded())))
    }

    func setLongEdge(_ text: String) {
        if fullSize { fullSize = false }
        longEdgeText = text
    }

    func setScale(_ percent: Int) {
        fullSize = true
        if percent < 100 { scale = max(percent, 1) }
    }

    /// The scale the size chosen comes to; nil when several photos share a long edge or nothing is known.
    var shownScale: Int? {
        if let scale { return scale }
        if fullSize { return 100 }
        guard let key = sizedItem?.key, let frame = frames[key], let out = outputSize(of: key) else { return nil }
        return Int((100 * Double(max(out.width, out.height)) / Double(max(frame.width, frame.height))).rounded())
    }

    /// What the long edge field shows: the one typed, else the one photo's own; empty when several photos have none in common.
    var shownLongEdge: String {
        if !fullSize { return longEdgeText }
        return sizedItem.flatMap { outputSize(of: $0.key) }.map { String(max($0.width, $0.height)) } ?? ""
    }

    /// How many files the export makes, the low-res copies counted.
    var fileCount: Int { runnable.count * (makesLowRes ? 2 : 1) }
    var makesLowRes: Bool { alsoLowRes && !forPrint }

    /// The long edge one photo is made at: the one typed, or its own share of itself with a scale.
    private func ownLongEdge(for key: ExportItem.Key) -> Int? {
        guard let scale else { return longEdge }
        return frames[key].map { Self.scaledEdge($0, percent: scale) }
    }

    /// The settings one photo is made with: `settings`, with its own long edge when a scale is chosen.
    private func ownSettings(for key: ExportItem.Key) -> ExportSettings {
        var own = settings
        own.longEdge = ownLongEdge(for: key)
        return own
    }

    nonisolated static func scaledEdge(_ size: PixelSize, percent: Int) -> Int {
        max(1, Int((Double(max(size.width, size.height) * percent) / 100).rounded()))
    }

    /// Reads what the sheet shows of each photo before a folder is chosen: its size and whether it is denoised first.
    func readPhotos() async {
        let (shown, pixels, document, waits) = (shown, pixels, document, waitsForDenoise)
        for item in request.items {
            if Task.isCancelled || closed { return }
            let known = frames
            let (found, waiting) = await Task.detached(priority: .userInitiated) {
                (Self.frames([item], shown: shown, pixels: pixels, document: document, known: known), await waits(item))
            }.value
            frames.merge(found) { _, new in new }
            if waiting { denoiseWaiting.insert(item.key) }
        }
    }

    private nonisolated static func frames(_ items: [ExportItem], shown: (URL) -> CGSize?, pixels: (URL) -> (width: Int, height: Int)?,
                                           document: (URL) -> String?, known: [ExportItem.Key: PixelSize]) -> [ExportItem.Key: PixelSize] {
        var out: [ExportItem.Key: PixelSize] = [:]
        for item in items {
            if let kept = known[item.key] { out[item.key] = kept; continue }
            guard let source = shown(item.original) ?? pixels(item.original).map({ CGSize(width: $0.width, height: $0.height) }),
                  source.width >= 1, source.height >= 1 else { continue }
            let geometry = (item.version?.edit.document ?? document(item.original)).flatMap { EditGeometry(settings: $0, source: source) }
            let size = geometry?.cropInStraightened.size ?? source
            out[item.key] = PixelSize(width: max(1, Int(size.width.rounded())), height: max(1, Int(size.height.rounded())))
        }
        return out
    }

    static let liveWaitsForDenoise: @Sendable (ExportItem) async -> Bool = { item in
        if case .make = await SuperDenoiseExportPlan.live(item) { return true }
        return false
    }

    private nonisolated static func longSide(_ size: PixelSize?) -> Int { size.map { max($0.width, $0.height) } ?? 0 }

    // MARK: Calibration (the PNG and TIFF estimate)

    /// The calibration render's long edge as a share of the photo's. Measured 2026-11-28 with lightcraft-cli on the
    /// 5760 x 3840 CR2, unedited, scaling by pixel count: from one third (1900 px) 16-bit came within 3.4 percent at 3600 px
    /// and 6.2 percent at full size, the closest of the small sizes tried (1200 px: 5.5 and 8.2). 8-bit is NOT that close:
    /// it UNDER-estimates by about 12 percent at 3600 px and 24 percent at full size (its bytes per pixel grow with size),
    /// so the sheet always says "about" and the report afterwards gives the real size.
    static let calibrationShare = 1.0 / 3.0

    /// PNG bytes grow slightly faster than the pixel count. Measured 2026-11-28 with lightcraft-cli on one unedited CR2
    /// (5760 x 3840), between a third of full size and full size: bytes follow pixels^1.03 at 16-bit and about
    /// pixels^1.10 at 8-bit. Scaling by plain pixel count ran 3 to 24 percent LOW, the unsafe side (the real file came
    /// out larger than the sheet said). One photo only, so the sheet still says "about"; TIFF is not measured (1.0).
    static func sizeGrowth(format: ExportSettings.Format, bitDepth: Int) -> Double {
        guard format == .png else { return 1.0 }
        return bitDepth == 16 ? 1.03 : 1.10
    }

    struct CalibrationKey: Hashable, Sendable {
        var original: URL
        var format: ExportSettings.Format
        var bitDepth: Int
        var compression: ExportSettings.Compression
    }

    /// One measured render: its pixel count and its size in bytes.
    struct Calibration: Equatable, Sendable {
        var pixels: Double
        var bytes: Int
    }

    private func calibrationKey(_ original: URL) -> CalibrationKey {
        CalibrationKey(original: original, format: format, bitDepth: bitDepth, compression: compression)
    }

    nonisolated static func calibrationEdge(_ size: PixelSize) -> Int {
        max(1, Int((Double(max(size.width, size.height)) * calibrationShare).rounded()))
    }

    /// The pixels a photo comes out at for a long edge (never larger than the photo itself).
    nonisolated static func outputPixels(_ size: PixelSize, longEdge: Int?) -> Double {
        var (width, height) = (Double(size.width), Double(size.height))
        if let edge = longEdge, edge > 0, Double(edge) < max(width, height) {
            let scale = Double(edge) / max(width, height)
            (width, height) = ((width * scale).rounded(), (height * scale).rounded())
        }
        return width * height
    }

    /// Asks once for each photo's calibration at the current format and depth, one render at a time (largest photo
    /// first) and never on the main actor's time; the sheet never waits for it.
    private func calibrate() {
        guard sliderEnabled, !forPrint, phase == .setting, !closed else { return }
        let wanted = runnable.compactMap { line -> (key: CalibrationKey, size: PixelSize)? in
            // The render is version 1's, whichever version the line makes.
            guard let size = madeFrom(ExportItem(original: line.original, version: nil).key), size.width > 0, size.height > 0 else { return nil }
            let key = calibrationKey(line.original)
            return calibrationsAsked.contains(key) ? nil : (key, size)
        }.sorted { Self.longSide($0.size) > Self.longSide($1.size) }
        guard !wanted.isEmpty else { return }
        calibrationsAsked.formUnion(wanted.map(\.key))
        let (calibrator, colourSpace, previous) = (calibrator, colourSpace, calibrationTasks.last)
        calibrationTasks.append(Task { [weak self] in
            await previous?.value
            for (key, size) in wanted {
                if Task.isCancelled || self == nil { return }
                let edge = Self.calibrationEdge(size)
                let asked = ExportSettings(format: key.format, quality: 100, longEdge: edge, colourSpace: colourSpace,
                                           bitDepth: key.bitDepth, compression: key.compression)
                guard let bytes = await calibrator(key.original, asked), bytes > 0 else { continue }
                // Asked again: its size as shown may have been read meanwhile.
                let shown = self?.madeFrom(ExportItem(original: key.original, version: nil).key) ?? size
                self?.calibrations[key] = Calibration(pixels: Self.outputPixels(shown, longEdge: edge), bytes: bytes)
            }
        })
    }

    /// The sheet is closing: no calibration render or list-making outlives it.
    func close() {
        closed = true
        planTask?.cancel()
        calibrationTasks.forEach { $0.cancel() }
    }

    /// Waits for every calibration asked for so far (tests; the sheet never waits).
    func calibrated() async {
        for task in calibrationTasks { await task.value }
    }

    func sizeEstimate(for line: ExportPlanLine) -> String? { estimatedBytes(for: line).map(ExportWords.sizeEstimate(bytes:)) }

    /// The sum of every estimate in the list, or nil when none is known; a photo of unknown size is left out.
    var totalEstimatedBytes: Int? {
        let known = runnable.compactMap(estimatedBytes(for:))
        return known.isEmpty ? nil : known.reduce(0, +)
    }

    var totalEstimate: String? { totalEstimatedBytes.map(ExportWords.totalEstimate(bytes:)) }

    /// The credit to write: only when asked for and the persona has one.
    var metadata: ExportMetadata { addCredit && creditAvailable ? credit ?? .none : .none }

    var problem: String? { settings.problem }
    var runnable: [ExportPlanLine] { plan.filter { $0.target != nil } }
    /// The one plain line saying why Export is off, or nil when it can start.
    var startBlocker: String? {
        if phase != .setting || began { return ExportWords.blockedAlreadyUsed }
        if destination == nil { return ExportWords.blockedNoDestination }
        if let problem { return problem }
        if let printProblem { return printProblem }
        if kept.isEmpty, !request.items.isEmpty { return ExportWords.blockedAllLeftOut }
        if planPending { return ExportWords.blockedPending }
        if runnable.isEmpty { return ExportWords.blockedNothing }
        if presetBlocks, let presetLine { return presetLine }
        let neural = blocked(runnable, verdicts: neuralVerdicts)
        if !neural.isEmpty { return ExportWords.blockedNeural(neural.map { ExportWords.neuralLine($0.name, $0.words) }) }
        return nil
    }
    /// The lines whose heals stop the export, each named, in list order: each version by its own verdict.
    private func blocked(_ lines: [ExportPlanLine], verdicts: [ExportItem.Key: NeuralExportCheck.Verdict]) -> [ExportSummary.Item] {
        lines.flatMap { line in
            NeuralExportCheck.blocked([line.original], verdicts: [line.original: verdicts[line.id] ?? .none], settings: settings, forPrint: forPrint)
        }
    }

    var canStart: Bool { startBlocker == nil }
    var running: Bool { if case .running = phase { true } else { false } }
    /// LT-PHOTOSHOOT-RENAME: every sheet that began an export, held weakly, so a rename can refuse while one of its
    /// photoshoot's exports runs.
    static let begun = NSHashTable<ExportSheetModel>.weakObjects()
    static func running(shoot name: String) -> Bool { begun.allObjects.contains { $0.running && $0.request.shootName == name } }

    // MARK: Presets (EXP1)

    private func applyPreset() {
        guard let target = preset?.target, !forPrint else { return }
        format = target.format
        quality = Double(target.quality)
        colourSpace = target.colourSpace
        bitDepth = target.bitDepth
        fullSize = target.longEdge == nil
        if let edge = target.longEdge { longEdgeText = String(edge) }
        addCredit = target.credit && creditAvailable
    }

    /// A line's output sides with the settings as they are now; nil when not known.
    func outputSides(for line: ExportPlanLine) -> (long: Int, short: Int)? {
        guard let size = croppedSides[line.id], size.width > 0 else { return nil }
        return VersionSizeRule.scaled(long: CGFloat(size.width), short: CGFloat(size.height), export: ownSettings(for: line.id))
    }

    /// What a line falls short of under the chosen preset (none without one).
    func unmet(for line: ExportPlanLine) -> [ExportRequirementCheck.Unmet] {
        guard let target = preset?.target, line.target != nil else { return [] }
        return ExportRequirementCheck.unmet(target, sides: outputSides(for: line), bytes: estimatedBytes(for: line))
    }

    /// A preset edited from the sheet: replaced in the list, and filled in again when it is the one chosen.
    func replacePreset(_ edited: ExportPreset) {
        guard let at = presets.firstIndex(where: { $0.id == edited.id }) else { return }
        presets[at] = edited
        if presetID == edited.id { applyPreset() }
    }

    /// Whether any photo falls short of the chosen preset.
    var presetUnmet: Bool { !planPending && runnable.contains { !unmet(for: $0).isEmpty } }

    /// Whether the chosen preset stops the export: a blocking preset with a size rule unmet by any photo.
    var presetBlocks: Bool {
        guard let target = preset?.target, !planPending else { return false }
        return runnable.contains { ExportRequirementCheck.blocks(unmet(for: $0), target: target) }
    }

    /// The preset's one line, shown in the footer: the first photo short of the preset's rules (and how many more), or that all meet
    /// them; nil without a preset or before the list is made.
    var presetLine: String? {
        guard let preset, !planPending, !runnable.isEmpty else { return nil }
        let short = runnable.compactMap { line -> (ExportPlanLine, [ExportRequirementCheck.Unmet])? in
            let unmet = unmet(for: line)
            return unmet.isEmpty ? nil : (line, unmet)
        }
        guard let (first, unmet) = short.first else { return ExportPresetWords.meets(preset.name) }
        let name = first.target?.lastPathComponent ?? first.original.lastPathComponent
        return ExportPresetWords.line(preset.name, photo: name, unmet: unmet, others: short.count - 1, blocks: presetBlocks)
    }

    /// The footer's words before an export: why Export is off, then the preset's line, which is never said twice.
    var settingRemark: String? {
        guard let startBlocker else { return presetLine }
        guard presetUnmet, let presetLine, presetLine != startBlocker else { return startBlocker }
        return startBlocker + "\n" + presetLine
    }

    /// After a photo is made: why its file is over the preset's largest size, or nil.
    private func writtenOverLimit(_ target: URL?) -> String? {
        guard let preset, let max = preset.target.maxMegabytes else { return nil }
        let bytes = Self.fileBytes(target)
        return Double(bytes) > max * 1_000_000 ? ExportPresetWords.writtenTooLarge(preset.name, bytes: bytes, max: max) : nil
    }

    /// Each photo's sides before the long edge, from its version's or its sidecar's crop on its pixel size (the file's
    /// own sides when the edit can't be read).
    private nonisolated static func croppedSides(_ items: [ExportItem], sizes: [URL: PixelSize], document: @Sendable (URL) -> String?,
                                                 known: [ExportItem.Key: PixelSize]) -> [ExportItem.Key: PixelSize] {
        var out: [ExportItem.Key: PixelSize] = [:]
        for item in items {
            if let kept = known[item.key] { out[item.key] = kept; continue }
            guard let size = sizes[item.original], size.width > 0, size.height > 0 else { continue }
            let source = CGSize(width: size.width, height: size.height)
            let text = item.version?.edit.document ?? document(item.original)
            if let text, let sides = VersionSizeRule.sides(document: text, source: source) {
                out[item.key] = PixelSize(width: sides.long, height: sides.short)
            } else {
                out[item.key] = PixelSize(width: max(size.width, size.height), height: min(size.width, size.height))
            }
        }
        return out
    }

    /// A version 1 photo's edit: its sidecar's LightTable document, or nil.
    static let sidecarDocument: @Sendable (URL) -> String? = { original in
        LightCraft.sidecar(of: original).flatMap { SidecarReader.read($0)?.lcSettings }
    }

    // MARK: Destination

    /// Where the folder picker opens: the folder last chosen for this persona if it is still there, else the Finals folder.
    var pickerStart: URL? {
        if let v2 = request.finalsDefault, !forPrint { return v2 }
        return ExportDestinations.last(for: request.persona, forPrint: forPrint, in: preferences) ?? request.startFolder
    }

    func chooseDestination(_ folder: URL) {
        destination = folder
        ExportDestinations.remember(folder, for: request.persona, forPrint: forPrint, in: preferences)
    }

    // MARK: The list

    struct PixelSize: Equatable, Sendable {
        var width: Int
        var height: Int
    }

    /// Makes the list again, off the main actor and after a short pause for typing; until it lands nothing starts.
    private func refreshPlan() {
        planTask?.cancel()
        guard let folder = destination else { plan = []; planPending = false; return }
        planPending = true
        let (settings, items, protected, pixels, known, delay) = (settings, kept, request.protectedFolders, pixels, sizes, planDelay)
        let (scale, shown, knownFrames) = (scale, shown, frames)
        let (template, album, captured, document, knownSides) = (subfolder, request.album, captured, document, croppedSides)
        let shoot = request.shootName
        let (check, checked) = (lineCheck, neuralVerdicts)
        // EXIF dates are read only when the template names them, and once per photo for the sheet's life.
        let usesCapture = template.contains("{date}") || template.contains("{hour}")
        let dates = captureCache
        planTask = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            if Task.isCancelled { return }
            let made = await Task.detached(priority: .userInitiated) {
                // Read here only for a scale, which gives each photo its own long edge.
                let frames = scale == nil ? [:] : Self.frames(items, shown: shown, pixels: pixels, document: document, known: knownFrames)
                let plan = Self.makePlan(items, into: folder, settings: settings, scale: scale, frames: frames, protected: protected, pixels: pixels, known: known, shoot: shoot,
                                         subfolder: { original in ExportSubfolder.folder(folder, template: template, album: album, capture: usesCapture ? dates.capture(of: original, read: captured) : nil) })
                // Version 1's too: it is the one the size estimate is measured on.
                let sided = items + items.filter { $0.version != nil }.map { ExportItem(original: $0.original, version: nil) }
                return (plan, Self.croppedSides(sided, sizes: plan.sizes, document: document, known: knownSides), frames)
            }.value
            var verdicts = checked
            for line in made.0.lines where line.target != nil && verdicts[line.id] == nil {
                if Task.isCancelled { break }
                verdicts[line.id] = await check(line.item)
            }
            guard let self else { return }
            // What a superseded list found (each photo's size and verdict) is kept for the next one.
            neuralVerdicts = verdicts
            sizes = made.0.sizes
            if !made.2.isEmpty { frames.merge(made.2) { _, new in new } }
            guard !Task.isCancelled else { return }
            croppedSides = made.1
            plan = made.0.lines
            planPending = false
            calibrate()
        }
    }

    /// Waits for the list to be made (the sheet never needs to: the Export button is off meanwhile).
    func settled() async { await planTask?.value }

    /// `subfolder` gives each photo's folder (SM1): the chosen folder, or a folder inside it that may not be made yet. The
    /// guard is asked about the deepest folder of that path that is there now (a folder made later is inside it, and the
    /// run asks the guard again once it is made).
    private nonisolated static func makePlan(_ items: [ExportItem], into base: URL, settings: ExportSettings, scale: Int?,
                                             frames: [ExportItem.Key: PixelSize], protected: [URL],
                                             pixels: @Sendable (URL) -> (width: Int, height: Int)?, known: [URL: PixelSize],
                                             shoot: String? = nil, subfolder: (URL) -> URL)
        -> (lines: [ExportPlanLine], sizes: [URL: PixelSize]) {
        var sizes = known
        var claimed: Set<String> = []
        let lines = items.map { item -> ExportPlanLine in
            let (original, version) = (item.original, item.version)
            let folder = subfolder(original)
            let name = ExportFileName.name(of: original, versionName: version?.name, settings: settings, shoot: shoot)
            let wanted = folder.appending(path: name)
            let checked = existingFolder(folder, within: base).appending(path: name)
            if let refusal = ExportWriteGuard.problem(target: checked, original: original, format: settings.format, protected: protected) {
                return ExportPlanLine(original: original, target: nil, refusal: refusal, version: version)
            }
            var own = settings
            if let scale {
                guard let frame = frames[item.key] else {
                    return ExportPlanLine(original: original, target: nil, refusal: ExportWords.sizeUnknown, version: version)
                }
                own.longEdge = scaledEdge(frame, percent: scale)
            }
            var target = ExportWriteGuard.freeTarget(for: wanted)
            var number = 2
            // Two photos of one name in a batch: the second is numbered, as the run will number it (names compare
            // without regard to case, as the file system does).
            while let candidate = target, claimed.contains(candidate.path.lowercased()), number < 10_000 {
                let stem = wanted.deletingPathExtension().lastPathComponent
                target = ExportWriteGuard.freeTarget(for: folder.appending(path: "\(stem)-\(number).\(settings.format.fileExtension)"))
                number += 1
            }
            guard let target else { return ExportPlanLine(original: original, target: nil, refusal: "no free name was found", version: version) }
            claimed.insert(target.path.lowercased())
            if sizes[original] == nil { sizes[original] = pixels(original).map { PixelSize(width: $0.width, height: $0.height) } ?? PixelSize(width: 0, height: 0) }
            return ExportPlanLine(original: original, target: target, refusal: nil, warning: warning(sizes[original], settings: own), version: version)
        }
        return (lines, sizes)
    }

    /// `folder`, or the deepest folder above it (never above `base`) that is there now.
    nonisolated static func existingFolder(_ folder: URL, within base: URL) -> URL {
        var at = folder
        while at.path.count > base.path.count, !FileManager.default.fileExists(atPath: at.path) { at = at.deletingLastPathComponent() }
        return at
    }

    private nonisolated static func warning(_ size: PixelSize?, settings: ExportSettings) -> String? {
        guard let size, size.width > 0 else { return nil }
        var (width, height) = (Double(size.width), Double(size.height))
        if let edge = settings.longEdge, Double(edge) < max(width, height) {
            let scale = Double(edge) / max(width, height)
            (width, height) = (width * scale, height * scale)
        }
        return width * height > Double(pixelLimit) ? ExportWords.mayBeTooLarge(Int(width * height / 1_000_000)) : nil
    }

    // MARK: Running

    func start() {
        guard canStart else { return }
        begin()
        task = Task { await execute() }
    }

    /// The photo under way finishes, unless it is still being denoised: that stops and it isn't exported. The rest are
    /// not started. Before a run begins it does nothing.
    func cancel() {
        guard running else { return }
        stop.set()
        exportRun?.stop()
        cancelling = true
    }

    /// Runs the list one photo at a time; awaitable, so tests need no waiting. A second call does nothing.
    func run() async {
        await settled()
        guard canStart else { return }
        begin()
        await execute()
    }

    /// What both ways of starting keep: the subfolder, prefix and suffix last typed are remembered.
    private func begin() {
        began = true
        Self.begun.add(self)
        rememberSubfolder()
        ExportFileName.remember(prefix: namePrefix, suffix: nameSuffix, in: preferences)
        if let photoshoot { LastExportSettings.write(lastSettings, in: photoshoot) }
        if request.quickRaw, !request.forPrint { preferences.setUI(lastSettings.json, forKey: QuickRaw.lastExportSetting) }
    }

    /// 208-E6: what the sheet's choices are now, as the photoshoot keeps them for next time.
    var lastSettings: LastExportSettings {
        LastExportSettings(format: format, quality: Int(quality.rounded()), fullSize: fullSize, longEdge: Int(longEdgeText.trimmingCharacters(in: .whitespaces)).flatMap { $0 > 0 ? $0 : nil } ?? 2048,
                           colourSpace: colourSpace, bitDepth: bitDepth, compression: compression, addCredit: addCredit, alsoLowRes: alsoLowRes, scale: scale)
    }

    private func rememberSubfolder() {
        if !preferences.holdsUnreadable(ExportSubfolder.key) { preferences.set(subfolder, forKey: ExportSubfolder.key) }
    }

    private func execute() async {
        let run = ExportRun { [weak self] in Task { @MainActor in self?.stage = self?.exportRun?.words } }
        exportRun = run
        await ExportRun.$current.withValue(run) { await makeAll(run) }
    }

    private func makeAll(_ run: ExportRun) async {
        guard let base = destination else { return }
        let (lines, metadata, protected) = (runnable, metadata, request.protectedFolders)
        let settings = lines.map { ownSettings(for: $0.id) }
        var summary = ExportSummary()
        for line in plan where line.target == nil {
            summary.skipped.append(.init(name: line.original.lastPathComponent, words: line.refusal ?? ""))
        }
        calibrationTasks.forEach { $0.cancel() }
        phase = .running(done: 0, total: lines.count)
        // Neural 3f-A: all or nothing. Checked fresh (a heal may have changed since the list was made) before any file is
        // written; one blocked photo stops the whole export, each blocked photo named.
        var fresh: [ExportItem.Key: NeuralExportCheck.Verdict] = [:]
        let check = lineCheck
        for line in lines { fresh[line.id] = await check(line.item) }
        neuralVerdicts.merge(fresh) { _, new in new }
        let stopped = blocked(lines, verdicts: fresh)
        if !stopped.isEmpty {
            summary.failed += stopped
            summary.notStarted = lines.count
            phase = .finished(summary)
            cancelling = false
            return
        }
        var made: [(file: URL, destination: String, version: String?)] = []
        for (at, line) in lines.enumerated() {
            if stop.isSet { summary.notStarted = lines.count - at; break }
            run.replacing = line.target.flatMap { target in
                replacesIn.map { FileManager.default.fileExists(atPath: $0.appending(path: target.lastPathComponent).path) }
            } ?? false
            let name = line.original.lastPathComponent
            let failedBefore = summary.failed.count
            // SM1: the photo's subfolder is made now, inside the chosen folder; the runner's guard then checks it.
            let folder = line.target?.deletingLastPathComponent() ?? base
            if folder != base, (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) == nil {
                summary.failed.append(.init(name: name, words: ExportWords.notRun))
                phase = .running(done: at + 1, total: lines.count)
                continue
            }
            let printJob = printSettings.map { PrintJob(proof: $0, layer: request.printLayers[line.original]) }
            // FV2: the photoshoot's name before the file's own (the runner names the file from these settings).
            let lineSettings = ExportFileName.settings(settings[at], for: line.original, versionName: line.version?.name, shoot: request.shootName)
            let entry = forPrint ? nil : request.finalsPlace.map {
                FinalsExportRecord.entry(original: line.original, version: line.version, workingCopy: $0.workingCopy, settings: lineSettings)
            }
            let result = if let version = line.version {
                await versionRunner(line.original, version, folder, lineSettings, metadata, protected, printJob, request.alternates[version.id] ?? 1)
            } else if let printJob {
                await printRunner(line.original, folder, lineSettings, metadata, protected, printJob)
            } else {
                await runner(line.original, folder, lineSettings, metadata, protected)
            }
            if run.stoppedDenoising { summary.notStarted = lines.count - at; break }
            switch result {
            case .done, .noted:
                made.append((line.original, line.target?.path ?? folder.path, line.version?.id))
                if let entry, let target = line.target { recordable[target] = entry }
            case .failed, .left: break
            }
            switch result {
            case .done:
                summary.exported += 1
                summary.bytesWritten += Self.fileBytes(line.target)
                if let over = writtenOverLimit(line.target) { summary.noted.append(.init(name: name, words: over)) }
            case let .noted(words):
                summary.exported += 1
                summary.bytesWritten += Self.fileBytes(line.target)
                summary.noted.append(.init(name: name, words: (words + [writtenOverLimit(line.target)].compactMap { $0 }).joined(separator: " ")))
            case let .failed(why): summary.failed.append(.init(name: name, words: why))
            case let .left(why): summary.failed.append(.init(name: name, words: why))
            }
            if alsoLowRes, !forPrint, summary.failed.count == failedBefore {
                await makeLowRes(of: line, in: folder, settings: lineSettings, metadata: metadata, protected: protected, into: &summary)
            }
            phase = .running(done: at + 1, total: lines.count)
        }
        // LT-EXPORT-ROWS: a note when a row can't be written, never a failed export.
        if let place = request.finalsPlace, FinalsExportRecord.isInside(base, place.finals), !recordable.isEmpty {
            summary.noted += FinalsExportRecord.write(made: recordable, place: place)
        }
        phase = .finished(summary)
        cancelling = false
        if !made.isEmpty {
            await delivered(made, forPrint)
        }
    }

    /// The extra copy after the normal export of a photo; a failure is reported but never undoes the normal export.
    private func makeLowRes(of line: ExportPlanLine, in folder: URL, settings: ExportSettings, metadata: ExportMetadata, protected: [URL],
                            into summary: inout ExportSummary) async {
        let lowFolder = folder.appending(path: Self.lowResFolderName, directoryHint: .isDirectory)
        let version = line.version
        let lowSettings = Self.lowRes(named: settings)
        let name = ExportFileName.name(of: line.original, versionName: version?.name, settings: lowSettings)
        // `settings` are the line's own (FV2: the photoshoot's name already in its prefix), so the copy is named the same.
        do { try FileManager.default.createDirectory(at: lowFolder, withIntermediateDirectories: true) } catch {
            summary.failed.append(.init(name: name, words: ExportWords.notRun))
            return
        }
        let target = ExportWriteGuard.freeTarget(for: lowFolder.appending(path: name))
        let made = if let version {
            await versionRunner(line.original, version, lowFolder, lowSettings, metadata, protected, nil, request.alternates[version.id] ?? 1)
        } else {
            await runner(line.original, lowFolder, lowSettings, metadata, protected)
        }
        switch made {
        case .done, .noted:
            let bytes = Self.fileBytes(target)
            summary.bytesWritten += bytes
            if bytes > Self.lowResLimitBytes {
                summary.noted.append(.init(name: target?.lastPathComponent ?? name, words: ExportWords.lowResTooBig(bytes)))
            }
            if case let .noted(words) = made, let plain = words.first(where: SuperDenoiseExport.isNote) {
                summary.noted.append(.init(name: target?.lastPathComponent ?? name, words: plain))
            }
        case let .failed(why), let .left(why): summary.failed.append(.init(name: name, words: why))
        }
    }

    private final class Stop: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool { lock.withLock { value } }
        func set() { lock.withLock { value = true } }
    }

    // MARK: The app's own runner and pixel reader

    static let liveRunner: Runner = { original, folder, settings, metadata, protected in
        guard let engine = EmbeddedRenderEngine.shared else { return .failed(ExportWords.noEngine) }
        let exporter = EmbeddedFinalExporter(engine: engine, settings: settings, protectedFolders: protected)
        let made = await exporter.exportAll([original], into: folder, metadata: metadata)
        return made.outcomes.first?.result ?? .failed(ExportWords.notRun)
    }

    /// VC1c: the version's exporter (`forVersion`): its document, heals and Neural Denoise, named `<stem>-<name>`.
    static let liveVersionRunner: VersionRunner = { original, version, folder, settings, metadata, protected, job, alternate in
        guard let engine = EmbeddedRenderEngine.shared else { return .failed(ExportWords.noEngine) }
        let exporter = EmbeddedFinalExporter(engine: engine, settings: settings, protectedFolders: protected, print: job)
            .forVersion(version, alternate: alternate)
        let made = await exporter.exportAll([original], into: folder, metadata: metadata)
        return made.outcomes.first?.result ?? .failed(ExportWords.notRun)
    }

    static let liveVersionCheck: @Sendable (URL, PhotoVersion) async -> NeuralExportCheck.Verdict = { original, version in
        guard let engine = EmbeddedRenderEngine.shared else { return .none }
        return await NeuralExportCheck.version(original, edit: version.edit, engine: engine)
    }

    /// Each line's heal check: a version 2+'s own, else the sidecar's.
    private var lineCheck: @Sendable (ExportItem) async -> NeuralExportCheck.Verdict {
        let (base, version) = (neuralCheck, versionCheck)
        return { item in
            if let found = item.version { return await version(item.original, found) }
            return await base(item.original)
        }
    }

    static let livePrintRunner: PrintRunner = { original, folder, settings, metadata, protected, job in
        guard let engine = EmbeddedRenderEngine.shared else { return .failed(ExportWords.noEngine) }
        let exporter = EmbeddedFinalExporter(engine: engine, settings: settings, protectedFolders: protected, print: job)
        let made = await exporter.exportAll([original], into: folder, metadata: metadata)
        return made.outcomes.first?.result ?? .failed(ExportWords.notRun)
    }

    /// One calibration render through the real export's own engine, into a fresh folder in the app's temp space (never
    /// the user's folders, never beside an original), measured and then removed by the app.
    static let liveCalibrator: Calibrator = { original, settings in
        guard let engine = EmbeddedRenderEngine.shared else { return nil }
        let files = FileManager.default
        let folder = files.temporaryDirectory.appending(path: "LightTableCalibration-\(UUID().uuidString)", directoryHint: .isDirectory)
        guard (try? files.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return nil }
        defer { try? files.removeItem(at: folder) }
        var exporter = EmbeddedFinalExporter(engine: engine, settings: settings, protectedFolders: [])
        // A size estimate never starts a denoise.
        exporter.superDenoiseMake = { _ in .failed("only its size is being estimated") }
        guard let result = await exporter.exportAll([original], into: folder, metadata: .none).outcomes.first?.result else { return nil }
        switch result {
        case .done, .noted: break
        case .failed, .left: return nil
        }
        let made = (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        let bytes = made.compactMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize }.reduce(0, +)
        return bytes > 0 ? bytes : nil
    }

    /// The size of a file just written (the plan line's target, which the runner made), or 0 when it cannot be read.
    nonisolated static func fileBytes(_ url: URL?) -> Int {
        guard let url, let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int else { return 0 }
        return size
    }

    /// The file's pixel size from its header only (nothing is decoded). A crop in the sidecar is not known here.
    static let filePixels: @Sendable (URL) -> (width: Int, height: Int)? = { url in
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        return (width, height)
    }
}

// MARK: The library's one flag

extension Library {
    /// Every entry point comes here: the same sheet opens for the same photos.
    func askExport(_ request: ExportAsk) {
        // One sheet at a time: a second ask while it is up (or an export is running) is ignored.
        guard !request.files.isEmpty, exportRequest == nil else { return }
        // LOCAL-WB: never from a checked-out photoshoot while it is locked (the photoshoot's screen says why).
        guard !lockedByCheckout(request.files) else { return }
        exportRequest = request
    }

    /// File › Export Photo…: the photos selected on the screen now.
    func askExportOfSelection(forPrint: Bool = false) {
        guard var ask = exportCandidate else { return }
        ask.forPrint = forPrint
        askExport(ask)
    }

    func makeExportRequest(files: [URL], of shoot: Photoshoot) -> ExportAsk {
        var layers: [URL: PrintLayer] = [:]
        if let originals = originalsFolder(of: shoot) {
            let kept = prints(.originals, of: shoot)
            for file in files { layers[file] = kept[Originals.key(file, in: originals)] }
        }
        // EXP-DUPES: every live version of each original is exported, version 1 first, each as its own file.
        let images = originalsFolder(of: shoot).map { VersionLookup.photoshoot(shoot.folder, workingCopy: $0).images(files) } ?? [:]
        let everyVersion = images.mapValues { image in image.ids.compactMap { image.versions[$0] } }
        let finals = URL(fileURLWithPath: shoot.record.finalsPath, isDirectory: true)
        return ExportAsk(files: files, persona: personas.persona(shoot.record.persona)?.id ?? shoot.record.persona,
                         startFolder: finals, protectedFolders: protectedOriginalsFolders,
                         album: shoot.record.name, printLayers: layers, everyVersion: everyVersion, shootName: shoot.record.name,
                         finalsDefault: FinalsVersions.isVersioned(shoot.record) ? finals : nil,
                         alternates: CaptureTimeOffset.alternateNumbers(images.values),
                         finalsPlace: originalsFolder(of: shoot).map {
                             FinalsPlace(shootFolder: shoot.folder, workingCopy: $0, photoshoot: shoot.record.id, finals: FinalsVersions.folders(of: shoot.record))
                         }, previews: PreviewCache.folder(for: shoot))
    }

    func makeExportRequest(files: [URL], of gallery: Gallery) -> ExportAsk {
        ExportAsk(files: files, persona: shownPersona(of: gallery), startFolder: gallery.folder.deletingLastPathComponent(), protectedFolders: protectedOriginalsFolders,
                  album: gallery.name)
    }

    /// Every photoshoot's RAW Workbench Originals folder.
    var protectedOriginalsFolders: [URL] { allPhotoshoots.compactMap { originalsFolder(of: $0) } }
}
