//
//  ShootRenameBanner.swift
//  LightTable
//
//  LT-PHOTOSHOOT-RENAME: the line at the top of a photoshoot once a rename has ended (JOBS1: while it runs, its step
//  shows in the top bar's jobs pill), and once LightTable finds a rename left unfinished (it quit,
//  crashed or slept): Resume or Roll Back, never picked up by itself. Modelled on MergeBackBanner.
//

import SwiftUI

struct ShootRenameBanner: View {
    let library: Library
    let shoot: Photoshoot
    @State private var left: ShootRename.Journal?
    @State private var notice: String?

    var body: some View {
        let job = library.renameJob(for: shoot)
        let running = job?.running == true
        // JOBS1: while the rename runs its progress is in the top bar's jobs pill; the banner is for what is left after.
        let journal = running ? nil : (job?.journal.unfinished == false ? job?.journal : left)
        VStack(alignment: .leading, spacing: 6) {
            if let journal {
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: journal.unfinished ? "exclamationmark.triangle" : "checkmark.circle").foregroundStyle(.orange)
                    Text(ShootRenameWords.line(journal, running: false, status: "")).font(Theme.TypeScale.caption).fontWeight(.semibold)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    if journal.unfinished {
                        if journal.state != .rollingBack { Button(ShootRenameWords.resume) { act(rollBack: false) } }
                        Button(journal.state == .rollingBack ? ShootRenameWords.carryOn : ShootRenameWords.rollBack) { act(rollBack: true) }
                    }
                }
                if let notice {
                    Text(notice).font(Theme.TypeScale.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, journal == nil ? 0 : 16)
        .padding(.vertical, journal == nil ? 0 : 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(journal == nil ? Color.clear : Color.orange.opacity(0.12))
        .task(id: running) { left = library.unfinishedRename(for: shoot) }
    }

    private func act(rollBack: Bool) {
        notice = library.resumeRename(shoot, rollBack: rollBack)
        left = nil
    }
}
