//
//  LensProfileMigration.swift
//  LightTable
//
//  LENS1b: once, at a launch after LENS1, every saved photo whose lens
//  the engine's database knows and whose saved edits have the lens profile off is switched on. Each photo is claimed
//  in EditSessions (so the editor can't open it meanwhile; one already open is left for the next launch), opened as an
//  edit session of its own, switched by `develop.merge` as ONE undo step ("Lens correction on", kept in its history),
//  then saved and closed as the loupe saves it: the sidecar through
//  SidecarWriter (compare-and-swap, `crs:` untouched), a version 2+ through versions.json. Before the first change to a
//  photo its sidecar (or its photoshoot's versions.json) and its history file are copied to `Backup/`. A journal makes
//  the run resumable; `done.json` ends it for good.
//

import CryptoKit
import Foundation
import LightTableKit

@MainActor
enum LensProfileMigration {
    nonisolated static let name = "LENS1b"

    /// One saved edit: version 1 (the sidecar) when `version` is nil, else a version 2+.
    struct Photo: Sendable {
        var original: URL
        var version: VersionTarget?
        /// Where its history is kept (the editor's own locator for its photoshoot).
        var history: @Sendable (URL) async -> EditHistoryLocation?

        var id: String { original.standardizedFileURL.path + (version.map { "~" + $0.id } ?? "") }
    }

    struct Outcome: Equatable {
        var changed = 0
        var noProfile = 0
        var alreadyOn = 0
        /// No LightTable settings (nothing saved here, or Lightroom edited it last): the engine decides at open.
        var notLightTable = 0
        var failed = 0
        /// Open in the editor now: left for the next launch.
        var busy = 0
        var finished = false

        var summary: String {
            "\(name): changed \(changed), skipped no profile \(noProfile), already on \(alreadyOn), not LightTable's \(notLightTable), "
                + "failed \(failed), left open in the editor \(busy)" + (finished ? ", finished" : ", to continue at the next launch")
        }
    }

    /// `~/Library/Application Support/LightTable/Migrations/LENS1b/`: the marker, the journal and the backups.
    struct Folder: Sendable {
        var root: URL
        var marker: URL { root.appending(path: "done.json") }
        var journal: URL { root.appending(path: "journal.json") }
        var backups: URL { root.appending(path: "Backup", directoryHint: .isDirectory) }
        var isDone: Bool { FileManager.default.fileExists(atPath: marker.path) }

        static var app: Folder { Folder(root: AppSettings.defaultFolder.appending(path: "Migrations/\(name)", directoryHint: .isDirectory)) }
    }

    /// The journal's states. `started` is written after the backup and before the change, so an interrupted photo is
    /// looked at again (and found switched on, never switched twice).
    enum State: String {
        case started, changed, noProfile, alreadyOn, notLightTable, failed
        var isFinal: Bool { self != .started }
    }

    /// A settings document's `optics.lens_profile` (absent reads as off, as the engine reads it).
    nonisolated static func isOn(_ document: String) -> Bool {
        let object = (try? JSONSerialization.jsonObject(with: Data(document.utf8))) as? NSDictionary
        return (object?.value(forKeyPath: "optics.lens_profile") as? Bool) ?? false
    }

    /// The run. nil when it has already finished (the marker is there). `complete`: every photoshoot was reached, so a
    /// run with nothing left open in the editor may finish for good.
    static func run(_ photos: [Photo], complete: Bool, folder: Folder, catalogue: ControlCatalogue,
                    sessions: EditSessions, environment: (Photo) -> EditSession.Environment, now: () -> Date = { .now },
                    pause: Duration = .zero) async -> Outcome? {
        guard !folder.isDone else { return nil }
        var journal = Journal.read(folder.journal)
        var outcome = Outcome()
        var profiles: [URL: Bool] = [:]
        for photo in photos {
            if let state = journal.state(photo.id), state.isFinal { continue }
            let state = await migrate(photo, folder: folder, journal: &journal, profiles: &profiles, catalogue: catalogue,
                                      sessions: sessions, environment: environment(photo), now: now)
            switch state {
            case .changed: outcome.changed += 1
            case .noProfile: outcome.noProfile += 1
            case .alreadyOn: outcome.alreadyOn += 1
            case .notLightTable: outcome.notLightTable += 1
            case .failed: outcome.failed += 1
            case .started, nil: outcome.busy += 1
            }
            if pause > .zero { try? await Task.sleep(for: pause) }
        }
        if complete, outcome.busy == 0 {
            let done: [String: Any] = ["version": 1, "finished": now().ISO8601Format(), "summary": outcome.summary]
            if let data = try? JSONSerialization.data(withJSONObject: done, options: [.prettyPrinted, .sortedKeys]),
               (try? data.write(to: folder.marker, options: .atomic)) != nil {
                outcome.finished = true
            }
        }
        return outcome
    }

    /// One photo; nil when it is open in the editor (left for the next launch, nothing written).
    private static func migrate(_ photo: Photo, folder: Folder, journal: inout Journal, profiles: inout [URL: Bool], catalogue: ControlCatalogue,
                                sessions: EditSessions, environment: EditSession.Environment, now: () -> Date) async -> State? {
        func record(_ state: State, backups: [[String: String]] = []) -> State {
            journal.set(photo, state, backups: backups, at: now())
            journal.write(to: folder.journal)
            return state
        }
        // Cheap first: what is stored now, read without the engine.
        guard let stored = await storedDocument(photo) else { return record(.notLightTable) }
        if isOn(stored) { return record(journal.state(photo.id) == .started ? .changed : .alreadyOn) }
        let known: Bool
        if let cached = profiles[photo.original] {
            known = cached
        } else {
            guard let untouched = try? await environment.untouched(photo.original) else { return record(.failed) }
            let document = untouched.document
            known = isOn(document)
            profiles[photo.original] = known
        }
        guard known else { return record(.noProfile) }
        let versionID = photo.version?.id
        // Held for the whole step, in the same main-actor turn as the check: the editor opening this photo now waits
        // and then reads what was written; one already open or opening is left for the next launch.
        guard sessions.claim(photo.original, version: versionID) else { return nil }
        defer { sessions.release(photo.original, version: versionID) }

        guard let backups = await backUp(photo, into: folder.backups) else { return record(.failed) }
        _ = record(.started, backups: backups)

        // A session of its own, never one the editor holds, so the step can never land in his.
        let session: EditSession
        do {
            guard let opened = try await EditSession.open(photo.original, catalogue: catalogue, environment: environment, version: photo.version,
                                                          confirmLightroom: { false }) else { return record(.notLightTable) }
            session = opened
        } catch {
            return record(.failed)
        }
        guard session.lensProfileOn == false else {
            _ = await session.close()
            return record(.alreadyOn)
        }
        let switched = (try? await session.setLensProfile(true, label: HistoryWords.lensCorrectionOn)) ?? false
        _ = await session.flush()
        if switched, session.saving == .saved, !session.hasUnsavedEdits {
            _ = await session.close()
            return record(.changed)
        }
        // Not written (a refusal, a conflict): let go with its step unsaved, so nothing is left in memory or in its
        // history and the photo stays exactly as it was on disk.
        session.abandon()
        return record(.failed)
    }

    /// The saved document (`lc:settings`, or the version's), nil when there is none to switch.
    private static func storedDocument(_ photo: Photo) async -> String? {
        if let version = photo.version { return try? await version.read().edit.document }
        let original = photo.original
        return await Task.detached(priority: .utility) {
            LightCraft.sidecar(of: original).flatMap { SidecarReader.read($0)?.lcSettings }
        }.value
    }

    /// Copies what the change will rewrite: the sidecar (or versions.json) and the history file. A copy already made
    /// (an interrupted run) is kept, never written over. nil when a copy can't be made: then nothing is changed.
    private static func backUp(_ photo: Photo, into backups: URL) async -> [[String: String]]? {
        var location = await photo.history(photo.original)
        if let version = photo.version { location?.versionID = version.id }
        let sources = [photo.version.map(\.store.url) ?? LightCraft.sidecar(of: photo.original), location?.url].compactMap { $0 }
        let id = photo.id
        return await Task.detached(priority: .utility) { () -> [[String: String]]? in
            let fm = FileManager.default
            do { try fm.createDirectory(at: backups, withIntermediateDirectories: true) } catch { return nil }
            var made: [[String: String]] = []
            for (index, source) in sources.enumerated() {
                guard fm.fileExists(atPath: source.path) else {
                    if index == 0 { return nil }
                    continue
                }
                // versions.json is one file per photoshoot: one copy of it, named by its own path.
                let owner = index == 0 && source.lastPathComponent == VersionFile.fileName ? source.path : id
                let copy = backups.appending(path: "\(hash(owner))-\(source.lastPathComponent)")
                if !fm.fileExists(atPath: copy.path) {
                    do { try fm.copyItem(at: source, to: copy) } catch { return nil }
                }
                made.append(["from": source.path, "copy": copy.path])
            }
            return made
        }.value
    }

    nonisolated private static func hash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
    }

    /// `journal.json`: `{"version": 1, "photos": {<id>: {"state", "original", "version", "at", "backups": [{"from", "copy"}]}}}`.
    struct Journal {
        var photos: [String: [String: Any]] = [:]

        static func read(_ url: URL) -> Journal {
            guard let data = try? Data(contentsOf: url), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let photos = object["photos"] as? [String: [String: Any]] else { return Journal() }
            return Journal(photos: photos)
        }

        func state(_ id: String) -> State? { (photos[id]?["state"] as? String).flatMap(State.init) }

        mutating func set(_ photo: Photo, _ state: State, backups: [[String: String]], at date: Date) {
            var entry = photos[photo.id] ?? [:]
            entry["state"] = state.rawValue
            entry["original"] = photo.original.path
            entry["version"] = photo.version?.id ?? VersionFile.mainID
            entry["at"] = date.ISO8601Format()
            if !backups.isEmpty { entry["backups"] = backups }
            photos[photo.id] = entry
        }

        func write(to url: URL) {
            let object: [String: Any] = ["version": 1, "photos": photos]
            guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]) else { return }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }
}

extension LensProfileMigration {
    /// The saved edits of these photoshoots: each original with a sidecar (version 1), and each of its versions 2+.
    /// `complete` is false when a `required` photoshoot's originals could not be reached (its drive offline), so the run
    /// is not finished for good and goes on at a later launch. Archived photoshoots are not required: done when reached.
    nonisolated static func photos(in shoots: [(folder: URL, record: PhotoshootRecord, required: Bool)]) -> (photos: [Photo], complete: Bool) {
        var photos: [Photo] = []
        var complete = true
        for shoot in shoots {
            let listing = PhotoshootSide.originals.listing(of: shoot.record)
            guard case let .files(workingCopy, files) = listing else {
                if case .unreachable = listing, shoot.required { complete = false }
                continue
            }
            let index = OriginalsIndex.read(in: shoot.folder)
            let (id, shootFolder) = (shoot.record.id, shoot.folder)
            let history: @Sendable (URL) async -> EditHistoryLocation? = { original in
                EditHistoryLocation.photoshoot(id, photo: LicencePhoto.identify(original, original: original, workingCopy: workingCopy,
                                                                               shootFolder: shootFolder, index: index))
            }
            for file in files where LightCraft.sidecar(of: file) != nil {
                photos.append(Photo(original: file, version: nil, history: history))
            }
            let lookup = VersionLookup.photoshoot(shoot.folder, workingCopy: workingCopy, index: index)
            for (file, image) in lookup.images(files).sorted(by: { $0.key.path < $1.key.path }) {
                guard let place = lookup.place(file) else { continue }
                for version in image.ids where version != VersionFile.mainID {
                    photos.append(Photo(original: file, version: place.target(version), history: history))
                }
            }
        }
        return (photos, complete)
    }
}
