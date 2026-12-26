//
//  FinalsLicensingPanel.swift
//  LightTable
//
//  Slice C1b: the webshop licensing controls under a final's details in the Finals info panel. Draws
//  FinalsLicensingState; every change goes through Library.setWebshop, whose rules refuse what must not happen.
//

import SwiftUI

struct FinalsLicensingPanel: View {
    let library: Library
    let shoot: Photoshoot
    /// The final's path in the Finals folder.
    let key: String
    /// EX1: the final itself and the licensing it is checked against; nil licensing (the example photoshoot) has none.
    let url: URL
    let licensing: PhotoLicensing?
    @State private var photo: LicencePhoto?

    @State private var draftTitle = ""
    @State private var note = ""
    @State private var edited = false
    @State private var sequence = 0
    /// Gives focus back to the photo grid.
    let refocusGrid: () -> Void

    /// Asked by a record's X; another final drops it, as the panel is made afresh for each (`.id(key)`).
    @State private var removal = ChannelRemovalAsk()
    @FocusState private var titleFocused: Bool

    private var state: FinalsLicensingState {
        FinalsLicensingState.make(webshop: library.webshop(of: shoot)[key], channels: library.channels(of: shoot)[key] ?? [],
                                  list: SalesChannel.list(), edition: edition)
    }

    /// EDN1c: the register's view of this final's image, once it is known; nil for the example photoshoot.
    private var edition: ChannelEdition? {
        guard let photo, let editions = licensing?.editions else { return nil }
        return ChannelEdition(editions.contents, photo: photo)
    }

    var body: some View {
        let state = state
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            if let holder = exclusivity.flatMap({ Exclusivity.holder(of: $0) }) {
                Text(Exclusivity.line(holder)).font(Theme.TypeScale.caption.weight(.semibold))
            }
            Toggle("Include in Webshop", isOn: Binding(get: { state.include }, set: { apply(.include($0)) }))
                .font(Theme.TypeScale.body)
                .disabled(removal.isAsking)
            if state.include {
                TextField("Title", text: $draftTitle)
                    .textFieldStyle(.roundedBorder).font(Theme.TypeScale.caption)
                    .focused($titleFocused)
                    .onSubmit(commitTitle)
                    .onChange(of: draftTitle) { edited = ChannelFieldCommit.isEdited(draft: draftTitle, saved: savedTitle ?? "", focused: titleFocused) }
                    .onChange(of: titleFocused) { _, focused in if !focused { commitTitle() } }
                    .onChange(of: savedTitle) { if !titleFocused || !edited { draftTitle = savedTitle ?? "" } }
                    .disabled(removal.isAsking)
            }
            if state.showsRights {
                ForEach(state.controls, id: \.right) { control in
                    Toggle(control.right.label, isOn: Binding(get: { control.isOn }, set: { apply(.right(control.right, $0)) }))
                        .disabled(!state.isInteractive(control) || removal.isAsking)
                        .font(Theme.TypeScale.caption)
                }
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(state.explanations, id: \.self) { words in
                        Text(words).font(Theme.TypeScale.caption).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 120, maxHeight: 120, alignment: .topLeading)
                ForEach(state.warnings, id: \.self) { words in
                    Text(words).font(Theme.TypeScale.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
            }
            if state.include || state.channelCount > 0 {
                ChannelRecordsEditor(library: library, shoot: shoot, key: key, licensed: exclusivity?.licensed, edition: edition, report: report,
                                     removal: $removal, refocusGrid: refocusGrid)
            }
            Group {
                if let confirm = removal.pending {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(confirm.question).font(Theme.TypeScale.caption).lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 8) {
                            Button("Remove") {
                                if let change = removal.remove(confirm) { report(library.setChannels(change, for: key, in: shoot)) }
                            }
                            Button("Keep") { removal.keep() }.keyboardShortcut(.cancelAction)
                            // The latest outcome stays in sight, such as a draft the X just committed being refused.
                            Text(note).font(Theme.TypeScale.caption).foregroundStyle(.secondary).lineLimit(1).help(note)
                        }
                    }
                    .controlSize(.small)
                } else {
                    Text(note).font(Theme.TypeScale.caption).foregroundStyle(.secondary).help(note)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 66, maxHeight: 66, alignment: .topLeading)
            Button("Sync to Shop") {}
                .disabled(FinalsLicensingSync.syncIsInert)
                .help(FinalsLicensingSync.help)
                .controlSize(.small)
        }
        .task(id: key) {
            guard let licensing else { return }
            let found = await licensing.identify(url)
            if !Task.isCancelled { photo = found }
        }
        .onAppear { draftTitle = savedTitle ?? "" }
        .onDisappear(perform: commitTitle)
        .navigationTag("photoshoot.licensing")
    }

    /// EX1: the final's records and licences once it is known; with no licensing, its records alone.
    private var exclusivity: Exclusivity.Photo? {
        guard let licensing else {
            return Exclusivity.Photo(channels: library.channels(of: shoot)[key] ?? [], list: SalesChannel.list())
        }
        return photo.map { licensing.exclusivity(url, photo: $0) }
    }

    private var savedTitle: String? { library.webshop(of: shoot)[key]?.title }

    private func commitTitle() {
        let write = FinalsLicensingState.titleToCommit(draft: draftTitle, edited: edited, saved: savedTitle)
        edited = false
        if let write { apply(.title(write)) }
    }

    private func apply(_ change: WebshopChange) {
        report(library.setWebshop(change, for: key, in: shoot))
    }

    /// The one note slot of the panel; an older result can never overwrite a newer one.
    private func report(_ outcome: WebshopOutcome) {
        sequence += 1
        let mine = sequence
        note = outcome.note ?? ""
        Task {
            do { try await outcome.value } catch let refused as WebshopRefused { if mine == sequence { note = refused.reason } } catch {}
        }
    }
}
