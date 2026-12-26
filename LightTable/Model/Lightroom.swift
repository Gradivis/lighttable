//
//  Lightroom.swift
//  LightTable
//
//  Alpha 43: Edit in Lightroom Classic. LightTable writes a plain-text hand-off (the
//  photoshoot, its Finals folder, the export settings and one `file=` line per checked original) beside the
//  photoshoot's record and at a fixed place in LightTable's own Application Support folder, then starts or brings
//  forward Lightroom Classic with no files. The LightTable plugin (tools/lightroom/) reads the fixed copy. LightTable
//  never quits Lightroom, never passes it files and never reads or writes anything of Adobe's.
//

import Foundation

enum Lightroom {
    /// What the hand-off says about the photoshoot.
    struct Photoshoot: Equatable {
        var name: String
        var id: String
        var finals: String
        /// The photoshoot's own folder, where its copy of the hand-off is kept beside photoshoot.json.
        var folder: URL
        /// Alpha 45: the Lightroom catalog this photoshoot is linked to (photoshoot.json `lightroom.catalog`), or empty.
        /// A path only: LightTable never opens, reads or writes it.
        var catalog = ""
    }

    enum Outcome: Equatable {
        case sent(String)
        case refused(String)
    }

    static let fileName = "lightroom-handoff.txt"
    static let defaultApp = "Adobe Lightroom Classic"

    /// The copy the plugin reads, in LightTable's own folder (never Adobe's).
    static let realPointer = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: "Library/Application Support/LightTable/\(fileName)")

    #if DEBUG
    /// Replaced by `--check-navigation` with a file in its scratch folder.
    nonisolated(unsafe) static var pointer = realPointer
    #else
    static let pointer = realPointer
    #endif

    private static func oneLine(_ text: String) -> String {
        text.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
    }

    /// Line-based `key=value`, read by the plugin's Handoff.lua (Lightroom's Lua has no JSON parser). Version 2 (alpha
    /// 45) adds `catalog=`, so a plugin from before it refuses rather than adding to whichever catalog is open; the
    /// export settings are the plugin's own (Finals.lua), so they are no longer listed. Alpha 46: the catalog twice,
    /// composed (NFC) and decomposed (NFD), since the plugin's Lua cannot normalise Unicode and Lightroom's
    /// `catalog:getPath()` may give either form; an alpha 45 plugin ignores the extra line, so still version 2.
    static func handoff(_ photoshoot: Photoshoot, files: [URL]) -> String {
        let name = oneLine(photoshoot.name)
        let catalog = oneLine(photoshoot.catalog)
        let lines = ["version=2", "photoshoot=\(name)", "id=\(oneLine(photoshoot.id))", "collection=\(name) (LightTable)",
                     "finals=\(oneLine(photoshoot.finals))", "catalog=\(catalog.precomposedStringWithCanonicalMapping)",
                     "catalogNFD=\(catalog.decomposedStringWithCanonicalMapping)"]
            + files.map { "file=\($0.path)" }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Writes the hand-off to the photoshoot's folder and to `pointer`, then opens Lightroom Classic (or brings it
    /// forward). Refuses, writing and running nothing, for files outside the working copy or a missing app path.
    static func send(_ originals: [URL], workingCopy: URL, photoshoot: Photoshoot, pointer: URL, app: String,
                     runner: LightCraft.Runner, exists: (String) -> Bool) async -> Outcome {
        guard !originals.isEmpty else { return .refused("None of the checked originals is in the RAW Workbench now, so nothing was sent.") }
        let folder = workingCopy.standardizedFileURL.path + "/"
        if let outside = originals.first(where: { !$0.standardizedFileURL.path.hasPrefix(folder) }) {
            return .refused("\(outside.lastPathComponent) is not in this photoshoot's RAW Workbench folder, so nothing was sent.")
        }
        if let broken = originals.first(where: { $0.path.contains("\n") || $0.path.contains("\r") }) {
            return .refused("\(broken.lastPathComponent) has a line break in its name, so nothing was sent.")
        }
        // A name is found by `open -a`; only a path can be checked beforehand.
        if app.hasPrefix("/"), !exists(app) { return .refused(LightCraft.missing("Lightroom Classic", at: app)) }
        let text = Data(handoff(photoshoot, files: originals).utf8)
        do {
            try text.write(to: photoshoot.folder.appending(path: fileName), options: .atomic)
            try FileManager.default.createDirectory(at: pointer.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: pointer, options: .atomic)
        } catch {
            return .refused("The list for Lightroom Classic couldn't be written: \(error.localizedDescription)")
        }
        let opened = await runner(LightCraft.open, ["-a", app])
        guard opened.status == 0 else {
            let line = (opened.stderr + "\n" + opened.stdout).split(separator: "\n").first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            return .refused("Lightroom Classic didn't open: \(line.map(String.init) ?? "status \(opened.status)"). Set where it is in Settings › Photoshoots.")
        }
        let count = originals.count == 1 ? "1 file" : "\(originals.count) files"
        return .sent("Sent \(count) to Lightroom Classic. In Lightroom: Library › Plug-in Extras › Add LightTable selection.")
    }
}
