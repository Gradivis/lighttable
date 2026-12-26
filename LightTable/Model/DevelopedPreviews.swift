//
//  DevelopedPreviews.swift
//  LightTable
//
//  S1: which originals carry edits, who made them, and where their developed (engine-rendered)
//  preview is kept. Separate from PreviewCache's embedded-image previews on purpose: those do not change with an XMP, and
//  keying them by one would blank every card on each write. Read only: nothing here writes a sidecar.
//

import Foundation
import LightTableKit

enum DevelopedPreviews {
    static let folderName = "developed"

    /// The original's sidecar and who made the edits in it, or nil: no sidecar, one that holds no edits, or nothing to
    /// develop. A rating or a label is not an edit.
    static func edits(of original: URL) -> (sidecar: URL, owner: EditApp)? {
        guard let sidecar = LightCraft.sidecar(of: original) else { return nil }
        let owner = EditOwner.owner(sidecar)
        return owner == .none ? nil : (sidecar, owner)
    }

    /// `<dir>/developed`.
    static func folder(in dir: URL) -> URL { dir.appending(path: folderName, directoryHint: .isDirectory) }

    /// Slice B: the name part that tells whose preview it is. The CLI's keeps the name it always had (so every preview
    /// already cached stays valid); the linked-in engine's carries `-embedded`, so each engine only ever sees its own.
    /// `engine` is an EditorEngine.key. S4: `-embedded-vivid` since the linked-in engine starts a photo with no look of
    /// its own from Vivid, so its older `-embedded` previews (drawn from Color) are no longer read; they stay on disk.
    static func engineSuffix(_ engine: String) -> String { engine == "embedded" ? "-embedded-vivid" : "" }

    /// `<dir>/developed/<key>-<PreviewKey digest>[-embedded-vivid].jpg`: from the original's and the sidecar's stamps, the
    /// engine version and which engine, so an edit makes a new name. Nil when the original is not a plain file (a link).
    /// FIN1: a photo whose edits are Lightroom's alone now develops untouched (neither engine reads `crs:`), so its
    /// preview gets `-untouched` and the ones drawn with Lightroom's settings are no longer read (they stay on disk).
    /// RIM1: the linked-in engine's also carries the process (`-untouched-p<process>`). Such a photo has no process of its own
    /// and opens on the newest, so without it the card would keep the picture of an older process.
    /// VC1b: a version 2+'s developed preview, `<key>~<version id>-<digest><engine suffix>.jpg`, keyed by its own
    /// document (an edit to it makes a new preview and no other). Drawn by `EmbeddedRenderEngine.develop(_:document:...)`.
    static func url(of original: URL, version: PhotoVersion, key: String, in dir: URL, engine: String = "embedded") -> URL? {
        guard let digest = PreviewKey.digest(original: original, sidecar: nil, version: version) else { return nil }
        return folder(in: dir).appending(path: "\(key)~\(version.id)-\(digest)\(engineSuffix(engine)).jpg")
    }

    static func url(of original: URL, sidecar: URL, key: String, in dir: URL, engine: String = "cli", owner: EditApp = .lightCraft) -> URL? {
        guard let digest = PreviewKey.digest(original: original, sidecar: sidecar) else { return nil }
        let process = engine == "embedded" ? "-p\(EmbeddedRenderEngine.currentProcess)" : ""
        return folder(in: dir).appending(path: "\(key)-\(digest)\(engineSuffix(engine))\(owner == .lightroom ? "-untouched\(process)" : "").jpg")
    }
}
