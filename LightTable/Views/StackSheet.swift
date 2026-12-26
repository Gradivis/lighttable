//
//  StackSheet.swift
//  LightTable
//
//  LL-b: a stack's progress while it runs (Cancel between frames), then the file it made or why it didn't. The work is
//  StackRun's.
//

import SwiftUI

struct StackSheet: View {
    let run: StackRun
    let finished: () async -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let state = run.state {
                Text(StackWords.title(state.mode)).font(.headline)
                if state.finished {
                    if let made = state.made {
                        Text("Made \(made.lastPathComponent) beside the first photo.").textSelection(.enabled)
                        Text(StackWords.classicOnly).font(.system(size: 11)).foregroundStyle(.secondary)
                    } else if let problem = state.problem {
                        Text(problem).textSelection(.enabled)
                    }
                    if let note = state.note {
                        Text(note).font(.system(size: 11)).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    HStack {
                        Spacer()
                        Button("Done") { run.dismiss() }.keyboardShortcut(.defaultAction)
                    }
                } else {
                    JobFocus(job: .stack(state))
                    HStack {
                        Spacer()
                        Button("Cancel") { run.stop() }.keyboardShortcut(.cancelAction)
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 400)
        .interactiveDismissDisabled(run.isRunning)
        .onChange(of: run.state?.finished == true) { _, done in if done { Task { await finished() } } }
    }
}
