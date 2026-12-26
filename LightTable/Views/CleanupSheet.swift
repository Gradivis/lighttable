//
//  CleanupSheet.swift
//  LightTable
//
//  Alpha 52: Clean Up RAW Workbench, for one photoshoot (docs/PHOTOSHOOT.md, "Clean Up RAW Workbench"). Nothing starts
//  until Check and Copy; nothing moves until the one confirmation. The job is the library's, so it runs on when this
//  sheet closes. One fixed-size sheet; its parts change in place.
//
//  Review fix 8: the confirmation is part of the sheet, not an alert (whose default button the system chooses). No
//  button here has a Return shortcut, so Return does nothing; Esc is Cancel (or Done); the destructive button has no
//  shortcut at all. A check that expired (age, a reload, a destination change, LightTable back to the front) is never
//  confirmed: Check and Copy runs it again.
//

import SwiftUI

struct CleanupSheet: View {
    let library: Library
    let shoot: Photoshoot
    let openRelink: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var refusal: String?
    @State private var confirming = false

    private var job: CleanupJob? { library.cleanupJob(for: shoot) }
    private var title: String { shoot.record.name }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "externaldrive.badge.checkmark").font(.system(size: 17)).foregroundStyle(.secondary)
                Text("Clean Up RAW Workbench").font(Theme.TypeScale.sheetTitle)
            }
            Text("Checks that every RAW file of \(title) is on the backup (the Photography Vault, or Backup Drive when no Vault is set up) with the same size and checksum, copies its XMPs and its Lightroom catalog there and checks them, then asks once before moving the RAW Workbench copies to the Trash. Nothing is deleted, and nothing moves if anything doesn't match.")
                .font(Theme.TypeScale.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(lines, id: \.self) { line in
                        Text(line).font(Theme.TypeScale.body).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 150)
            progress
            if confirming, let plan = job?.plan, job?.awaitingConfirmation == true {
                // The one confirmation, in a fixed place: Cancel first; neither button answers Return.
                VStack(alignment: .leading, spacing: 8) {
                    Text(plan.confirmation).font(Theme.TypeScale.body.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Spacer()
                        Button("Cancel") { confirming = false; job?.cancelConfirmation() }
                            .keyboardShortcut(.cancelAction)
                        Button(CleanupWords.moveButton, role: .destructive) { confirming = false; confirm() }
                    }
                }
                .frame(height: 64, alignment: .top)
            } else {
                HStack(spacing: 8) {
                    if job?.result != nil {
                        Button(CleanupWords.relinkOffer) { dismiss(); openRelink() }
                            .help("Point this photoshoot at its backed-up originals (checked file by file first)")
                    }
                    Spacer()
                    Button(job?.running == true ? "Close" : "Done") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                    Button(job?.awaitingConfirmation == true ? "Move to the Trash…" : "Check and Copy") {
                        if job?.awaitingConfirmation == true { confirming = true } else { Task { refusal = await library.startCleanup(shoot) } }
                    }
                    .disabled(shoot.isDemo || job?.running == true || job?.result != nil)
                    .help(job?.awaitingConfirmation == true ? "Asks once more, with the counts" : CleanupWords.help)
                }
                .frame(height: 64, alignment: .top)
            }
        }
        .padding(24)
        .frame(width: 600, height: 440, alignment: .top)
        .navigationTag("sheet.cleanup")
    }

    /// A destination changed since the check expires it; otherwise the job moves what it verified.
    private func confirm() {
        guard let job else { return }
        if library.cleanupDestination(seams: job.seams) != job.destination { job.expire(); return }
        job.confirm()
    }

    private var lines: [String] {
        if let refusal { return [refusal] }
        guard let job else { return [] }
        if let result = job.result { return result.lines }
        if job.running { return [] }
        if job.cancelled { return ["Cancelled at the confirmation; nothing was moved. The XMPs and the Lightroom catalog copied to the backup stay there."] }
        guard let plan = job.plan else { return [] }
        if plan.gatePassed {
            if !job.awaitingConfirmation { return [CleanupWords.expired] }
            var out = ["Every RAW file is on \(plan.destination) with the same size and checksum."]
            out.append("Checked and ready to move: \(plan.raws.count) RAW, \(plan.xmps.count) XMP" + (plan.catalogComplete ? ", and the Lightroom catalog." : "."))
            return out + plan.problems
        }
        return plan.lines
    }

    /// One fixed slot: the shared job line and words while it runs (JOBS-UNIFY), Stop in them; empty otherwise.
    private var progress: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let job, job.running {
                JobFocus(job: .cleanup(job))
            }
        }
        .frame(maxWidth: .infinity, minHeight: 40, maxHeight: 40, alignment: .top)
    }
}
