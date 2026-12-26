//
//  LightroomPresetMenu.swift
//  LightTable
//
//  LRPRESET-MENU: File › Import Lightroom Preset… on MCP-LRPRESET's code (LightroomPresetImport): the same folders,
//  groups ("<source>/<its Lightroom group>"), content check (new, unchanged, changed) and report. The sheet
//  (Views/ImportSheets.swift) shows the plan; every new preset is ticked, a changed one is replaced only when ticked,
//  an unchanged one is skipped. The Source field (default Lightroom) names the parent group; a new source reads again.
//

import Foundation
import LightTableKit

extension LightroomPresetImport {
    /// A typed source as a group name: trimmed, 1 to 60 characters, no "/" and no control characters; nil when not.
    static func checkedSource(_ typed: String) -> String? {
        let source = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty, source.count <= 60, !source.contains("/"),
              !source.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        return source
    }
}

@MainActor
@Observable
final class PresetImportModel {
    static let shared = PresetImportModel()

    var isShown = false
    var source = LightroomPresetImport.defaultSource
    private(set) var busy: String?
    private(set) var plan: LightroomPresetImport.Plan?
    /// The ticked presets, by file name (`Item.file`).
    var chosen: Set<String> = []
    private(set) var outcome: LightroomPresetImport.Outcome?
    private(set) var failure: String?
    private var paths: [URL] = []

    /// What can be ticked: a new preset, or a changed one (ticked means replace it).
    static func offered(_ item: LightroomPresetImport.Item) -> Bool { item.state == .new || item.state == .changed }

    var sourceProblem: String? { LightroomPresetImport.checkedSource(source) == nil ? PresetImportWords.badSource : nil }
    /// The plan was read for another source than the one typed now.
    var stale: Bool { plan != nil && plan?.source != LightroomPresetImport.checkedSource(source) }
    var canImport: Bool { busy == nil && outcome == nil && plan != nil && !stale && !chosen.isEmpty }

    /// The Lightroom fields not carried, each with how many presets drop it, most first.
    var droppedCounts: [PresetImportPreview.Unmapped] {
        var counts: [String: Int] = [:]
        for item in plan?.items ?? [] { for field in item.dropped { counts[field, default: 0] += 1 } }
        return counts.map { .init(field: $0.key, count: $0.value) }.sorted { ($0.count, $1.field) > ($1.count, $0.field) }
    }

    func read(_ paths: [URL], bridge: EditCLIBridge, folder: URL) async {
        self.paths = paths
        (outcome, failure) = (nil, nil)
        await reread(bridge: bridge, folder: folder)
    }

    func reread(bridge: EditCLIBridge, folder: URL) async {
        guard let source = LightroomPresetImport.checkedSource(source), busy == nil else { return }
        (plan, chosen, busy) = (nil, [], PresetImportWords.reading)
        do {
            let read = try await LightroomPresetImport.plan(paths, source: source, bridge: bridge, folder: folder)
            plan = read
            chosen = Set(read.items.filter { $0.state == .new }.map(\.file))
        } catch { failure = error.localizedDescription }
        busy = nil
    }

    func importChosen(folder: URL) {
        guard let plan, canImport else { return }
        outcome = LightroomPresetImport.run(plan, replace: true, only: chosen, folder: folder)
        NotificationCenter.default.post(name: PresetImport.didImport, object: nil)
    }

    func dismiss() {
        guard busy == nil else { return }
        isShown = false
    }
}
