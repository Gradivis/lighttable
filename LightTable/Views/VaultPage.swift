//
//  VaultPage.swift
//  LightTable
//
//  BATCH6: the Vault page, read only (VaultReport.swift). In a photoshoot, the Vault stage shows its report in place of
//  the grid; in the sidebar, Vault lists every photoshoot of the persona with its status line, those needing attention
//  first. Every read is off the main thread, and nothing here copies, sends, mounts or writes.
//

import AppKit
import SwiftUI

/// One photoshoot's report: the status line, then the four answers.
struct VaultReportPanel: View {
    let library: Library
    let shoot: Photoshoot
    @State private var report: VaultReport?
    @State private var vaultOnline = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let report {
                    VaultStatusLine(report: report)
                    if !vaultOnline, library.places.photographyVault != nil {
                        Text(VaultPageWords.vaultOffline).font(Theme.TypeScale.caption).foregroundStyle(Theme.warning)
                    }
                    section(VaultPageWords.originalsHeading, report.originalsLines)
                    section(VaultPageWords.finalsHeading, report.finalsLines)
                    section(VaultPageWords.syncHeading, report.syncLines)
                    section(VaultPageWords.outOfDateHeading, outOfDateLines(report))
                    Text(VaultPageWords.readOnly).font(Theme.TypeScale.caption).foregroundStyle(.tertiary)
                } else {
                    Text(VaultPageWords.checking).font(Theme.TypeScale.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .padding(.horizontal, Theme.pageInset)
            .padding(.vertical, 16)
        }
        .navigationTag("photoshoot.vaultPage")
        .task(id: "\(shoot.id)|\(String(describing: shoot.record.completedAt))|\(library.vaultProgress[shoot.id] == nil)") { await read() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in Task { await read() } }
    }

    private func read() async {
        let input = library.vaultReportInput(shoot)
        vaultOnline = input.vaultOnline
        report = await Task.detached(priority: .utility) { VaultReport.read(input) }.value
    }

    private func outOfDateLines(_ report: VaultReport) -> [String] {
        var out: [String] = []
        if !report.staleFinals.isEmpty {
            out.append("Finals older than their edit (Update finals makes them again): \(report.staleFinals.count.formatted())")
            out += report.staleFinals.prefix(50).map { "  " + $0 }
        }
        if !report.vaultChanged.isEmpty {
            out.append("Not on the Vault or changed since (Update Vault Copy copies them): \(report.vaultChanged.count.formatted()), the Lightroom catalog counted once")
            out += report.vaultChanged.prefix(50).map { "  " + $0 }
        }
        let shown = min(report.staleFinals.count, 50) + min(report.vaultChanged.count, 50)
        if shown < report.outOfDate.count { out.append("and \((report.outOfDate.count - shown).formatted()) more") }
        if out.isEmpty {
            out.append(report.sync == .offline ? VaultPageWords.nothingOutOfDate + " The Vault side is not checked while it is offline." : VaultPageWords.nothingOutOfDate)
        }
        return out
    }

    private func section(_ title: String, _ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(Theme.TypeScale.headline)
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(line).font(Theme.TypeScale.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
    }
}

/// The overall line, coloured by whether it needs attention (the theme's own colours).
struct VaultStatusLine: View {
    let report: VaultReport

    var body: some View {
        Text(report.statusLine)
            .font(Theme.TypeScale.headline)
            .foregroundStyle(report.overall <= .finalsNotSent ? Theme.warning : report.overall == .inSync ? Theme.accent : .secondary)
    }
}

/// The sidebar's Vault page: every photoshoot of the persona, needing attention first; a click opens the photoshoot.
struct VaultOverview: View {
    @Bindable var library: Library
    @Bindable var navigator: Navigator
    @State private var reports: [URL: VaultReport] = [:]
    @State private var vaultOnline = false
    @State private var cards = VaultCards(setUp: false, online: false)

    private var shoots: [Photoshoot] { library.vaultPagePhotoshoots(scope: navigator.scope) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(VaultPageWords.title).font(Theme.TypeScale.pageTitle)
                Text(VaultPageWords.overviewHelp).font(Theme.TypeScale.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                ForEach(cards.cards, id: \.title) { card in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(card.title).font(Theme.TypeScale.caption).foregroundStyle(.secondary)
                        Text(card.value).font(Theme.TypeScale.headline).foregroundStyle(card.warn ? Theme.warning : .primary)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .frame(minWidth: 140, alignment: .leading)
                    .background(Theme.raised.opacity(0.7), in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).strokeBorder(Theme.hairline))
                }
                Spacer(minLength: 0)
            }
            .navigationTag("vault.cards")
            if library.places.photographyVault == nil {
                Text(VaultPageWords.noVault).font(Theme.TypeScale.caption).foregroundStyle(Theme.warning)
            } else if !vaultOnline {
                Text(VaultPageWords.vaultOffline).font(Theme.TypeScale.caption).foregroundStyle(Theme.warning)
            }
            if shoots.isEmpty {
                Text(VaultPageWords.noPhotoshoots).font(Theme.TypeScale.caption).foregroundStyle(.secondary)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(VaultReport.sorted(shoots.map { ($0, reports[$0.id]) }) { library.summary(of: $0).name }, id: \.0.id) { shoot, report in
                        row(shoot, report)
                        Rectangle().fill(Theme.hairline).frame(height: 1)
                    }
                }
            }
        }
        .padding(.horizontal, Theme.pageInset)
        .padding(.top, Theme.pageTop)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.well)
        .navigationTag("vault.overview")
        .task(id: "\(navigator.scope)|\(shoots.map(\.id.path))") { await readAll() }
    }

    private func row(_ shoot: Photoshoot, _ report: VaultReport?) -> some View {
        Button { navigator.go(.photoshoot(shoot.id), scope: library.scope(of: shoot)) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(library.summary(of: shoot).name).font(Theme.TypeScale.body).lineLimit(1).frame(width: 260, alignment: .leading)
                if let report {
                    VaultStatusLine(report: report).lineLimit(1)
                    Spacer(minLength: 8)
                    Text(detail(report)).font(Theme.TypeScale.caption).foregroundStyle(.secondary).lineLimit(1)
                } else {
                    Text(VaultPageWords.checking).font(Theme.TypeScale.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                }
            }
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .navigationTag("card.photoshoot")
        .help(report.map { ([$0.statusLine] + $0.originalsLines.prefix(1) + $0.finalsLines.prefix(1)).joined(separator: "\n") } ?? "")
    }

    /// Copies and the send, in a few words.
    private func detail(_ r: VaultReport) -> String {
        let copies = r.noOriginals ? "No originals" : r.originals == 0 ? "No originals yet" : VaultPageWords.copies(r.fullCopies)
        let sent = r.sentAt.map { "finals sent " + $0.formatted(date: .abbreviated, time: .omitted) } ?? (r.finals == 0 ? "no finals" : "finals not sent")
        return copies + " · " + sent
    }

    /// One photoshoot after another, off the main thread; each row fills in as its report lands.
    private func readAll() async {
        let inputs = shoots.map { library.vaultReportInput($0) }
        vaultOnline = library.vaultState?.allowsWriting == true
        let (vault, online) = (library.places.photographyVault?.url, vaultOnline)
        cards = await Task.detached(priority: .utility) { VaultCards.read(vault: vault, online: online) }.value
        for input in inputs {
            if Task.isCancelled { return }
            let report = await Task.detached(priority: .utility) { VaultReport.read(input) }.value
            reports[input.shoot.id] = report
        }
    }
}
