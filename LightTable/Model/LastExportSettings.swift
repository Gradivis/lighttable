//
//  LastExportSettings.swift
//  LightTable
//
//  208-E6 ("if I export 8bit @ 3000px, the next time I export an image in this shoot it should save that
//  previous export setting in memory"). The Export sheet's choices, kept per photoshoot as `lastExport` in its own
//  photoshoot.json, written when an export starts and read when the sheet opens. The folder, subfolder and file name words
//  are remembered elsewhere (EXP1 and FNAME1 left them as they were); a preset is not remembered. Every other key in
//  photoshoot.json, and any key inside `lastExport` this version does not know, is kept as it was.
//

import Foundation
import LightTableKit

struct LastExportSettings: Equatable {
    static let key = "lastExport"

    var format: ExportSettings.Format
    var quality: Int
    var fullSize: Bool
    var longEdge: Int
    var colourSpace: ExportSettings.ColourSpace
    var bitDepth: Int
    var compression: ExportSettings.Compression
    var addCredit: Bool
    var alsoLowRes: Bool
    /// EXPORT-SCREEN: a percentage of each photo's own size (1 to 99); nil for full size or the long edge.
    var scale: Int?

    var json: [String: Any] {
        ["format": format.rawValue, "quality": quality, "fullSize": fullSize, "longEdge": longEdge, "colourSpace": colourSpace.rawValue,
         "bitDepth": bitDepth, "compression": compression.rawValue, "addCredit": addCredit, "alsoLowRes": alsoLowRes,
         // Always written, so an earlier export's scale never stays behind.
         "scale": scale ?? 100]
    }

    /// Nil unless every field reads: a half-readable record is left unused, never half applied.
    init?(json j: [String: Any]) {
        guard let format = (j["format"] as? String).flatMap(ExportSettings.Format.init(rawValue:)),
              let quality = j["quality"] as? Int, let fullSize = j["fullSize"] as? Bool, let longEdge = j["longEdge"] as? Int, longEdge > 0,
              let space = (j["colourSpace"] as? String).flatMap(ExportSettings.ColourSpace.init(rawValue:)),
              let depth = j["bitDepth"] as? Int, [8, 16].contains(depth),
              let compression = (j["compression"] as? String).flatMap(ExportSettings.Compression.init(rawValue:)),
              let credit = j["addCredit"] as? Bool, let low = j["alsoLowRes"] as? Bool else { return nil }
        (self.format, self.quality, self.fullSize, self.longEdge, colourSpace, bitDepth, self.compression, addCredit, alsoLowRes) =
            (format, quality, fullSize, longEdge, space, depth, compression, credit, low)
        // Absent in a record kept by an earlier build.
        scale = fullSize ? (j["scale"] as? Int).flatMap { (1..<100).contains($0) ? $0 : nil } : nil
    }

    init(format: ExportSettings.Format, quality: Int, fullSize: Bool, longEdge: Int, colourSpace: ExportSettings.ColourSpace,
         bitDepth: Int, compression: ExportSettings.Compression, addCredit: Bool, alsoLowRes: Bool, scale: Int? = nil) {
        (self.format, self.quality, self.fullSize, self.longEdge, self.colourSpace, self.bitDepth, self.compression, self.addCredit, self.alsoLowRes) =
            (format, quality, fullSize, longEdge, colourSpace, bitDepth, compression, addCredit, alsoLowRes)
        self.scale = scale
    }

    /// QUICK-RAW: the same record kept in preferences.json's `ui` map under `setting`.
    static func read(ui setting: String, in preferences: PreferencesStore) -> LastExportSettings? {
        (preferences.ui(setting) as? [String: Any]).flatMap(LastExportSettings.init(json:))
    }

    static func read(in photoshoot: URL) -> LastExportSettings? {
        (JSONFile.read(RecordStore.url(PhotoshootRecord.fileName, in: photoshoot))?[key] as? [String: Any]).flatMap(LastExportSettings.init(json:))
    }

    /// Records `settings` in photoshoot.json, keeping every other key. Nil when done, else one sentence.
    @discardableResult
    static func write(_ settings: LastExportSettings, in photoshoot: URL) -> String? {
        let url = RecordStore.url(PhotoshootRecord.fileName, in: photoshoot)
        // Never makes a record for a folder that has none.
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do {
            try JSONFile.write(url, version: PhotoshootRecord.currentVersion) { old in
                var out = old
                var inner = old[key] as? [String: Any] ?? [:]
                inner.merge(settings.json) { _, new in new }
                out[key] = inner
                return out
            }
            return nil
        } catch {
            return "The last export settings couldn't be kept in \(PhotoshootRecord.fileName): \(error.localizedDescription)"
        }
    }
}
