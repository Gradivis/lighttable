//
//  ArtemisBackupBatch.swift
//  LightTable
//
//  MULTI-a (2026-12-12): back_up_now with items, several photoshoots to the Photography Vault as one request: one
//  question, one Do It, then the backups run one after another (the Vault takes one photoshoot at a time and nothing
//  queues). Each step starts through artemisStartBackup, so every guarantee of the backup code stays: nothing on the
//  Vault is replaced or deleted. The sequence lives in Library, so it outlives the question sheet; it is in memory only,
//  so a LightTable that quits starts nothing more.
//

import Foundation

/// back_up_now's items: each photoshoot as asked, where it goes, and why it is left out. Worked out again on Do It, and
/// started only when that comes to the same.
struct BackupBatch: Equatable {
    struct Entry: Equatable {
        /// The id Artemis gave.
        var asked: String
        var shoot: Photoshoot.ID?
        var destination: String
        /// The destinations the question named (as start_backup's `going`).
        var going: [String] = []
        var refused: String?
    }

    var entries: [Entry]
    var runs: [Entry] { entries.filter { $0.refused == nil } }
}

/// The batch's backups, strictly one after another: the next starts only once the one before has ended cleanly and its
/// destination is free. A step that fails to start, or ends failed or stopped, stops the rest, which are recorded as not
/// run with the reason. `start` and `busy` are seams (Library's own, or a test's fakes).
@MainActor
final class BackupSequence {
    struct Step: Equatable {
        var shoot: Photoshoot.ID
        var destination: String
        var going: [String]
    }

    struct Missed: Equatable {
        var shoot: Photoshoot.ID
        var reason: String
    }

    let request: String
    let steps: [Step]
    private(set) var next = 0
    private(set) var running: (shoot: Photoshoot.ID, job: UUID)?
    private(set) var done: [Photoshoot.ID] = []
    private(set) var failed: [Missed] = []
    private(set) var notRun: [Missed] = []
    /// Starts the step's backup; the job's id, or throws why it did not start.
    var start: (Step) throws -> UUID
    /// Whether the step's destination is taken now (a run, or one queued there), so the step waits.
    var busy: (Step) -> Bool
    /// Called after every change, for the request's note.
    var changed: () -> Void = {}

    init(request: String, steps: [Step], start: @escaping (Step) throws -> UUID, busy: @escaping (Step) -> Bool) {
        (self.request, self.steps, self.start, self.busy) = (request, steps, start, busy)
    }

    var finished: Bool { running == nil && next >= steps.count }
    func contains(_ shoot: Photoshoot.ID) -> Bool { steps.contains { $0.shoot == shoot } }

    /// Starts the next step when nothing of the batch runs and its destination is free.
    func advance() {
        guard running == nil, next < steps.count else { return }
        let step = steps[next]
        guard !busy(step) else { return }
        next += 1
        do {
            running = (step.shoot, try start(step))
        } catch {
            stop(after: step.shoot, (error as? ToolError)?.message ?? error.localizedDescription)
        }
        changed()
    }

    /// A backup ended: when it is the batch's, the next starts, or a failure stops the rest. Any end may free the
    /// destination a waiting step needs, so it is tried again either way.
    func ended(job: UUID, failure: String?) {
        if let running, running.job == job {
            self.running = nil
            if let failure { stop(after: running.shoot, failure) } else { done.append(running.shoot) }
            changed()
        }
        advance()
    }

    /// Nothing more starts; the run going now, if any, carries on to its end.
    func cancel(_ reason: String) {
        notRun += steps[next...].map { Missed(shoot: $0.shoot, reason: reason) }
        next = steps.count
        changed()
    }

    private func stop(after shoot: Photoshoot.ID, _ reason: String) {
        failed.append(Missed(shoot: shoot, reason: reason))
        cancel("Not started: the backup before it did not complete.")
    }
}

extension BackupResult {
    /// Why this run stops a batch after it, or nil when it ended cleanly. Files left out count: the next photoshoot
    /// waits for the user to see why.
    var batchFailure: String? {
        if let problem { return problem }
        if stopped || folder?.stopped != nil { return "It was stopped before the end." }
        if offline || folder?.offline == true { return BackupWords.offline(destination) }
        if let noSpace { return noSpace }
        if let indexProblem { return "backups.json couldn't be written (\(indexProblem))." }
        if let waiting = folder?.waiting, !waiting.isEmpty { return "\(waiting.count) still downloading from iCloud, so not backed up yet." }
        let missed = failed.count + (folder?.failed.count ?? 0)
        return missed > 0 ? "\(missed) \(missed == 1 ? "file was" : "files were") not backed up." : nil
    }
}

extension Library {
    /// Each item as one back_up_now would check it; a photoshoot named twice is left out the second time.
    func artemisBackupBatch(_ asked: [String]) -> BackupBatch {
        let vault = PhotographyVault.destinationID
        var seen = Set<Photoshoot.ID>()
        return BackupBatch(entries: asked.map { id in
            var entry = BackupBatch.Entry(asked: id, destination: vault)
            guard let shoot = allPhotoshoots.first(where: { ArtemisTools.id(of: $0) == id }), !shoot.isDemo else {
                entry.refused = "No photoshoot with that id (examples can't be used)."
                return entry
            }
            entry.shoot = shoot.id
            guard seen.insert(shoot.id).inserted else {
                entry.refused = "The same photoshoot as earlier in this batch."
                return entry
            }
            do { entry.going = try artemisBackupCheck(shoot, destination: vault).map(\.id) } catch {
                entry.refused = (error as? ToolError)?.message ?? error.localizedDescription
            }
            return entry
        })
    }

    func artemisBackupBatchName(_ entry: BackupBatch.Entry) -> String {
        entry.shoot.flatMap { photoshoot($0)?.record.name } ?? entry.asked
    }

    func artemisBackupBatchQuestion(_ batch: BackupBatch) -> ArtemisAsk {
        let runs = batch.runs
        var question = ArtemisAsk(title: "Back Up Now \(ArtemisAsk.count(runs.count, "photoshoot")) to the \(PhotographyVault.name), one after another?",
                                  facts: [.init("What", "each whole photoshoot"), .init("Originals", "each copy checked"),
                                          .init("Other files", "the newest kept; the copy it replaces moves to Previous Edits")],
                                  footer: "One at a time, in this order; if one fails or is stopped, the rest are not started. Nothing is deleted.")
        question.sections.append(.init("Photoshoots (\(runs.count))", runs.map { entry in
            let bare = entry.shoot.flatMap { photoshoot($0) }.map(Backup.noOriginals) ?? false
            return "\(artemisBackupBatchName(entry)) · " + (bare ? BackupWords.noOriginalsWhat : "the whole photoshoot")
        }))
        let refused = batch.entries.filter { $0.refused != nil }
        if !refused.isEmpty {
            question.sections.append(.init("Left out (\(refused.count))", refused.map { "\(artemisBackupBatchName($0)): \($0.refused ?? "")" }))
        }
        return question
    }

    /// Do It: worked out again and refused whole when it is not what was asked; then the first backup starts and the rest
    /// follow as each ends (`artemisBackupBatchEnded`). Nil once the sequence is under way, else why nothing started.
    func artemisStartBackupBatch(_ asked: BackupBatch, request: String) -> String? {
        if let sequence = artemisBackupSequence, !sequence.finished {
            return "Another batch of backups the assistant started is still running, so nothing was started. Ask again once it has finished."
        }
        guard artemisBackupBatch(asked.entries.map(\.asked)) == asked else {
            return "A photoshoot, or what it would back up to, has changed since the assistant asked (or a rule now refuses it), so nothing was backed up. Ask the assistant again."
        }
        let steps = asked.runs.compactMap { e in e.shoot.map { BackupSequence.Step(shoot: $0, destination: e.destination, going: e.going) } }
        let sequence = BackupSequence(request: request, steps: steps, start: { [unowned self] step in
            guard let shoot = self.photoshoot(step.shoot) else { throw ToolError("That photoshoot is not listed any more, so it was not backed up.") }
            _ = try self.artemisStartBackup(shoot, destination: step.destination, expecting: step.going)
            guard let job = self.backupJobs[step.destination], job.running, job.shoot.id == step.shoot else { throw ToolError("The backup could not start.") }
            return job.id
        }, busy: { [unowned self] step in self.backupJobs[step.destination]?.running == true || self.backupQueued(on: step.destination) })
        sequence.changed = { [weak self, weak sequence] in
            guard let self, let sequence, artemisOutcomes[sequence.request] != nil else { return }
            finishArtemisRequest(sequence.request, sequence.failed.isEmpty ? .done : .failed, artemisBackupBatchNote(sequence))
        }
        artemisBackupSequence = sequence
        sequence.advance()
        if let first = sequence.failed.first, sequence.done.isEmpty, sequence.running == nil {
            return "\(photoshoot(first.shoot)?.record.name ?? "The first photoshoot") did not start: \(first.reason) Nothing was backed up."
        }
        return nil
    }

    /// Every backup that ends comes here (after the records are read again and the destination's own queue has had
    /// its turn), so the batch's next step starts.
    func artemisBackupBatchEnded(_ job: BackupJob) {
        artemisBackupSequence?.ended(job: job.id, failure: job.result?.batchFailure ?? (job.result == nil ? "It ended without a result." : nil))
    }

    /// get_request's note for the batch, plain and short.
    func artemisBackupBatchNote(_ s: BackupSequence) -> String {
        func name(_ id: Photoshoot.ID) -> String { "\u{201C}\(photoshoot(id)?.record.name ?? id.lastPathComponent)\u{201D}" }
        let total = s.steps.count
        if let failed = s.failed.first {
            let rest = s.notRun.isEmpty ? "" : s.notRun.count == 1 ? " The one after it was not started." : " The \(s.notRun.count) after it were not started."
            return "Stopped: \(name(failed.shoot)) did not back up (\(failed.reason))\(rest) \(s.done.count) of \(total) backed up. get_backup_status gives batch."
        }
        if let running = s.running { return "Backing up one after another: \(s.done.count) of \(total) done, now \(name(running.shoot)). get_backup_status gives batch." }
        if s.finished { return s.notRun.isEmpty ? "All \(total) backed up, one after another." : "\(s.done.count) of \(total) backed up; the rest were not started." }
        return "Waiting for the \(PhotographyVault.name) to be free: \(s.done.count) of \(total) done. get_backup_status gives batch."
    }

    /// get_backup_status's batch, for a photoshoot in the last batch Artemis started.
    func artemisBackupBatchStatus(_ shoot: Photoshoot.ID) -> JSON {
        guard let s = artemisBackupSequence, s.contains(shoot) else { return .null }
        func id(_ shoot: Photoshoot.ID) -> JSON { .string(photoshoot(shoot).map(ArtemisTools.id(of:)) ?? shoot.lastPathComponent) }
        func missed(_ list: [BackupSequence.Missed]) -> JSON { .array(list.map { ["photoshoot": id($0.shoot), "reason": .string($0.reason)] }) }
        return ["total": .number(Double(s.steps.count)), "done": .number(Double(s.done.count)),
                "running": s.running.map { id($0.shoot) } ?? .null, "finished": .bool(s.finished),
                "failed": missed(s.failed), "not_run": missed(s.notRun)]
    }
}
