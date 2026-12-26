//
//  SidecarWriter.swift
//  LightTableKit
//
//  Alpha 70: the one place LightTable writes an XMP sidecar. Compare-and-swap on the
//  sidecar's PathStamp (taken before reading, checked again just before the replace), the edit made in the file's own
//  bytes (XMPPacket) so everything LightTable does not know is kept, an atomic replace, a `.bak` copy once, and never a
//  write to a sidecar SidecarReader can't read. Every write leaves the edit-owner marker (EditOwner). Never the engine's
//  own save. First sidecar: `create` makes a new one where there is none, and never replaces anything that is there.
//  Kit seam S2: moved from the Mac app, XMLDocument replaced by XMPPacket so iOS can write the same sidecars.
//

import Foundation
import os

public enum SidecarWriter {
    public enum Refusal: Error, Equatable {
        case missing
        /// A folder, a link or anything else that isn't a plain file.
        case notAFile
        /// Changed since it was seen (`expected`) or since it was read, by another app most likely: left as it is.
        case changed
        /// SidecarReader can't read it (the one definition of unreadable), or the edit made it so.
        case unreadable
        /// No `expected` stamp for a sidecar that exists: the caller must say which version it saw.
        case expectedStampRequired
        /// Valid XML but no XMP packet (`x:xmpmeta` or `rdf:RDF` root with an `rdf:Description`), or the edit and the
        /// edit-owner marker did not land in it.
        case notXMP
        /// The serialised XML, read back, has other elements or text than the edited document: never written.
        case reserialiseChanged
        /// `create` only: something (a file, a folder, a link, even a broken one) is already at the name or a case
        /// variant of it. Left as it is.
        case exists
        /// `create` only: the folder beside the original isn't there, or isn't a folder.
        case folderMissing
        /// `create` only: the folder can't be written to (read-only volume, permissions). Nothing was made.
        case cannotWrite
    }

    public static let xmp = "http://ns.adobe.com/xap/1.0/"
    public static let rdf = XMPPacket.rdf

    public static func backupURL(_ sidecar: URL) -> URL { sidecar.appendingPathExtension("bak") }

    /// MIGRATE-WB: folders whose files are being copied elsewhere now. No sidecar inside one is written meanwhile
    /// (`cannotWrite`), so the copy never misses an edit and the folder is only read.
    private static let frozen = OSAllocatedUnfairLock<[String: Int]>(initialState: [:])

    public static func freeze(_ folder: URL) {
        let path = frozenKey(folder).path
        frozen.withLock { $0[path, default: 0] += 1 }
    }

    public static func thaw(_ folder: URL) {
        let path = frozenKey(folder).path
        frozen.withLock { held in
            if let n = held[path], n > 1 { held[path] = n - 1 } else { held[path] = nil }
        }
    }

    /// Standardized from the nearest folder that is there: standardizing drops `/private` only from a path that exists,
    /// so a sidecar not made yet would otherwise never match its frozen folder.
    private static func frozenKey(_ url: URL) -> URL {
        var existing = url.standardizedFileURL
        var tail: [String] = []
        while !FileManager.default.fileExists(atPath: existing.path), existing.path != "/" {
            tail.insert(existing.lastPathComponent, at: 0)
            existing = existing.deletingLastPathComponent()
        }
        var out = existing.standardizedFileURL
        for part in tail { out.append(path: part) }
        return out
    }

    public static func isFrozen(_ url: URL) -> Bool {
        let parts = frozenKey(url).pathComponents
        return frozen.withLock { $0.keys.contains { parts.starts(with: URL(fileURLWithPath: $0).pathComponents) } }
    }

    /// Applies `edit` to the sidecar's XMP and replaces the file with the result, or refuses and leaves it as it is.
    /// Returns the stamp the sidecar has now, for the next call's `expected`. AN1: `marksOwner` false (a caption or
    /// keywords, never a develop setting) leaves the edit-owner marker as it is, so who edited the photo is unchanged.
    @discardableResult
    public static func update(sidecar: URL, expected: PathStamp?, owner: EditApp = .lightCraft, marksOwner: Bool = true, now: Date = .now,
                              serialize: (XMPPacket) -> Data = SidecarWriter.serialized, beforeReplace: () -> Void = {},
                              edit: (XMPPacket) throws -> Void) throws -> PathStamp {
        guard !isFrozen(sidecar) else { throw Refusal.cannotWrite }
        guard let before = PathStamp.of(sidecar) else { throw Refusal.missing }
        guard before.regular else { throw Refusal.notAFile }
        guard let expected else { throw Refusal.expectedStampRequired }
        guard expected == before else { throw Refusal.changed }
        guard let data = try? Data(contentsOf: sidecar), SidecarReader.read(data) != nil, let doc = XMPPacket(data) else { throw Refusal.unreadable }
        guard doc.isXMP else { throw Refusal.notXMP }
        try edit(doc)
        guard let edited = SidecarReader.read(serialized(doc)) else { throw Refusal.unreadable }
        guard doc.isXMP else { throw Refusal.notXMP }
        if marksOwner { mark(owner, at: now, crs: edited.crsDigest, in: doc) }
        let out = serialize(doc)
        guard let shape = XMPPacket.shape(out), shape == XMPPacket.shape(doc.data) else { throw Refusal.reserialiseChanged }
        guard let written = SidecarReader.read(out) else { throw Refusal.unreadable }
        // The edit as the reader saw it, kept through marking, and the marker itself, or nothing is written.
        guard !marksOwner || written.lt["editor"] == owner.rawValue && written.lt["crs"] == edited.crsDigest,
              written.crsDigest == edited.crsDigest, written.lcSettings == edited.lcSettings, written.dc == edited.dc,
              written.ltNeural == edited.ltNeural, written.ltSuperDenoise == edited.ltSuperDenoise,
              written.ltGrain == edited.ltGrain else { throw Refusal.notXMP }

        let fm = FileManager.default
        let temporary = sidecar.deletingLastPathComponent().appending(path: ".\(sidecar.lastPathComponent)-lighttable-\(UUID().uuidString.prefix(8)).tmp")
        // Only the hidden file this write made, never anything else. Registered before the write: a failed or partial write
        // must not leave it behind.
        defer { if fm.fileExists(atPath: temporary.path) { try? fm.removeItem(at: temporary) } }
        try out.write(to: temporary, options: .withoutOverwriting)
        // The sidecar as LightTable first found it, kept once: a copy of the bytes read, never a move, never overwritten.
        do { try data.write(to: backupURL(sidecar), options: .withoutOverwriting) } catch CocoaError.fileWriteFileExists {}
        guard PathStamp.of(sidecar) == before else { throw Refusal.changed }
        beforeReplace()
        // The replaced file is kept under a hidden name until it is known to be the one that was read: a write that
        // landed in the gap between the check and the replace is put back, never lost.
        let kept = sidecar.deletingLastPathComponent().appending(path: ".\(sidecar.lastPathComponent)-lighttable-kept-\(UUID().uuidString.prefix(8))")
        _ = try fm.replaceItemAt(sidecar, withItemAt: temporary, backupItemName: kept.lastPathComponent, options: .withoutDeletingBackupItem)
        if PathStamp.of(kept) != before {
            _ = try fm.replaceItemAt(sidecar, withItemAt: kept)
            throw Refusal.changed
        }
        try? fm.removeItem(at: kept)
        guard let after = PathStamp.of(sidecar) else { throw Refusal.missing }
        return after
    }

    /// First sidecar: a new XMP for an original that has none, made from an empty packet
    /// with `edit` and the edit-owner marker, under the same read-back guards as `update`. Written to a hidden file beside
    /// it, then renamed with RENAME_EXCL, so it never replaces anything: whatever is at the name (or `.xmp`/`.XMP`/`.Xmp`
    /// of the same stem) when it is checked or when it is renamed is refused as `exists` and left untouched. No `.bak`.
    /// AN1: `marksOwner` false makes a sidecar for a caption alone: no marker and no develop settings.
    @discardableResult
    public static func create(sidecar: URL, owner: EditApp = .lightCraft, marksOwner: Bool = true, now: Date = .now,
                              serialize: (XMPPacket) -> Data = SidecarWriter.serialized, beforeRename: () -> Void = {},
                              edit: (XMPPacket) throws -> Void) throws -> PathStamp {
        guard !isFrozen(sidecar) else { throw Refusal.cannotWrite }
        let fm = FileManager.default
        let folder = sidecar.deletingLastPathComponent()
        var isFolder: ObjCBool = false
        guard fm.fileExists(atPath: folder.path, isDirectory: &isFolder), isFolder.boolValue else { throw Refusal.folderMissing }
        guard !taken(sidecar) else { throw Refusal.exists }
        guard let doc = XMPPacket(Data(emptyPacket.utf8)) else { throw Refusal.notXMP }
        try edit(doc)
        guard let edited = SidecarReader.read(serialized(doc)) else { throw Refusal.unreadable }
        guard doc.isXMP else { throw Refusal.notXMP }
        if marksOwner { mark(owner, at: now, crs: edited.crsDigest, in: doc) }
        let out = serialize(doc)
        guard let shape = XMPPacket.shape(out), shape == XMPPacket.shape(doc.data) else { throw Refusal.reserialiseChanged }
        guard let written = SidecarReader.read(out) else { throw Refusal.unreadable }
        guard !marksOwner || written.lt["editor"] == owner.rawValue && written.lt["crs"] == edited.crsDigest && written.lcSettings != nil,
              written.crsDigest == edited.crsDigest, written.lcSettings == edited.lcSettings, written.dc == edited.dc,
              written.ltNeural == edited.ltNeural, written.ltSuperDenoise == edited.ltSuperDenoise,
              written.ltGrain == edited.ltGrain else { throw Refusal.notXMP }

        let temporary = folder.appending(path: ".\(sidecar.lastPathComponent)-lighttable-\(UUID().uuidString.prefix(8)).tmp")
        // Only the hidden file this call made, never anything else. Registered before the write so a partial write is cleaned.
        defer { if PathStamp.of(temporary) != nil { try? fm.removeItem(at: temporary) } }
        do { try out.write(to: temporary, options: .withoutOverwriting) } catch { throw Refusal.cannotWrite }
        beforeRename()
        guard !taken(sidecar) else { throw Refusal.exists }
        guard renamex_np(temporary.path, sidecar.path, UInt32(RENAME_EXCL)) == 0 else {
            throw errno == EEXIST ? Refusal.exists : Refusal.cannotWrite
        }
        guard let after = PathStamp.of(sidecar) else { throw Refusal.missing }
        return after
    }

    /// The smallest XMP packet `set` can write into: one `rdf:Description` with the namespaces LightTable uses declared.
    static let emptyPacket = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="\(rdf)"><rdf:Description rdf:about="" \
        xmlns:xmp="\(xmp)" xmlns:lc="\(SidecarReader.lc)" xmlns:lt="\(SidecarReader.lt)"/></rdf:RDF></x:xmpmeta>
        """

    /// Anything at all (lstat, so a folder or a broken link counts) at the name or a case variant of its stem's `.xmp`.
    private static func taken(_ sidecar: URL) -> Bool {
        let stem = sidecar.deletingPathExtension()
        return ([sidecar] + ["xmp", "XMP", "Xmp"].map { stem.appendingPathExtension($0) }).contains { PathStamp.of($0) != nil }
    }

    /// LightCraft's develop settings (`lc:settings`, JSON text), replacing the ones there. Adobe `crs:` values are left.
    public static func setSettings(_ json: String, in doc: XMPPacket) { doc.set(json, SidecarReader.lc, prefix: "lc", local: "settings") }

    /// Neural slice 3a: the neural strokes (`lt:neuralStrokes`, NeuralStrokesFile JSON text), always set whole. There is no
    /// remove: nil writes the empty list.
    public static func setNeural(_ json: String?, in doc: XMPPacket) {
        doc.set(json ?? NeuralStrokesFile.encode([]), SidecarReader.lt, prefix: "lt", local: "neuralStrokes")
    }

    /// RF2: Super Denoise for the photo (`lt:superDenoise`, JSON text), set whole; nothing else in the packet is touched.
    public static func setSuperDenoise(_ json: String, in doc: XMPPacket) {
        doc.set(json, SidecarReader.lt, prefix: "lt", local: "superDenoise")
    }

    /// G1c: Film Grain (`lt:grain`, GrainSettings JSON text), set whole; nil takes it off (no Film Grain). The caller
    /// never passes a sidecar whose `lt:grain` it could not read (a newer version or unreadable text stays as it is).
    public static func setGrain(_ json: String?, in doc: XMPPacket) {
        if let json { doc.set(json, SidecarReader.lt, prefix: "lt", local: "grain") } else { doc.remove(SidecarReader.lt, local: "grain") }
    }

    /// HIST2 (Reset to Original): LightTable's own edits taken off the sidecar, `lc:settings` always, and the neural
    /// strokes and Neural Denoise unless the caller keeps them (a format this build can't write is never touched). The
    /// same compare-and-swap, `.bak` once and atomic replace as `update`; every `crs:` key and every byte LightTable
    /// does not own stays exactly as it was, and the sidecar itself is never removed, even one LightTable made.
    @discardableResult
    /// `then`: what else the same write sets (strokes or Neural Denoise kept on at the Original).
    /// G1c: `grain` false keeps Film Grain (one this build can't write).
    public static func clearLightTableEdits(sidecar: URL, expected: PathStamp?, neural: Bool = true, superDenoise: Bool = true,
                                            grain: Bool = true, now: Date = .now, then edit: (XMPPacket) -> Void = { _ in }) throws -> PathStamp {
        try update(sidecar: sidecar, expected: expected, owner: .lightCraft, now: now) { doc in
            doc.remove(SidecarReader.lc, local: "settings")
            if neural { doc.remove(SidecarReader.lt, local: "neuralStrokes") }
            if superDenoise { doc.remove(SidecarReader.lt, local: "superDenoise") }
            if grain { doc.remove(SidecarReader.lt, local: "grain") }
            edit(doc)
        }
    }

    /// AN1: the caption (`dc:description`, one `x-default` item) and keywords (`dc:subject`, a Bag), as Lightroom writes
    /// them; nil leaves that one as it is. An empty caption or list is written empty, never removed.
    public static func setCaption(_ description: String?, keywords: [String]?, in doc: XMPPacket) {
        if let description { doc.set(description.isEmpty ? [] : [description], in: .alt, SidecarReader.dc, prefix: "dc", local: "description") }
        if let keywords { doc.set(keywords, in: .bag, SidecarReader.dc, prefix: "dc", local: "subject") }
    }

    /// `xmp:Rating` only: label, title, keywords and everything else stay as they are.
    public static func setRating(_ rating: Int, in doc: XMPPacket) { doc.set(String(rating), xmp, prefix: "xmp", local: "Rating") }

    private static let dates: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    public static func date(_ text: String) -> Date? { dates.date(from: text) }

    private static func mark(_ owner: EditApp, at now: Date, crs: String, in doc: XMPPacket) {
        doc.set(owner.rawValue, SidecarReader.lt, prefix: "lt", local: "editor")
        doc.set(dates.string(from: now), SidecarReader.lt, prefix: "lt", local: "edited")
        doc.set(crs, SidecarReader.lt, prefix: "lt", local: "crs")
    }

    /// The packet's own bytes: nothing outside the properties set is rewritten.
    public static func serialized(_ doc: XMPPacket) -> Data { doc.data }
}

/// Which app edited a sidecar last (EditOwner), as SidecarWriter's `lt:editor` marker names it.
public enum EditApp: String, Sendable {
    case lightCraft = "lightcraft"
    case lightroom
    case none

    /// Who edited a sidecar with no marker: LightCraft's settings, else Lightroom's adjustments, else nobody. Unreadable
    /// is SidecarReader.read's nil, the same one SidecarWriter refuses; here it stays LightCraft's.
    public static func of(_ sidecar: URL?) -> EditApp {
        guard let sidecar else { return .none }
        guard let reader = SidecarReader.read(sidecar) else { return .lightCraft }
        if reader.lcSettings != nil { return .lightCraft }
        return reader.crsAdjustments && !reader.crsAlreadyApplied ? .lightroom : .none
    }
}

/// A path as lstat sees it (a link is not followed): what a compare-and-swap compares.
public struct PathStamp: Equatable, Sendable {
    public var regular: Bool
    public var link: Bool
    public var size: Int64
    public var mtime: Double
    public var device: Int64
    public var inode: UInt64

    public init(regular: Bool, link: Bool, size: Int64, mtime: Double, device: Int64, inode: UInt64) {
        self.regular = regular
        self.link = link
        self.size = size
        self.mtime = mtime
        self.device = device
        self.inode = inode
    }

    public static func of(_ url: URL) -> PathStamp? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        let kind = info.st_mode & S_IFMT
        return PathStamp(regular: kind == S_IFREG, link: kind == S_IFLNK, size: Int64(info.st_size),
                         mtime: Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9, device: Int64(info.st_dev), inode: UInt64(info.st_ino))
    }
}
