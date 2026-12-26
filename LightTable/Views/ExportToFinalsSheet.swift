//
//  ExportToFinalsSheet.swift
//  LightTable
//
//  Alpha 42: Export to Finals with LightCraft, over a photoshoot's screen. Starts at once on the checked originals,
//  counts them off one at a time, and can be stopped after the file in hand; then says plainly what was exported and
//  why anything was not. A fixed size, so nothing moves as it runs. The Finals side reads the folder again on return.
//  Alpha 46: every final made is recorded in finals.json, and the same sheet runs Update finals.
//  FIN1: both through the linked-in engine's exporter (the export sheet's JPEG), no longer lightcraft-cli.
//

import LightTableKit
import SwiftUI

struct ExportRequest: Identifiable {
    let id = UUID()
    let files: [URL]
    /// Alpha 46: Update finals instead of Export to Finals; `.some(nil)` means every final in the photoshoot.
    var update: Set<String>?? = nil
}

struct ExportToFinalsSheet: View {
    let request: ExportRequest
    let finals: URL?
    let place: FinalsExport.Place
    let settings: LightCraftSettings
    /// FIN1: every photoshoot's RAW Workbench Originals folder, which a final is never written into.
    var protectedFolders: [URL] = []
    @State private var export = FinalsExport()
    @State private var started = false
    @Environment(\.dismiss) private var dismiss

    private var finished: Bool { started && !export.running }
    private var updating: Bool { request.update != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(updating ? "Update finals" : "Export to Finals").font(Theme.TypeScale.sheetTitle)
            Text(updating
                 ? "Finals out of date are exported again with LightTable's edits from the original, full size, as sRGB JPEGs at quality \(ExportSettings.defaultQuality) with full colour detail. Each new final is checked first, and each old final is kept beside it as a .bak. Finals made in Lightroom are updated from Lightroom; finals LightTable didn't make are left as they are."
                 : "\(request.files.count) original\(request.files.count == 1 ? "" : "s") developed with LightTable's edits from the original, full size, as sRGB JPEGs at quality \(ExportSettings.defaultQuality) with full colour detail into \(finals.map(PhotoshootPlan.shown) ?? "the Finals folder"). Nothing is replaced: where a final of the same name is already there, the new one gets the next free number (-2, -3). Where a raw and its camera JPEG are both checked, the raw makes the final.")
                .font(Theme.TypeScale.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ProgressView(value: Double(export.done), total: Double(max(export.total, 1)))
            Text(finished ? export.summary : "\(export.done) of \(export.total)" + (export.stage.map { ". \($0)" } ?? ""))
                .font(Theme.TypeScale.body).monospacedDigit()
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(export.notes.enumerated()), id: \.offset) { _, note in
                        Text(note).font(Theme.TypeScale.caption).foregroundStyle(SuperDenoiseExport.isNote(note) ? Color.orange : Color.secondary)
                            .textSelection(.enabled)
                    }
                    ForEach(Array(export.failures.enumerated()), id: \.offset) { _, failure in
                        Text("\(failure.name): \(failure.reason)").font(Theme.TypeScale.caption).foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 140)
            HStack {
                Spacer()
                if finished {
                    Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                } else {
                    Button("Stop") { export.stop() }.keyboardShortcut(.cancelAction)
                        .help("Stop after the original being exported now")
                }
            }
        }
        .padding(20)
        .frame(width: 520)
        .interactiveDismissDisabled(!finished)
        .onExitCommand { if finished { dismiss() } else { export.stop() } }
        .task {
            guard !started else { return }
            started = true
            let exists = { (path: String) in FileManager.default.fileExists(atPath: path) }
            // FIN1: the export sheet's encoder, through the linked-in engine; none when it could not start.
            let maker = FinalsExport.Maker.engine(EmbeddedRenderEngine.shared.map {
                EmbeddedFinalExporter.forFinals(engine: $0, protectedFolders: protectedFolders)
            })
            if let only = request.update {
                await export.update(finals: finals, place: place, only: only, settings: settings, runner: LightCraft.runner, exists: exists, maker: maker)
            } else {
                // VC1c: each original's current version makes its final.
                let (files, shootFolder, workingCopy) = (request.files, place.shootFolder, place.workingCopy)
                let versions = await Task.detached(priority: .userInitiated) {
                    VersionLookup.photoshoot(shootFolder, workingCopy: workingCopy).currentVersions(files)
                }.value
                await export.run(request.files, finals: finals, settings: settings, runner: LightCraft.runner, exists: exists, record: place, maker: maker,
                                 versions: versions)
            }
        }
    }
}
