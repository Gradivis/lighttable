//
//  ExportPhotoList.swift
//  LightTable
//
//  EXPORT-SCREEN: the Export sheet's photos. A tick leaves one out; a click shows it in the preview. Each says what will be
//  made of it: format, size in pixels, about how many bytes, and the file's name (the whole path under the pointer) or why
//  not. Every row has the same height, whatever is known.
//

import LightTableKit
import SwiftUI

struct ExportPhotoList: View {
    let model: ExportSheetModel
    let selected: ExportItem.Key?
    let select: (ExportItem?) -> Void

    var body: some View {
        let items = model.request.items
        let lines = Dictionary(model.plan.map { ($0.id, $0) }) { first, _ in first }
        VStack(spacing: 0) {
            HStack {
                Toggle(ExportWords.allPhotos, isOn: Binding { model.leftOut.isEmpty } set: { model.setKept($0, items) })
                    .toggleStyle(.checkbox).disabled(model.phase != .setting)
                Spacer()
                Text(JobWords.exportStep(items.count - model.leftOut.count, of: items.count)).monospacedDigit().foregroundStyle(.secondary)
            }
            .font(Theme.TypeScale.caption)
            .padding(.horizontal, 16)
            .frame(height: 40)
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(items, id: \.key) { item in
                        ExportPhotoRow(model: model, item: item, line: lines[item.key], selected: item.key == selected) { select(item) }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
        }
    }
}

private struct ExportPhotoRow: View {
    let model: ExportSheetModel
    let item: ExportItem
    /// Nil before a folder is chosen, and for a photo left out.
    let line: ExportPlanLine?
    let selected: Bool
    let select: () -> Void
    /// The developed preview LightTable already has of this version; the camera's picture until it is found, or without one.
    @State private var developed: URL?
    @Environment(Library.self) private var library: Library?

    private var kept: Bool { !model.leftOut.contains(item.key) }

    var body: some View {
        HStack(spacing: 10) {
            Toggle(name, isOn: Binding { kept } set: { model.setKept($0, [item]) })
                .toggleStyle(.checkbox).labelsHidden().disabled(model.phase != .setting)
            Thumbnail(url: developed ?? item.original, fill: true, keepsShown: true, hidden: library?.hidesInPublicMode(item.original) ?? false)
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: ChromeStyle.chipCorner, style: .continuous))
                .opacity(kept ? 1 : 0.45)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).foregroundStyle(kept ? .primary : .secondary)
                Text(kept ? details : ExportWords.leftOut).monospacedDigit().font(Theme.TypeScale.caption).foregroundStyle(.secondary)
                Text(outcome ?? " ").font(Theme.TypeScale.caption).foregroundStyle(outcomeColour)
            }
            .lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(height: 60)
        .background(Color.primary.opacity(selected ? 0.12 : 0), in: RoundedRectangle(cornerRadius: ChromeStyle.corner, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture(perform: select)
        .task {
            guard let folder = model.request.finalsPlace?.workingCopy, let previews = model.request.previews else { return }
            developed = await Task.detached(priority: .utility) { [item] in
                DevelopedOriginals.cached(item.original, version: item.version, key: Originals.key(item.original, in: folder), in: previews)
            }.value
        }
        .help(line?.text ?? item.original.path)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityAction(named: Text(ExportPreviewWords.title), select)
    }

    private var name: String {
        item.original.deletingPathExtension().lastPathComponent + (item.version.map { " · " + $0.name } ?? "")
    }

    private var details: String {
        [ExportWords.formatName(model.format), model.outputSize(of: item.key).map { ExportWords.pixelSize($0.width, $0.height) },
         line.flatMap { model.estimatedBytes(for: $0) }.map(ExportWords.about)].compactMap { $0 }.joined(separator: "  ")
    }

    private var outcome: String? { kept ? line.flatMap { $0.refusal ?? $0.warning ?? $0.target?.lastPathComponent } : nil }
    private var outcomeColour: Color { line?.target == nil ? .orange : line?.warning == nil ? .secondary : .yellow }
}
