//
//  LightCraft.swift
//  LightTable
//
//  Alpha 42: Edit in LightCraft and Export to Finals, on a photoshoot's checked originals.
//  Edit opens the working copy's files in the LightCraft app on the photoshoot's own LightCraft library, with automatic
//  XMP writing on, so every edit leaves `<stem>.xmp` beside its original. Export develops each original headless with
//  lightcraft-cli (its sidecar's settings when there is one) into `<Finals>/<stem>.jpg`, full size, sRGB, 8-bit, one
//  process at a time, writing nothing anywhere but the photoshoot's own Finals folder. LightTable never quits LightCraft.
//

import AppKit
import LightTableKit

/// Where LightCraft and its CLI are, and the control port LightTable starts the app with (Settings › Photoshoots).
struct LightCraftSettings: Codable, Equatable {
    var app = "/Applications/LightCraft.app"
    var cli = "/opt/homebrew/bin/lightcraft-cli"
    var port = 7980
    /// Alpha 43: Lightroom Classic, by name (found by `open -a`) or by path.
    var lightroom = Lightroom.defaultApp

    init() {}

    /// A field missing from places.json keeps its default.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = LightCraftSettings()
        app = try c.decodeIfPresent(String.self, forKey: .app) ?? d.app
        cli = try c.decodeIfPresent(String.self, forKey: .cli) ?? d.cli
        port = try c.decodeIfPresent(Int.self, forKey: .port) ?? d.port
        lightroom = try c.decodeIfPresent(String.self, forKey: .lightroom) ?? d.lightroom
    }
}

/// The action bar's Edit in… menu: when it can be used and what its help says.
enum EditIn {
    static func available(side: PhotoshootSide, checked: Int, isExample: Bool, relinked: Bool = false) -> Bool {
        side == .originals && checked > 0 && !isExample && !relinked
    }

    static func help(side: PhotoshootSide, checked: Int, isExample: Bool, relinked: Bool = false) -> String {
        // Alpha 51 review: LightCraft writes <stem>.xmp beside each original, so never in a relinked location.
        if relinked, side == .originals { return RelinkWords.editRefused }
        if side == .finals { return "Editing is for originals: switch to Originals" }
        if isExample { return "Not for the example photoshoot" }
        if checked == 0 { return "Check the originals to edit first" }
        return "Edit the \(checked) checked original\(checked == 1 ? "" : "s"), or export \(checked == 1 ? "it" : "them") to Finals"
    }
}

enum LightCraft {
    typealias Runner = @Sendable (_ executable: String, _ arguments: [String]) async -> ConnectionTest.Output

    static let libraryFolderName = "LightCraft Library"
    static let open = "/usr/bin/open"
    /// Alpha 45: the finals' JPEG quality, LightCraft's highest (its CLI takes 1..100; without a size limit it encodes
    /// 4:4:4, no chroma subsampling). Change it here, in this one line.
    static let jpegQuality = 100

    /// Camera raw extensions, lower case. A raw beside a non-raw of the same stem makes the final (alpha 45).
    static let rawExtensions: Set<String> = ["cr2", "cr3", "crw", "nef", "nrw", "arw", "srf", "sr2", "raf", "orf", "rw2", "pef", "dng"]

    static func isRaw(_ url: URL) -> Bool { rawExtensions.contains(url.pathExtension.lowercased()) }
    /// RF2: Super Denoise's cached result beside a RAW (`<stem>.superdenoise.dng`): never a photo of its own.
    static func isSuperDenoiseDerived(_ url: URL) -> Bool { url.lastPathComponent.lowercased().hasSuffix(SuperDenoisePaths.suffix) }

    private static let configDirLock = NSLock()
    /// Set once the embedded engine has taken `LIGHTCRAFT_CONFIG_DIR` for the whole process; `inheritedConfigDir` is what
    /// the variable held before that (a value the user set in his own launch environment), or nil if it was not set.
    private nonisolated(unsafe) static var engineHoldsConfigDir = false
    private nonisolated(unsafe) static var inheritedConfigDir: String?

    /// Called by the embedded engine just before it sets `LIGHTCRAFT_CONFIG_DIR`: remembers the value the process was
    /// started with, once, so children can be given that back.
    static func engineWillSetConfigDir(_ environment: [String: String] = ProcessInfo.processInfo.environment) {
        configDirLock.lock()
        defer { configDirLock.unlock() }
        guard !engineHoldsConfigDir else { return }
        engineHoldsConfigDir = true
        inheritedConfigDir = environment["LIGHTCRAFT_CONFIG_DIR"]
    }

    /// The environment of every child process LightTable starts. Until the embedded engine is used it is simply the
    /// process's own. Once it is, the engine's settings folder (`LIGHTCRAFT_CONFIG_DIR`, which engine/src/lib.rs sets for
    /// the whole process because the engine reads it for as long as it runs) is replaced by the value the process was
    /// started with (or removed if there was none), so lightcraft-cli and LightCraft keep their own folder and lens data.
    static func childEnvironment(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        configDirLock.lock()
        defer { configDirLock.unlock() }
        guard engineHoldsConfigDir else { return environment }
        var child = environment
        child["LIGHTCRAFT_CONFIG_DIR"] = inheritedConfigDir
        return child
    }

    #if DEBUG
    /// Tests only: sets the remembered state and returns the old one, to be put back when the test is done.
    @discardableResult
    static func swapEngineConfigDirStateForTests(_ state: (held: Bool, inherited: String?)) -> (held: Bool, inherited: String?) {
        configDirLock.lock()
        defer { configDirLock.unlock() }
        let old = (engineHoldsConfigDir, inheritedConfigDir)
        (engineHoldsConfigDir, inheritedConfigDir) = state
        return old
    }
    #endif

    /// A child process with no terminal; a full-size raw develop can take a while, so it gets ten minutes.
    static let process: Runner = { executable, arguments in await ConnectionTest.process(executable, arguments, timeout: 600) }

    #if DEBUG
    /// Replaced by `--check-navigation` with a recorder that runs nothing, so the check can never start LightCraft.
    nonisolated(unsafe) static var runner: Runner = process
    nonisolated(unsafe) static var isRunning: (String) -> Bool = running
    #else
    static let runner: Runner = process
    static let isRunning: (String) -> Bool = running
    #endif

    /// Whether the app at `path` is running, by its bundle; read only, nothing is sent to it.
    static func running(_ path: String) -> Bool {
        let app = URL(fileURLWithPath: path).standardizedFileURL
        let id = Bundle(url: app)?.bundleIdentifier
        return NSWorkspace.shared.runningApplications.contains { other in
            other.bundleURL?.standardizedFileURL == app || (id != nil && other.bundleIdentifier == id)
        }
    }

    /// One LightCraft library per photoshoot, in the photoshoot's own folder beside photoshoot.json.
    static func library(in shootFolder: URL) -> URL {
        shootFolder.appending(path: libraryFolderName, directoryHint: .isDirectory)
    }

    static func missing(_ what: String, at path: String) -> String {
        "\(what) isn't at \(path). Set where it is in Settings › Photoshoots."
    }

    private static func inside(_ url: URL, _ folder: URL) -> Bool {
        url.standardizedFileURL.path.hasPrefix(folder.standardizedFileURL.path + "/")
    }

    static func firstLine(_ output: ConnectionTest.Output) -> String {
        let lines = (output.stderr + "\n" + output.stdout).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        return lines.first { !$0.isEmpty } ?? "status \(output.status)"
    }

    /// Opens the originals in LightCraft on the photoshoot's library, or says in a sentence why not (nil when done).
    /// With LightCraft closed: turns on stem-named XMP writing in the library (headless, making the library the first
    /// time), then starts the app on it with the files and the control port. With it open: asks over the port which
    /// library it has open and adds the files only when it is this one. Never quits or restarts LightCraft.
    static func edit(_ originals: [URL], workingCopy: URL, library: URL, settings: LightCraftSettings, running: Bool, relinked: Bool = false,
                     runner: Runner, exists: (String) -> Bool) async -> String? {
        if relinked { return RelinkWords.editRefused }
        guard !originals.isEmpty else { return "None of the checked originals is in the RAW Workbench now, so nothing was opened." }
        if let outside = originals.first(where: { !inside($0, workingCopy) }) {
            return "\(outside.lastPathComponent) is not in this photoshoot's RAW Workbench folder, so nothing was opened."
        }
        // Alpha 66: autoWrite is library-wide, so it could write or overwrite <stem>.xmp beside any raw of the
        // photoshoot, over Lightroom's edits: the whole RAW Workbench folder is looked at, not only the checked ones.
        if let refusal = await Task.detached(priority: .userInitiated, operation: { foreignSidecarRefusal(in: workingCopy) }).value {
            return refusal
        }
        guard exists(settings.app) else { return missing("LightCraft", at: settings.app) }
        guard exists(settings.cli) else { return missing("lightcraft-cli", at: settings.cli) }
        let xmp = ["library.xmpPreferences", "autoWrite=true", "naming=stem"]
        let paths = originals.map(\.path)
        guard running else {
            let prefs = await runner(settings.cli, ["run", "--library", library.path] + xmp)
            guard prefs.status == 0 else { return "LightCraft's library for this photoshoot couldn't be set up: \(firstLine(prefs))" }
            let opened = await runner(open, ["-a", settings.app, "--args", "--library", library.path, "--no-demo",
                                             "--control", String(settings.port)] + paths)
            return opened.status == 0 ? nil : "LightCraft didn't open: \(firstLine(opened))"
        }
        let connect = ["run", "--connect", "127.0.0.1:\(settings.port)"]
        let info = await runner(settings.cli, connect + ["library.info"])
        guard info.status == 0, let current = openLibrary(info.stdout) else {
            return "LightCraft is open, but not in a way LightTable can reach. Quit LightCraft and try again."
        }
        guard URL(fileURLWithPath: current).standardizedFileURL.path == library.standardizedFileURL.path else {
            return "LightCraft has another library open. Quit LightCraft and try again."
        }
        let list = (try? JSONSerialization.data(withJSONObject: paths, options: .withoutEscapingSlashes)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
        let added = await runner(settings.cli, connect + xmp + ["library.import", "paths=\(list)", "mode=add"])
        return added.status == 0 ? nil : "LightCraft didn't take the files: \(firstLine(added))"
    }

    /// The library path in `lightcraft-cli run`'s answer to library.info (one JSON line per command).
    static func openLibrary(_ stdout: String) -> String? {
        for line in stdout.split(separator: "\n") {
            guard let json = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  json["command"] as? String == "library.info", json["ok"] as? Bool == true,
                  let result = json["result"] as? [String: Any], let path = result["path"] as? String else { continue }
            return path
        }
        return nil
    }

    static func sidecar(of original: URL) -> URL? { SidecarReader.sidecar(of: original) }

    /// Why LightCraft could not take develop settings from this sidecar, or nil when it can. Needed because LightCraft's
    /// render, finding a sidecar it can't use, quietly develops the photo unedited. Mirrors LightCraft's `parse_sidecar`:
    /// `lc:settings` when it is a JSON object, else any `crs:` adjustment (not bookkeeping, not already applied).
    static func sidecarProblem(_ sidecar: URL) -> String? {
        guard (try? Data(contentsOf: sidecar)) != nil else { return "it can't be opened" }
        guard let reader = SidecarReader.read(sidecar) else { return "it isn't valid XMP" }
        // Invalid lc:settings is an error even beside crs: settings, which LightCraft would fall back to: those may be
        // another app's older edit, not the one made in LightCraft.
        if let settings = reader.lcSettings {
            let json = try? JSONSerialization.jsonObject(with: Data(settings.utf8))
            return json is [String: Any] ? nil : "its LightCraft settings aren't valid"
        }
        return reader.crsAdjustments && !reader.crsAlreadyApplied ? nil : noDevelopSettings
    }

    /// A sidecar with no develop settings is not a failure (alpha 45): the photo has no edits, and is exported as it is.
    static let noDevelopSettings = "it holds no develop settings"

    /// Alpha 46: the other sidecars of this original's stem in its folder, by name, that its render does not read:
    /// LightCraft gives a raw `IMG_1.xmp` and its camera JPEG `IMG_1.JPG.xmp` (`ImportStems` in LightCraft's
    /// `crates/engine/src/sidecar.rs`), and a headless render of the raw reads only the raw's.
    static func unusedSidecars(of original: URL, used: URL?) -> [String] {
        let stem = original.deletingPathExtension().lastPathComponent.lowercased()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: original.deletingLastPathComponent().path)) ?? []
        return names.filter { name in
            let lower = name.lowercased()
            guard lower.hasSuffix(".xmp"), lower != used?.lastPathComponent.lowercased() else { return false }
            let base = String(lower.dropLast(4))
            return base == stem || (base.hasPrefix(stem + ".") && !base.dropFirst(stem.count + 1).contains("."))
        }
        .sorted()
    }

    /// Alpha 66: why Add Selection to LightCraft must not run, or nil. Every XMP in the RAW Workbench folder and the
    /// folders directly in it (where the originals are; not the Lightroom catalog's folder) must be LightCraft's own.
    /// Fails closed: a folder that can't be listed refuses too. Off the main thread.
    nonisolated static func foreignSidecarRefusal(in workbench: URL) -> String? {
        let fm = FileManager.default
        func entries(_ url: URL) throws -> [URL] {
            try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey]).filter { !DotNamed.matches($0) }
        }
        func isFolder(_ url: URL) -> Bool { (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        var all: [URL]
        do {
            let top = try entries(workbench)
            all = top
            for sub in top where isFolder(sub) && sub.lastPathComponent != LightroomCatalogue.folderName {
                do { all += try entries(sub) } catch { return unlisted(sub) }
            }
        } catch { return unlisted(workbench) }
        let foreign = all.filter { $0.pathExtension.lowercased() == "xmp" && !isFolder($0) && !writtenByLightCraft($0) }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        guard let first = foreign.first else { return nil }
        let more = foreign.count > 1 ? " and \(foreign.count - 1) more" : ""
        return "Lightroom has already edited some of these (\(first.lastPathComponent)\(more)). Adding them to LightCraft could overwrite those edits, so nothing was added."
    }

    private nonisolated static func unlisted(_ folder: URL) -> String {
        "\(folder.lastPathComponent) in the RAW Workbench can't be read to look for Lightroom's edits, so nothing was added."
    }

    /// LightCraft's own sidecar has `lc:` properties and no Adobe `crs:` property at all (LightCraft 0.21.1 writes
    /// none, `LightCraftSidecarFixture`); Lightroom keeps an `lc:` block and adds `crs:`, so that counts as Lightroom's.
    /// One that can't be read or parsed is not LightCraft's (fail closed).
    nonisolated static func writtenByLightCraft(_ xmp: URL) -> Bool {
        guard let reader = SidecarReader.read(xmp) else { return false }
        return reader.lcProperties && !reader.crsAny
    }

    /// Which app holds the edits in this sidecar, read only, by LightCraft's own rule: `lc:settings` first, else
    /// Adobe `crs:` adjustments (Lightroom), else none. One that can't be read goes to LightCraft, whose export then
    /// refuses it with its sentence rather than exporting without the edits.
    static func editApp(_ sidecar: URL?) -> EditApp {
        EditApp.of(sidecar)
    }

    /// The original itself (never a preview or an earlier final), full size (no --size), sRGB, 8-bit JPEG at
    /// `jpegQuality`, no output sharpening, all metadata kept. Sharpening and metadata are LightCraft's defaults today,
    /// pinned so a change of default never changes finals unnoticed. Never `--settings`: that reads a preset, so from an
    /// XMP only Adobe `crs:` settings, not LightCraft's own `lc:settings`. The render adds the original to a fresh
    /// in-memory library, which reads the sidecar beside it the way the app does (`lc:settings`, else `crs:`).
    static func renderArguments(_ original: URL, to output: URL) -> [String] {
        ["render", original.path, "-o", output.path, "--quality", String(jpegQuality), "--opt", "colorSpace=srgb", "--opt", "bitDepth=8",
         "--opt", "sharpen=none", "--opt", "metadata=all"]
    }

    /// `<Finals>/<stem>.jpg`, or nil when writing there could reach outside the Finals folder (a link, a folder).
    static func exportTarget(_ original: URL, finals: URL, stem: String? = nil) -> URL? {
        // VC1b: a version's final is `<stem>-<version name>.jpg` (VersionNaming).
        let name = (stem ?? original.deletingPathExtension().lastPathComponent) + ".jpg"
        guard !name.hasPrefix("."), !name.contains("/") else { return nil }
        let target = finals.appending(path: name)
        let fm = FileManager.default
        if (try? fm.destinationOfSymbolicLink(atPath: target.path)) != nil { return nil }
        var folder: ObjCBool = false
        if fm.fileExists(atPath: target.path, isDirectory: &folder), folder.boolValue { return nil }
        guard target.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
                == finals.resolvingSymlinksInPath().standardizedFileURL.path else { return nil }
        return target
    }

    /// S2: the Kit's result, so any FinalExporter answers in the same words.
    typealias Exported = ExportResult

    /// Renders into a hidden file beside the final, then gives it its name, so a failed or stopped render never leaves
    /// half a JPEG where a final was. Without `expect` nothing is replaced: a taken name gets the next free `-2`, `-3`.
    /// Alpha 47: with `expect`, the final is replaced only if it is still exactly that (checked just before the move),
    /// and only once the old one is kept as a .bak. `written` is the file this export
    /// actually wrote, nil when none. `rename` (`renamex_np`) and `link` are seams for tests.
    static func exportOne(_ original: URL, to target: URL, cli: String, runner: Runner, expect: FileStamp? = nil,
                          rename: (String, String, UInt32) -> Int32 = { renamex_np($0, $1, $2) },
                          link: (String, String) -> Int32 = { Darwin.link($0, $1) }) async -> (result: Exported, written: URL?) {
        let fm = FileManager.default
        let temporary = target.deletingLastPathComponent().appending(path: ".\(target.deletingPathExtension().lastPathComponent)-lighttable-\(UUID().uuidString.prefix(8)).jpg")
        var notes: [String] = []
        let used = sidecar(of: original)
        let unused = unusedSidecars(of: original, used: used)
        if !unused.isEmpty {
            let from = used.map { "edits from \($0.lastPathComponent)" } ?? "no sidecar of its own"
            notes.append("\(original.lastPathComponent): \(from), \(unused.joined(separator: ", ")) not used")
        }
        if let sidecar = used, let why = sidecarProblem(sidecar) {
            guard why == noDevelopSettings else {
                return (.failed("its edits in \(sidecar.lastPathComponent) can't be read (\(why)), so it was not exported rather than exported without them"), nil)
            }
            notes.append("\(original.lastPathComponent): no edits in \(sidecar.lastPathComponent), exported unedited")
        }
        let output = await runner(cli, renderArguments(original, to: temporary))
        // Only the hidden file this render was given, never anything else; after a swap it holds the old final instead.
        var ownRender = true
        defer { if ownRender, fm.fileExists(atPath: temporary.path) { try? fm.removeItem(at: temporary) } }
        guard output.status == 0 else { return (.failed(firstLine(output)), nil) }
        guard fm.fileExists(atPath: temporary.path) else { return (.failed("lightcraft-cli wrote no file"), nil) }
        guard let expect else {
            // Nothing is ever replaced: a taken name gets the next free -2, -3, ... as the embedded exporter does.
            switch ExportWriteGuard.publish(temporary, as: target) {
            case let .failure(refusal): return (.failed(refusal.message), nil)
            case let .success(written):
                if written.lastPathComponent != target.lastPathComponent {
                    notes.append("\(original.lastPathComponent) was exported as \(written.lastPathComponent): \(target.lastPathComponent) was taken")
                }
                return (notes.isEmpty ? .done : .noted(notes), written)
            }
        }
        let replaced = replaceFinal(target, with: temporary, expect: expect, rename: rename, link: link)
        ownRender = replaced.renderStillHere
        switch replaced.result {
        case .done: return (notes.isEmpty ? .done : .noted(notes), replaced.written)
        case let .noted(more): return (.noted(notes + more), replaced.written)
        case .failed, .left: return (replaced.result, nil)
        }
    }

    /// Update finals (alpha 47; FIN1: shared by both exporters): `render`, a finished file hidden beside `target`, takes the
    /// final's place only while the final is still exactly `expect`. The old final gets a second name, its .bak, first (so
    /// its own name is never empty), and is not replaced if that can't be done; then the render and the old final change
    /// places in one step (`RENAME_SWAP`). `renderStillHere`: the render was not used and is still the caller's to clear
    /// away; otherwise its hidden name is gone or holds an older final (said in a note). `rename` and `link` are seams.
    static func replaceFinal(_ target: URL, with render: URL, expect: FileStamp,
                             rename: (String, String, UInt32) -> Int32 = { renamex_np($0, $1, $2) },
                             link: (String, String) -> Int32 = { Darwin.link($0, $1) }) -> (result: Exported, written: URL?, renderStillHere: Bool) {
        let changed = "\(target.lastPathComponent) changed while updating, left as it is"
        guard expect.same(FileStamp.of(target)) else { return (.left(changed), nil, true) }
        let bak: URL
        do {
            bak = try keepOldByLink(target, link: link)
        } catch {
            return (.failed("\(target.lastPathComponent) was not replaced: \(error.localizedDescription)"), nil, true)
        }
        // A save landing between the stamp check and the link: the .bak is then that newer file, so nothing is replaced,
        // and the .bak (only a second name for the live final) goes when provably the same file.
        if !expect.same(FileStamp.of(bak)) {
            if sameFile(target, bak) { _ = unlink(bak.path) }
            return (.left(changed), nil, true)
        }
        var notes: [String] = []
        if rename(render.path, target.path, UInt32(RENAME_SWAP)) == 0 {
            if sameFile(render, bak) {
                // Only a second name of the .bak: removing it loses no bytes. A failed unlink just leaves it hidden.
                if unlink(render.path) != 0 { notes.append("\(target.lastPathComponent): the old final is also left in the hidden file \(render.path)") }
            } else {
                // The final was replaced by another file between the .bak and the swap (an app saving over it): that
                // newer file is now in the hidden temp, so it gets a visible .bak name of its own.
                notes.append(keepVisible(render, as: target))
            }
        } else if errno == ENOENT, rename(render.path, target.path, UInt32(RENAME_EXCL)) == 0 {
            // The final went after the stamp check; its .bak still holds it.
        } else {
            let why = String(cString: strerror(errno))
            // The .bak is then only a second name for the live final (a later edit would change both), and retries would
            // add one each time, so it goes, but only when it is provably that same file.
            if sameFile(target, bak), unlink(bak.path) == 0 {
                return (.failed("\(target.lastPathComponent) couldn't be written (\(why)); the old final is as it was"), nil, true)
            }
            return (.failed("\(target.lastPathComponent) couldn't be written (\(why)); the old final is kept as \(bak.lastPathComponent)"), nil, true)
        }
        return (notes.isEmpty ? .done : .noted(notes), target, false)
    }

    /// FIN1: what Export to Finals says before the linked-in engine makes a final, read from the sidecar the engine reads
    /// (`SidecarReader.sidecar`, as `EmbeddedRenderEngine.open`): a failure when the edits can't be read (never a final
    /// made without them), else notes. Lightroom's `crs:` settings are never used: a sidecar with only those is exported
    /// from the original, and said so.
    static func finalsPreflight(_ original: URL) -> (failure: String?, notes: [String]) {
        var notes: [String] = []
        let used = sidecar(of: original)
        let unused = unusedSidecars(of: original, used: used)
        if !unused.isEmpty {
            let from = used.map { "edits from \($0.lastPathComponent)" } ?? "no sidecar of its own"
            notes.append("\(original.lastPathComponent): \(from), \(unused.joined(separator: ", ")) not used")
        }
        guard let sidecar = used else { return (nil, notes) }
        guard (try? Data(contentsOf: sidecar)) != nil, let reader = SidecarReader.read(sidecar) else {
            return ("its edits in \(sidecar.lastPathComponent) can't be read, so it was not exported rather than exported without them", notes)
        }
        if let settings = reader.lcSettings {
            guard (try? JSONSerialization.jsonObject(with: Data(settings.utf8))) is [String: Any] else {
                return ("its edits in \(sidecar.lastPathComponent) can't be read (its LightCraft settings aren't valid), so it was not exported rather than exported without them", notes)
            }
            return (nil, notes)
        }
        // PLACEHOLDER WORDING: The user to change.
        notes.append(reader.crsAdjustments && !reader.crsAlreadyApplied
                     ? "\(original.lastPathComponent): Lightroom's edits in \(sidecar.lastPathComponent) are not used, exported from the original"
                     : "\(original.lastPathComponent): no edits in \(sidecar.lastPathComponent), exported unedited")
        return (nil, notes)
    }

    /// Gives `hidden` (a final displaced by the swap) the next free .bak name of `target`, then drops the hidden name
    /// once the visible one is provably the same file. The note to show.
    private static func keepVisible(_ hidden: URL, as target: URL) -> String {
        guard let visible = try? keepOldByLink(target, from: hidden) else {
            return "\(target.lastPathComponent) changed during the update; that version is left in the hidden file \(hidden.path)"
        }
        if sameFile(hidden, visible) { _ = unlink(hidden.path) }
        return "\(target.lastPathComponent) changed during the update; that version is kept as \(visible.lastPathComponent)"
    }

    /// Hard-links `source` (by default `target` itself) to `<target>.bak`, or the first free `.bak2`, `.bak3`, ...
    /// (`link` never takes a name that is there), and returns it.
    static func keepOldByLink(_ target: URL, from source: URL? = nil, link: (String, String) -> Int32 = { Darwin.link($0, $1) }) throws -> URL {
        for n in 1...999 {
            let bak = target.deletingLastPathComponent().appending(path: target.lastPathComponent + (n == 1 ? ".bak" : ".bak\(n)"))
            if link((source ?? target).path, bak.path) == 0 { return bak }
            if errno != EEXIST { throw Ingest.Failure(message: "the old final couldn't be kept as .bak (\(String(cString: strerror(errno))))") }
        }
        throw Ingest.Failure(message: "too many .bak copies already")
    }

    /// Two names for one file (same device and inode, with at least two links), so removing one loses no bytes.
    static func sameFile(_ a: URL, _ b: URL) -> Bool {
        var first = stat(), second = stat()
        guard lstat(a.path, &first) == 0, lstat(b.path, &second) == 0 else { return false }
        return first.st_dev == second.st_dev && first.st_ino == second.st_ino && first.st_nlink >= 2
    }

    /// For each original that a raw of the same stem in the same folder replaces (`IMG_1.JPG` beside `IMG_1.CR2`), the
    /// raw that makes the final instead. Two raws, or two non-raws, with one stem are not a pair.
    static func pairedRaws(_ originals: [URL]) -> [URL: URL] {
        func key(_ url: URL) -> String { url.deletingPathExtension().standardizedFileURL.path.lowercased() }
        var raws: [String: URL] = [:]
        for original in originals where isRaw(original) && raws[key(original)] == nil { raws[key(original)] = original }
        return originals.reduce(into: [:]) { out, original in
            if !isRaw(original), let raw = raws[key(original)] { out[original] = raw }
        }
    }
}

/// One Export to Finals run: the checked originals in turn, one lightcraft-cli at a time, off the main thread, with a
/// count, Stop (after the file in hand) and a plain summary.
@MainActor
@Observable
final class FinalsExport {
    struct Failure: Equatable {
        var name: String
        var reason: String
    }

    private(set) var total = 0
    private(set) var done = 0
    private(set) var failures: [Failure] = []
    /// Alpha 45: what was worth saying but put nothing at risk, one sentence each (a camera JPEG skipped for its raw, a
    /// photo with no edits exported as it is). Not failures.
    private(set) var notes: [String] = []

    /// "Exported N", then only the counts that are not zero.
    static func counts(exported: Int, noted: Int, failed: Int) -> String {
        "Exported \(exported)" + (noted > 0 ? ", \(noted) noted" : "") + (failed > 0 ? ", \(failed) failed" : "")
    }
    private(set) var running = false
    private(set) var summary = ""
    private var stopping = false

    /// What the original under way is waiting for ("Denoising IMG_1.CR2… 40%"), nil while it renders.
    private(set) var stage: String?
    @ObservationIgnored private var exportRun: ExportRun?

    /// After the original under way, unless it is still being denoised: that stops at once and it isn't exported.
    func stop() {
        stopping = true
        exportRun?.stop()
    }

    /// Alpha 46: where a run records the finals it makes (finals.json in the photoshoot's own folder).
    struct Place: Sendable {
        var shootFolder: URL
        var workingCopy: URL
        var photoshoot: String
        /// FV2: the photoshoot's name, put before every new final's name (ExportFileName.shootStem); nil for none.
        var shootName: String? = nil
    }

    /// Alpha 47: what Update finals found, worked out off the main actor.
    struct UpdatePlan: Sendable {
        var summary: String?
        var export: [URL] = []
        var notes: [String] = []
        /// The final each LightTable-made record expects to find, by name: Update finals replaces a final only while it
        /// is still exactly that.
        var expected: [String: FileStamp] = [:]
        /// FV2: each stale final's own name, in `export`'s order: Update finals replaces it under that name.
        var names: [String] = []
        /// ALT-FINALS-UPDATE: the version a final made from a version 2+ is remade from, by the final's name.
        var versions: [String: PhotoVersion] = [:]
    }

    /// Update finals' reading and planning: finals.json, every final, the working copy, sidecars. Nonisolated, so it
    /// runs off the main actor; records the finals LightTable didn't make that it finds for the first time.
    nonisolated static func planUpdate(finals: URL, place: Place, only: Set<String>?) -> UpdatePlan {
        let contents = FinalsRecord.read(in: place.shootFolder, finals: finals)
        guard !contents.newer else { return UpdatePlan(summary: "\(FinalsRecord.Newer().localizedDescription). Nothing was exported.") }
        let statuses = FinalsSync.statuses(finalsFolder: finals, workingCopy: place.workingCopy, records: contents.records,
                                           versions: FinalsSync.versionFinder(shootFolder: place.shootFolder, workingCopy: place.workingCopy))
        var first: [String] = []
        var found: [String: FinalRecord] = [:]
        for (name, status) in statuses where !status.madeByLightTable && contents.records[name] == nil {
            guard let original = status.original, let stamp = FileStamp.of(finals.appending(path: name)) else { continue }
            var entry = FinalsRecord.entry(for: original, workingCopy: place.workingCopy, source: .unknown)
            (entry.finalStamp, entry.exported) = (stamp, Date(timeIntervalSince1970: stamp.modified))
            found[name] = entry
        }
        if !found.isEmpty {
            do {
                try FinalsRecord.write(found, in: place.shootFolder, finals: finals, photoshoot: place.photoshoot)
            } catch {
                first.append("Finals LightTable didn't make couldn't be recorded in finals.json: \(error.localizedDescription)")
            }
        }
        let plan = FinalsSync.plan(statuses, only: only)
        let relabelled = plan.relabel.reduce(into: [String: FinalRecord]()) { out, row in
            if let record = contents.records[row.key] { out[row.key] = FinalsSync.relabelled(record, to: row.value) }
        }
        if !relabelled.isEmpty {
            do {
                try FinalsRecord.write(relabelled, in: place.shootFolder, finals: finals, photoshoot: place.photoshoot)
            } catch {
                first.append("Finals whose versions were swapped couldn't be recorded in finals.json: \(error.localizedDescription)")
            }
        }
        guard !plan.export.isEmpty || !plan.notes.isEmpty || !first.isEmpty else { return UpdatePlan(summary: "Every final is up to date.") }
        let expected = contents.records.filter { $0.value.source == .lightTable }.mapValues(\.finalStamp)
        return UpdatePlan(export: plan.export, notes: first + plan.notes, expected: expected, names: plan.names, versions: plan.versions)
    }

    /// Update finals (alpha 46): exports again, through LightCraft and from the original, only the stale finals that
    /// LightTable made, among those named in `only` (every final with nil). Finals it did not make are recorded as
    /// such in finals.json and never touched; the plan's notes say what was left and why. Alpha 47: the planning runs
    /// off the main actor, and a final that changed since it was recorded is left as it is.
    func update(finals: URL?, place: Place, only: Set<String>?, settings: LightCraftSettings, runner: @escaping LightCraft.Runner,
                exists: (String) -> Bool, maker: Maker = .cli) async {
        guard maker.ready(cli: settings.cli, exists: exists), let finals, PhotoshootPlan.isFolder(finals) else {
            // The same one-sentence refusals as Export to Finals.
            return await run([], finals: finals, settings: settings, runner: runner, exists: exists, maker: maker)
        }
        running = true
        stopping = false
        let plan = await Task.detached(priority: .userInitiated) { Self.planUpdate(finals: finals, place: place, only: only) }.value
        // A Stop pressed while planning must not be wiped by `run`: nothing is exported (it replaces finals).
        if stopping {
            (total, done, failures, notes, summary, running) = (0, 0, [], [], "Stopped. Nothing was exported.", false)
            return
        }
        if let summary = plan.summary {
            (total, done, failures, notes, self.summary, running) = (0, 0, [], [], summary, false)
            return
        }
        await run(plan.export, finals: finals, settings: settings, runner: runner, exists: exists, record: place, notes: plan.notes,
                  expected: plan.expected, replacing: true, maker: maker, replaceNames: plan.names, replaceVersions: plan.versions)
    }

    /// FIN1: what makes the finals. The app gives the linked-in engine's exporter (the export
    /// sheet's encoder), nil when that engine could not start, and then nothing is exported. `.cli` is lightcraft-cli,
    /// which made every final before FIN1 and is kept for the tests of the run's own rules.
    enum Maker {
        case cli
        case engine(FinalExporter?)

        func ready(cli: String, exists: (String) -> Bool) -> Bool {
            switch self {
            case .cli: exists(cli)
            case let .engine(exporter): exporter != nil
            }
        }
    }

    /// Alpha 47: finals.json is written for every `recordEvery` finals made, or after `recordInterval` seconds, and at
    /// the end (stopped or not), each time by atomic replace: a crash leaves a whole file missing at most the last few.
    static let recordEvery = 10
    static let recordInterval: TimeInterval = 5
    /// How many times this run wrote finals.json.
    private(set) var recordWrites = 0

    /// One final: the record of what it is made from (taken before the render, so an edit made during it reads as
    /// newer), the render, and the final's own stamp. Nonisolated, so the sidecar reading and the file work run off the
    /// main actor.
    nonisolated static func exportAndStamp(_ original: URL, to target: URL, exporter: FinalExporter,
                                           workingCopy: URL?, expect: FileStamp?) async -> (LightCraft.Exported, FinalRecord?) {
        var entry = workingCopy.map { FinalsRecord.entry(for: original, workingCopy: $0, source: .lightTable) }
        // S2: what this final is made from, read before the render like the stamps (an edit made during it reads as newer).
        if var recorded = entry {
            // VC1b: a version's final records its id and its own document's hash (`v:`), never the sidecar's.
            if let version = (exporter as? EmbeddedFinalExporter)?.version {
                recorded.version = version.id
                recorded.settingsHash = version.edit.settingsHash
            } else {
                recorded.settingsHash = FinalsRecord.settingsHash(sidecar: LightCraft.sidecar(of: original))
            }
            recorded.engineVersion = PreviewKey.engineVersion
            if exporter is EmbeddedFinalExporter { recorded.engine = EmbeddedFinalExporter.finalsEngine }
            entry = recorded
        }
        let (outcome, written) = await exporter.exportWritten(original, to: target, expecting: expect.map { ExpectedFinal(size: $0.size, modified: $0.modified) },
                                                              metadata: .none)
        switch outcome {
        case .failed, .left: return (outcome, nil)
        case .done, .noted:
            // Only the file this export wrote, and only under `target`'s name: a numbered final (the name was taken,
            // perhaps by a file dropped in during the render) is not the one finals.json records there.
            guard written?.standardizedFileURL == target.standardizedFileURL, var made = entry, let stamp = FileStamp.of(target) else { return (outcome, nil) }
            (made.finalStamp, made.exported) = (stamp, .now)
            return (outcome, made)
        }
    }

    /// VC1b: Export to Finals of one version 2+: `<Finals>/<stem>-<version name>.jpg` (never replacing a file: a taken
    /// name gets the next free `-2`), made with the version's own edit, and recorded in finals.json with its id. The
    /// sidecar is never read for its settings and never written.
    nonisolated static func exportVersion(_ original: URL, version: PhotoVersion, finals: URL, place: Place,
                                          exporter: EmbeddedFinalExporter, alternate: Int = 1) async -> (LightCraft.Exported, written: URL?) {
        let stem = ExportFileName.shootStem(VersionNaming.exportStem(original, versionName: version.name), shoot: place.shootName)
        guard let target = LightCraft.exportTarget(original, finals: finals, stem: stem) else {
            return (.failed("its final would be written outside the Finals folder"), nil)
        }
        let made = exporter.forVersion(version, alternate: alternate)
        let (outcome, entry) = await exportAndStamp(original, to: target, exporter: made, workingCopy: place.workingCopy, expect: nil)
        // Not exported, or under another (numbered) name: no record, as Export to Finals.
        guard let entry else { return (outcome, nil) }
        if let problem = await record([target.lastPathComponent: entry], place: place, finals: finals) {
            return (.noted(["\(target.lastPathComponent) was exported, but finals.json couldn't be updated (\(problem))"]), target)
        }
        return (outcome, target)
    }

    /// FV2: a new final made under the photoshoot's name while the same photo's final under the old name is still in
    /// the folder: both stay (nothing is replaced or renamed), and the run says so.
    nonisolated static func oldNamedFinal(plain: String, stem: String, finals: URL, replacing: Bool) -> String? {
        guard !replacing, plain != stem else { return nil }
        let old = plain + ".jpg"
        guard FileManager.default.fileExists(atPath: finals.appending(path: old).path) else { return nil }
        return ExportWords.oldNameKept(old: old, new: stem + ".jpg")
    }

    nonisolated private static func record(_ entries: [String: FinalRecord], place: Place, finals: URL) async -> String? {
        do {
            try FinalsRecord.write(entries, in: place.shootFolder, finals: finals, photoshoot: place.photoshoot)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Alpha 46: with `record`, each final made is recorded in the photoshoot's finals.json; `notes` start the list.
    /// Alpha 47: with `expected`, a final of that name is replaced only while it is still exactly as recorded.
    /// With `replacing` (Update finals), a final with no recorded stamp in `expected` is refused, never replaced unchecked.
    func run(_ originals: [URL], finals: URL?, settings: LightCraftSettings, runner: @escaping LightCraft.Runner, exists: (String) -> Bool,
             record: Place? = nil, notes initial: [String] = [], expected: [String: FileStamp] = [:], replacing: Bool = false,
             maker: Maker = .cli, versions: [URL: PhotoVersion] = [:], replaceNames: [String] = [],
             replaceVersions: [String: PhotoVersion] = [:]) async {
        (total, done, failures, notes, summary, stopping, running, recordWrites) = (originals.count, 0, [], initial, "", false, true, 0)
        defer { running = false }
        let denoising = ExportRun { [weak self] in Task { @MainActor in self?.stage = self?.exportRun?.words } }
        exportRun = denoising
        let exporter: FinalExporter
        switch maker {
        case .cli:
            guard exists(settings.cli) else {
                summary = LightCraft.missing("lightcraft-cli", at: settings.cli)
                return
            }
            exporter = CLIFinalExporter(cli: settings.cli, runner: runner)
        case let .engine(chosen):
            guard let chosen else {
                summary = ExportWords.noEngine
                return
            }
            exporter = chosen
        }
        guard let finals else {
            summary = "This photoshoot names no Finals folder. Nothing was exported."
            return
        }
        guard PhotoshootPlan.isFolder(finals) else {
            summary = "The Finals folder isn't there: \(finals.path). Nothing was exported."
            return
        }
        let paired = LightCraft.pairedRaws(originals)
        // ALT-EXPORT-TIME: each alternate's place in its photo's stored order, for its capture-time offset (1 when unknown).
        var alternates: [String: Int] = [:]
        if let place = record, !(versions.isEmpty && replaceVersions.isEmpty) {
            alternates = await Task.detached(priority: .userInitiated) {
                CaptureTimeOffset.alternateNumbers(VersionLookup.photoshoot(place.shootFolder, workingCopy: place.workingCopy).images(originals).values)
            }.value
        }
        var names = Set<String>()
        var notStarted = 0
        var exported = 0
        // Alpha 46: a JPEG skipped for its raw is noted after the run, so the note only says the raw made the final
        // when it did.
        var skipped: [(jpeg: URL, raw: URL)] = []
        var made = Set<URL>()
        var pending: [String: FinalRecord] = [:]
        var lastRecorded = Date.now
        func flush() async {
            guard let place = record, !pending.isEmpty else { return }
            let batch = pending
            pending = [:]
            lastRecorded = .now
            recordWrites += 1
            if let problem = await Self.record(batch, place: place, finals: finals) {
                for name in batch.keys.sorted() {
                    notes.append("\(name) was exported, but finals.json couldn't be updated (\(problem)), so Update finals will leave it alone")
                }
            }
        }
        for (at, original) in originals.enumerated() {
            if stopping {
                notStarted = originals.count - at
                break
            }
            defer { done += 1 }
            if let raw = paired[original] {
                skipped.append((original, raw))
                continue
            }
            let outcome: LightCraft.Exported
            // VC1c: an original whose current version is a version 2+ makes that version's final, `<stem>-<name>.jpg`.
            // ALT-FINALS-UPDATE: Update finals remakes a version's final from that version, whichever is current.
            let version = replacing ? (at < replaceNames.count ? replaceVersions[replaceNames[at]] : nil) : versions[original]
            let chosen: FinalExporter? = version.map { version in
                (exporter as? EmbeddedFinalExporter)?.forVersion(version, alternate: alternates[version.id] ?? 1)
            } ?? exporter
            // FV2: Update finals keeps each final's own name; a new final gets the photoshoot's name before it.
            let plain = VersionNaming.exportStem(original, versionName: version?.name)
            let stem = replacing && at < replaceNames.count ? (replaceNames[at] as NSString).deletingPathExtension
                : ExportFileName.shootStem(plain, shoot: record?.shootName)
            // Both refusals protect a file: another photo's final, or anything outside the Finals folder.
            if chosen == nil {
                outcome = .failed(VersionWords.needsEngine)
            } else if let chosen, let target = LightCraft.exportTarget(original, finals: finals, stem: stem) {
                if replacing, expected[target.lastPathComponent] == nil {
                    outcome = .failed("finals.json has no record of \(target.lastPathComponent) as LightTable made it, so it was not replaced")
                } else if names.insert(target.lastPathComponent.lowercased()).inserted {
                    let (result, entry) = await ExportRun.$current.withValue(denoising) {
                        await Self.exportAndStamp(original, to: target, exporter: chosen,
                                                  workingCopy: record?.workingCopy, expect: expected[target.lastPathComponent])
                    }
                    if denoising.stoppedDenoising {
                        notStarted = originals.count - at
                        break
                    }
                    outcome = result
                    if let entry { pending[target.lastPathComponent] = entry }
                    if pending.count >= Self.recordEvery || Date.now.timeIntervalSince(lastRecorded) >= Self.recordInterval { await flush() }
                } else {
                    outcome = .failed("another checked original is also exported as \(target.lastPathComponent)")
                }
            } else {
                outcome = .failed("its final would be written outside the Finals folder")
            }
            switch outcome {
            case .done:
                exported += 1
                made.insert(original)
                if let old = Self.oldNamedFinal(plain: plain, stem: stem, finals: finals, replacing: replacing) { notes.append(old) }
            case let .noted(more):
                exported += 1
                made.insert(original)
                notes += more
                if let old = Self.oldNamedFinal(plain: plain, stem: stem, finals: finals, replacing: replacing) { notes.append(old) }
            case let .left(note): notes.append(note)
            case let .failed(reason): failures.append(Failure(name: original.lastPathComponent, reason: reason))
            }
        }
        await flush()
        for (jpeg, raw) in skipped {
            notes.append(made.contains(raw) ? "\(jpeg.lastPathComponent) skipped: \(raw.lastPathComponent) makes the final"
                                            : "\(jpeg.lastPathComponent) skipped with \(raw.lastPathComponent), which did not export")
        }
        let plain = notes.filter(SuperDenoiseExport.isNote).count
        let counts = Self.counts(exported: exported, noted: notes.count, failed: failures.count)
            + (plain > 0 ? ", " + ExportWords.withoutDenoiseCount(plain) : "")
        summary = notStarted > 0 ? "Stopped. \(counts), \(notStarted) not started" : counts
    }
}

/// S2: today's exporter, lightcraft-cli through `LightCraft.exportOne` (a hidden file, then published without
/// replacing anything: RENAME_EXCL with the next free `-2`, `-3`, or for Update finals a .bak first and then a swap), with the same stamp check and sRGB 8-bit preset. The embedded engine's exporter
/// replaces it behind the same protocol.
struct CLIFinalExporter: FinalExporter {
    var cli: String
    var runner: LightCraft.Runner

    /// E1: `metadata` is accepted and not written (the CLI preset is unchanged).
    func export(_ original: URL, to target: URL, expecting: ExpectedFinal?, metadata: ExportMetadata) async -> ExportResult {
        await exportWritten(original, to: target, expecting: expecting, metadata: metadata).result
    }

    func exportWritten(_ original: URL, to target: URL, expecting: ExpectedFinal?, metadata: ExportMetadata) async -> (result: ExportResult, written: URL?) {
        await LightCraft.exportOne(original, to: target, cli: cli, runner: runner,
                                   expect: expecting.map { FileStamp(size: $0.size, modified: $0.modified) })
    }
}
