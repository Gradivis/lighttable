//
//  ArtemisAskSheet.swift
//  LightTable
//
//  ASK-UX-a: an "Artemis asks" request as a small sheet instead of an alert, so it can read as a
//  question with one fact per line, one photo per line, a small footer and the file internals under Details, which an
//  alert can't show. MULTI-b (ASK-UX-h): the sheet is the approvals list, every waiting request one row with its own
//  tick; Do It (n) and Don't (n) answer the ticked ones, Later closes it with all still waiting. ASK-UX-i: Do It is
//  the filled button; Return is Do It only when every ticked row is copy-only, else Later; Escape is Later; Don't is
//  always a click. Words and layout:
//

import SwiftUI

struct ArtemisAskSheet: View {
    @Bindable var library: Library
    /// Runs the ticked requests in list order (Library.approveArtemisRequests); its problems land in
    /// `library.artemisBatchProblems`.
    let approve: ([String]) async -> Void
    @State private var opened: Set<String> = []

    var body: some View {
        let waiting = library.artemisWaiting
        let approvals = library.artemisApprovals
        let chosen = approvals.chosen(waiting).map(\.id)
        let running = library.artemisBatchRunning
        let problems = library.artemisBatchProblems
        let returnKey = approvals.returnKey(waiting, running: running)
        VStack(alignment: .leading, spacing: 12) {
            Text("\(ArtemisRequest.title) · \(waiting.count) waiting").font(Theme.TypeScale.caption).foregroundStyle(.secondary)
            ScrollView {
                // Age and expiry move on while the list is open.
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    VStack(alignment: .leading, spacing: 6) {
                        // MULTI-c: the rows of the last Do It (n), with how each stands.
                        ForEach(library.artemisRunner?.rows ?? []) { row in
                            ArtemisRunRow(row: row)
                            Divider()
                        }
                        ForEach(waiting) { request in
                            ArtemisApprovalRow(request: request, now: context.date, ticked: approvals.ticked.contains(request.id),
                                               opened: waiting.count == 1 || opened.contains(request.id),
                                               toggle: { library.artemisApprovals.toggle(request.id) },
                                               open: { opened.formSymmetricDifference([request.id]) })
                            Divider()
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(maxHeight: 440)
            .fixedSize(horizontal: false, vertical: true)
            if !problems.isEmpty {
                Text(problems.joined(separator: "\n")).font(Theme.TypeScale.caption).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            HStack {
                Button("Select All") { library.artemisApprovals.selectAll() }
                Button("Select None") { library.artemisApprovals.selectNone() }
                Spacer()
                // ASK-UX-i: Later carries Return only through the invisible button below, so it never takes the
                // filled default look; Do It is always the filled one.
                // MULTI-c: Later stays while a Do It (n) runs; the rows run on behind it.
                Button("Later", action: later)
                    .help("Close this list; everything in it keeps waiting, and what Do It started runs on. Assistant (n) in the top bar opens it again.")
                Button(approvals.declineLabel(waiting)) { library.declineArtemisRequests(chosen) }.disabled(chosen.isEmpty || running)
                Button(approvals.confirmLabel(waiting)) { Task { await approve(chosen) } }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(returnKey == .doIt ? .defaultAction : nil)
                    .disabled(chosen.isEmpty || running)
            }
            .background {
                if returnKey == .later {
                    Button("Later", action: later).keyboardShortcut(.defaultAction)
                        .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
                }
            }
        }
        .padding(20)
        .frame(width: 620)
        .onAppear { library.artemisApprovals.sync(waiting) }
        .onChange(of: waiting.map(\.id)) { library.artemisApprovals.sync(library.artemisWaiting) }
        .onExitCommand(perform: later)
    }

    private func later() { library.laterArtemisApprovals() }
}

/// One waiting request: its tick, its question (orange when it changes a listing or setting, red when it deletes or
/// moves), the photoshoot, what it writes, how long it has waited and how long it has left; the whole question as the
/// tooltip, and under the chevron as the sheet showed it before MULTI-b.
struct ArtemisApprovalRow: View {
    let request: ArtemisRequest
    let now: Date
    let ticked: Bool
    let opened: Bool
    let toggle: () -> Void
    let open: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Toggle(isOn: Binding(get: { ticked }, set: { _ in toggle() })) { EmptyView() }
                    .toggleStyle(.checkbox).labelsHidden()
                    .accessibilityLabel(request.ask.title)
                VStack(alignment: .leading, spacing: 2) {
                    Text(request.ask.title).lineLimit(1).truncationMode(.tail).foregroundStyle(colour)
                    Text(line).font(Theme.TypeScale.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(request.summary)
                Button(action: open) { Image(systemName: opened ? "chevron.down" : "chevron.right") }
                    .buttonStyle(.borderless).help(opened ? "Hide the whole question" : "Show the whole question")
            }
            if opened { ArtemisQuestion(ask: request.ask).padding(.leading, 26) }
        }
    }

    private var colour: Color {
        switch request.safety {
        case .copyOnly: .primary
        case .listing: .orange
        case .destructive: .red
        }
    }

    private var line: String {
        ([request.photoshootName, request.writes, request.age(at: now), request.expiry(at: now)].compactMap { $0 }).joined(separator: " · ")
    }
}

/// MULTI-c: a row of the last Do It (n): its question and how it stands (waiting, running, done, failed, not started,
/// dropped), with why when it was not done.
struct ArtemisRunRow: View {
    let row: ArtemisRunner.Row

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(colour).frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.request.ask.title).lineLimit(1).truncationMode(.tail)
                Text(([row.request.photoshootName, state] + [row.note]).compactMap { $0 }.joined(separator: " · "))
                    .font(Theme.TypeScale.caption).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(row.request.summary)
        }
    }

    private var state: String {
        switch row.state {
        case .waiting: "waiting for its turn"
        case .running: "running"
        case .done: "done"
        case .failed: "failed"
        case .notStarted: "not started"
        case .dropped: "dropped"
        }
    }

    private var symbol: String {
        switch row.state {
        case .waiting: "clock"
        case .running: "arrow.triangle.2.circlepath"
        case .done: "checkmark.circle"
        case .failed: "xmark.octagon"
        case .notStarted, .dropped: "minus.circle"
        }
    }

    private var colour: Color {
        switch row.state {
        case .failed: .red
        case .done: .green
        default: .secondary
        }
    }
}

/// A request's whole question: facts, sections, footer and Details (ASK-UX-a).
struct ArtemisQuestion: View {
    let ask: ArtemisAsk
    @State private var showsDetails = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ArtemisFacts(facts: ask.facts)
            ForEach(Array(ask.sections.enumerated()), id: \.offset) { _, section in
                VStack(alignment: .leading, spacing: 4) {
                    if let heading = section.heading { Text(heading).font(.headline) }
                    ArtemisFacts(facts: section.facts)
                    ForEach(Array(section.lines.enumerated()), id: \.offset) { _, line in
                        Text(line).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                }
            }
            if !ask.footer.isEmpty {
                Text(ask.footer).font(Theme.TypeScale.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if !ask.details.isEmpty {
                DisclosureGroup("Details", isExpanded: $showsDetails) {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(ask.details.enumerated()), id: \.offset) { _, line in
                            Text(line).font(Theme.TypeScale.caption).foregroundStyle(.secondary).textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(Theme.TypeScale.caption)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Label and value, one per line, the labels in a column.
struct ArtemisFacts: View {
    let facts: [ArtemisAsk.Fact]

    var body: some View {
        if !facts.isEmpty {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 4) {
                ForEach(Array(facts.enumerated()), id: \.offset) { _, fact in
                    GridRow {
                        Text(fact.label).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                        Text(fact.value).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                }
            }
        }
    }
}
