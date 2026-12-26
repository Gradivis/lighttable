//
//  LegacySidecarWriter.swift
//  LightTableTests
//
//  Kit seam S2: the Mac's XMLDocument SidecarWriter as it was before LightTableKit's took its place, kept only so
//  SidecarWriterParityTests can show the two write the same XMP. Not used by the app.
//
//  Alpha 70: the one place LightTable writes an XMP sidecar. Compare-and-swap on the
//  sidecar's Cleanup.stamp (taken before reading, checked again just before the replace), the edit made in the file's
//  own XML so everything LightTable does not know is kept, an atomic replace, a `.bak` copy once, and never a write to
//  a sidecar SidecarReader can't read. Every write leaves the edit-owner marker (EditOwner). Never the engine's own save.
//  First sidecar: `create` makes a new one where there is none, and never replaces anything that is there.
//

import Foundation
import LightTableKit

enum LegacySidecarWriter {
    typealias Refusal = SidecarWriter.Refusal

    static let xmp = "http://ns.adobe.com/xap/1.0/"
    static let rdf = "http://www.w3.org/1999/02/22-rdf-syntax-ns#"

    static func backupURL(_ sidecar: URL) -> URL { sidecar.appendingPathExtension("bak") }

    /// Applies `edit` to the sidecar's XML and replaces the file with the result, or refuses and leaves it as it is.
    /// Returns the stamp the sidecar has now, for the next call's `expected`.
    @discardableResult
    static func update(sidecar: URL, expected: Cleanup.Stamp?, owner: EditApp = .lightCraft, now: Date = .now,
                       serialize: (XMLDocument) -> Data = LegacySidecarWriter.serialized, beforeReplace: () -> Void = {},
                       edit: (XMLDocument) throws -> Void) throws -> Cleanup.Stamp {
        guard let before = Cleanup.stamp(sidecar) else { throw Refusal.missing }
        guard before.regular else { throw Refusal.notAFile }
        guard let expected else { throw Refusal.expectedStampRequired }
        guard expected == before else { throw Refusal.changed }
        guard let data = try? Data(contentsOf: sidecar), SidecarReader.read(data) != nil,
              let doc = try? XMLDocument(data: data, options: parsing) else { throw Refusal.unreadable }
        guard isXMP(doc) else { throw Refusal.notXMP }
        try edit(doc)
        guard let edited = SidecarReader.read(serialized(doc)) else { throw Refusal.unreadable }
        guard isXMP(doc) else { throw Refusal.notXMP }
        mark(owner, at: now, crs: edited.crsDigest, in: doc)
        let out = serialize(doc)
        guard let reparsed = try? XMLDocument(data: out, options: parsing), shape(reparsed) == shape(doc) else { throw Refusal.reserialiseChanged }
        guard let written = SidecarReader.read(out) else { throw Refusal.unreadable }
        // The edit as the reader saw it, kept through marking, and the marker itself, or nothing is written.
        guard written.lt["editor"] == owner.rawValue, written.lt["crs"] == edited.crsDigest,
              written.crsDigest == edited.crsDigest, written.lcSettings == edited.lcSettings,
              written.ltNeural == edited.ltNeural else { throw Refusal.notXMP }

        let fm = FileManager.default
        let temporary = sidecar.deletingLastPathComponent().appending(path: ".\(sidecar.lastPathComponent)-lighttable-\(UUID().uuidString.prefix(8)).tmp")
        // Only the hidden file this write made, never anything else. Registered before the write: a failed or partial write
        // must not leave it behind.
        defer { if fm.fileExists(atPath: temporary.path) { try? fm.removeItem(at: temporary) } }
        try out.write(to: temporary, options: .withoutOverwriting)
        // The sidecar as LightTable first found it, kept once: a copy of the bytes read, never a move, never overwritten.
        do { try data.write(to: backupURL(sidecar), options: .withoutOverwriting) } catch CocoaError.fileWriteFileExists {}
        guard Cleanup.stamp(sidecar) == before else { throw Refusal.changed }
        beforeReplace()
        // The replaced file is kept under a hidden name until it is known to be the one that was read: a write that
        // landed in the gap between the check and the replace is put back, never lost.
        let kept = sidecar.deletingLastPathComponent().appending(path: ".\(sidecar.lastPathComponent)-lighttable-kept-\(UUID().uuidString.prefix(8))")
        _ = try fm.replaceItemAt(sidecar, withItemAt: temporary, backupItemName: kept.lastPathComponent, options: .withoutDeletingBackupItem)
        if Cleanup.stamp(kept) != before {
            _ = try fm.replaceItemAt(sidecar, withItemAt: kept)
            throw Refusal.changed
        }
        try? fm.removeItem(at: kept)
        guard let after = Cleanup.stamp(sidecar) else { throw Refusal.missing }
        return after
    }

    /// First sidecar: a new XMP for an original that has none, made from an empty packet
    /// with `edit` and the edit-owner marker, under the same read-back guards as `update`. Written to a hidden file beside
    /// it, then renamed with RENAME_EXCL, so it never replaces anything: whatever is at the name (or `.xmp`/`.XMP`/`.Xmp`
    /// of the same stem) when it is checked or when it is renamed is refused as `exists` and left untouched. No `.bak`.
    @discardableResult
    static func create(sidecar: URL, owner: EditApp = .lightCraft, now: Date = .now,
                       serialize: (XMLDocument) -> Data = LegacySidecarWriter.serialized, beforeRename: () -> Void = {},
                       edit: (XMLDocument) throws -> Void) throws -> Cleanup.Stamp {
        let fm = FileManager.default
        let folder = sidecar.deletingLastPathComponent()
        var isFolder: ObjCBool = false
        guard fm.fileExists(atPath: folder.path, isDirectory: &isFolder), isFolder.boolValue else { throw Refusal.folderMissing }
        guard !taken(sidecar) else { throw Refusal.exists }
        guard let doc = try? XMLDocument(data: Data(emptyPacket.utf8), options: parsing) else { throw Refusal.notXMP }
        try edit(doc)
        guard let edited = SidecarReader.read(serialized(doc)) else { throw Refusal.unreadable }
        guard isXMP(doc) else { throw Refusal.notXMP }
        mark(owner, at: now, crs: edited.crsDigest, in: doc)
        let out = serialize(doc)
        guard let reparsed = try? XMLDocument(data: out, options: parsing), shape(reparsed) == shape(doc) else { throw Refusal.reserialiseChanged }
        guard let written = SidecarReader.read(out) else { throw Refusal.unreadable }
        guard written.lt["editor"] == owner.rawValue, written.lt["crs"] == edited.crsDigest, written.crsDigest == edited.crsDigest,
              let settings = written.lcSettings, settings == edited.lcSettings, written.ltNeural == edited.ltNeural else { throw Refusal.notXMP }

        let temporary = folder.appending(path: ".\(sidecar.lastPathComponent)-lighttable-\(UUID().uuidString.prefix(8)).tmp")
        // Only the hidden file this call made, never anything else. Registered before the write so a partial write is cleaned.
        defer { if Cleanup.stamp(temporary) != nil { try? fm.removeItem(at: temporary) } }
        do { try out.write(to: temporary, options: .withoutOverwriting) } catch { throw Refusal.cannotWrite }
        beforeRename()
        guard !taken(sidecar) else { throw Refusal.exists }
        guard renamex_np(temporary.path, sidecar.path, UInt32(RENAME_EXCL)) == 0 else {
            throw errno == EEXIST ? Refusal.exists : Refusal.cannotWrite
        }
        guard let after = Cleanup.stamp(sidecar) else { throw Refusal.missing }
        return after
    }

    /// The smallest XMP packet `set` can write into: one `rdf:Description` with the namespaces LightTable uses declared.
    private static let emptyPacket = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="\(rdf)"><rdf:Description rdf:about="" \
        xmlns:xmp="\(xmp)" xmlns:lc="\(SidecarReader.lc)" xmlns:lt="\(SidecarReader.lt)"/></rdf:RDF></x:xmpmeta>
        """

    /// Anything at all (lstat, so a folder or a broken link counts) at the name or a case variant of its stem's `.xmp`.
    private static func taken(_ sidecar: URL) -> Bool {
        let stem = sidecar.deletingPathExtension()
        return ([sidecar] + ["xmp", "XMP", "Xmp"].map { stem.appendingPathExtension($0) }).contains { Cleanup.stamp($0) != nil }
    }

    /// LightCraft's develop settings (`lc:settings`, JSON text), replacing the ones there. Adobe `crs:` values are left.
    static func setSettings(_ json: String, in doc: XMLDocument) { set(json, SidecarReader.lc, prefix: "lc", local: "settings", in: doc) }

    /// Neural slice 3a: the neural strokes (`lt:neuralStrokes`, NeuralStrokesFile JSON text), always set whole. There is no
    /// remove: nil writes the empty list.
    static func setNeural(_ json: String?, in doc: XMLDocument) {
        set(json ?? NeuralStrokesFile.encode([]), SidecarReader.lt, prefix: "lt", local: "neuralStrokes", in: doc)
    }

    /// `xmp:Rating` only: label, title, keywords and everything else stay as they are.
    static func setRating(_ rating: Int, in doc: XMLDocument) { set(String(rating), xmp, prefix: "xmp", local: "Rating", in: doc) }

    private static let dates: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func date(_ text: String) -> Date? { dates.date(from: text) }

    private static func mark(_ owner: EditApp, at now: Date, crs: String, in doc: XMLDocument) {
        set(owner.rawValue, SidecarReader.lt, prefix: "lt", local: "editor", in: doc)
        set(dates.string(from: now), SidecarReader.lt, prefix: "lt", local: "edited", in: doc)
        set(crs, SidecarReader.lt, prefix: "lt", local: "crs", in: doc)
    }

    /// Character references and entities resolved on reading: kept as written, libxml2 emits the text beside them
    /// unescaped, so `&lt;b&gt;x&lt;/b&gt; &#8364;` would come back as a `<b>` element.
    private static let parsing = XMLNode.Options.nodePreserveAll.subtracting([.nodePreserveCharacterReferences, .nodePreserveEntities])

    /// Element names, their attributes (sorted) and text, in document order: what a re-serialise must never change.
    private static func shape(_ node: XMLNode) -> [String] {
        let own: [String] = switch node.kind {
        case .element:
            ["<\(node.name ?? "")"] + ((node as? XMLElement)?.attributes ?? []).map { "@\($0.name ?? "")=\($0.stringValue ?? "")" }.sorted()
        case .text: ["\"\(node.stringValue ?? "")"]
        default: []
        }
        return own + (node.children ?? []).flatMap(shape)
    }

    /// The document's own nodes in order, without an `<?xml?>` declaration it did not have.
    static func serialized(_ doc: XMLDocument) -> Data {
        Data(((doc.children ?? []).map { $0.xmlString(options: [.nodePreserveAll]) }.joined(separator: "\n") + "\n").utf8)
    }

    private static func elements(_ doc: XMLDocument) -> [XMLElement] {
        var out: [XMLElement] = []
        func walk(_ node: XMLNode) {
            if let element = node as? XMLElement { out.append(element) }
            node.children?.forEach(walk)
        }
        doc.rootElement().map(walk)
        return out
    }

    /// An `x:xmpmeta` or `rdf:RDF` root holding at least one `rdf:Description`, where `set` can put a property.
    private static func isXMP(_ doc: XMLDocument) -> Bool {
        guard let root = doc.rootElement(),
              `is`(root.name, "adobe:ns:meta/", "xmpmeta", at: root) || `is`(root.name, rdf, "RDF", at: root) else { return false }
        return elements(doc).contains { `is`($0.name, rdf, "Description", at: $0) }
    }

    private static func `is`(_ name: String?, _ namespace: String, _ local: String, at element: XMLElement) -> Bool {
        guard let name, name.contains(":") else { return false }
        return XMLNode.localName(forName: name) == local && element.resolveNamespace(forName: name)?.stringValue == namespace
    }

    /// The property set where it is (an element or an attribute of an rdf:Description), else added to the first
    /// rdf:Description, declaring its namespace there when needed.
    private static func set(_ value: String, _ namespace: String, prefix: String, local: String, in doc: XMLDocument) {
        let all = elements(doc)
        if let element = all.first(where: { `is`($0.name, namespace, local, at: $0) }) {
            element.stringValue = value
            return
        }
        let descriptions = all.filter { `is`($0.name, rdf, "Description", at: $0) }
        for description in descriptions {
            if let attribute = description.attributes?.first(where: { `is`($0.name, namespace, local, at: description) }) {
                attribute.stringValue = value
                return
            }
        }
        guard let description = descriptions.first else { return }
        var name = prefix
        while let bound = description.resolveNamespace(forName: name + ":x"), bound.stringValue != namespace { name += "x" }
        if description.resolveNamespace(forName: name + ":x") == nil {
            description.addNamespace(XMLNode.namespace(withName: name, stringValue: namespace) as! XMLNode)
        }
        description.addChild(XMLElement(name: "\(name):\(local)", stringValue: value))
    }
}
