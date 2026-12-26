//
//  BackgroundJobs.swift
//  LightTable
//
//  JOBS1: one progress style for every background job. Each running job (ingest, the screen's
//  previews, backup, a backup to a chosen location, clean-up, renaming a photoshoot, sending finals to the Photography
//  Vault) is read here into one shape, name, step, how far and Stop where the job has one; the window draws them all
//  the same way (JobProgress.swift).
//  Only the presentation is shared: each job keeps its own run, Stop and results.
//

import Foundation
import Observation

struct BackgroundJob: Identifiable {
    struct Stop {
        let help: String
        let enabled: Bool
        let run: @MainActor () -> Void
    }

    let id: String
    let name: String
    let step: String
    /// How far, 0 to 1; nil when the job does not know.
    let fraction: Double?
    let stop: Stop?
}

/// The photoshoot screen's preview job, which belongs to its screen, while that screen is up.
@MainActor
@Observable
final class ScreenJobs {
    static let shared = ScreenJobs()
    private(set) var previews: PreviewJob?

    func show(_ job: PreviewJob) { previews = job }
    func hide(_ job: PreviewJob) { if previews === job { previews = nil } }
}

enum JobWords {
    static let stop = "Stop"
    static func ingesting(_ name: String) -> String { "Importing \(name)" }
    static let previews = "Making previews"
    static func backingUp(_ name: String, to destination: String) -> String { "Backing up \(name) to \(destination)" }
    static func cleaningUp(_ name: String, clearing: Bool) -> String { clearing ? "Moving \(name) to the Trash" : "Checking \(name) before clean-up" }
    static func renaming(_ name: String) -> String { "Renaming \(name)" }
    static func sendingToVault(_ name: String) -> String { "Sending \(name) to the Vault" }
    static func backingUpElsewhere(_ name: String) -> String { "Backing up \(name) to the chosen location" }
    static let exporting = "Exporting"
    static func exportStep(_ done: Int, of total: Int) -> String { "\(done.formatted()) of \(total.formatted())" }
    /// 207-A: a match names the frame it matches to.
    static func batchPaste(_ kind: BatchPaste.Kind, frame: String? = nil) -> String {
        switch kind {
        case .paste: "Pasting settings"
        case .match: "Matching to " + (frame ?? "the frame")
        case .undo: "Putting settings back"
        }
    }
    static let stacking = "Reading photos"
    static let trail = "Making frames"
    static let reel = "Making the reel"
    static let publishing = "Making photos ready"
    static func publishUnchanged(_ count: Int) -> String { "\(count) unchanged since last time" }
    static let findingRejected = "Finding rejected originals"
    static func more(_ count: Int) -> String { "+\(count)" }
    static let moreHelp = "Every job running now"

    static let ingestStopHelp = "Stop copying; what is copied and checked stays, and Resume carries on from there"
    static let previewsStopHelp = "Stop making previews; the rest are made the next time this photoshoot opens"
    static let backupStopHelp = "Stop backing up; what is verified stays, and Back Up Now carries on from there"
    static let cleanupStopHelp = "Stop the clean-up; nothing has moved yet, and it checks again from the start next time"
    static let alternateBackupStopHelp = "Stop backing up; what is verified stays, and the next run carries on from there"

    static func fraction(_ done: Int64, of total: Int64) -> Double? {
        total > 0 ? min(1, max(0, Double(done) / Double(total))) : nil
    }

    static func fraction(_ done: Int, of total: Int) -> Double? { fraction(Int64(done), of: Int64(total)) }
}

extension Library {
    /// Every job running now, in a fixed order (ingest, previews, backup, chosen-location backup, clean-up, rename,
    /// Vault), so the pill's first job does not jump about while several run.
    func backgroundJobs(screen: ScreenJobs? = nil) -> [BackgroundJob] {
        let screen = screen ?? .shared
        func name(_ id: Photoshoot.ID) -> String { photoshoot(id)?.record.name ?? "photoshoot" }
        var jobs: [BackgroundJob] = []
        for job in ingestJobs.values.filter(\.running).sorted(by: { $0.shoot.record.name < $1.shoot.record.name }) {
            jobs.append(.ingest(job))
        }
        if let previews = screen.previews, previews.running {
            jobs.append(BackgroundJob(id: "previews", name: JobWords.previews, step: previews.counts,
                                      fraction: JobWords.fraction(previews.done, of: previews.total),
                                      stop: .init(help: JobWords.previewsStopHelp, enabled: true, run: previews.stop)))
        }
        for job in backupJobs.values.filter(\.running).sorted(by: { $0.destination.id < $1.destination.id }) {
            jobs.append(BackgroundJob(id: "backup|\(job.destination.id)", name: JobWords.backingUp(job.shoot.record.name, to: job.destination.name),
                                      step: job.slotText, fraction: JobWords.fraction(job.bytesDone, of: job.bytesTotal),
                                      stop: .init(help: JobWords.backupStopHelp, enabled: !job.stopping, run: job.stop)))
        }
        for job in alternateBackupJobs.values.filter(\.running).sorted(by: { $0.shoot.record.name < $1.shoot.record.name }) {
            jobs.append(BackgroundJob(id: "alternate|\(job.shoot.id.path)", name: JobWords.backingUpElsewhere(job.shoot.record.name),
                                      step: job.slotText, fraction: JobWords.fraction(job.bytesDone, of: job.bytesTotal),
                                      stop: .init(help: JobWords.alternateBackupStopHelp, enabled: !job.stopping, run: job.stop)))
        }
        for job in cleanupJobs.values.filter(\.running).sorted(by: { $0.shoot.record.name < $1.shoot.record.name }) {
            jobs.append(.cleanup(job))
        }
        for job in renameJobs.values.filter(\.running).sorted(by: { $0.id < $1.id }) {
            jobs.append(BackgroundJob(id: "rename|\(job.id)", name: JobWords.renaming(job.journal.from),
                                      step: job.status.isEmpty ? job.slotText : job.status,
                                      fraction: JobWords.fraction(job.bytesDone, of: job.bytesTotal), stop: nil))
        }
        for (id, step) in vaultProgress.sorted(by: { $0.key.path < $1.key.path }) {
            jobs.append(BackgroundJob(id: "vault|\(id.path)", name: JobWords.sendingToVault(name(id)), step: step, fraction: nil, stop: nil))
        }
        return jobs
    }
}

/// JOBS-UNIFY: each job read into the shared shape, for the pill and for the sheets that show it as JobFocus. A sheet
/// whose own buttons already hold Stop or Cancel passes `stop: false`, so its Stop stays where it was.
@MainActor
extension BackgroundJob {
    static func ingest(_ job: IngestJob, stop: Bool = true) -> BackgroundJob {
        BackgroundJob(id: "ingest|\(job.shoot.id.path)", name: JobWords.ingesting(job.shoot.record.name), step: job.slotText,
                      fraction: JobWords.fraction(job.bytesDone, of: job.bytesTotal),
                      stop: stop ? .init(help: JobWords.ingestStopHelp, enabled: !job.stopping, run: job.stop) : nil)
    }

    static func cleanup(_ job: CleanupJob) -> BackgroundJob {
        BackgroundJob(id: "cleanup|\(job.shoot.id.path)", name: JobWords.cleaningUp(job.shoot.record.name, clearing: job.clearing),
                      step: job.slotText, fraction: JobWords.fraction(job.bytesDone, of: job.bytesTotal),
                      stop: .init(help: JobWords.cleanupStopHelp, enabled: !job.stopping && !job.clearing, run: job.stop))
    }

    static func batchPaste(_ run: BatchPaste.Run) -> BackgroundJob {
        BackgroundJob(id: "batchPaste", name: JobWords.batchPaste(run.kind, frame: run.frame), step: JobWords.exportStep(run.done, of: run.total),
                      fraction: JobWords.fraction(run.done, of: run.total) ?? 0, stop: nil)
    }

    static func stack(_ state: StackRun.State) -> BackgroundJob {
        BackgroundJob(id: "stack", name: JobWords.stacking, step: JobWords.exportStep(state.done, of: state.total),
                      fraction: JobWords.fraction(state.done, of: state.total) ?? 0, stop: nil)
    }

    static func trail(_ state: TrailRun.State) -> BackgroundJob {
        BackgroundJob(id: "trail", name: JobWords.trail, step: JobWords.exportStep(state.done, of: state.total),
                      fraction: JobWords.fraction(state.done, of: state.total) ?? 0, stop: nil)
    }

    static func reel(_ state: ReelRun.State) -> BackgroundJob {
        BackgroundJob(id: "reel", name: JobWords.reel, step: state.total == 0 ? ReelWords.preparing : JobWords.exportStep(state.done, of: state.total),
                      fraction: JobWords.fraction(state.done, of: state.total) ?? 0, stop: nil)
    }

    static func publish(_ job: PublishJob) -> BackgroundJob {
        BackgroundJob(id: "publish", name: JobWords.publishing, step: JobWords.exportStep(job.done, of: job.count),
                      fraction: JobWords.fraction(job.done, of: job.count) ?? 0, stop: nil)
    }

    static var findingRejected: BackgroundJob { BackgroundJob(id: "batchDelete", name: JobWords.findingRejected, step: "", fraction: nil, stop: nil) }
}
