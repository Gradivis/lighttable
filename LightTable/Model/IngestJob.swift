//
//  IngestJob.swift
//  LightTable
//
//  Alpha 50: ingest as an app-level job. The Library holds one IngestJob per photoshoot,
//  so closing the sheet or leaving the photoshoot's screen never stops a copy; its progress is by bytes, with an ETA,
//  shown in a fixed slot. Every file of the run is journalled in ingest-run.json beside photoshoot.json (planned,
//  copying, verified or failed, with the card's label, its path on the card, its size and modification time), so a run
//  that was stopped, ran out of space or lost its card is resumed without reading again what it already verified.
//  Previews are not part of the copy: the photoshoot's screen hands the new files to its PreviewJob once the copy ends.
//

import Foundation
import Observation

/// The stand-ins a test puts in place of the disk, the card and the Trash. The app uses the defaults.
struct IngestSeams: @unchecked Sendable {
    /// Bytes free where the working copy is; nil when the volume does not say (then nothing is refused).
    var freeSpace: (URL) -> Int64? = Ingest.freeSpace
    /// Whether the card (the chosen folder) is still there; asked before each file and after any read error.
    var sourcePresent: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
    /// After each piece read from the card: a test throws here to simulate a card pulled out mid-read.
    var readFault: ((URL) throws -> Void)?
    /// Before each piece is written to the partial copy: a test throws ENOSPC here to simulate a full disk.
    var beforeWrite: ((URL) throws -> Void)?
    /// What happens to a partial copy the run gives up. Only ever LightTable's own hidden partial file.
    var discard: (URL) -> Void = { try? FileManager.default.removeItem(at: $0) }
    /// Each time a file on the card is opened for reading by the copy or a hash (the tests count them).
    var opened: ((URL) -> Void)?
    /// Whether the read-back of each copy was opened with the page cache off.
    var readBack: ((Bool) -> Void)?
    /// After each write of originals.json.
    var indexWritten: (() -> Void)?
    /// The run's own mark in its partial files' names; a fresh UUID per run unless a test names it.
    var partialTag: String?
    /// The card's volume UUID, kept beside its label in the journal.
    var volumeID: (URL) -> String? = { try? $0.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString }
    /// Just before a verified copy is renamed into place (a test takes the name here).
    var beforeRename: ((URL) -> Void)?
}

/// ingest-run.json, beside photoshoot.json: the run's journal (docs/PHOTOSHOOT.md, "ingest-run.json").
enum IngestJournal {
    static let fileName = "ingest-run.json"
    static let version = 1

    enum Status: String {
        case running, stopped, cardRemoved, noSpace, finished, cancelled

        /// What a run left that can be picked up again. `running` is a run the app never finished (it quit or crashed).
        var resumable: Bool { [.running, .stopped, .cardRemoved, .noSpace].contains(self) }
    }

    enum State: String { case planned, copying, verified, failed }

    struct Row: Equatable {
        var state: State
        var card: String
        var size: Int64
        var mtime: Double
        var target: String?
        var reason: String?
    }

    struct Run: Equatable {
        var photoshoot = ""
        var card = ""
        var source = ""
        var status: Status = .running
        var message: String?
        var started: Date?
        /// The card's volume UUID when the volume gives one (alpha 50 review; optional).
        var volume: String?
        /// By the file's path on the card.
        var rows: [String: Row] = [:]
        /// From a newer LightTable (or of a version this one can't read): read only, never resumed or written.
        var newer = false

        var verified: Int { rows.values.filter { $0.state == .verified }.count }
        var bytes: Int64 { rows.values.reduce(0) { $0 + $1.size } }
    }

    private static let stamps: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func url(in shootFolder: URL) -> URL { RecordStore.url(fileName, in: shootFolder) }

    /// Called with whether each read or write of the journal ran on the main thread (the tests).
    nonisolated(unsafe) static var ioObserver: ((Bool) -> Void)?

    static func read(in shootFolder: URL) -> Run? {
        ioObserver?(Thread.isMainThread)
        var json: [String: Any]?
        var error: NSError?
        FileReads.note(url(in: shootFolder))
        if JSONFile.stillDownloading(url(in: shootFolder)) { return nil }
        NSFileCoordinator().coordinate(readingItemAt: url(in: shootFolder), options: [], error: &error) { json = JSONFile.read($0) }
        guard let json else { return nil }
        var run = Run()
        run.newer = JSONFile.refusal(json, name: fileName, current: version) != nil
        run.photoshoot = json["photoshoot"] as? String ?? ""
        run.card = json["card"] as? String ?? ""
        run.source = json["source"] as? String ?? ""
        run.status = (json["status"] as? String).flatMap(Status.init) ?? .stopped
        run.message = json["message"] as? String
        run.started = (json["started"] as? String).flatMap(stamps.date)
        run.volume = json["volumeUUID"] as? String
        for (path, value) in json["files"] as? [String: Any] ?? [:] {
            guard let o = value as? [String: Any], let state = (o["state"] as? String).flatMap(State.init) else { continue }
            run.rows[path] = Row(state: state, card: o["card"] as? String ?? run.card, size: (o["size"] as? NSNumber)?.int64Value ?? -1,
                                 mtime: (o["mtime"] as? NSNumber)?.doubleValue ?? -1, target: o["target"] as? String, reason: o["reason"] as? String)
        }
        return run
    }

    /// The run to offer Resume for: one this LightTable may write, that was not finished or cancelled, with files to go.
    static func resumable(in shootFolder: URL) -> Run? {
        guard let run = read(in: shootFolder), !run.newer, run.status.resumable, run.verified < run.rows.count else { return nil }
        return run
    }

    /// Writes the run by coordinated replace (JSONFile.write): keys this version does not know are kept at the top and
    /// in each row still listed. A file from a newer LightTable is refused (throws) and left as it is.
    static func write(_ run: Run, in shootFolder: URL, now: Date = .now) throws {
        ioObserver?(Thread.isMainThread)
        try JSONFile.write(url(in: shootFolder), version: version) { old in
            var out = old
            let oldFiles = old["files"] as? [String: Any] ?? [:]
            var files: [String: Any] = [:]
            for (path, row) in run.rows {
                var o = oldFiles[path] as? [String: Any] ?? [:]
                o["state"] = row.state.rawValue
                o["card"] = row.card
                o["size"] = row.size
                o["mtime"] = row.mtime
                o["target"] = row.target ?? NSNull()
                o["reason"] = row.reason ?? NSNull()
                files[path] = o
            }
            out["files"] = files
            out["photoshoot"] = run.photoshoot
            out["card"] = run.card
            // Re-review E: a run on a volume with no UUID does not keep the last card's.
            out["volumeUUID"] = run.volume
            out["source"] = run.source
            out["status"] = run.status.rawValue
            out["message"] = run.message ?? NSNull()
            if let started = run.started { out["started"] = stamps.string(from: started) }
            out["updated"] = stamps.string(from: now)
            return out
        }
    }

    /// Don't Resume: the stopped run is marked cancelled, off the main thread. Nothing it copied is touched.
    static func dontResume(in shootFolder: URL) async {
        await Task.detached(priority: .userInitiated) { try? mark(.cancelled, message: nil, in: shootFolder) }.value
    }

    /// Sets the run's status (and its message), changing nothing else.
    static func mark(_ status: Status, message: String?, in shootFolder: URL) throws {
        guard var run = read(in: shootFolder) else { return }
        guard !run.newer else { throw JSONFile.Newer(name: fileName) }
        run.status = status
        run.message = message
        run.started = nil
        try write(run, in: shootFolder)
    }
}

/// The words of ingest on screen.
enum PhotoshootIngestWords {
    /// Alpha 50: the photoshoot's way to bring in more originals (alpha 36 to 49 named it Add from a Card or Folder).
    static let ingestAnotherCard = "Import from SD/folder…"
    static let cardRemoved = "Card removed. Reinsert it to continue."
    static let nothingToResume = "There is nothing to resume: the last import into this photoshoot finished or was ended."
    static let newerJournal = "The last import was recorded by a newer LightTable, so this one can't resume it. Nothing was changed."
    static let busyWorkingCopy = "Another photoshoot is importing into this RAW Workbench folder. Wait until it is done, then import this card."
    /// The changing text after Stop in the photoshoot's status slot: a fixed width, so nothing beside it moves.
    static let statusWidth: CGFloat = 112
    static let vaultBackupRunning = "This photoshoot is being backed up to the Photography Vault. Import once that has finished."
    static let alreadyHere = "already in this photoshoot"
    static let deletedEarlier = "you deleted this earlier"
    static let noSpace = "The RAW Workbench's disk is full. Nothing more was copied, and every file already checked is kept. Free some space, then Resume."
}

/// One ingest, start to finish, for one photoshoot (PublishJob's shape): the copy runs off the main actor; its progress
/// comes back at most every 0.2 s; Stop and Cancel are seen between two pieces of a file.
@MainActor
@Observable
final class IngestJob {
    let shoot: Photoshoot
    private(set) var running = false
    private(set) var stopping = false
    private(set) var bytesDone: Int64 = 0
    private(set) var bytesTotal: Int64 = 0
    private(set) var filesDone = 0
    private(set) var filesTotal = 0
    private(set) var name = ""
    private(set) var result: IngestResult?
    /// Bumped whenever newly verified files are in the working copy and the index, and at the end: the photoshoot's
    /// screen reloads on it, so each photo is there to use without waiting for the whole card.
    private(set) var revision = 0
    @ObservationIgnored var seams = IngestSeams()
    @ObservationIgnored private(set) var token = IngestCancel()
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var started: Date?
    /// Bytes the run skipped (already there), left out of the rate.
    @ObservationIgnored private var skipped: Int64 = 0
    /// Alpha 51: called once the run is over (the Library starts an automatic backup from here).
    @ObservationIgnored var onEnd: ((IngestJob) -> Void)?

    init(shoot: Photoshoot) { self.shoot = shoot }

    var line: String { Self.line(done: bytesDone, total: bytesTotal) }

    /// From the bytes this run copied so far, once it has run for 3 s.
    var eta: String? {
        guard running, let started, bytesTotal > bytesDone else { return nil }
        let elapsed = Date().timeIntervalSince(started)
        let copied = bytesDone - skipped
        guard elapsed >= 3, copied > 0 else { return nil }
        return Self.eta(remaining: bytesTotal - bytesDone, bytesPerSecond: Double(copied) / elapsed)
    }

    /// Copies `files` from the card or folder `source` into the photoshoot's working copy. While it runs, starting it
    /// again does nothing.
    func start(_ files: [URL], from source: URL) {
        guard !running else { return }
        token = IngestCancel()
        running = true
        stopping = false
        result = nil
        bytesDone = 0
        bytesTotal = 0
        filesDone = 0
        filesTotal = files.count
        name = files.first?.lastPathComponent ?? ""
        started = .now
        skipped = 0
        let (shoot, token, seams) = (shoot, token, seams)
        let relay = ProgressRelay(job: self)
        task = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                Ingest.run(files, from: source, into: shoot, cancel: token, progress: relay.send, seams: seams,
                           onFlush: { relay.flushed() })
            }.value
            self?.end(result)
        }
    }

    /// Picks up the run ingest-run.json left: the same card, at the same place. Returns why it can't, or nil.
    func resume() async -> String? {
        guard !running else { return nil }
        let plan = await planResume()
        if let problem = plan.problem { return problem }
        guard !running else { return nil }
        start(plan.files, from: plan.source)
        return nil
    }

    /// What Resume would copy, read off the main thread; nothing is started.
    func planResume() async -> (problem: String?, source: URL, files: [URL]) {
        // Off the main thread: the journal of a large card is a big file.
        let (folder, seams) = (shoot.folder, seams)
        let found = await Task.detached(priority: .userInitiated) { () -> (problem: String?, source: URL, files: [URL]) in
            let none = URL(fileURLWithPath: "/")
            guard let run = IngestJournal.read(in: folder) else { return (PhotoshootIngestWords.nothingToResume, none, []) }
            if run.newer { return (PhotoshootIngestWords.newerJournal, none, []) }
            guard run.status.resumable, run.verified < run.rows.count else { return (PhotoshootIngestWords.nothingToResume, none, []) }
            let source = URL(fileURLWithPath: run.source, isDirectory: true)
            guard seams.sourcePresent(source), Ingest.label(of: source) == run.card else { return (PhotoshootIngestWords.cardRemoved, none, []) }
            let files = run.rows.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map { source.appending(path: $0) }
            return (nil, source, files)
        }.value
        return found
    }

    /// Stops between two pieces of a file. What was verified stays, and the journal is left to resume.
    func stop() {
        guard running else { return }
        stopping = true
        token.cancel()
    }

    /// Stops the same way, and ends the run: the journal is marked cancelled and Resume is not offered. Nothing that
    /// was copied and verified is removed.
    func cancel() {
        guard running else { return }
        stopping = true
        token.abandon()
    }

    /// Returns once the run is over.
    func finished() async { await task?.value }

    func apply(_ p: IngestProgress) {
        guard running else { return }
        bytesDone = p.bytesDone
        bytesTotal = p.bytesTotal
        filesDone = p.done
        filesTotal = p.total
        name = p.name
        skipped = p.skippedBytes
    }

    func bump() { revision += 1 }

    private func end(_ result: IngestResult) {
        bytesTotal = result.bytesTotal
        bytesDone = result.bytesDone
        filesTotal = result.filesTotal
        filesDone = result.filesTotal - result.notReached
        self.result = result
        running = false
        stopping = false
        revision += 1
        onEnd?(self)
    }

    /// The status slot's short form, which fits its fixed width at its longest ("23 h 59 min left").
    nonisolated static func slotEta(remaining: Int64, bytesPerSecond: Double) -> String {
        guard bytesPerSecond > 0 else { return "" }
        let seconds = Double(remaining) / bytesPerSecond
        if seconds < 60 { return "under 1 min left" }
        let minutes = Int((seconds / 60).rounded())
        if minutes < 60 { return "\(minutes) min left" }
        return minutes % 60 == 0 ? "\(minutes / 60) h left" : "\(minutes / 60) h \(minutes % 60) min left"
    }

    nonisolated static func slotFiles(done: Int, total: Int) -> String { "\(done.formatted()) of \(total.formatted())" }

    /// The slot's changing text: the short ETA once there is one, else the files.
    var slotText: String {
        guard running, let started, bytesTotal > bytesDone else { return Self.slotFiles(done: filesDone, total: filesTotal) }
        let elapsed = Date().timeIntervalSince(started), copied = bytesDone - skipped
        guard elapsed >= 3, copied > 0 else { return Self.slotFiles(done: filesDone, total: filesTotal) }
        return Self.slotEta(remaining: bytesTotal - bytesDone, bytesPerSecond: Double(copied) / elapsed)
    }

    nonisolated static func line(done: Int64, total: Int64) -> String {
        "Copying \(bytes(done)) of \(bytes(total))"
    }

    nonisolated static func bytes(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }

    nonisolated static func eta(remaining: Int64, bytesPerSecond: Double) -> String {
        guard bytesPerSecond > 0 else { return "" }
        let seconds = Double(remaining) / bytesPerSecond
        if seconds < 60 { return "less than a minute left" }
        let minutes = Int((seconds / 60).rounded())
        if minutes < 60 { return "about \(minutes) min left" }
        return minutes % 60 == 0 ? "about \(minutes / 60) h left" : "about \(minutes / 60) h \(minutes % 60) min left"
    }
}

/// Hands the copy's progress to the job on the main actor, at most every 0.2 s (and on each new file), so a card of
/// thousands of files never floods the main thread.
final class ProgressRelay: @unchecked Sendable {
    private let lock = NSLock()
    private var last = Date.distantPast
    private let clock: () -> Date
    private let deliver: (IngestProgress) -> Void
    private let flush: () -> Void

    init(clock: @escaping () -> Date = Date.init, deliver: @escaping (IngestProgress) -> Void, flush: @escaping () -> Void = {}) {
        self.clock = clock
        self.deliver = deliver
        self.flush = flush
    }

    convenience init(job: IngestJob) {
        self.init(deliver: { [weak job] p in Task { @MainActor in job?.apply(p) } },
                  flush: { [weak job] in Task { @MainActor in job?.bump() } })
    }

    func send(_ p: IngestProgress) {
        let due: Bool = lock.withLock {
            let now = clock()
            // Always the 0.2 s: a resume that skips thousands of verified files changes the file number each time.
            guard now.timeIntervalSince(last) >= 0.2 else { return false }
            last = now
            return true
        }
        if due { deliver(p) }
    }

    func flushed() { flush() }
}
