//
//  ImportSheets.swift
//  LightTable
//
//  PRE1b: File › Import Lightroom Preset… and File › Import LUT Profile…: the open panel, then a sheet over the main
//  window with what the engine read (what carries over, what does not, what is already there), and Import. The work is
//  LightroomPresetImport's (LRPRESET-MENU, Model/LightroomPresetMenu.swift) and LutImport's.
//

import AppKit
import LightTableKit
import SwiftUI
import UniformTypeIdentifiers

extension PresetImportModel {
    /// The open panel, then the sheet reading what was chosen.
    func start(cli: String) {
        guard !isShown else { return }
        let panel = NSOpenPanel()
        panel.title = PresetImportWords.title
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        // (a zipped pack too, as import_lightroom_presets reads it)
        panel.allowedContentTypes = (PresetImport.fileExtensions + ["zip"]).compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        let paths = panel.urls
        isShown = true
        Task { await read(paths, bridge: Self.bridge(cli), folder: EditPresetFolder.app.folder) }
    }

    func reread(cli: String) {
        Task { await reread(bridge: Self.bridge(cli), folder: EditPresetFolder.app.folder) }
    }

    func importChosen() { importChosen(folder: EditPresetFolder.app.folder) }

    private static func bridge(_ cli: String) -> EditCLIBridge { EditCLIBridge(cli: cli, runner: LightCraft.runner) }
}

struct PresetImportSheet: View {
    @Bindable var model: PresetImportModel
    let cli: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(PresetImportWords.title).font(.headline)
            HStack(spacing: 8) {
                Text(PresetImportWords.sourceLabel)
                TextField(LightroomPresetImport.defaultSource, text: $model.source)
                    .frame(width: 200)
                    .onSubmit { model.reread(cli: cli) }
                    .disabled(model.busy != nil || model.outcome != nil)
            }
            if let problem = model.sourceProblem {
                Text(problem).font(.system(size: 11)).foregroundStyle(.orange)
            } else if model.stale, model.busy == nil {
                Text(PresetImportWords.stale).font(.system(size: 11)).foregroundStyle(.orange)
            }
            if let busy = model.busy {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text(busy) }
            } else if let failure = model.failure {
                Text(failure).foregroundStyle(.secondary).textSelection(.enabled)
            } else if let outcome = model.outcome {
                Text(PresetImportWords.outcome(outcome))
                lines(outcome.skipped.map { "\($0.file): \($0.reason)" })
                if let report = outcome.report { lines([PresetImportWords.report(report.lastPathComponent)]) }
            } else if let plan = model.plan {
                review(plan)
            }
            HStack {
                Spacer()
                if model.outcome == nil, model.failure == nil, model.plan?.items.isEmpty == false {
                    Button(PresetImportWords.cancel) { model.dismiss() }.keyboardShortcut(.cancelAction)
                    Button(PresetImportWords.importButton) { model.importChosen() }
                        .glitchyButton().keyboardShortcut(.defaultAction)
                        .disabled(!model.canImport)
                } else {
                    Button(PresetImportWords.done) { model.dismiss() }.keyboardShortcut(.defaultAction).disabled(model.busy != nil)
                }
            }
        }
        .padding(20)
        .frame(width: 520)
        .interactiveDismissDisabled(model.busy != nil)
    }

    @ViewBuilder
    private func review(_ plan: LightroomPresetImport.Plan) -> some View {
        if plan.items.isEmpty {
            Text(PresetImportWords.nothingFound).foregroundStyle(.secondary)
        } else {
            Text(PresetImportWords.summary(plan))
            let counts = model.droppedCounts
            if counts.isEmpty {
                Text(PresetImportWords.allCarried).font(.system(size: 11)).foregroundStyle(.secondary)
            } else {
                Text(PresetImportWords.notCarried).font(.system(size: 11)).foregroundStyle(.secondary)
                lines(counts.map { PresetImportWords.unmapped($0, of: plan.items.count) })
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(plan.items.enumerated()), id: \.offset) { _, item in row(item) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 260)
        }
        if !plan.brushes.isEmpty {
            Text(PresetImportWords.local).font(.system(size: 11)).foregroundStyle(.secondary)
            lines(plan.brushes)
        }
        if !plan.failed.isEmpty {
            Text(PresetImportWords.failed).font(.system(size: 11)).foregroundStyle(.secondary)
            lines(plan.failed.map { "\($0.file): \($0.reason)" })
        }
    }

    private func row(_ item: LightroomPresetImport.Item) -> some View {
        let ticked = Binding(get: { model.chosen.contains(item.file) }, set: { on in
            if on { model.chosen.insert(item.file) } else { model.chosen.remove(item.file) }
        })
        return VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                Toggle(isOn: ticked) { Text("\(item.group) › \(item.name)") }.disabled(!PresetImportModel.offered(item))
                switch item.state {
                case .changed: Text(PresetImportWords.changedReplace).foregroundStyle(.orange)
                case .unchanged: Text(PresetImportWords.unchanged).foregroundStyle(.secondary)
                case .repeats: Text(PresetImportWords.repeatsName).foregroundStyle(.secondary)
                case .new: EmptyView()
                }
            }
            if !item.dropped.isEmpty {
                Text(item.dropped.joined(separator: ", ")).foregroundStyle(.secondary).padding(.leading, 20)
            }
            ForEach(item.approximate, id: \.self) { line in
                Text(line).foregroundStyle(.secondary).padding(.leading, 20)
            }
        }
        .font(.system(size: 11))
    }

    private func lines(_ texts: [String]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(texts.enumerated()), id: \.offset) { _, text in
                Text(text).font(.system(size: 11)).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
    }
}

@MainActor
@Observable
final class LutImportModel {
    static let shared = LutImportModel()

    var isShown = false
    private(set) var busy: String?
    private(set) var check: LutImportCheck?
    private(set) var result: (copied: [String], skipped: [PresetImportFailure])?
    private(set) var failure: String?

    static var folder: URL { EmbeddedRenderEngine.lutProfileFolder(in: EmbeddedRenderEngine.configFolder) }

    func start(cli: String) {
        guard !isShown else { return }
        let panel = NSOpenPanel()
        panel.title = LutImportWords.title
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [UTType(filenameExtension: LutImport.fileExtension)].compactMap { $0 }
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        let picked = panel.urls
        (check, result, failure, busy, isShown) = (nil, nil, nil, LutImportWords.reading, true)
        let bridge = EditCLIBridge(cli: cli, runner: LightCraft.runner)
        let folder = Self.folder
        Task {
            do { check = try await LutImport.check(picked, folder: folder, bridge: bridge) } catch { failure = error.localizedDescription }
            busy = nil
        }
    }

    func run() {
        guard let check, busy == nil else { return }
        busy = PresetImportWords.importing
        let folder = Self.folder
        Task {
            let done = LutImport.install(check, into: folder)
            await EmbeddedRenderEngine.shared?.importLutProfiles()
            result = done
            NotificationCenter.default.post(name: LutImport.didImport, object: nil)
            busy = nil
        }
    }

    func dismiss() {
        guard busy == nil else { return }
        isShown = false
    }
}

struct LutImportSheet: View {
    let model: LutImportModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(LutImportWords.title).font(.headline)
            if !EngineChoice.embedded { Text(LutImportWords.cliEngine).font(.system(size: 11)).foregroundStyle(.orange) }
            if let busy = model.busy {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text(busy) }
            } else if let failure = model.failure {
                Text(failure).foregroundStyle(.secondary).textSelection(.enabled)
            } else if let result = model.result {
                Text(LutImportWords.outcome(result.copied.count, result.skipped.count))
                lines(result.skipped.map { "\($0.file): \($0.reason)" })
            } else if let check = model.check {
                Text(check.ready.isEmpty ? LutImportWords.nothing : LutImportWords.explainer).font(.system(size: 11)).foregroundStyle(.secondary)
                lines(check.ready.map { "\($0.name) (\($0.file.lastPathComponent))" })
                lines(check.skipped.map { "\($0.file): \($0.reason)" })
            }
            HStack {
                Spacer()
                if model.result == nil, model.failure == nil, model.check?.ready.isEmpty == false {
                    Button(PresetImportWords.cancel) { model.dismiss() }.keyboardShortcut(.cancelAction)
                    Button(LutImportWords.importButton) { model.run() }.glitchyButton().keyboardShortcut(.defaultAction).disabled(model.busy != nil)
                } else {
                    Button(PresetImportWords.done) { model.dismiss() }.keyboardShortcut(.defaultAction).disabled(model.busy != nil)
                }
            }
        }
        .padding(20)
        .frame(width: 460)
        .interactiveDismissDisabled(model.busy != nil)
    }

    private func lines(_ texts: [String]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(texts.enumerated()), id: \.offset) { _, text in
                Text(text).font(.system(size: 11)).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
    }
}
