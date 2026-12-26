//
//  ChannelRecordsEditor.swift
//  LightTable
//
//  Slice C1c: the channel records of one final, edited in the Finals info panel. Every change goes through
//  Library.setChannels, whose rules refuse what must not happen; nothing is clamped and nothing is written unless the
//  user typed or picked it.
//

import SwiftUI

struct ChannelRecordsEditor: View {
    let library: Library
    let shoot: Photoshoot
    let key: String
    /// EX1: the final's licences, which an added record is checked against; nil until they are known, and no record
    /// is added before then.
    let licensed: Exclusivity.Licensed?
    /// EDN1c: the register's view of the final's image; sold counts come from it, never typed. Nil until it is known.
    let edition: ChannelEdition?

    let report: (WebshopOutcome) -> Void
    /// The record the X asked about; the panel's note slot confirms it.
    @Binding var removal: ChannelRemovalAsk
    /// Gives focus back to the photo grid, which also ends any typing in a field (committing its draft).
    let refocusGrid: () -> Void

    @State private var naming = false
    @State private var newName = ""

    private var records: [ChannelRecord] { library.channels(of: shoot)[key] ?? [] }

    var body: some View {
        let list = SalesChannel.list()
        let records = records
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Channels").font(Theme.TypeScale.caption).foregroundStyle(.secondary)
                Spacer()
                let addable = ChannelRowState.addable(records: records, list: list)
                Menu("Add channel") {
                    ForEach(addable, id: \.id) { channel in
                        Button(channel.name) { apply(.add(channel: channel.id)) }
                    }
                    if !addable.isEmpty { Divider() }
                    Button("New Channel…") { newName = ""; naming = true }
                }
                .menuStyle(.borderlessButton).fixedSize().disabled(removal.isAsking || licensed == nil)
            }
            ForEach(Array(records.enumerated()), id: \.offset) { index, record in
                if let row = ChannelRowState.make(record: record, list: list, edition: edition) {
                    let channelID = row.channelID
                    ChannelRecordBlock(row: row, confirming: removal.isAsking,
                                       apply: { field in apply(.update(index: index, channel: channelID, field)) },
                                       askRemoval: {
                                           // Ends any typing first, so its draft commits to the record it was typed in
                                           // while the indices still hold (a borderless button never takes focus).
                                           refocusGrid()
                                           // The draft commits on a later update, so the record is read again here;
                                           // if the draft lands after this, apply asks again about the saved record.
                                           Task { @MainActor in
                                               removal.ask(index: index, channel: channelID,
                                                           in: library.channels(of: shoot)[key] ?? [], name: row.name)
                                           }
                                       })
                        .id("\(index)|\(channelID)")
                }
            }
        }
        .alert("New Channel", isPresented: $naming) {
            TextField("Name", text: $newName)
            Button("Add") { create(releasedFree: false) }
            Button("Add as Released Free") { create(releasedFree: true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Somewhere you sell or show photos. Released free: anyone may use a photo there at no cost.")
        }
    }

    /// Adds the channel to the list, then this final's record on it. A name already in the list is left as it is.
    private func create(releasedFree: Bool) {
        guard let new = SalesChannel.adding(newName, releasedFree: releasedFree, to: SalesChannel.list()) else { return }
        SalesChannel.save(new.list)
        apply(.add(channel: new.channel.id))
    }

    private func apply(_ change: ChannelChange) {
        report(library.setChannels(change, for: key, in: shoot, licensed: licensed ?? .init(), edition: edition))
        removal.refresh(after: change, in: records)
    }
}

private struct ChannelRecordBlock: View {
    let row: ChannelRowState
    /// While a removal is being confirmed nothing can be typed, so no draft is left in a field when the records move up.
    let confirming: Bool
    let apply: (ChannelField) -> Void
    let askRemoval: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(row.name).font(Theme.TypeScale.caption.weight(.semibold))
                if row.releasedFree { Text(ChannelRowState.releasedFreeTag).font(Theme.TypeScale.caption).foregroundStyle(.tertiary) }
                Spacer()
                Picker("Status", selection: Binding(get: { row.status }, set: { if let status = $0, status != row.status { apply(.status(status)) } })) {
                    if row.status == nil { Text(row.statusLabel).tag(ChannelStatus?.none) }
                    ForEach(ChannelStatus.allCases, id: \.self) { Text($0.label).tag(ChannelStatus?.some($0)) }
                }
                .labelsHidden().fixedSize().disabled(confirming)
                Button(action: askRemoval) { Image(systemName: "xmark") }
                    .buttonStyle(.borderless).foregroundStyle(.secondary)
                    .help("Remove this record")
                    .accessibilityLabel("Remove this record")
            }
            Group {
                ChannelTextCommitField(placeholder: "URL", saved: row.url) { apply(.url($0)) }
                HStack {
                    ChannelNumberCommitField(placeholder: "Allocation", saved: row.editionAllocation) { apply(.editionAllocation($0)) }
                    // EDN1c: sold is the register's (Record Sale), never typed here.
                    Text(EditionWords.channelSold(row.sold ?? 0)).font(Theme.TypeScale.caption).foregroundStyle(.secondary)
                        .fixedSize()
                    ChannelTextCommitField(placeholder: "Date (yyyy-MM-dd)", saved: row.date) { apply(.date($0)) }
                }
                ChannelTextCommitField(placeholder: "Note", saved: row.note) { apply(.note($0)) }
            }
            .disabled(confirming)
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: ChromeStyle.corner).fill(.quaternary.opacity(0.4)))
    }
}

/// A text field that writes only what the user typed while it was focused, on return or when it loses focus.
private struct ChannelTextCommitField: View {
    let placeholder: String
    let saved: String
    let commit: (String) -> Void

    @State private var draft = ""
    @State private var edited = false
    @FocusState private var focused: Bool

    var body: some View {
        TextField(placeholder, text: $draft)
            .textFieldStyle(.roundedBorder).font(Theme.TypeScale.caption)
            .focused($focused)
            .onSubmit(finish)
            .onChange(of: draft) { edited = ChannelFieldCommit.isEdited(draft: draft, saved: saved, focused: focused) }
            .onChange(of: focused) { _, isFocused in if !isFocused { finish() } }
            .onChange(of: saved) { if !focused || !edited { draft = saved } }
            .onAppear { draft = saved }
            .onDisappear(perform: finish)
    }

    private func finish() {
        let write = ChannelFieldCommit.valueToCommit(draft: draft, edited: edited, saved: saved)
        edited = false
        if let write { commit(write) }
        draft = saved
    }
}

private struct ChannelNumberCommitField: View {
    let placeholder: String
    let saved: Int?
    let commit: (Int) -> Void

    @State private var draft = ""
    @State private var edited = false
    @FocusState private var focused: Bool

    private var savedText: String { saved.map(String.init) ?? "" }

    var body: some View {
        TextField(placeholder, text: $draft)
            .textFieldStyle(.roundedBorder).font(Theme.TypeScale.caption)
            .focused($focused)
            .onSubmit(finish)
            .onChange(of: draft) { edited = ChannelFieldCommit.isEdited(draft: draft, saved: savedText, focused: focused) }
            .onChange(of: focused) { _, isFocused in if !isFocused { finish() } }
            .onChange(of: saved) { if !focused || !edited { draft = savedText } }
            .onAppear { draft = savedText }
            .onDisappear(perform: finish)
    }

    private func finish() {
        let write = ChannelFieldCommit.valueToCommit(draft: draft, edited: edited, saved: saved)
        edited = false
        if let write { commit(write) }
        draft = savedText
    }
}
