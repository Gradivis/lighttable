//
//  ChannelsOverviewSection.swift
//  LightTable
//
//  Slice C1c: the Channels section on the Finals side, under Videos. Read only; the filters are manual, never saved,
//  and start again when the photoshoot opens (the view is made afresh per photoshoot).
//

import SwiftUI

struct ChannelsOverviewSection: View {
    let library: Library
    let shoot: Photoshoot
    /// EDN1c: the Finals folder, and how a final's image is known (nil for the example photoshoot: no register).
    let folder: URL
    let identify: ((URL) async -> LicencePhoto)?

    @State private var filterChannel: String?
    @State private var filterStatus: ChannelStatus?
    /// EDN1c: each listed final's image, by key, once known.
    @State private var photos: [String: LicencePhoto] = [:]
    @State private var importing = false
    @State private var importNote = ""
    @Environment(\.openWindow) private var openWindow

    private var keys: [String] {
        Set(library.webshop(of: shoot).filter { $0.value.include }.keys).union(library.channels(of: shoot).filter { !$0.value.isEmpty }.keys).sorted()
    }

    private var prints: [String: [EditionPrint]]? {
        guard identify != nil else { return nil }
        return photos.mapValues { library.editions.prints(for: $0) }
    }

    private var pendingImport: [EditionImport.Item] {
        guard identify != nil, library.editions.writable else { return [] }
        return EditionImport.pending(webshop: library.webshop(of: shoot), channels: library.channels(of: shoot)) { key in
            photos[key].map { ChannelEdition(library.editions, photo: $0) }
        }
    }

    var body: some View {
        let list = SalesChannel.list()
        let rows = ChannelsOverview.rows(webshop: library.webshop(of: shoot), channels: library.channels(of: shoot), list: list,
                                         prints: prints, filterChannel: filterChannel, filterStatus: filterStatus)
        let pending = pendingImport
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text("Channels").font(Theme.TypeScale.headline)
                Spacer(minLength: 8)
                // EDN1d: every print of every edition, with returns and the print detail.
                Button(EditionWords.openRegister) { openWindow(id: EditionRegisterView.windowID) }
                    .help(EditionWords.openRegisterHelp).controlSize(.small)
                Picker("Channel", selection: $filterChannel) {
                    Text("All channels").tag(String?.none)
                    ForEach(list, id: \.id) { Text($0.name).tag(String?.some($0.id)) }
                }
                .labelsHidden().fixedSize()
                Picker("Status", selection: $filterStatus) {
                    Text("Any status").tag(ChannelStatus?.none)
                    ForEach(ChannelStatus.allCases, id: \.self) { Text($0.label).tag(ChannelStatus?.some($0)) }
                }
                .labelsHidden().fixedSize()
            }
            if !pending.isEmpty || !importNote.isEmpty {
                HStack(spacing: 8) {
                    if !pending.isEmpty {
                        Button(EditionWords.importSold) { runImport(pending) }
                            .disabled(importing).help(EditionWords.importSoldHelp).controlSize(.small)
                    }
                    Text(importNote).font(Theme.TypeScale.caption).foregroundStyle(.secondary)
                }
            }
            if rows.isEmpty {
                Text(library.picksReadProblem(of: shoot) == nil ? ChannelsOverview.emptyLine : ChannelsOverview.unreadableLine).font(Theme.TypeScale.caption).foregroundStyle(.secondary)
            } else {
                ForEach(rows) { row in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.fileName).font(Theme.TypeScale.caption.weight(.semibold))
                            if !row.title.isEmpty { Text(row.title).font(Theme.TypeScale.caption).foregroundStyle(.secondary) }
                        }
                        .frame(width: 220, alignment: .leading)
                        Text(row.channelsText.isEmpty ? "-" : row.channelsText).font(Theme.TypeScale.caption)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text("Public prints left: \(row.remainingText)").font(Theme.TypeScale.caption).foregroundStyle(.secondary)
                        Text("Sold: \(row.totalSold)").font(Theme.TypeScale.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(.top, 6)
        .task(id: keys) {
            guard let identify else { return }
            var found: [String: LicencePhoto] = [:]
            for key in keys {
                found[key] = await identify(folder.appending(path: key))
                if Task.isCancelled { return }
            }
            photos = found
        }
        .navigationTag("photoshoot.channels")
    }

    private func runImport(_ items: [EditionImport.Item]) {
        importing = true
        let photos = photos
        Task {
            importNote = await library.importLegacySold(items, photos: photos)
            importing = false
        }
    }
}
