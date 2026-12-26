//
//  ReelSheet.swift
//  LightTable
//
//  REEL-1: the reel's order and options, then its progress with Cancel, then the file it made or why not. The work is
//  ReelRun's. `made` is told when a reel is in the Videos folder, so the photoshoot registers and shows it.
//

import SwiftUI

struct ReelSheet: View {
    @Bindable var run: ReelRun
    var made: () async -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(ReelWords.title).font(.headline)
            if let state = run.state {
                if state.finished {
                    if let made = state.made {
                        Text(ReelWords.made(made.url.lastPathComponent)).textSelection(.enabled)
                        if made.dissolves > 0 { note(ReelWords.dissolves(made.dissolves, of: made.changes)) }
                        if made.unmeasured > 0 { note(ReelWords.unmeasured(made.unmeasured, of: made.changes)) }
                    } else if let problem = state.problem {
                        Text(problem).textSelection(.enabled)
                    }
                    HStack {
                        Spacer()
                        Button("Done") { run.dismiss() }.keyboardShortcut(.defaultAction)
                    }
                } else {
                    JobFocus(job: .reel(state))
                    if state.total == 0 { note(ReelWords.preparingNote) }
                    HStack {
                        Spacer()
                        Button("Cancel") { run.stop() }.keyboardShortcut(.cancelAction)
                    }
                }
            } else {
                choices
            }
        }
        .padding(20)
        .frame(width: 460)
        .interactiveDismissDisabled(run.isRunning)
    }

    @ViewBuilder private var choices: some View {
        note(ReelWords.order)
        List {
            ForEach(run.order, id: \.self) { url in
                HStack(spacing: 10) {
                    // Blurred in Public mode as every thumbnail is (Thumbnail looks the final up by its file).
                    Thumbnail(url: url).frame(width: 64, height: 48)
                    Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary)
                }
            }
            .onMove { run.move(from: $0, to: $1) }
        }
        .frame(height: 240)
        Picker(ReelWords.shape, selection: $run.options.shape) {
            ForEach(ReelShape.allCases, id: \.self) { Text($0.label).tag($0) }
        }
        Stepper(value: $run.options.seconds, in: 0.5...10, step: 0.1) {
            Text("\(ReelWords.seconds): \(run.options.seconds.formatted(.number.precision(.fractionLength(1))))").monospacedDigit()
        }
        Stepper(value: $run.options.morph, in: 0.2...5, step: 0.1) {
            Text("\(ReelWords.morph): \(run.options.morph.formatted(.number.precision(.fractionLength(1))))").monospacedDigit()
        }
        note(ReelWords.timing)
        HStack {
            Picker(ReelWords.layout, selection: $run.options.fit) {
                Text(ReelWords.fill).tag(false)
                Text(ReelWords.fit).tag(true)
            }
            .pickerStyle(.segmented)
            Picker(ReelWords.background, selection: $run.options.whiteBackground) {
                Text("Black").tag(false)
                Text("White").tag(true)
            }
            .disabled(!run.options.fit)
        }
        .help(ReelWords.layoutHelp)
        HStack {
            Text(ReelWords.length(run.length)).monospacedDigit().foregroundStyle(.secondary)
            Spacer()
            Button("Cancel") { run.dismiss() }.keyboardShortcut(.cancelAction)
            Button(ReelWords.make) { Task { if await run.start() != nil { await made() } } }
                .keyboardShortcut(.defaultAction)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
