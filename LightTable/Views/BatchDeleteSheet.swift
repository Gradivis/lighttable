//
//  BatchDeleteSheet.swift
//  LightTable
//
//  Alpha 37: the Batch delete run, started from Home's Batch Delete… button and never from a tile. Lists exactly what
//  would go across every photoshoot: per photoshoot, each flagged original with the sidecars that go with
//  it, and a warning for any also selected for editing or with a final of the same file stem in Finals. Each photoshoot
//  and each file can be unticked. Nothing moves until the button naming the counts is pressed; then everything ticked
//  goes to the Trash (BatchDelete.run), never removed outright.
//

import SwiftUI

struct BatchDeleteSheet: View {
    let library: Library
    @State private var groups: [BatchDelete.Group]?
    @State private var unticked: Set<String> = []
    @State private var running = false
    @State private var outcome: BatchDelete.Outcome?
    @Environment(\.dismiss) private var dismiss

    private var movable: [BatchDelete.Item] { (groups ?? []).flatMap(\.items).filter { $0.refusal == nil && !unticked.contains($0.id) } }
    private var shootCount: Int { Set(movable.map(\.shoot)).count }
    private var companionCount: Int { movable.reduce(0) { $0 + $1.companions.count } }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "trash").font(.system(size: 17)).foregroundStyle(.secondary)
                    .frame(width: 40, height: 40).background(Color.secondary.opacity(0.12), in: Circle())
                VStack(alignment: .leading, spacing: 3) {
                    Text("Batch Delete").font(Theme.TypeScale.sheetTitle)
                    Text("Every rejected original, in every photoshoot. Only the RAW Workbench's files and their sidecars are moved, to the Trash; nothing on a card or in a backup is touched. Nothing moves until you press the button below.")
                        .font(Theme.TypeScale.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            // Review fix 3.4: every photoshoot left out, with why.
            let leftOut = groups == nil ? [] : library.batchDeleteLeftOut
            if outcome == nil, !leftOut.isEmpty {
                Text("Left out: " + leftOut.joined(separator: ", "))
                    .font(Theme.TypeScale.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if let outcome {
                summary(outcome)
            } else if let groups {
                if groups.isEmpty {
                    Text("Nothing is rejected.").font(Theme.TypeScale.body).foregroundStyle(.secondary)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 18) {
                            ForEach(groups) { group in groupView(group) }
                        }
                    }
                    .frame(height: 380)
                }
            } else {
                JobFocus(job: .findingRejected)
            }
            footer
        }
        .padding(20)
        .frame(width: 720)
        .interactiveDismissDisabled(running)
        .task { groups = await library.batchDeletePlan() }
    }

    private func groupView(_ group: BatchDelete.Group) -> some View {
        let ids = group.items.filter { $0.refusal == nil }.map(\.id)
        let ticked = ids.filter { !unticked.contains($0) }.count
        return VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: Binding(get: { ticked > 0 && ticked == ids.count }, set: { on in
                if on { unticked.subtract(ids) } else { unticked.formUnion(ids) }
            })) {
                HStack(spacing: 8) {
                    Text(group.name).font(Theme.TypeScale.headline)
                    Text("\(ticked) of \(group.items.count) \(group.items.count == 1 ? "file" : "files")")
                        .font(Theme.TypeScale.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            .toggleStyle(.checkbox)
            .disabled(ids.isEmpty || running)
            ForEach(group.items) { item in itemView(item) }
            if !group.missing.isEmpty {
                Text("Rejected but not in the RAW Workbench now, nothing to move (still rejected): " + group.missing.joined(separator: ", "))
                    .font(Theme.TypeScale.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 20)
            }
        }
    }

    private func itemView(_ item: BatchDelete.Item) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Toggle(isOn: Binding(get: { item.refusal == nil && !unticked.contains(item.id) }, set: { on in
                if on { unticked.remove(item.id) } else { unticked.insert(item.id) }
            })) {
                Text(item.key).font(Theme.TypeScale.body).lineLimit(1).truncationMode(.middle)
            }
            .toggleStyle(.checkbox)
            .disabled(item.refusal != nil || running)
            Group {
                if let refusal = item.refusal {
                    Text("Won't be moved: \(refusal).")
                }
                if !item.companions.isEmpty {
                    Text("With " + item.sidecars.map(\.lastPathComponent).joined(separator: ", "))
                }
                ForEach(item.warnings, id: \.self) { warning in
                    Label(warning, systemImage: "exclamationmark.triangle")
                }
            }
            .font(Theme.TypeScale.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            .padding(.leading, 20)
        }
        .padding(.leading, 20)
    }

    private func summary(_ outcome: BatchDelete.Outcome) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(outcome.summary).font(Theme.TypeScale.body)
            if !outcome.failures.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(outcome.failures, id: \.path) { failure in
                            Text("\(failure.path): \(failure.reason)").font(Theme.TypeScale.caption).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 240)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if !movable.isEmpty, outcome == nil {
                Text("\(movable.count) \(movable.count == 1 ? "original" : "originals") from \(shootCount) \(shootCount == 1 ? "photoshoot" : "photoshoots")"
                     + (companionCount > 0 ? ", with \(companionCount) \(companionCount == 1 ? "sidecar" : "sidecars")" : ""))
                    .font(Theme.TypeScale.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            Spacer()
            if outcome != nil {
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).navigationTag("sheet.cancel")
            } else {
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction).disabled(running).navigationTag("sheet.cancel")
                // No default-key shortcut: Return must never start it.
                Button(role: .destructive, action: runIt) {
                    Text("Move \(movable.count) \(movable.count == 1 ? "Original" : "Originals") from \(shootCount) \(shootCount == 1 ? "Photoshoot" : "Photoshoots") to the Trash")
                }
                .disabled(movable.isEmpty || running)
                .navigationTag("batchDelete.confirm")
            }
        }
    }

    private func runIt() {
        guard let all = groups else { return }
        running = true
        // Alpha 52 review fix 6: a photoshoot with a clean-up under way is left out, each of its files listed as not moved.
        Task {
            outcome = await library.startBatchDelete(all, excluding: unticked)
            running = false
        }
    }
}
