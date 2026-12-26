//
//  CompatibilityTests.swift
//  LightTableTests
//
//  Alpha 47 (docs/DATA-COMPATIBILITY.md): every file LightTable stores, as earlier alphas wrote it, read by this
//  version with its meaning intact, then rewritten by this version's own writer with every field kept, including keys
//  this version does not know, put in at every level. A file from a newer LightTable is read only. The fixtures are in
//  Fixtures/compat/<alphaNN>/: alpha 46's were written by alpha 46's own code; older ones are made from the schema in
//  docs/PHOTOSHOOT.md for the alpha that introduced each (no format changed between them and alpha 46). The rule: an
//  alpha that changes a stored format adds a fixture of the new version and a migration test before it is installed;
//  `testEveryStoredFormatsCurrentVersionHasAFixture` fails until it does.
//

import LightTableKit
import XCTest

@MainActor
final class CompatibilityTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default
    private let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/compat", directoryHint: .isDirectory)

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableCompatTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    // Alpha 52: nothing is removed here any more (no test deletes anything); the temporary folders are removed with the run root at
    // bundle end.


    /// Every stored file kind: its name, the key holding its version, and the version this LightTable writes.
    private static let kinds: [(name: String, key: String, version: Int)] = [
        ("photoshoot.json", "version", PhotoshootRecord.currentVersion), ("picks.json", "version", PhotoshootPicks.version),
        ("originals.json", "version", OriginalsIndex.version), ("finals.json", "version", FinalsRecord.version),
        ("gallery.json", "contract_version", Gallery.contractVersion), ("client.json", "version", ClientStore.version),
        ("documents.json", "version", DocumentStore.version), ("personas.json", "version", PersonaRegistry.version),
        ("places.json", "version", 1),
        // Alpha 49: the preview cache's manifest, LightTable's own cache on this Mac, versioned all the same.
        ("manifest.json", "version", PreviewManifest.version),
        // Alpha 50: the ingest run's journal, beside photoshoot.json.
        ("ingest-run.json", "version", IngestJournal.version),
        // Alpha 51: the backup job's per-file record, beside originals.json.
        ("backups.json", "version", BackupIndex.version),
        // Alpha 52: Clean Up RAW Workbench's per-file record, beside photoshoot.json.
        ("cleanup-run.json", "version", CleanupJournal.version),
        // Alpha 60: the archive record, beside personas.json.
        ("archive.json", "version", PhotoshootArchive.version),
        // Combined pass A: the registrations and app-wide switches, beside places.json.
        ("preferences.json", "version", PreferencesStore.version),
        // The Videos folder pass: the Videos folder's index, beside originals.json, in its shape.
        ("videos.json", "version", VideosIndex.version),
        // LIC1a: the central licences record, beside personas.json.
        ("licences.json", "version", LicenceFile.version),
        // ST1: the record store's list, the mirror's state, and the index the iPhone reads (Fixtures/compat/alpha-st1).
        ("records.json", "version", RecordStore.version), ("mirror-state.json", "version", RecordMirror.stateVersion),
        ("index.json", "version", RecordMirror.indexVersion),
        // VC1a: a photoshoot's versions 2+ (Fixtures/compat/alpha-vc1).
        ("versions.json", "version", VersionFile.version),
        // EDN1a: the edition register, beside licences.json (Fixtures/compat/alpha-edn1a).
        ("editions.json", "version", EditionFile.version),
    ]

    /// Stored formats with a writer of their own (not JSONFile), so only the fixture check covers them here; their own
    /// tests cover newer, unreadable and unknown keys. HIST2: a photo's edit history on this Mac (Fixtures/compat/hist2:
    /// the plain JSON and its .lthistory; the .lthistory is LZMA-compressed JSON).
    private static let ownWriterKinds: [(name: String, key: String, version: Int)] = [
        ("history.json", "version", EditHistoryFile.version),
        // SK2: a skin (Fixtures/compat/alpha-sk2, beside the preferences.json that chooses it).
        ("Sample v1.ltskin", "version", SkinFile.formatVersion),
    ]

    /// The fixture copied into a fresh folder laid out as LightTable keeps it; returns the folder its writer takes.
    private func place(_ fixture: URL) throws -> URL {
        let folder = root.appending(path: "\(fixture.deletingLastPathComponent().lastPathComponent)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try fm.copyItem(at: fixture, to: folder.appending(path: fixture.lastPathComponent))
        return folder
    }

    /// Reads the file with this version's reader and checks what it means; nil when it reads nothing.
    private func meaning(_ name: String, in folder: URL) throws -> String {
        switch name {
        case "photoshoot.json":
            let r = try XCTUnwrap(PhotoshootRecord.read(folder.appending(path: name)))
            return [r.id, r.name, r.persona, r.kind.rawValue, r.finalsPath, r.photoDumpPath, "\(r.backups.count) backups",
                    r.galleries.map(\.folder).joined(separator: ","), r.lightroomCatalog ?? "no catalog", r.previousOriginals.map(\.path).joined(separator: ","), r.backups.map { $0.state.rawValue }.joined(separator: ","),
                    // Alpha 58.
                    r.category.map { "\($0.name) / \($0.subgroup ?? "no sub-group")" } ?? "no category",
                    // Alpha 64.
                    r.completedAt.map(PhotoshootRecord.stamp) ?? "not complete", r.vaultCatalogPending ? "catalog pending" : "-"].joined(separator: " | ")
        case "picks.json":
            let p = PhotoshootPicks.read(in: folder)
            return [p.names(.editing).sorted().joined(separator: ","), p.names(.finals).sorted().joined(separator: ","),
                    p.flagged.keys.sorted().joined(separator: ",")].joined(separator: " | ")
        case "originals.json":
            return OriginalsIndex.read(in: folder).sorted { $0.key < $1.key }.map { "\($0.key) \($0.value.sha256.prefix(4)) \($0.value.size)" }
                .joined(separator: ", ")
        case "videos.json":
            return VideosIndex.read(in: folder).sorted { $0.key < $1.key }
                .map { "\($0.key) \($0.value.sha256.prefix(4)) \($0.value.size) \($0.value.source) \($0.value.modified.timeIntervalSince1970)" }
                .joined(separator: ", ")
        case "finals.json":
            let c = FinalsRecord.read(in: folder)
            // Alpha 61: the matching, when there is one.
            var matching = ""
            if let m = c.matching {
                let matched: [String] = m.matched.keys.sorted().map { "\($0)=\(m.matched[$0] ?? "")" }
                let date: String = m.updated.map { "\($0.timeIntervalSince1970)" } ?? "no date"
                let parts: [String] = ["matched " + matched.joined(separator: ","), "no original " + m.finalsWithoutOriginal.joined(separator: ","),
                                       "no final " + m.originalsWithoutFinal.joined(separator: ","), date]
                matching = " | " + parts.joined(separator: "; ")
            }
            return (c.newer ? "newer: " : "") + c.records.sorted { $0.key < $1.key }
                // Alpha 70: and what the final was made with, when recorded.
                .map { "\($0.key) \($0.value.original) \($0.value.source.rawValue) \($0.value.edits.rawValue) \($0.value.finalStamp.size)"
                    + " \($0.value.settingsHash ?? "-") \($0.value.engineVersion ?? "-") \($0.value.process.map(String.init) ?? "-")" }
                .joined(separator: ", ") + matching
        case "gallery.json":
            let g = Gallery(folder: folder, scan: false)
            return [g.name, g.type.rawValue, g.persona ?? "", g.client?.id ?? "", "\(g.profiles.count) profiles",
                    "\(g.mark("IMG_0001.jpg").rating) stars", g.tags.joined(separator: ","),
                    // Content flags in the sidecar.
                    g.mark("IMG_0001.jpg").contentFlags.joined(separator: ",")].joined(separator: " | ")
        case "client.json":
            let c = try XCTUnwrap(ClientStore.read(folder: folder))
            // EX1 and CU1: the customer's category (the EX1 flag reads as Exclusive agency).
            // AG1: and its royalty-free rule.
            // EXP1: and its export preset.
            return [c.id, c.name, c.email, c.phone, c.persona ?? "", c.category.rawValue, "\(c.rfExcludesFreeSites)",
                    c.exportTarget.map(ExportPresetWords.summary) ?? ""].joined(separator: " | ")
        case "documents.json":
            return DocumentStore.read(folder).map { "\($0.id) \($0.type.rawValue) \($0.status.rawValue) \($0.file ?? "")" }.joined(separator: ", ")
        case "personas.json":
            // Alpha 58: each persona's stored categories (nil, the seed, until changed) and their sub-groups.
            // Alpha 59: each folder's path and, in settings kept in iCloud Drive, its iCloud-relative path.
            return PersonaRegistry(folder: folder, keys: KeyStore.memory().store).personas.map { p in
                p.id + (p.categories.map { ": " + $0.map { "\($0.name) [\($0.subgroups.joined(separator: ","))]" }.joined(separator: "; ") } ?? "")
                    + [p.clientsFolder, p.finalsFolder, p.photoDumpFolder].map { ref in ref.map { " \($0.path) (\($0.iCloudPath ?? "-"))" } ?? " none" }.joined()
            }.joined(separator: ",")
        case "places.json":
            let p = StoragePlaces(folder: folder)
            // Alpha 63: and the RAW Workbench drive's UUID, when recorded.
            return "\(p.backups.map(\.name)) \(p.lastPersona) \(p.rawWorkbench?.path ?? "no RAW Workbench location") \(p.rawWorkbenchVolumeUUID ?? "no drive UUID") \(p.photographyVault?.path ?? "no Vault") \(p.photographyVaultVolumeUUID ?? "no Vault UUID")"
        case "cleanup-run.json":
            let j = try XCTUnwrap(CleanupJournal.read(in: folder))
            let rows = j.rows.sorted { $0.key < $1.key }.map { [$0.key, $0.value.kind, $0.value.state, String($0.value.size), String($0.value.sha256.prefix(6)), $0.value.reason ?? ""].joined(separator: " ") }
            return [j.photoshoot, j.destination, j.status.rawValue, j.cleanedAt.map { "cleaned \($0.timeIntervalSince1970)" } ?? "not cleaned", rows.joined(separator: ", ")].joined(separator: " | ")
        case "manifest.json":
            let m = PreviewManifest.read(in: folder)
            func rows(_ side: PhotoshootSide) -> String {
                m.files(side).sorted { $0.key < $1.key }.map { "\($0.key) \($0.value.size) \($0.value.mtime) \($0.value.preview ?? "none")" }.joined(separator: ", ")
            }
            return [m.photoshoot, m.folder, m.photoDumpPath, m.finalsPath, rows(.originals), rows(.finals)].joined(separator: " | ")
        case "ingest-run.json":
            let r = try XCTUnwrap(IngestJournal.read(in: folder))
            let rows = r.rows.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value.state.rawValue) \($0.value.card) \($0.value.size) \($0.value.mtime) \($0.value.target ?? "none") \($0.value.reason ?? "")" }
            return [r.photoshoot, r.card, r.volume ?? "no volume", r.source, r.status.rawValue, r.message ?? "", rows.joined(separator: ", ")].joined(separator: " | ")
        case "backups.json":
            let b = BackupIndex.read(in: folder)
            var parts = [b.photoshoot]
            for (id, d) in b.destinations.sorted(by: { $0.key < $1.key }) {
                var rows: [String] = []
                for (key, row) in d.rows.sorted(by: { $0.key < $1.key }) {
                    rows.append([key, row.state.rawValue, String(row.size), String(row.sha256.prefix(6)), row.reason ?? ""].joined(separator: " "))
                }
                // The Videos folder pass: the Videos folder's rows, when recorded.
                let videos = (d.videos?.rows ?? [:]).sorted(by: { $0.key < $1.key }).map { key, row in
                    [key, row.state.rawValue, String(row.size), String(row.sha256.prefix(6)), row.reason ?? ""].joined(separator: " ")
                }
                parts.append(id + " " + d.path + " " + rows.joined(separator: ", ") + (d.videos.map { " videos " + $0.path + " " } ?? "") + videos.joined(separator: ", "))
            }
            return parts.joined(separator: " | ")
        case "archive.json":
            let read = PhotoshootArchive.read(in: folder)
            return (read.problem.map { "problem: \($0) " } ?? "") + read.entries.map { e in
                [e.folder, e.photoshootID ?? "no id", e.name, e.persona ?? "no persona", e.archived.map { "\($0.timeIntervalSince1970)" } ?? "no date",
                 e.onlineArchived ? "online archived" : "online as it was"].joined(separator: " ")
            }.joined(separator: ", ")
        case "preferences.json":
            let p = PreferencesStore(folder: folder)
            return PreferencesStore.keys.sorted().map { key in
                // SET1: the maps, as their readers see them (a newer field inside is not part of what they mean).
                switch key {
                case ExportCredits.key:
                    return key + "=" + (p.object(forKey: key).flatMap(ExportCredits.decoded).map { records in
                        records.keys.sorted().map { "\($0): \(records[$0].map { [$0.artistName, $0.copyrightTemplate, $0.website] } ?? [])" }
                            .joined(separator: "; ")
                    } ?? "-")
                case ExportDestinations.key, ExportDestinations.printKey:
                    let map = p.object(forKey: key) as? [String: Any] ?? [:]
                    return key + "=" + map.keys.sorted().compactMap { k in (map[k] as? String).map { "\(k): \($0)" } }.joined(separator: "; ")
                case UISettings.preferencesKey:
                    return key + "=" + UISettings.kinds.keys.sorted().map { "\($0): \(UISettings.value($0, in: p).map { "\($0)" } ?? "-")" }
                        .joined(separator: "; ")
                case AppearanceSettings.preferencesKey:
                    // SK2: the settings as Appearance reads them (skinFile included).
                    return key + "=" + "\(AppearanceSettings.load(from: p))"
                case PanelLayout.preferencesKey:
                    // PNL1: the layout as the loupe reads it.
                    let layout = PanelLayout.load(from: p)
                    return key + "=" + [layout.left.map(\.rawValue).joined(separator: ","), layout.right.map(\.rawValue).joined(separator: ","),
                                        layout.heights.map { "\($0.key.rawValue): \($0.value)" }.sorted().joined(separator: ","),
                                        layout.collapsed.map(\.rawValue).sorted().joined(separator: ",")].joined(separator: " | ")
                case CollageTray.preferencesKey:
                    // COL-M3: the tray as the Collages view reads it.
                    return key + "=" + CollageTray.items(from: p.object(forKey: key)).map { "\($0.photoshoot)/\($0.final)" }.joined(separator: ",")
                case ResumePlace.preferencesKey:
                    // RESUME1: the place as the launch reads it.
                    return key + "=" + (ResumePlace.read(p.object(forKey: key)).map { "\($0)" } ?? "-")
                default: break
                }
                let value = p.object(forKey: key)
                let shown = (value as? [Data]).map { $0.map { PreferencesStore.recordedPath($0) ?? "?" }.joined(separator: ",") } ?? value.map { "\($0)" } ?? "-"
                return key + "=" + shown
            }.joined(separator: " | ")
        case "licences.json":
            let c = LicenceFile.read(in: folder)
            let photos = c.photos.keys.sorted().map { key in
                let p = c.photos[key]!
                return key + " [" + p.paths.joined(separator: ",") + "] " + p.licences.map { l in
                    [l.id, l.customer.kind, l.customer.id, l.type, l.startDate, l.endDate, l.territory, l.exclusivity, l.fee, l.invoice,
                     l.paidStatus, l.paidDate, l.published.map { "\($0.channel)@\($0.url)@\($0.date)\($0.delivered ? "@delivered" : "")" }.joined(separator: "+"),
                     // LIC4: the linked release document.
                     l.release, l.releaseFile, l.note, "\(l.created.timeIntervalSince1970)", l.updated.map { "\($0.timeIntervalSince1970)" } ?? "-",
                     // LNK3: the file it was granted on.
                     l.grantedOn.map { [$0.photoshoot, $0.side, $0.path, $0.round ?? "-", $0.size.map { "\($0)" } ?? "-", $0.sha256 ?? "-"].joined(separator: "@") } ?? "-"]
                        .joined(separator: " ")
                }.joined(separator: "; ")
            }
            // EX1 and CU1: and each one's category.
            // AG1: and its royalty-free rule.
            // EXP1: and its export preset, and the seeded ones.
            let buyers = c.buyers.map { [$0.id, $0.name, $0.email, $0.source, $0.notes, $0.category.rawValue, "\($0.rfExcludesFreeSites)",
                                         $0.exportTarget.map(ExportPresetWords.summary) ?? ""].joined(separator: " ") }
            return (c.writable ? "" : "read only: ") + (photos + buyers + c.seededExportTargets).joined(separator: " | ")
        case "editions.json":
            let c = EditionFile.read(in: folder)
            let editions = c.editions.keys.sorted().map { key in
                let e = c.editions[key]!
                return key + " [" + e.paths.joined(separator: ",") + "] " + e.prints.map { p in
                    [p.id, p.kind, p.number.map(String.init) ?? "-", p.state, p.channel, p.date, p.customer.map { "\($0.kind)/\($0.id)" } ?? "-",
                     p.price, p.order, p.printSize, p.note, p.versionID, p.versionName, "\(p.created.timeIntervalSince1970)",
                     p.updated.map { "\($0.timeIntervalSince1970)" } ?? "-"].joined(separator: " ")
                }.joined(separator: "; ")
            }
            return (c.writable ? "" : "read only: ") + editions.joined(separator: " | ")
        // ST1: the record store's list, the mirror's state and the iPhone's index.
        case "records.json":
            return try RecordStore(root: folder).allEntries.sorted { $0.id < $1.id }.map {
                [$0.kind.rawValue, $0.id, $0.folders.joined(separator: ","), $0.migrated, $0.source, $0.forgotten ?? "-"].joined(separator: " ")
            }.joined(separator: " | ")
        case "mirror-state.json":
            let s = RecordMirror.state(from: try XCTUnwrap(JSONFile.read(folder.appending(path: name))))
            return "\(s.generation) " + s.files.keys.sorted().map { key in
                let f = s.files[key]!
                return "\(key) \(f.destination) \(f.sha256) \(f.size) \(f.modified)"
            }.joined(separator: " | ") + " pending \(s.pending.sorted()) removals \(s.removals.sorted())"
        case "index.json":
            let json = try XCTUnwrap(JSONFile.read(folder.appending(path: name)))
            return "\(json["generation"] ?? "-") " + (json["files"] as? [[String: Any]] ?? []).map { f in
                ["path", "sha256", "size", "kind", "id", "shootID"].map { "\(f[$0] ?? "-")" }.joined(separator: " ")
            }.joined(separator: " | ")
        case "versions.json":
            let c = VersionStore(url: folder.appending(path: name)).read()
            return (c.writable ? "" : "read only: ") + c.images.keys.sorted().map { key in
                let i = c.images[key]!
                func row(_ v: PhotoVersion) -> String {
                    [v.id, v.name, v.created, v.basedOn ?? "-", v.basedOnName ?? "-", String(v.revision), v.modified ?? "-", v.edit.document,
                     v.edit.neuralStrokes ?? "-", v.edit.superDenoise ?? "-", v.lastPreset.map { "\($0.id)/\($0.name)" } ?? "-", v.deletedAt ?? "-"]
                        .joined(separator: " ")
                }
                return [key, i.paths.joined(separator: ","), i.currentID, i.mainName, i.ids.joined(separator: ","),
                        i.versions.keys.sorted().map { row(i.versions[$0]!) }.joined(separator: "; "),
                        "deleted " + i.deleted.keys.sorted().map { row(i.deleted[$0]!) }.joined(separator: "; ")].joined(separator: " | ")
            }.joined(separator: " || ")
        default:
            XCTFail("no reader for \(name)")
            return ""
        }
    }

    /// Rewrites the file through this version's own writer, changing nothing it means.
    private func rewrite(_ name: String, in folder: URL) throws {
        let url = folder.appending(path: name)
        switch name {
        case "photoshoot.json": try XCTUnwrap(PhotoshootRecord.read(url)).write(in: folder)
        case "picks.json":
            let json = try XCTUnwrap(JSONFile.read(url))
            let editing = ((json["stages"] as? [String: Any])?["editing"] as? [String: Any])?["folder"] as? String ?? ""
            _ = try PhotoshootPicks.set([], picked: true, stage: .editing, in: folder, photoshoot: json["photoshoot"] as? String ?? "", originals: editing)
        case "originals.json": try OriginalsIndex.markRemoved(["(no such original)"], in: folder)
        case "videos.json":
            let json = try XCTUnwrap(JSONFile.read(url))
            let rows = VideosIndex.read(in: folder)
            if JSONFile.refusal(json, name: name, current: VideosIndex.version) != nil { throw JSONFile.Newer(name: name) }
            try VideosIndex.add(Array(rows.values), in: folder, photoshoot: json["photoshoot"] as? String ?? "")
        case "finals.json":
            let json = try XCTUnwrap(JSONFile.read(url))
            let read = FinalsRecord.read(in: folder)
            if read.newer { throw JSONFile.Newer(name: name) }
            try FinalsRecord.write(read.records, in: folder, photoshoot: json["photoshoot"] as? String ?? "")
            if let matching = read.matching { try FinalsRecord.writeMatching(matching, in: folder, photoshoot: json["photoshoot"] as? String ?? "") }
        case "gallery.json":
            let gallery = Gallery(folder: folder, scan: false)
            // A save with no change writes nothing, so the rewrite is a real one: a rating on a photo no fixture names,
            // and one edit inside each object key, so every other key inside them (the fixture's, the marked unknown
            // ones) must survive the per-key merge. The leaves edited on purpose are in `galleryEdits`.
            gallery.setRating(1, for: ["(compatibility check).jpg"])
            gallery.downloads = DownloadLevel(web: !gallery.downloads.web, full: gallery.downloads.full)
            gallery.master.open.toggle()
            if !gallery.profiles.isEmpty { gallery.profiles[0].name += " (checked)" }
            gallery.releaseRequired.toggle()
            gallery.state = gallery.state == .dev ? .live : .dev
            if let photo = Self.editedPhoto(in: JSONFile.read(url) ?? [:]) {
                gallery.setFlag(gallery.mark(photo).flag == .pick ? .reject : .pick, for: [photo])
            }
            // A client held as a plain name (an older tool's) becomes an object when edited, so only an object one is.
            if var client = gallery.client, gallery.sidecarValue("client") is [String: Any] {
                client.notes += " (checked)"
                gallery.client = client
            }
            gallery.save()
            if let problem = gallery.saveProblem { throw CocoaError(.fileWriteNoPermission, userInfo: [NSLocalizedDescriptionKey: problem]) }
        case "client.json": try ClientStore.write(try XCTUnwrap(ClientStore.read(folder: folder)))
        case "documents.json": try DocumentStore.write(DocumentStore.read(folder), in: folder)
        case "personas.json":
            let registry = PersonaRegistry(folder: folder, keys: KeyStore.memory().store)
            guard registry.writable else { throw JSONFile.Newer(name: name) }
            registry.save()
        case "places.json":
            let places = StoragePlaces(folder: folder)
            guard places.writable else { throw JSONFile.Newer(name: name) }
            places.save()
        case "manifest.json":
            let m = PreviewManifest.read(in: folder)
            // The manifest is only ever written inside the preview cache: here, the fixture's folder is a key folder.
            let saved = PreviewCache.root
            PreviewCache.root = folder.deletingLastPathComponent()
            defer { PreviewCache.root = saved }
            for side in PhotoshootSide.allCases {
                try PreviewManifest.record(side, m.files(side), photoshoot: m.photoshoot, folder: m.folder, photoDumpPath: m.photoDumpPath,
                                           finalsPath: m.finalsPath, in: folder, force: true)
            }
        case "ingest-run.json":
            let r = IngestJournal.read(in: folder)
            try IngestJournal.mark(r?.status ?? .stopped, message: r?.message, in: folder)
        case "backups.json":
            let b = BackupIndex.read(in: folder)
            if b.newer { throw JSONFile.Newer(name: name) }
            for (id, d) in b.destinations { try BackupIndex.write(d, id: id, in: folder, photoshoot: b.photoshoot) }
        case "cleanup-run.json":
            let j = try XCTUnwrap(CleanupJournal.read(in: folder))
            if j.newer { throw JSONFile.Newer(name: name) }
            try CleanupJournal.write(j, in: folder)
        case "archive.json": try PhotoshootArchive.remove(folder: "(no such photoshoot folder)", in: folder)
        case "preferences.json":
            let p = PreferencesStore(folder: folder)
            guard p.writable else { throw JSONFile.Newer(name: name) }
            p.set(p.bool("showDemo"), forKey: "showDemo")
        case "licences.json":
            // Every licence and buyer saved again through the writer, as the licence sheet saves them.
            let c = LicenceFile.read(in: folder)
            guard c.writable else { throw JSONFile.Newer(name: name) }
            for (key, photo) in c.photos {
                let id = key.hasPrefix(LicencePhoto.provisionalPrefix)
                    ? LicencePhoto(path: String(key.dropFirst(LicencePhoto.provisionalPrefix.count)))
                    : LicencePhoto(hash: key, path: photo.paths.first ?? "/(no path)")
                for licence in photo.licences { try LicenceFile.apply(.save(licence, photo: id), in: folder) }
            }
            for buyer in c.buyers { try LicenceFile.apply(.saveBuyer(buyer), in: folder) }
        case "editions.json":
            // Every print saved again through the writer, as the register will save an edited print.
            let c = EditionFile.read(in: folder)
            guard c.writable else { throw JSONFile.Newer(name: name) }
            for (key, edition) in c.editions {
                let id = key.hasPrefix(LicencePhoto.provisionalPrefix)
                    ? LicencePhoto(path: String(key.dropFirst(LicencePhoto.provisionalPrefix.count)))
                    : LicencePhoto(hash: key, path: edition.paths.first ?? "/(no path)")
                for print in edition.prints { try EditionFile.apply(.update(print, photo: id, limited: true), in: folder) }
            }
        case "records.json": try RecordStore(root: folder).save()
        case "mirror-state.json": try RecordMirror.write(RecordMirror.state(from: try XCTUnwrap(JSONFile.read(url))), to: url)
        case "index.json":
            let json = try XCTUnwrap(JSONFile.read(url))
            let known: Set<String> = ["path", "sha256", "size", "kind", "id", "shootID"]
            let files = (json["files"] as? [[String: Any]] ?? []).map { $0.filter { known.contains($0.key) } }
            try RecordMirror.writeIndex(files, generation: json["generation"] as? Int ?? 0, to: url)
        case "versions.json":
            // Each image's current version set again, as the version strip does.
            let store = VersionStore(url: url)
            let json = try XCTUnwrap(JSONFile.read(url))
            if JSONFile.refusal(json, name: name, current: VersionFile.version) != nil { throw JSONFile.Newer(name: name) }
            for (key, image) in store.read().images {
                let path = image.paths.first ?? "/(no path)"
                let photo = key.hasPrefix(LicencePhoto.provisionalPrefix) ? LicencePhoto(path: path) : LicencePhoto(hash: key, path: path)
                try store.setCurrent(photo, image.current)
            }
        default: XCTFail("no writer for \(name)")
        }
    }

    /// Values a writer sets to now on every write, so they are not expected to survive.
    /// The gallery.json leaves `rewrite` edits on purpose.
    private static let galleryEdits: [String] = [["downloads", "web"], ["master", "open"], ["profiles", "0", "name"], ["client", "notes"],
                                                 ["release", "required"], ["publish", "state"]].map { $0.joined(separator: dot) }
    /// An existing photos entry the rewrite flags (not the one `meaning` reads the rating of), so its other keys must survive.
    private static func editedPhoto(in sidecar: [String: Any]) -> String? {
        (sidecar["photos"] as? [String: Any])?.keys.filter { $0 != "IMG_0001.jpg" }.sorted().first
    }
    /// ST1: records.json counts its writes (`generation`); index.json says when it was written.
    private static let refreshed: Set<String> = ["updated", ["stages", "editing", "updated"].joined(separator: dot), "generation", "written"]
    /// Between keys in a path: file names hold dots and slashes.
    private static let dot = " ▸ "
    /// Alpha 61: finals.json's `matching ▸ matched` is a map of final names to originals.
    private static let maps: Set<String> = ["aliases", "lastPersona", "matched", "registrationIDs"]

    // MARK: Old files read and rewritten by this version

    func testEveryEarlierFixtureReadsTheSameAndKeepsEveryFieldWhenRewritten() throws {
        var checked = 0
        for alpha in try fm.contentsOfDirectory(atPath: fixtures.path).filter({ $0.hasPrefix("alpha") }).sorted() {
            for name in try fm.contentsOfDirectory(atPath: fixtures.appending(path: alpha).path).filter({ $0.hasSuffix(".json") }).sorted() {
                let fixture = fixtures.appending(path: "\(alpha)/\(name)")
                let label = "\(alpha)/\(name)"
                let folder = try place(fixture)
                let url = folder.appending(path: name)
                let read = try meaning(name, in: folder)
                XCTAssertFalse(read.isEmpty, label)

                // Keys this version does not know, at every level LightTable rewrites.
                let original = try XCTUnwrap(JSONFile.read(url), label)
                let marked = Self.marked(original, path: "") as! [String: Any]
                try JSONSerialization.data(withJSONObject: marked, options: [.prettyPrinted, .sortedKeys]).write(to: url)
                XCTAssertEqual(try meaning(name, in: folder), read, "\(label): unknown keys change nothing it means")

                try rewrite(name, in: folder)
                let written = try XCTUnwrap(JSONFile.read(url), label)
                XCTAssertEqual(try meaning(name, in: folder), read, "\(label): the same after the rewrite")
                let edited = name == Gallery.sidecarName
                    ? Self.galleryEdits + (Self.editedPhoto(in: marked).map { [["photos", $0, "flag"].joined(separator: Self.dot)] } ?? []) : []
                for (path, value) in Self.leaves(marked) where !Self.refreshed.contains(path) && !edited.contains(where: { path == $0 || path.hasPrefix($0 + Self.dot) }) {
                    XCTAssertTrue(Self.value(at: path, in: written).map { ($0 as AnyObject).isEqual(value) } ?? false,
                                  "\(label): \(path) was \(value), now \(Self.value(at: path, in: written).map { "\($0)" } ?? "gone")")
                }
                // The first-edit copy of a gallery.json is not a version backup.
                XCTAssertTrue(try fm.contentsOfDirectory(atPath: folder.path).allSatisfy { !$0.hasSuffix(".bak") || $0 == Gallery.firstEditBackupName },
                              "\(label): same version, no .bak")
                checked += 1
            }
        }
        XCTAssertGreaterThanOrEqual(checked, 14)
    }

    func testAFileWithoutAVersionReadsAsVersionOne() throws {
        for name in ["picks.json", "gallery.json"] {
            let folder = try place(fixtures.appending(path: "noversion/\(name)"))
            let read = try meaning(name, in: folder)
            XCTAssertFalse(read.isEmpty)
            try rewrite(name, in: folder)
            let key = name == "gallery.json" ? "contract_version" : "version"
            XCTAssertEqual(JSONFile.read(folder.appending(path: name))?[key] as? Int, 1, name)
            XCTAssertEqual(try meaning(name, in: folder), read, name)
            XCTAssertTrue(fm.fileExists(atPath: JSONFile.backupURL(folder.appending(path: name), version: 1).path), "\(name): kept as v1 first")
        }
    }

    // MARK: Newer files are read only

    func testAFileFromANewerLightTableIsNeverRewritten() throws {
        for (name, _, _) in Self.kinds {
            let fixture = fixtures.appending(path: "newer/\(name)")
            let folder = try place(fixture)
            let url = folder.appending(path: name)
            let before = try Data(contentsOf: url)
            _ = try? meaning(name, in: folder)
            XCTAssertThrowsError(try rewrite(name, in: folder), name)
            XCTAssertEqual(try Data(contentsOf: url), before, "\(name) is byte for byte as it was")
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path), [name], "\(name): nothing written beside it")
        }
    }

    func testEveryWriterRefusesANewerFile() throws {
        let shoot = try place(fixtures.appending(path: "newer/photoshoot.json"))
        for name in ["picks.json", "originals.json", "finals.json"] { try fm.copyItem(at: fixtures.appending(path: "newer/\(name)"), to: shoot.appending(path: name)) }
        let before = try fm.contentsOfDirectory(atPath: shoot.path).sorted().map { try Data(contentsOf: shoot.appending(path: $0)) }
        XCTAssertNotNil(PhotoshootRecord.linkLightroomCatalog("/Volumes/X/New.lrcat", in: shoot))
        XCTAssertThrowsError(try PhotoshootPicks.flag(["IMG_9.JPG"], flagged: true, in: shoot, photoshoot: "p", originals: "/o"))
        XCTAssertThrowsError(try PhotoshootPicks.set(["IMG_9.JPG"], picked: true, stage: .finals, in: shoot, photoshoot: "p", originals: "/o"))
        let entry = OriginalEntry(path: "x/IMG_9.JPG", size: 1, modified: .now, captured: nil, bodySerial: nil, imageUniqueID: nil, fileNumber: 9,
                                  shutterCount: nil, sha256: "d", ingested: .now, source: "card")
        XCTAssertThrowsError(try OriginalsIndex.add([entry], in: shoot, photoshoot: "p"))
        XCTAssertThrowsError(try OriginalsIndex.markRemoved(["2026-06-25/IMG_0001.CR2"], in: shoot))
        let record = FinalRecord(original: "x", originalStamp: FileStamp(size: 1, modified: 1), sidecar: nil, sidecarStamp: nil, edits: .none,
                                 exported: .now, engine: "lightcraft-cli", finalStamp: FileStamp(size: 1, modified: 1), source: .lightTable)
        XCTAssertThrowsError(try FinalsRecord.write(["IMG_9.jpg": record], in: shoot, photoshoot: "p"))
        XCTAssertThrowsError(try FinalsAdoption.adopt(["IMG_9.jpg": record], in: shoot, photoshoot: "p"))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: shoot.path).sorted().map { try Data(contentsOf: shoot.appending(path: $0)) }, before)
    }

    // MARK: Alpha 60: settings from before archive.json

    func testAlpha59SettingsWithNoArchiveReadAsNothingArchivedAndTheFirstArchiveWritesOnlyArchiveJson() throws {
        let folder = try place(fixtures.appending(path: "alpha59/personas.json"))
        let personas = try Data(contentsOf: folder.appending(path: "personas.json"))
        XCTAssertEqual(PhotoshootArchive.read(in: folder), PhotoshootArchive.Read(), "nothing archived, nothing wrong")
        try PhotoshootArchive.add(["folder": "/x/Rooftops", "name": "Rooftops", "online": ["archived": true]], in: folder)
        XCTAssertEqual(PhotoshootArchive.read(in: folder).entries.map(\.name), ["Rooftops"])
        XCTAssertEqual(JSONFile.read(folder.appending(path: PhotoshootArchive.fileName))?["version"] as? Int, 1)
        XCTAssertEqual(try Data(contentsOf: folder.appending(path: "personas.json")), personas, "personas.json untouched")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path).sorted(), [PhotoshootArchive.fileName, "personas.json"], "no .bak, nothing else")
    }

    // MARK: Alpha 61: finals.json from before the matching

    func testAlpha46FinalsJsonReadsAsNoMatchingAndTheFirstMatchingIsAddedWithEveryRecordKept() throws {
        let folder = try place(fixtures.appending(path: "alpha46/finals.json"))
        let url = folder.appending(path: FinalsRecord.fileName)
        let before = try XCTUnwrap(JSONFile.read(url))
        let records = FinalsRecord.read(in: folder).records
        XCTAssertNil(FinalsRecord.read(in: folder).matching)
        let matching = FinalsMatching(matched: ["IMG_0001.jpg": "2026-06-25/IMG_0001.CR2"], finalsWithoutOriginal: ["IMG_0002.jpg"],
                                      originalsWithoutFinal: ["2026-06-25/IMG_0003.CR2"], updated: Date(timeIntervalSince1970: 1_781_000_400))
        try FinalsRecord.writeMatching(matching, in: folder, photoshoot: before["photoshoot"] as? String ?? "")
        let after = try XCTUnwrap(JSONFile.read(url))
        XCTAssertEqual(FinalsRecord.read(in: folder).matching, matching)
        XCTAssertEqual(FinalsRecord.read(in: folder).records, records)
        XCTAssertTrue((after["finals"] as? NSDictionary)?.isEqual(to: before["finals"] as! [String: Any]) == true, "every record byte for byte in meaning")
        XCTAssertEqual(after["version"] as? Int, 1)
        XCTAssertEqual(after["photoshoot"] as? String, before["photoshoot"] as? String)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path), [FinalsRecord.fileName], "same version: no .bak")
    }

    // MARK: Alpha 63: places.json from before the drive's UUID

    func testAlpha52PlacesReadAsNoDriveUUIDAndARewriteAddsNothing() throws {
        let folder = try place(fixtures.appending(path: "alpha52/places.json"))
        let before = try XCTUnwrap(JSONFile.read(folder.appending(path: "places.json")))
        let places = StoragePlaces(folder: folder)
        XCTAssertNil(places.rawWorkbenchVolumeUUID)
        places.save()
        let after = try XCTUnwrap(JSONFile.read(folder.appending(path: "places.json")))
        XCTAssertNil(after["rawWorkbenchVolumeUUID"], "no key written while none is recorded")
        XCTAssertNil(places.photographyVault, "slice H: no Vault")
        XCTAssertNil(after["photographyVaultLocation"])
        XCTAssertNil(after["photographyVaultVolumeUUID"])
        for (key, value) in before { XCTAssertTrue((after[key] as AnyObject?)?.isEqual(value) == true, "\(key) kept as it was") }
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path), ["places.json"], "same version: no .bak")
    }

    // MARK: Alpha 64: photoshoot.json from before Complete

    func testAlpha58PhotoshootReadsAsNotCompleteAndMarkingCompleteAddsOnlyItsKey() throws {
        let folder = try place(fixtures.appending(path: "alpha58/photoshoot.json"))
        let url = folder.appending(path: PhotoshootRecord.fileName)
        let before = try XCTUnwrap(JSONFile.read(url))
        XCTAssertNil(PhotoshootRecord.read(url)?.completedAt)
        XCTAssertNil(PhotoshootRecord.setComplete(Date(timeIntervalSince1970: 1_790_000_000), catalogPending: true, in: folder))
        let after = try XCTUnwrap(JSONFile.read(url))
        XCTAssertEqual(Set(after.keys).subtracting(before.keys), ["completedAt", "vaultCatalogPending"])
        for (key, value) in before { XCTAssertTrue((after[key] as AnyObject?)?.isEqual(value) == true, "\(key) kept as it was") }
        XCTAssertEqual(PhotoshootRecord.read(url)?.vaultCatalogPending, true)
        XCTAssertEqual(after["version"] as? Int, 1)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path), [PhotoshootRecord.fileName], "same version: no .bak")
    }

    // MARK: Alpha 70: finals.json rows from before settingsHash, engineVersion and process

    func testAlpha61FinalsRowsRoundTripUnchangedAndTheNewFieldsAreWrittenOnlyWhenSet() throws {
        let folder = try place(fixtures.appending(path: "alpha61/finals.json"))
        let url = folder.appending(path: FinalsRecord.fileName)
        let before = try XCTUnwrap(JSONFile.read(url))
        var records = FinalsRecord.read(in: folder).records
        let old = try XCTUnwrap(records["IMG_0001.jpg"])
        XCTAssertNil(old.settingsHash)
        XCTAssertNil(old.engineVersion)
        XCTAssertNil(old.process)
        try FinalsRecord.write(records, in: folder, photoshoot: before["photoshoot"] as? String ?? "")
        let after = try XCTUnwrap(JSONFile.read(url))
        XCTAssertTrue((after["finals"] as? NSDictionary)?.isEqual(to: before["finals"] as! [String: Any]) == true, "an old row is written exactly as it was")
        XCTAssertEqual(after["version"] as? Int, 1)

        var made = old
        (made.settingsHash, made.engineVersion, made.process) = ("3f9a0c21b7d4", PreviewKey.engineVersion, 8)
        records["IMG_0001.jpg"] = made
        try FinalsRecord.write(records, in: folder, photoshoot: before["photoshoot"] as? String ?? "")
        let row = try XCTUnwrap((JSONFile.read(url)?["finals"] as? [String: Any])?["IMG_0001.jpg"] as? [String: Any])
        let oldRow = try XCTUnwrap((before["finals"] as? [String: Any])?["IMG_0001.jpg"] as? [String: Any])
        XCTAssertEqual(Set(row.keys).subtracting(oldRow.keys), ["settingsHash", "engineVersion", "process"])
        XCTAssertEqual(FinalsRecord.read(in: folder).records["IMG_0001.jpg"], made)
        XCTAssertEqual(JSONFile.read(url)?["version"] as? Int, 1, "additive: still version 1")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path), [FinalsRecord.fileName], "same version: no .bak")
    }

    // MARK: The rule for later alphas

    /// HIST2: the history fixture reads the same from its plain JSON and its `.lthistory`, keeps a newer build's keys (at
    /// every level, and a step of a kind it does not know) through a rewrite, and a newer or empty file is read as such.
    func testHist2HistoryRoundTripsWithEveryUnknownKeyAndRefusesNewer() throws {
        let folder = fixtures.appending(path: "hist2", directoryHint: .isDirectory)
        guard case let .history(plain) = EditHistoryFile.read(at: folder.appending(path: "history.json")),
              case let .history(packed) = EditHistoryFile.read(at: folder.appending(path: "history.lthistory")) else { return XCTFail("fixture not read") }
        XCTAssertEqual(plain.steps, packed.steps)
        XCTAssertEqual(packed.steps.map(\.kind), ["original", "before", "reset", "laterKind"])
        XCTAssertEqual(packed.current, 2)
        XCTAssertEqual(packed.steps[1].state.neural.first?.id, "5f0e0a8e-1111-4111-8111-111111111111")
        XCTAssertEqual(packed.steps[1].state.superDenoise, SuperDenoiseSettings(on: true, amount: 40))
        XCTAssertEqual(packed.steps[2].state.controls.profileEdit, "lc.vivid")

        let copy = root.appending(path: "a~main.lthistory")
        try fm.copyItem(at: folder.appending(path: "history.lthistory"), to: copy)
        var changed = packed
        changed.current = 1
        try EditHistoryFile.write(changed, to: copy)
        let written = try XCTUnwrap(JSONSerialization.jsonObject(with: (try Data(contentsOf: copy) as NSData).decompressed(using: .lzma) as Data))
        let original = try XCTUnwrap(JSONSerialization.jsonObject(with: try Data(contentsOf: folder.appending(path: "history.json"))))
        let marks = Self.leaves(original).filter { $0.0.contains("zzLater") }
        XCTAssertEqual(marks.count, 9)
        for (path, value) in marks {
            XCTAssertEqual(Self.value(at: path, in: written) as? String, value as? String, path)
        }
        XCTAssertEqual(Self.value(at: ["steps", "3", "kind"].joined(separator: Self.dot), in: written) as? String, "laterKind", "a step of an unknown kind is kept")
        XCTAssertEqual(Self.value(at: "current", in: written) as? Int, 1)

        let newer = root.appending(path: "n~main.lthistory")
        try fm.copyItem(at: folder.appending(path: "newer.lthistory"), to: newer)
        let newerBytes = try Data(contentsOf: newer)
        XCTAssertEqual(EditHistoryFile.read(at: newer), .newer)
        XCTAssertThrowsError(try EditHistoryFile.write(packed, to: newer))
        XCTAssertEqual(try Data(contentsOf: newer), newerBytes)
        XCTAssertEqual(EditHistoryFile.read(at: folder.appending(path: "empty.lthistory")), .missing)
    }

    /// VC1a: an empty versions.json is no versions (every image has only version 1) and is written as new; a later
    /// format's writer keeps `versions.json.v1.bak` first.
    func testVC1VersionsJsonEmptyReadsAsVersionOneOnlyAndALaterVersionKeepsABackup() throws {
        let folder = try place(fixtures.appending(path: "alpha-vc1/versions.json"))
        let url = folder.appending(path: VersionFile.fileName)
        try Data().write(to: url)
        let store = VersionStore(url: url)
        let photo = LicencePhoto(hash: "0123abcd", path: "/s/IMG.CR2")
        XCTAssertEqual(store.image(photo).ids, [VersionFile.mainID])
        XCTAssertTrue(store.read().writable)
        try store.rename(photo, VersionFile.mainID, to: "Marketplace")
        XCTAssertEqual(store.image(photo).mainName, "Marketplace")
        XCTAssertFalse(fm.fileExists(atPath: JSONFile.backupURL(url, version: 1).path), "nothing to keep from an empty file")

        try fm.copyItem(at: fixtures.appending(path: "alpha-vc1/versions.json"), to: folder.appending(path: "v1.json"))
        try JSONFile.write(folder.appending(path: "v1.json"), version: VersionFile.version + 1) { $0 }
        XCTAssertTrue(fm.fileExists(atPath: JSONFile.backupURL(folder.appending(path: "v1.json"), version: 1).path))
    }

    /// SK2: a v1 `.ltskin` reads with its tokens and layout, keeps what this version does not know (an unknown colour
    /// role, an unknown group) through a rewrite, and the preferences.json that chooses it loads it as the active skin.
    func testSK2SkinFileReadsKeepsUnknownKeysAndIsChosenByItsPreferences() throws {
        let folder = fixtures.appending(path: "alpha-sk2", directoryHint: .isDirectory)
        let file = try SkinFile(data: Data(contentsOf: folder.appending(path: "Sample v1.ltskin")))
        XCTAssertEqual(file.problems, [])
        XCTAssertEqual(file.manifest, SkinManifest(name: "Sample v1", author: "Fixture", version: "0.1", licence: "CC0-1.0"))
        XCTAssertEqual(file.skin[.well], SkinColourPair(json: ["light": 0.95, "dark": "#141414"]))
        XCTAssertEqual(file.skin[.accent], SkinColourPair(json: ["light": "#0A84FF", "dark": [0.04, 0.52, 1]]))
        XCTAssertEqual(file.skin[.loupe], SkinColourPair(SkinColour(white: 0.02)))
        XCTAssertEqual(file.skin[.body], SkinFont(size: 14, weight: .medium))
        XCTAssertEqual(file.skin[.panelTitleSize], 13)
        XCTAssertEqual(file.skin[.corner], 7)
        XCTAssertEqual(file.skin[.duration], 0.3)
        XCTAssertEqual(file.skin[.tileCorner], Skin.standard[.tileCorner], "a token the file leaves out is the standard one")
        XCTAssertEqual(file.panelLayout?["right"] as? [String], ["navigator", "histogram", "vectorscope", "presets"])

        let written = try XCTUnwrap(JSONSerialization.jsonObject(with: file.data()) as? [String: Any])
        XCTAssertEqual(Self.value(at: ["colours", "future"].joined(separator: Self.dot), in: written) as? String, "#123456")
        XCTAssertEqual(Self.value(at: ["sounds", "click"].joined(separator: Self.dot), in: written) as? String, "tick.aiff")
        XCTAssertEqual(Self.value(at: ["manifest", "homepage"].joined(separator: Self.dot), in: written) as? String, "https://example.org")
        // A grey is written as its number, so compare a rewrite to the byte, as the file states colours.
        let reread = try SkinFile(data: file.data()).skin
        for role in [Skin.ColourRole.well, .loupe] {
            XCTAssertEqual([reread[role].light.hex, reread[role].dark.hex], [file.skin[role].light.hex, file.skin[role].dark.hex], role.rawValue)
        }
        XCTAssertEqual(reread[.accent], file.skin[.accent])
        XCTAssertEqual(reread[.body], file.skin[.body])
        XCTAssertEqual(reread[.corner], 7)

        let home = root.appending(path: "sk2", directoryHint: .isDirectory)
        let skins = home.appending(path: "Skins", directoryHint: .isDirectory)
        try fm.createDirectory(at: skins, withIntermediateDirectories: true)
        try fm.copyItem(at: folder.appending(path: "Sample v1.ltskin"), to: skins.appending(path: "Sample v1.ltskin"))
        try fm.copyItem(at: folder.appending(path: "preferences.json"), to: home.appending(path: PreferencesStore.fileName))
        let active = ActiveSkin()
        let store = AppearanceStore(store: PreferencesStore(folder: home), skins: SkinLibrary(folder: skins, bundled: nil), active: active)
        XCTAssertEqual(store.settings.skinFile, "Sample v1.ltskin")
        XCTAssertTrue(store.settings.glitchEnabled)
        XCTAssertEqual(active.skin, file.skin)
        XCTAssertEqual(active.fileName, "Sample v1.ltskin")
    }

    func testEveryStoredFormatsCurrentVersionHasAFixture() throws {
        for (name, key, version) in Self.kinds + Self.ownWriterKinds {
            let found = try fm.contentsOfDirectory(atPath: fixtures.path).filter { $0.hasPrefix("alpha") || $0.hasPrefix("hist") }.contains { alpha in
                (JSONFile.read(fixtures.appending(path: "\(alpha)/\(name)"))?[key] as? Int) == version
            }
            XCTAssertTrue(found, "\(name) is now version \(version): add Fixtures/compat/alphaNN/\(name) written by this version, and a migration test")
        }
    }

    // MARK: Helpers

    /// The object with `"zzLater": {...}` added to every record (an object holding anything but objects), the way a
    /// newer LightTable would add a field. Maps keyed by name (files, originals, finals, photos: objects of objects; and
    /// the two maps of plain strings) are not records: a key there names a photo or a client, so none is added.
    private static func marked(_ value: Any, path: String) -> Any {
        if var object = value as? [String: Any] {
            for (key, inner) in object { object[key] = marked(inner, path: path.isEmpty ? key : path + Self.dot + key) }
            let key = path.components(separatedBy: dot).last ?? ""
            if object.values.contains(where: { !($0 is [String: Any]) }), !Self.maps.contains(key) { object["zzLater"] = ["at": path.isEmpty ? "top" : path] }
            return object
        }
        if let array = value as? [Any] { return array.enumerated().map { marked($1, path: path + dot + String($0)) } }
        return value
    }

    private static func leaves(_ value: Any, path: String = "") -> [(String, Any)] {
        if let object = value as? [String: Any] {
            return object.flatMap { leaves($1, path: path.isEmpty ? $0 : path + dot + $0) }
        }
        if let array = value as? [Any] {
            return array.isEmpty ? [(path, array)] : array.enumerated().flatMap { leaves($1, path: path + dot + String($0)) }
        }
        return [(path, value)]
    }

    private static func value(at path: String, in object: Any) -> Any? {
        var current: Any? = object
        for part in path.components(separatedBy: dot) {
            if let o = current as? [String: Any] { current = o[part] } else if let a = current as? [Any], let i = Int(part), i < a.count { current = a[i] } else { return nil }
        }
        return current
    }
}
