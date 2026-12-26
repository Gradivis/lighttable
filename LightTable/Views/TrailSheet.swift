//
//  TrailSheet.swift
//  LightTable
//
//  LL-f: the trail video's options (frame rate, fade), then its progress with Cancel, then the file it made or why not.
//  The work is TrailRun's.
//

import SwiftUI

struct TrailSheet: View {
    @Bindable var run: TrailRun

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(TrailWords.title).font(.headline)
            if let state = run.state {
                if state.finished {
                    if let made = state.made {
                        Text("Made \(made.lastPathComponent) beside the first frame.").textSelection(.enabled)
                    } else if let problem = state.problem {
                        Text(problem).textSelection(.enabled)
                    }
                    HStack {
                        Spacer()
                        Button("Done") { run.dismiss() }.keyboardShortcut(.defaultAction)
                    }
                } else {
                    JobFocus(job: .trail(state))
                    HStack {
                        Spacer()
                        Button("Cancel") { run.stop() }.keyboardShortcut(.cancelAction)
                    }
                }
            } else if let files = run.asking {
                Stepper(value: $run.options.fps, in: 1...60) {
                    Text("\(TrailWords.fps): \(run.options.fps)").monospacedDigit()
                }
                HStack {
                    Text(TrailWords.fade)
                    Slider(value: $run.options.fade, in: 0.5...1)
                    Text(run.options.fade.formatted(.number.precision(.fractionLength(2)))).monospacedDigit().frame(width: 40)
                }
                .help(TrailWords.fadeHelp)
                Text(TrailWords.fadeHelp).font(.system(size: 11)).foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("Cancel") { run.asking = nil }.keyboardShortcut(.cancelAction)
                    Button(TrailWords.make) { Task { await run.start(files) } }
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(width: 420)
        .interactiveDismissDisabled(run.isRunning)
    }
}
