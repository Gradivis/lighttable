//
//  PreviewKey.swift
//  LightTable
//
//  Alpha 70: a preview's cache key, from what decides how it looks: the original's
//  Cleanup.stamp, its sidecar's (none for a final) and the engine version. An edit or a new engine makes a new preview.
//

import CryptoKit
import Foundation

enum PreviewKey {
    /// The LightCraft engine LightTable is built and tested against (LightCraftSidecarFixture).
    /// TONE1 (temporary, upstream #1371, drop when fixed upstream): `.tone1`, Highlights and Whites on low-key raws.
    /// GAM1 (temporary, see upstream #3992 area; drop when fixed upstream): `.gam1`, bright LED reds keep their chroma.
    /// BASE1 (temporary, see upstream #3992/#1371 area; drop when fixed upstream): `.base1`, the per-photo Adobe-like base.
    /// HL1 (temporary, see upstream #3992 area; drop when fixed upstream): `.hl1`, a highlight shoulder that keeps colour ratios.
    /// BASE2 (temporary, see upstream #5370 / #3992 area; drop when fixed upstream): `.base2`, the base refit lens-on.
    /// DET1 (temporary LightTable fork process, drop if upstream matches Camera Raw's sharpening): `.det1`, process V1001, crisper raws.
    /// TONE2 (temporary LightTable fork process, drop if upstream matches Camera Raw's Highlights): `.tone2`, process V1003, Highlights that follow the scene's bright end.
    /// CP2 (temporary LightTable fork process, drop if upstream's camera colour matches Camera Raw's): `.cp2`, process V1004, the second-generation camera look (engine LOOK_VERSION 29 to 30).
    /// UP23 (2026-12-15): upstream v0.23.0 (LOOK_VERSION 29 to 34 with CP2's 34, RENDER_CACHE_VERSION 90 to 94).
    static let engineVersion = "0.23.0+4ddea79.lens1.tone1.gam1.base1.hl1.base2.det1.tone2.cp2"
    /// FX1 (2026-12-02): every engine version previews were named under before this one, newest first. A bump moves the
    /// old version here, so its previews are still shown while the new ones are made (ENG1 blanked the cards without it).
    static let previousEngineVersions = ["0.22.0+6b3b7ea.lens1.tone1.gam1.base1.hl1.base2.det1.tone2.cp2", "0.22.0+6b3b7ea.lens1.tone1.gam1.base1.hl1.base2.det1.tone2", "0.22.0+6b3b7ea.lens1.tone1.gam1.base1.hl1.base2.det1", "0.22.0+6b3b7ea.lens1.tone1.gam1.base1.hl1.base2","0.22.0+6b3b7ea.lens1.tone1.gam1.base1.hl1", "0.22.0+6b3b7ea.lens1.tone1.gam1.base1", "0.22.0+6b3b7ea.lens1.tone1.gam1", "0.22.0+6b3b7ea.lens1.tone1", "0.22.0+6b3b7ea.lens1", "0.22.0+6b3b7ea", "0.22.0", "0.21.1"]

    /// P0-FIX (2026-12-10): the engine part of a plain decode's preview name (PreviewCache: ImageIO, never the engine), frozen
    /// at the version alpha 174 named them under, so an engine bump never remakes them. Fixed forever: never change it,
    /// with `engineVersion` or otherwise (a change would remake every cached preview of every photoshoot at the next launch).
    static let plainDecodeEngine = "0.22.0+6b3b7ea.lens1.tone1.gam1.base1"
    /// P0-FIX: the names plain decodes had before, newest first: still valid as they are, so found and never remade.
    static let plainDecodeOlderEngines = ["0.22.0+6b3b7ea.lens1.tone1.gam1", "0.22.0+6b3b7ea.lens1.tone1", "0.22.0+6b3b7ea.lens1", "0.22.0+6b3b7ea", "0.22.0", "0.21.1"]

    /// 12 hex of SHA-256, the same length as the old name's digest.
    static func digest(original: Cleanup.Stamp, sidecar: Cleanup.Stamp?, engine: String = engineVersion) -> String {
        let side = sidecar.map { "\($0.size) \($0.mtime)" } ?? "none"
        let text = "original \(original.size) \(original.mtime) sidecar \(side) engine \(engine)"
        return SHA256.hash(data: Data(text.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
    }

    /// VC1b: a version 2+'s preview: the original's stamp, the version's id and its document's digest, and the engine.
    /// Version 1 keeps `digest(original:sidecar:)` exactly, so every preview already made stays valid (its Film Grain is
    /// in the sidecar, so in its stamp). G1c: ` grain <digest>` only when the version has Film Grain, so every key made
    /// before it is unchanged.
    static func digest(original: Cleanup.Stamp, version id: String, document: String, grain: String? = nil, engine: String = engineVersion) -> String {
        let hex = { (text: String) in SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined() }
        let grainPart = grain.map { " grain \(hex($0))" } ?? ""
        let text = "original \(original.size) \(original.mtime) version \(id) document \(hex(document))\(grainPart) engine \(engine)"
        return SHA256.hash(data: Data(text.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
    }

    /// VC1b: the digest for a version: nil or version 1 is the sidecar's (today's key), else the version's own.
    static func digest(original: URL, sidecar: URL?, version: PhotoVersion?) -> String? {
        guard let version, version.id != VersionFile.mainID else { return digest(original: original, sidecar: sidecar) }
        guard let stamp = Cleanup.stamp(original), stamp.regular else { return nil }
        return digest(original: stamp, version: version.id, document: version.edit.document, grain: version.edit.grain)
    }

    /// Nil when the original isn't a plain file (a link: Cleanup.stamp does not follow it); the old name is used then.
    static func digest(original: URL, sidecar: URL?, engine: String = engineVersion) -> String? {
        guard let stamp = Cleanup.stamp(original), stamp.regular else { return nil }
        return digest(original: stamp, sidecar: sidecar.flatMap(Cleanup.stamp), engine: engine)
    }
}
