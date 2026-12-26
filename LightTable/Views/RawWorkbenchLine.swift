//
//  RawWorkbenchLine.swift
//  LightTable
//
//  Alpha 52: the line under the import progress (the sheet and the photoshoot's fixed progress slot) saying what the
//  RAW Workbench is, with a link that shows its folder in Finder. One fixed 16-point line; nothing around it moves.
//

import AppKit
import SwiftUI

struct RawWorkbenchLine: View {
    let folder: URL?
    /// In the photoshoot's narrow slot only the link shows; the sentence is its help.
    var compact = false

    var body: some View {
        HStack(spacing: 4) {
            if !compact {
                Text(RawWorkbench.explainer).lineLimit(1).truncationMode(.tail).layoutPriority(-1)
            }
            if let folder {
                Button(compact ? "\(RawWorkbench.name): \(RawWorkbench.shortPath(folder))" : RawWorkbench.shortPath(folder)) {
                    NSWorkspace.shared.activateFileViewerSelecting([folder])
                }
                .buttonStyle(.link)
                .lineLimit(1).truncationMode(.middle)
                .help("Show \(folder.path) in Finder")
            }
        }
        .font(Theme.TypeScale.caption).foregroundStyle(.secondary)
        .help(RawWorkbench.explainer)
        .frame(maxWidth: .infinity, minHeight: 16, maxHeight: 16, alignment: .leading)
    }
}

/// Alpha 52: the RAW Workbench location, in Settings › Photoshoots and, while it is not set, offered once in New
/// Photoshoot and a persona's settings (one row, not a wizard). Only a folder on this Mac is taken.
struct RawWorkbenchLocationRow: View {
    @Bindable var places: StoragePlaces
    @State private var refusal: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            FolderRow(title: RawWorkbench.locationRow, ref: places.rawWorkbench, placeholder: "Not set", choose: choose,
                      forget: { places.setRawWorkbench(nil); refusal = nil })
            HStack(spacing: 8) {
                if places.rawWorkbench == nil {
                    Button(RawWorkbench.useDefault, action: useDefault)
                        .help("Use \(RawWorkbench.defaultLocation().path), making that one folder if it isn't there yet")
                }
                Text(refusal ?? (places.rawWorkbench == nil ? RawWorkbench.setUpLine : "Each persona without a RAW Workbench folder of its own gets one inside it."))
                    .font(Theme.TypeScale.caption).foregroundStyle(refusal == nil ? Color.secondary : Color.orange).lineLimit(2)
            }
        }
    }

    private func choose() {
        guard let url = ClientsFolder.choose(message: "Choose the RAW Workbench location, a folder on this Mac (not iCloud Drive, not a network drive). Nothing already there is moved or changed.",
                                             prompt: "Use This Folder") else { return }
        refusal = places.setRawWorkbench(url)
    }

    private func useDefault() {
        let folder = RawWorkbench.defaultLocation()
        if !PhotoshootPlan.isFolder(folder) {
            do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false) } catch {
                refusal = "Couldn't make \(folder.path): \(error.localizedDescription)"
                return
            }
        }
        refusal = places.setRawWorkbench(folder)
    }
}

/// Alpha 63: one fixed 16-point line saying whether the RAW Workbench's drive is connected, looked at every few
/// seconds; blank when there is nothing to say. Nothing around it moves.
struct RawWorkbenchStatusLine: View {
    let library: Library
    /// A photoshoot's RAW Workbench folder; nil for the location itself.
    var path: String?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { _ in
            let state = library.workbenchState(path)
            let text = state.map { library.workbenchGuard.line($0) } ?? ""
            Label(text, systemImage: state?.allowsWriting == false ? "externaldrive.badge.xmark" : "externaldrive")
                .labelStyle(.titleAndIcon)
                .opacity(text.isEmpty ? 0 : 1)
                .foregroundStyle(state?.allowsWriting == false ? Color.orange : Color.secondary)
        }
        .font(Theme.TypeScale.caption).lineLimit(1).truncationMode(.tail)
        .frame(maxWidth: .infinity, minHeight: 16, maxHeight: 16, alignment: .leading)
    }
}

/// Alpha 63: Settings › Photoshoots › RAW Workbench: the drive's status and Move RAW Workbench to…, which shows every
/// record it would change and changes them only once confirmed. No file is moved.
struct RawWorkbenchMoveRow: View {
    let library: Library
    @State private var plan: WorkbenchMovePlan?
    @State private var outcome: String?
    @State private var checking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            RawWorkbenchStatusLine(library: library)
            HStack(spacing: 8) {
                Button(WorkbenchMoveWords.action, action: choose)
                    .disabled(library.places.rawWorkbench == nil || checking)
                    .help(WorkbenchMoveWords.note)
                // Review fix: one fixed line; a long outcome is cut short here and shown whole in its help, so nothing moves.
                Text(outcome ?? (checking ? "Checking…" : " "))
                    .font(Theme.TypeScale.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                    .help(outcome ?? "")
                    .frame(maxWidth: .infinity, minHeight: 16, maxHeight: 16, alignment: .leading)
            }
        }
        .sheet(item: Binding(get: { plan.map(PlanBox.init) }, set: { if $0 == nil { plan = nil } })) { box in
            confirm(box.plan)
        }
    }

    private struct PlanBox: Identifiable {
        let plan: WorkbenchMovePlan
        var id: String { plan.newRoot.path }
    }

    private func choose() {
        guard let url = ClientsFolder.choose(message: "Choose where the RAW Workbench is now (the drive or the folder on it). Move your files there yourself first: LightTable moves no file.",
                                             prompt: "Check This Folder") else { return }
        checking = true
        outcome = nil
        Task {
            let made = await library.workbenchMovePlan(to: url)
            checking = false
            if let refusal = made.refusal { outcome = refusal } else { plan = made }
        }
    }

    private func confirm(_ plan: WorkbenchMovePlan) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(WorkbenchMoveWords.action.replacingOccurrences(of: "…", with: " \(plan.newRoot.path)")).font(.system(size: 13, weight: .semibold))
            Text(WorkbenchMoveWords.note).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(plan.lines.enumerated()), id: \.offset) { Text($0.element).textSelection(.enabled) }
                    if plan.lines.isEmpty { Text("No photoshoot or persona folder names the old location; only the location changes.") }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 260)
            Text("\(plan.passing.count) photoshoots will be pointed at the new place; \(plan.skipped.count) are skipped and stay as they are.")
            HStack {
                Spacer()
                Button("Cancel") { self.plan = nil }.keyboardShortcut(.cancelAction)
                Button("Change the Records") {
                    let problems = library.applyWorkbenchMove(plan)
                    outcome = problems.isEmpty ? "Done: the records now name \(plan.newRoot.path)." : problems.joined(separator: " ")
                    self.plan = nil
                }
                .glitchyButton().keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560)
    }
}

/// Slice H: Settings › Photoshoots › Photography Vault: the drive's folder (taken while it is not plugged in, so it can
/// be set up early), a fixed status line, and nothing that moves. Setting it offers it as a backup destination.
struct PhotographyVaultRow: View {
    let library: Library
    @State private var refusal: String?
    @State private var askReplace = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            FolderRow(title: PhotographyVault.name, ref: library.places.photographyVault, placeholder: "Not set", choose: choose,
                      forget: { library.places.setPhotographyVault(nil); refusal = nil })
            TimelineView(.periodic(from: .now, by: 5)) { _ in
                let state = library.vaultState
                Text(refusal ?? state.map { PhotographyVault.guarding(library.volumeProbe).line($0) } ?? "")
                    .foregroundStyle(refusal != nil || state?.allowsWriting == false ? Color.orange : Color.secondary)
            }
            .font(Theme.TypeScale.caption).lineLimit(1)
            .frame(maxWidth: .infinity, minHeight: 16, maxHeight: 16, alignment: .leading)
            HStack(spacing: 8) {
                Button("Use the Drive Called \(PhotographyVault.name)") {
                    guard let drive = PhotographyVault.mounted else { return refusal = "No drive called \(PhotographyVault.name) is connected." }
                    refusal = library.places.setPhotographyVault(drive, probe: library.volumeProbe)
                }
                .disabled(library.places.photographyVault != nil)
                .help("The connected drive of that name; nothing is made on it. Choose… takes any other folder or drive")
                // Alpha 64: a fixed slot, dimmed unless another real drive stands at the Vault's place.
                Button(VaultCopyWords.replace) { askReplace = true }
                    .disabled(!library.places.canReplacePhotographyVaultDrive(probe: library.volumeProbe))
                    .help("Use the drive now at the Photography Vault's place, a different one from the drive set up, as the Vault")
                Text("Your long-term backup drive; it is added to the backup destinations.")
                    .font(Theme.TypeScale.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .task { library.places.confirmPhotographyVault(probe: library.volumeProbe) }
        .alert(VaultCopyWords.replaceTitle, isPresented: $askReplace) {
            Button(VaultCopyWords.replaceConfirm) { refusal = library.places.replacePhotographyVaultDrive(probe: library.volumeProbe) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(VaultCopyWords.replaceBody)
        }
    }

    private func choose() {
        guard let url = ClientsFolder.choose(message: "Choose the Photography Vault drive (or a folder on it). Nothing on it is moved or changed.",
                                             prompt: "Use This Drive") else { return }
        refusal = library.places.setPhotographyVault(url, probe: library.volumeProbe)
    }
}
