//
//  MergeBackBanner.swift
//  LightTable
//
//  Slice 2b: the line at the top of a photoshoot whose RAW Workbench is back while its temporary copy still has photos
//  not in it, with a button to merge them (MergeBack.swift). It never offers to delete or move the copy.
//

import SwiftUI

struct MergeBackBanner: View {
    let library: Library
    let shoot: Photoshoot
    @State private var plan: MergeBackPlan?
    @State private var notice: String?

    var body: some View {
        let connected = !library.workbenchAway(shoot)
        let merging = library.ingestJob(for: shoot)?.running == true
        let state = MergeBackState.of(connected: connected, demo: shoot.isDemo, relinked: shoot.record.originalsRelinked,
                                      hasCopy: library.hasTemporaryCopy(for: shoot), merging: merging, plan: plan)
        VStack(alignment: .leading, spacing: 6) {
            if state != .hidden {
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: "arrow.triangle.merge").foregroundStyle(.orange)
                    Text(headline(state)).font(Theme.TypeScale.caption).fontWeight(.semibold)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    if case .offerMerge = state { Button(MergeBackWords.button) { merge() } }
                }
                if let notice {
                    Text(notice).font(Theme.TypeScale.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, state == .hidden ? 0 : 16)
        .padding(.vertical, state == .hidden ? 0 : 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(state == .hidden ? Color.clear : Color.orange.opacity(0.12))
        .task(id: "\(connected)-\(merging)") { await reread() }
    }

    private func headline(_ state: MergeBackState) -> String {
        switch state {
        case .hidden: return ""
        case .offerMerge(let count): return MergeBackWords.offer(count)
        case .merging: return MergeBackWords.merging
        case .clashes(let names): return MergeBackWords.clashes(names)
        case .merged:
            let place = library.temporaryShootFolder(for: shoot).map { RawWorkbench.shortPath($0) } ?? ""
            return MergeBackWords.merged(place)
        }
    }

    private func reread() async {
        guard let source = library.mergeBackSource(for: shoot) else { return plan = nil }
        plan = await Task.detached(priority: .userInitiated) { MergeBackPlan.read(source) }.value
    }

    private func merge() {
        guard let plan else { return }
        notice = library.startMergeBack(shoot, plan: plan)
    }
}
