//
//  BatchPasteSheet.swift
//  LightTable
//
//  PRE1a: Paste Settings to several photos: the progress while it runs (with Stop between photos), then what was done,
//  each photo skipped with why, and Undo Paste. The work is BatchPaste's.
//

import SwiftUI

struct BatchPasteSheet: View {
    let batch: BatchPaste
    let saved: () async -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let run = batch.run {
                if run.finished {
                    Text(EditWords.batchPasteSummary(run)).font(.headline)
                    if !run.skipped.isEmpty {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(run.skipped, id: \.file) { skip in
                                    Text("\(skip.file.lastPathComponent): \(skip.reason)")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                        .textSelection(.enabled)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 160)
                    }
                    HStack {
                        Spacer()
                        if run.kind != .undo {
                            Button(run.kind == .match ? MatchFrameWords.undo : EditWords.undoPasteToSelection) { Task { await batch.undo(saved: saved) } }
                                .disabled(!batch.canUndo)
                        }
                        Button(EditWords.batchPasteDone) { batch.dismiss() }.keyboardShortcut(.defaultAction)
                    }
                } else {
                    JobFocus(job: .batchPaste(run))
                    HStack {
                        Spacer()
                        Button(EditWords.batchPasteStop) { batch.stop() }.keyboardShortcut(.cancelAction)
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 400)
        .interactiveDismissDisabled(batch.isRunning)
    }
}
