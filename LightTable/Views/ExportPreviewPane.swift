//
//  ExportPreviewPane.swift
//  LightTable
//
//  EXPORT-SCREEN: the Export sheet's middle column. The photo selected, drawn by full screen's own view (PhotoOnlyView: a
//  click zooms, a drag pans), with what the picture leaves out above it and the zoom below.
//

import LightTableKit
import SwiftUI

struct ExportPreviewPane: View {
    let preview: ExportPreviewModel
    @Environment(Library.self) private var library: Library?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(ExportPreviewWords.title).fontWeight(.medium)
                Spacer(minLength: 0)
                let notes = preview.notes.joined(separator: " ")
                Text(notes.isEmpty ? " " : notes).font(Theme.TypeScale.caption).foregroundStyle(.secondary).lineLimit(2).help(notes)
            }
            .padding(.horizontal, 16)
            .frame(height: 40)
            picture
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.black)
                .clipped()
            zoomBar.frame(height: 40)
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private var picture: some View {
        if let shown = preview.shown {
            let item = shown.item
            PhotoOnlyView(file: item.original, stand: nil, edited: { await preview.picture(of: item, box: $0) },
                          compare: .constant(BeforeAfterModel()), zoomAsks: 0, fullSize: { await preview.fullSize(of: item) },
                          hidden: library?.hidesInPublicMode(item.original) ?? false, bare: true, held: shown.held)
                .id(ObjectIdentifier(shown.held))
                .overlay {
                    if preview.rendering { ProgressView().controlSize(.small).environment(\.colorScheme, .dark).allowsHitTesting(false) }
                }
        } else {
            Color.black
        }
    }

    private var zoomBar: some View {
        let held = preview.shown?.held
        let zoomed = held?.zoom.zoomed == true
        let oneToOne = zoomed && held?.zoom.level == nil
        return HStack(spacing: 14) {
            Button { held?.magnify(times: 1 / 1.5) } label: { Image(systemName: "minus").frame(width: 20, height: 20) }
                .help(ExportPreviewWords.zoomOut).accessibilityLabel(ExportPreviewWords.zoomOut).disabled(!zoomed)
            Button(ExportPreviewWords.fit) { held?.zoom.reset() }.foregroundStyle(zoomed ? .secondary : .primary)
            Button(ExportPreviewWords.oneToOne) { held?.zoomOneToOne() }.foregroundStyle(oneToOne ? .primary : .secondary)
            Button { held?.magnify(times: 1.5) } label: { Image(systemName: "plus").frame(width: 20, height: 20) }
                .help(ExportPreviewWords.zoomIn).accessibilityLabel(ExportPreviewWords.zoomIn).disabled(oneToOne)
        }
        .buttonStyle(.borderless)
        .disabled(held?.canZoom != true)
    }
}
