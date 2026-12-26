//
//  CLIUntouched.swift
//  LightTable
//
//  FIN1: the older engine (lightcraft-cli, the fallback) opens a RAW as the linked-in engine
//  does. lightcraft-cli reads the sidecar beside the file it is given (`lc:settings`, else Lightroom's `crs:`), and has
//  no option to leave it out. So for a photo whose sidecar holds no `lc:settings`, it is given the original through a
//  link in a folder of its own (`path`), where it finds no sidecar: Lightroom's settings are never read, and the sidecar
//  is never touched. Then LightTable's own start (`Start`, the linked-in engine's untouched reading, HIST2's Original)
//  is laid over the CLI's reading, so both paths start a photo from the same settings (the CLI's own reading turns the
//  lens profile on where the linked-in engine's leaves it off, CURVE1). Without the linked-in engine the CLI's own
//  reading of the original alone is used.
//

import CryptoKit
import Foundation
import LightTableKit

enum CLIUntouched {
    /// LightTable's own start for an original with no `lc:settings` (a whole settings document), or nil when there is none.
    typealias Start = @Sendable (_ original: URL) async -> String?

    /// The app's: the linked-in engine's untouched reading, when that engine is running.
    static let live: Start = { original in try? await EmbeddedRenderEngine.shared?.untouchedSettings(of: original) }

    /// Whether the photo opens untouched (no `lc:settings` to read): no sidecar, or one that reads and holds none. A
    /// sidecar that can't be read is not: the CLI is given it as before, and refuses or reads it as it always has.
    static func opensUntouched(_ original: URL) -> Bool {
        guard let sidecar = LightCraft.sidecar(of: original) else { return !ownSettings(original) }
        guard let reader = SidecarReader.read(sidecar) else { return false }
        return reader.lcSettings == nil
    }

    /// Whether the file's own XMP (a JPEG's, a DNG's) holds `lc:settings`: LightTable's edits, read as before when there
    /// is no sidecar. Its `crs:` are not read (on the CLI path LightTable's start is laid over them).
    static func ownSettings(_ original: URL) -> Bool {
        LightroomCropReading.xmp(of: original, sidecar: nil)?.lcSettings != nil
    }

    /// The file the CLI is given for `original`: the original itself, unless a sidecar it must not read is beside it;
    /// then a link to it, `<run temp>/lighttable-cli-untouched/<12 hex of its path>/<its name>`, made once. A link that
    /// can't be made gives the original (and the CLI reads the sidecar, as before FIN1).
    static func path(_ original: URL) -> URL {
        guard let sidecar = LightCraft.sidecar(of: original), let reader = SidecarReader.read(sidecar), reader.lcSettings == nil else { return original }
        let fm = FileManager.default
        let hash = SHA256.hash(data: Data(original.standardizedFileURL.path.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
        let folder = fm.runTemporaryDirectory.appending(path: "lighttable-cli-untouched/\(hash)", directoryHint: .isDirectory)
        let link = folder.appending(path: original.lastPathComponent)
        if (try? fm.destinationOfSymbolicLink(atPath: link.path)) == original.path { return link }
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try fm.createSymbolicLink(atPath: link.path, withDestinationPath: original.path)
        } catch {
            if (try? fm.destinationOfSymbolicLink(atPath: link.path)) != original.path { return original }
        }
        return link
    }
}
