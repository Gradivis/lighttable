//
//  ExportPresets.swift
//  LightTable
//
//  EXP1: export presets are user data. A platform's file requirements live on its customer's
//  record (`exportTarget` on client.json or on a licences.json buyer); the export sheet's preset reads them from there.
//  Presets with no customer (Print master) are kept in preferences.json `exportPresets`. Wording is PLACEHOLDER
//  (ExportPresetWords).
//

import CoreGraphics
import Foundation
import LightTableKit

/// What a platform takes: the settings the export sheet is given, and the rules a file must meet.
struct ExportTarget: Hashable, Sendable {
    var format: ExportSettings.Format = .jpeg
    var quality = ExportSettings.defaultQuality
    var colourSpace: ExportSettings.ColourSpace = .sRGB
    var bitDepth = 8
    /// Nil: full resolution.
    var longEdge: Int?
    var credit = true
    var minLongSide: Int?
    var minShortSide: Int?
    /// Megabytes of 1,000,000 bytes.
    var maxMegabytes: Double?
    /// An unmet minimum size stops the export; otherwise every unmet rule is a warning.
    var blocks = false
    /// False: the platform's rules are not confirmed yet (shown beside the preset).
    var confirmed = true

    static let key = "exportTarget"

    var settings: ExportSettings {
        ExportSettings(format: format, quality: quality, longEdge: longEdge, colourSpace: colourSpace, bitDepth: bitDepth)
    }

    var hasSizeRules: Bool { minLongSide != nil || minShortSide != nil }

    init(format: ExportSettings.Format = .jpeg, quality: Int = ExportSettings.defaultQuality, colourSpace: ExportSettings.ColourSpace = .sRGB,
         bitDepth: Int? = nil, longEdge: Int? = nil, credit: Bool = true, minLongSide: Int? = nil, minShortSide: Int? = nil,
         maxMegabytes: Double? = nil, blocks: Bool = false, confirmed: Bool = true) {
        (self.format, self.quality, self.colourSpace, self.bitDepth) = (format, quality, colourSpace, bitDepth ?? format.defaultBitDepth)
        (self.longEdge, self.credit, self.minLongSide, self.minShortSide) = (longEdge, credit, minLongSide, minShortSide)
        (self.maxMegabytes, self.blocks, self.confirmed) = (maxMegabytes, blocks, confirmed)
    }

    /// Nil when absent, or not a target this LightTable can read (another build's format): such a value is left as it is.
    init?(json value: Any?) {
        guard let o = value as? [String: Any], let format = (o["format"] as? String).flatMap(ExportSettings.Format.init(rawValue:)) else { return nil }
        var colour = ExportSettings.ColourSpace.sRGB
        if let raw = o["colourSpace"] {
            guard let known = (raw as? String).flatMap(ExportSettings.ColourSpace.init(rawValue:)) else { return nil }
            colour = known
        }
        func int(_ key: String) -> Int? { Self.number(o[key]).flatMap { Int(exactly: $0.rounded()) } }
        func bool(_ key: String, _ fallback: Bool) -> Bool { WebshopJSON.bool(o[key]) ?? fallback }
        self.init(format: format, quality: int("quality") ?? ExportSettings.defaultQuality, colourSpace: colour, bitDepth: int("bitDepth"),
                  longEdge: int("longEdge"), credit: bool("credit", true), minLongSide: int("minLongSide"), minShortSide: int("minShortSide"),
                  maxMegabytes: Self.number(o["maxMegabytes"]), blocks: bool("blocks", false), confirmed: bool("confirmed", true))
    }

    private static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number.doubleValue
    }

    /// The fields this LightTable owns, written over `old` (its other keys kept).
    func json(over old: Any?) -> [String: Any] {
        var out = old as? [String: Any] ?? [:]
        out["format"] = format.rawValue
        out["quality"] = quality
        out["colourSpace"] = colourSpace.rawValue
        out["bitDepth"] = bitDepth
        out["longEdge"] = longEdge
        out["credit"] = credit
        out["minLongSide"] = minLongSide
        out["minShortSide"] = minShortSide
        out["maxMegabytes"] = maxMegabytes
        out["blocks"] = blocks
        out["confirmed"] = confirmed
        return out
    }

    /// Writes `target` as `object`'s `exportTarget`: left as it is when it already reads so (another build's unreadable
    /// value too, while none is set here), taken off for nil.
    static func write(_ target: ExportTarget?, into object: inout [String: Any]) {
        guard ExportTarget(json: object[key]) != target else { return }
        object[key] = target.map { $0.json(over: object[key]) }
    }
}

/// The presets LightTable starts with, each seeded once.
enum ExportPresetSeeds {
    static let printMaster = ExportTarget(format: .tiff, colourSpace: .adobeRGB, bitDepth: 16)
}

/// A preset with no customer, kept in preferences.json `exportPresets`: {"<id>": {"name", "target": {…}}}, merged entry
/// by entry. Seeded once while the key is absent; after that the stored map is the list, even if empty.
struct OwnExportPreset: Equatable, Sendable {
    var id: String
    var name: String
    var target: ExportTarget

    static let key = "exportPresets"
    static let seeded = [OwnExportPreset(id: "print-master", name: "Print master", target: ExportPresetSeeds.printMaster)]

    static func records(in store: PreferencesStore = .shared) -> [OwnExportPreset] {
        if store.holdsUnreadable(key) { return [] }
        guard let stored = store.object(forKey: key) else {
            for preset in seeded { save(preset, in: store) }
            return seeded
        }
        guard let map = stored as? [String: Any] else { return [] }
        return map.compactMap { id, value -> OwnExportPreset? in
            guard let entry = value as? [String: Any], let target = ExportTarget(json: entry["target"]) else { return nil }
            return OwnExportPreset(id: id, name: entry["name"] as? String ?? id, target: target)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Adds or replaces the preset, keeping the fields of its stored entry this version doesn't write.
    static func save(_ preset: OwnExportPreset, in store: PreferencesStore = .shared) {
        if store.holdsUnreadable(key) { return }
        var all = store.object(forKey: key) as? [String: Any] ?? [:]
        var entry = all[preset.id] as? [String: Any] ?? [:]
        entry["name"] = preset.name
        entry["target"] = preset.target.json(over: entry["target"])
        all[preset.id] = entry
        store.set(all, forKey: key)
    }

    static func remove(id: String, in store: PreferencesStore = .shared) {
        guard !store.holdsUnreadable(key), var all = store.object(forKey: key) as? [String: Any], all[id] != nil else { return }
        all[id] = nil
        store.set(all, forKey: key)
    }
}

/// One choice in the export sheet's preset picker.
struct ExportPreset: Identifiable, Equatable, Sendable {
    enum Owner: Hashable, Sendable {
        /// A client with a folder (its client.json).
        case client(folder: URL)
        case buyer(id: String)
        case own(id: String)
    }

    var owner: Owner
    var name: String
    var target: ExportTarget

    var id: String {
        switch owner {
        case let .client(folder): "client:" + folder.path
        case let .buyer(id): "buyer:" + id
        case let .own(id): "own:" + id
        }
    }

    /// Every customer with requirements, by name, then the presets with no customer. A buyer given a folder (CU2) is
    /// listed once, as its client; its client.json's requirements win, else the buyer's are read.
    static func all(clients: [Client], buyers: [LicenceFile.Buyer], own: [OwnExportPreset]) -> [ExportPreset] {
        let adopted = Set(clients.compactMap(\.fromBuyer))
        let fromClients = clients.compactMap { client -> ExportPreset? in
            guard let folder = client.folder,
                  let target = client.exportTarget ?? client.fromBuyer.flatMap({ id in buyers.first { $0.id == id }?.exportTarget }) else { return nil }
            return ExportPreset(owner: .client(folder: folder), name: client.name, target: target)
        }
        let fromBuyers = buyers.filter { !adopted.contains($0.id) }.compactMap { buyer in
            buyer.exportTarget.map { ExportPreset(owner: .buyer(id: buyer.id), name: buyer.name, target: $0) }
        }
        let customers = (fromClients + fromBuyers).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return customers + own.map { ExportPreset(owner: .own(id: $0.id), name: $0.name, target: $0.target) }
    }
}

/// What a file made with a preset falls short of.
enum ExportRequirementCheck {
    enum Unmet: Equatable {
        case longSide(have: Int, need: Int)
        case shortSide(have: Int, need: Int)
        /// The output's size can't be read, so a minimum can't be checked.
        case unknownSize
        case tooLarge(bytes: Int, maxMegabytes: Double)

        var isSize: Bool { if case .tooLarge = self { false } else { true } }
    }

    /// `sides`: the output's long and short side; `bytes`: its size (estimated before, real after), when known.
    static func unmet(_ target: ExportTarget, sides: (long: Int, short: Int)?, bytes: Int?) -> [Unmet] {
        var out: [Unmet] = []
        if target.hasSizeRules {
            if let sides {
                if let need = target.minLongSide, sides.long < need { out.append(.longSide(have: sides.long, need: need)) }
                if let need = target.minShortSide, sides.short < need { out.append(.shortSide(have: sides.short, need: need)) }
            } else {
                out.append(.unknownSize)
            }
        }
        if let max = target.maxMegabytes, let bytes, Double(bytes) > max * 1_000_000 { out.append(.tooLarge(bytes: bytes, maxMegabytes: max)) }
        return out
    }

    /// Whether these stop the export: a size rule unmet under a preset that blocks.
    static func blocks(_ unmet: [Unmet], target: ExportTarget) -> Bool { target.blocks && unmet.contains(where: \.isSize) }
}

/// PLACEHOLDER WORDING: The user to change.
enum ExportPresetWords {
    static let preset = "Preset"
    static let none = "None"
    static let unconfirmed = "(requirements not confirmed)"
    static func pickerName(_ preset: ExportPreset) -> String { preset.target.confirmed ? preset.name : preset.name + " " + unconfirmed }
    static func meets(_ name: String) -> String { "Every photo meets \(name)'s requirements." }
    static func unmet(_ unmet: ExportRequirementCheck.Unmet) -> String {
        switch unmet {
        case let .longSide(have, need): "its long side is \(pixels(have)), under \(pixels(need))"
        case let .shortSide(have, need): "its short side is \(pixels(have)), under \(pixels(need))"
        case .unknownSize: "its size can't be read, so the minimum can't be checked"
        case let .tooLarge(bytes, max): "it is about \(megabytes(Double(bytes) / 1_000_000)), over \(megabytes(max))"
        }
    }
    static func line(_ name: String, photo: String, unmet: [ExportRequirementCheck.Unmet], others: Int, blocks: Bool) -> String {
        let more = others > 0 ? " (and \(others) more)" : ""
        let head = blocks ? "Export is off: \(name) needs more. " : "\(name): "
        return head + photo + ": " + unmet.map(Self.unmet).joined(separator: "; ") + more + "."
    }
    static func writtenTooLarge(_ name: String, bytes: Int, max: Double) -> String {
        "it is \(megabytes(Double(bytes) / 1_000_000)), over \(name)'s \(megabytes(max))"
    }
    static func pixels(_ value: Int) -> String { value.formatted(.number.locale(Locale(identifier: "en_GB"))) + " px" }
    static func megabytes(_ value: Double) -> String {
        value == value.rounded() ? "\(Int(value)) MB" : String(format: "%.1f MB", value)
    }

    // Editing (the customer page and the export sheet).
    static let cardTitle = "Export Preset"
    static let cardNone = "No export preset. Add one to keep this customer's file requirements, and to choose it in Export."
    static let add = "Add Export Preset…"
    static let edit = "Edit…"
    static let remove = "Remove"
    static let editPreset = "Edit Preset…"
    static let editorTitle = "Export Preset"
    static let fullResolution = "Full resolution"
    static let minLongSide = "Minimum long side"
    static let minShortSide = "Minimum short side"
    static let maxSize = "Largest file"
    static let blocksToggle = "Below the minimum, Export is off (else a warning)"
    static let confirmedToggle = "Requirements confirmed with the platform"
    static let addCredit = "Add artist and copyright"
    static let noLimit = "none"
    static let save = "Save"
    static let cancel = "Cancel"
    static let customerGone = "That customer can't be found any more, so nothing was changed."
    static func summary(_ target: ExportTarget) -> String {
        var parts = [ExportWords.formatName(target.format)]
        if target.format == .jpeg || target.format == .jxl { parts.append("q\(target.quality)") }
        parts.append(ExportWords.colour(target.colourSpace))
        parts.append("\(target.bitDepth)-bit")
        parts.append(target.longEdge.map { pixels($0) + " long edge" } ?? fullResolution.lowercased())
        if target.credit { parts.append("credit") }
        var rules: [String] = []
        if let side = target.minLongSide { rules.append("long side at least \(pixels(side))") }
        if let side = target.minShortSide { rules.append("short side at least \(pixels(side))") }
        if let max = target.maxMegabytes { rules.append("under \(megabytes(max))") }
        var text = parts.joined(separator: ", ")
        if !rules.isEmpty { text += ". " + rules.joined(separator: ", ") + (target.blocks ? " (blocks)" : " (warns)") }
        if !target.confirmed { text += ". " + unconfirmed.trimmingCharacters(in: CharacterSet(charactersIn: "()")).capitalizedFirst }
        return text
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

extension Library {
    /// EXP1: the export sheet's presets, read now from the customers' records and preferences.json.
    func exportPresets(in store: PreferencesStore = .shared) -> [ExportPreset] {
        ExportPreset.all(clients: allClients, buyers: licences.buyers, own: OwnExportPreset.records(in: store))
    }

    /// EXP1: the customer page's Add, Edit and Remove (nil). Nil when done, else one sentence.
    func saveExportTarget(_ target: ExportTarget?, for owner: ExportPreset.Owner, name: String = "", in store: PreferencesStore = .shared) async -> String? {
        switch owner {
        case let .client(folder):
            guard var client = allClients.first(where: { $0.folder == folder }) else { return ExportPresetWords.customerGone }
            client.exportTarget = target
            do { try ClientStore.write(client) } catch { return error.localizedDescription }
            reloadClients()
            return nil
        case let .buyer(id):
            guard var buyer = licences.buyer(id) else { return ExportPresetWords.customerGone }
            buyer.exportTarget = target
            return await changeLicences(.saveBuyer(buyer))
        case let .own(id):
            if let target { OwnExportPreset.save(OwnExportPreset(id: id, name: name, target: target), in: store) } else { OwnExportPreset.remove(id: id, in: store) }
            return nil
        }
    }
}
