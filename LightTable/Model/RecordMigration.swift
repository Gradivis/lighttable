//
//  RecordMigration.swift
//  LightTable
//
//  ST1b (plan section 6): moves each registered folder's records into the RecordStore, one way, byte for byte (no
//  re-encode, so the sha256 is the same and unknown keys are kept trivially). A folder is moved whole or not at all:
//  one record still downloading from iCloud, unreadable, or from a newer LightTable leaves the folder exactly as it is
//  (said once in the migration log), and it is tried again at the next refresh. The originals in iCloud are never
//  touched: they become the mirror's first copies. Every copy is listed in `Records/migration.log` with the sha256 of
//  its source and of its destination.
//

import Foundation

enum RecordMigration {
    struct Source: Sendable, Equatable {
        var kind: RecordStore.Kind
        var folder: URL
    }

    struct Outcome: Sendable, Equatable {
        /// Folders moved in by this run, by path.
        var migrated: [String] = []
        /// Folders already in the store.
        var already = 0
        /// Folders with a record still downloading from iCloud (asked for), tried again next time.
        var waiting: [String] = []
        /// One sentence for each folder left where it is.
        var skipped: [String] = []
    }

    static let logName = "migration.log"

    /// A folder left where it is is tried again at every refresh, but said in the log once per launch.
    private static let saidLock = NSLock()
    private static var said: Set<String> = []
    private static func once(_ line: String) -> Bool { saidLock.withLock { said.insert(line).inserted } }
    static let interruptedFolder = "Interrupted"

    /// `afterCopy` is a test seam, run after each record is copied (a throw stands for a run stopped half-way).
    static func run(_ sources: [Source], store: RecordStore, mirror: RecordMirror? = nil, now: Date = .now,
                    newID: () -> String = { UUID().uuidString.lowercased() },
                    afterCopy: (URL) throws -> Void = { _ in }) -> Outcome {
        var outcome = Outcome()
        var log: [String] = []
        let stamp = RecordStore.timeStamp.string(from: now)
        for source in sources {
            let folder = source.folder, kind = source.kind, shown = Library.pathKey(folder)
            func skip(_ sentence: String) {
                outcome.skipped.append(sentence)
                if once("\(shown) \(sentence)") { log.append("\(stamp) \(kind.rawValue) skipped \(shown): \(sentence)") }
            }
            if store.entry(forFolder: folder) != nil { outcome.already += 1; continue }
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else { continue }
            let names = kind.records.keys.sorted().filter { name in
                let url = folder.appending(path: name)
                return FileManager.default.fileExists(atPath: url.path) || JSONFile.isEvicted(url)
            }
            if let idRecord = kind.idRecord, !names.contains(idRecord) { continue }
            if names.isEmpty { continue }
            // Dataless: asked for through iCloud and a coordinated read waiting for it (JSONFile.stillDownloading); the
            // folder waits, whole, for the next run.
            let downloading = names.filter { JSONFile.stillDownloading(folder.appending(path: $0)) }
            if !downloading.isEmpty {
                outcome.waiting.append(shown)
                if once("\(shown) waiting") { log.append("\(stamp) \(kind.rawValue) waiting \(shown): \(downloading.joined(separator: ", ")) still downloading from iCloud") }
                continue
            }
            var files: [(name: String, data: Data)] = []
            var problem: String?
            for name in names {
                let url = folder.appending(path: name)
                guard let data = RecordStore.coordinatedData(url) else { problem = "\(name) can't be read, so the folder was left where it is."; break }
                if !data.allSatisfy({ [0x20, 0x09, 0x0A, 0x0D].contains($0) }) {
                    guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                        problem = "\(name) can't be read, so the folder was left where it is."
                        break
                    }
                    if let refusal = JSONFile.refusal(object, name: name, current: kind.records[name] ?? 1) {
                        problem = "\(refusal.localizedDescription), so the folder was left where it is."
                        break
                    }
                }
                files.append((name, data))
            }
            if let problem { skip(problem); continue }
            let id: String
            if let idRecord = kind.idRecord {
                let object = files.first { $0.name == idRecord }.flatMap { (try? JSONSerialization.jsonObject(with: $0.data)) as? [String: Any] }
                let found = (object?["id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                guard let found = found ?? (kind == .client ? folder.lastPathComponent : nil) else {
                    skip("\(idRecord) has no id, so the folder was left where it is.")
                    continue
                }
                id = found
            } else {
                id = newID()
            }
            if let other = store.entry(kind, id) {
                // The same id at another path: the folder moved (its old path is gone), or a copy of it (both there).
                if FileManager.default.fileExists(atPath: other.folder) {
                    skip("It has the same id as \(other.folder), which is still there, so it was left where it is.")
                } else {
                    do {
                        try store.addPath(folder, to: other)
                        log.append("\(stamp) \(kind.rawValue) \(id) found at \(shown) (was \(other.folder))")
                    } catch { skip("records.json couldn't be written: \(error.localizedDescription)") }
                }
                continue
            }
            let directory = store.directory(kind, id)
            do {
                // A run stopped half-way left copies of a folder never listed in records.json: kept aside, never deleted.
                if FileManager.default.fileExists(atPath: directory.path) {
                    let aside = store.root.appending(path: interruptedFolder, directoryHint: .isDirectory)
                        .appending(path: "\(kind.rawValue)-\(id)-\(Int(now.timeIntervalSince1970))", directoryHint: .isDirectory)
                    try FileManager.default.createDirectory(at: aside.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try FileManager.default.moveItem(at: directory, to: aside)
                    log.append("\(stamp) \(kind.rawValue) \(id) earlier unfinished copy kept at \(aside.path)")
                }
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                var lines: [String] = []
                for file in files {
                    let target = directory.appending(path: file.name)
                    try file.data.write(to: target, options: .atomic)
                    try afterCopy(target)
                    let (from, to) = (RecordStore.sha256(file.data), (try? Data(contentsOf: target)).map(RecordStore.sha256) ?? "-")
                    guard from == to else { throw CopyDiffers(name: file.name) }
                    lines.append("\(stamp) \(kind.rawValue) \(id) \(folder.appending(path: file.name).path) \(from) -> \(target.path) \(to) copied")
                }
                try store.register(.init(kind: kind, id: id, folders: [shown], migrated: stamp, source: shown))
                log += lines
            } catch {
                skip("The move stopped (\(error.localizedDescription)); nothing in the folder was changed and it is tried again next time.")
                continue
            }
            // A write that reached the old place while the copies were made: copied again, unless the store has
            // changed since (then the store is newer).
            for file in files {
                let source = folder.appending(path: file.name), target = directory.appending(path: file.name)
                guard let now = RecordStore.coordinatedData(source), now != file.data,
                      (try? Data(contentsOf: target)) == file.data else { continue }
                if (try? now.write(to: target, options: .atomic)) != nil {
                    log.append("\(stamp) \(kind.rawValue) \(id) \(source.path) changed during the move, copied again \(RecordStore.sha256(now))")
                }
            }
            for file in files { mirror?.seed(canonical: directory.appending(path: file.name), destination: folder.appending(path: file.name)) }
            outcome.migrated.append(shown)
        }
        if !log.isEmpty { append(log, to: store.root.appending(path: logName)) }
        mirror?.saveSeeds()
        return outcome
    }

    struct CopyDiffers: LocalizedError {
        let name: String
        var errorDescription: String? { "the copy of \(name) read back differently" }
    }

    static func append(_ lines: [String], to url: URL) {
        let data = Data((lines.joined(separator: "\n") + "\n").utf8)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: url, options: .atomic)
        }
    }

    /// The folders a library registers, as sources: its photoshoots, the folder each listed gallery keeps its analysis
    /// in (when that is not a photoshoot), and every client folder in its Clients folders. Photoshoots first, so a
    /// path that is both is a photoshoot.
    static func sources(photoshoots: [URL], galleries: [URL], clientsFolders: [URL]) -> [Source] {
        var out = photoshoots.map { Source(kind: .photoshoot, folder: $0) }
        var seen = Set(photoshoots.map(Library.pathKey))
        for gallery in galleries {
            let store = AnalysisPlaces.store(forGallery: gallery)
            if seen.insert(Library.pathKey(store)).inserted { out.append(Source(kind: .gallery, folder: store)) }
        }
        let keys: [URLResourceKey] = [.isDirectoryKey]
        for clients in clientsFolders {
            let entries = (try? FileManager.default.contentsOfDirectory(at: clients, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
            for folder in entries.sorted(by: { $0.path < $1.path }) where (try? folder.resourceValues(forKeys: Set(keys)))?.isDirectory == true {
                if seen.insert(Library.pathKey(folder)).inserted { out.append(Source(kind: .client, folder: folder)) }
            }
        }
        return out
    }
}
