//
//  SidecarReader.swift
//  LightTable
//
//  Alpha 70: the one reader of XMP sidecars (moved out of LightCraft.swift), used by editApp, writtenByLightCraft,
//  sidecarProblem, EditOwner and SidecarWriter, so "unreadable" has one definition: `read(_:)` returns nil.
//

import CryptoKit
import Foundation

/// What a sidecar says about develop settings: LightCraft's `lc:settings` text, and whether it has Adobe `crs:` ones.
/// Prefixes are resolved through the file's own `xmlns:` declarations, as attributes or elements alike.
public final class SidecarReader: NSObject, XMLParserDelegate {
    public static let lc = "http://ns.lightcraft.app/lc/1.0/"
    public static let crs = "http://ns.adobe.com/camera-raw-settings/1.0/"
    /// Alpha 70: LightTable's own edit-owner marker (EditOwner).
    public static let lt = "http://ns.lighttable.app/lt/1.0/"
    /// AN1: Dublin Core, where Lightroom keeps a photo's caption (`dc:description`) and keywords (`dc:subject`).
    public static let dc = "http://purl.org/dc/elements/1.1/"
    /// `crs:` properties that change nothing in the rendering (LightCraft's `NON_ADJUSTMENT`, crates/engine/src/crs.rs, 0.21.1).
    public static let bookkeeping: Set<String> = [
        "Version", "ProcessVersion", "Name", "ShortName", "Group", "UUID", "PresetType", "SupportsAmount", "SupportsColor",
        "SupportsMonochrome", "SupportsHighDynamicRange", "SupportsNormalDynamicRange", "SupportsSceneReferred",
        "SupportsOutputReferred", "CameraModelRestriction", "Copyright", "ContactInfo", "HasSettings", "AlreadyApplied",
        "RawFileName", "HasCrop", "Cluster", "SupportsAmount2", "RequiresRGBTables", "SortName", "Description",
        "CropConstrainToWarp", "OverrideLookVignette", "AsShotTemperature", "AsShotTint", "CompatibleVersion",
        "CameraProfileDigest", "LensProfileDigest", "LensProfileName", "LensProfileFilename", "LensProfileIsEmbedded",
        "LensProfileSetup", "CropConstrainToUnitSquare",
    ]

    public private(set) var lcSettings: String?
    public private(set) var lcProperties = false
    public private(set) var crsAny = false
    public private(set) var crsAdjustments = false
    public private(set) var crsAlreadyApplied = false
    /// Alpha 70: every `crs:` adjustment as `name=value`, so a later Lightroom edit is seen even under LightTable's marker.
    public private(set) var crsValues: [String] = []
    /// Crop slice (#2687): Lightroom's crop properties (`HasCrop`, `CropAngle`, `CropTop`...), trimmed, by local name.
    public private(set) var crsCrop: [String: String] = [:]
    public private(set) var lt: [String: String] = [:]
    /// Neural slice 3a: `lt:neuralStrokes`, the NeuralStrokesFile JSON text.
    public var ltNeural: String? { lt["neuralStrokes"] }
    /// RF2: `lt:superDenoise`, `{"on":bool,"amount":0-100}` JSON text. Other `lt:` keys a reader does not know are ignored.
    public var ltSuperDenoise: String? { lt["superDenoise"] }
    /// G1c: `lt:grain`, the GrainSettings JSON text (Film Grain).
    public var ltGrain: String? { lt["grain"] }
    /// AN1: each `dc:` property's items by local name, trimmed and in order (an `x-default` item first), or its one plain
    /// value. Empty items are left out.
    public private(set) var dc: [String: [String]] = [:]
    /// The `dc:` property being read, its items so far, and whether the `rdf:li` open now is the `x-default` one.
    private var dcOpen: (local: String, items: [String], defaultItem: Bool)?
    private var scopes: [[String: String]] = []
    /// One per open element: its direct text, and a canonical form of its whole subtree (resolved names, sorted
    /// attributes, trimmed text, document order), so an `rdf:Seq` curve or mask is part of the `crs:` digest.
    private struct Open { var text = ""; var subtree = ""; var children = false }
    private var open: [Open] = []
    private var pending = ""

    /// The sidecar LightCraft's render will read for an original, where its own reading looks (`sidecar_candidates` in
    /// LightCraft's `crates/engine/src/sidecar.rs`): `<stem>.xmp` (`IMG_1234.xmp`), then `<name>.xmp` (`IMG_1234.CR3.xmp`).
    public static func sidecar(of original: URL) -> URL? {
        [original.deletingPathExtension(), original]
            .flatMap { base in ["xmp", "XMP", "Xmp"].map { base.appendingPathExtension($0) } }
            .first { url in
                var folder: ObjCBool = false
                return FileManager.default.fileExists(atPath: url.path, isDirectory: &folder) && !folder.boolValue
            }
    }

    /// The sidecar read, or nil when it can't be opened or isn't valid XML: the one definition of unreadable.
    public static func read(_ sidecar: URL) -> SidecarReader? {
        guard let data = try? Data(contentsOf: sidecar) else { return nil }
        return read(data)
    }

    public static func read(_ data: Data) -> SidecarReader? {
        let reader = SidecarReader()
        let parser = XMLParser(data: data)
        parser.delegate = reader
        return parser.parse() ? reader : nil
    }

    /// 12 hex of SHA-256 of the sorted `crs:` adjustments; the same text for none at all.
    public var crsDigest: String {
        SHA256.hash(data: Data(crsValues.sorted().joined(separator: "\n").utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
    }

    private func resolve(_ name: String) -> (namespace: String?, local: String) {
        let parts = name.split(separator: ":", maxSplits: 1).map(String.init)
        let (prefix, local) = parts.count == 2 ? (parts[0], parts[1]) : ("", name)
        return (scopes.reversed().lazy.compactMap { $0[prefix] }.first, local)
    }

    private func property(_ namespace: String?, _ local: String, _ value: String?) {
        if namespace == Self.lc { lcProperties = true }
        if namespace == Self.lc, local == "settings", let value { lcSettings = value }
        if namespace == Self.lt, let value { lt[local] = value.trimmingCharacters(in: .whitespacesAndNewlines) }
        if namespace == Self.dc, let value {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            dc[local] = trimmed.isEmpty ? [] : [trimmed]
        }
        guard namespace == Self.crs else { return }
        crsAny = true
        if local == "HasCrop" || local.hasPrefix("Crop"), let value { crsCrop[local] = value.trimmingCharacters(in: .whitespacesAndNewlines) }
        if local == "AlreadyApplied" {
            if value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "true" { crsAlreadyApplied = true }
        } else if !Self.bookkeeping.contains(local) {
            crsAdjustments = true
            crsValues.append("\(local)=\(value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")")
        }
    }

    public func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?,
                attributes: [String: String]) {
        let declares = { (key: String) in key == "xmlns" || key.hasPrefix("xmlns:") }
        scopes.append(Dictionary(attributes.filter { declares($0.key) }.map { ($0.key == "xmlns" ? "" : String($0.key.dropFirst(6)), $0.value) },
                                 uniquingKeysWith: { $1 }))
        for (key, value) in attributes where !declares(key) && key.contains(":") {
            let name = resolve(key)
            property(name.namespace, name.local, value)
        }
        let element = resolve(elementName)
        if element.namespace == Self.dc, dcOpen == nil { dcOpen = (element.local, [], false) }
        if element.namespace == XMPPacket.rdf, element.local == "li", dcOpen != nil { dcOpen?.defaultItem = attributes["xml:lang"] == "x-default" }
        flush()
        let canonical = { (name: String) in
            let resolved = self.resolve(name)
            return "{\(resolved.namespace ?? "")}\(resolved.local)"
        }
        let pairs = attributes.filter { !declares($0.key) }.map { "\(canonical($0.key))=\(String(reflecting: $0.value))" }.sorted()
        append("<\(([canonical(elementName)] + pairs).joined(separator: " "))>")
        if !open.isEmpty { open[open.count - 1].children = true }
        open.append(Open())
    }

    public func parser(_ parser: XMLParser, foundCharacters string: String) {
        pending += string
        if !open.isEmpty { open[open.count - 1].text += string }
    }

    public func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        let name = resolve(elementName)
        flush()
        let element = open.removeLast()
        append("</>")
        if name.namespace == XMPPacket.rdf, name.local == "li", let item = dcOpen {
            let text = element.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { if item.defaultItem { dcOpen?.items.insert(text, at: 0) } else { dcOpen?.items.append(text) } }
        } else if name.namespace == Self.dc, let item = dcOpen, item.local == name.local {
            dcOpen = nil
            if element.children {
                dc[name.local] = item.items
            } else {
                let text = element.text.trimmingCharacters(in: .whitespacesAndNewlines)
                dc[name.local] = text.isEmpty ? [] : [text]
            }
            scopes.removeLast()
            return
        }
        property(name.namespace, name.local, element.children ? element.subtree : element.text)
        scopes.removeLast()
    }

    private func append(_ token: String) {
        for index in open.indices { open[index].subtree += token }
    }

    private func flush() {
        let trimmed = pending.trimmingCharacters(in: .whitespacesAndNewlines)
        pending = ""
        if !trimmed.isEmpty { append(String(reflecting: trimmed)) }
    }
}
