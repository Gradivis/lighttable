//
//  DeleteFilesSheet.swift
//  LightTable
//
//  Alpha 67: the optional step after Remove This Photoshoot, shown in place in the same
//  sheet. One fixed size; the problem line's space is always kept. Cancel is first and keeps everything; no button
//  answers Return; Move to the Trash needs a tick and the photoshoot's name typed exactly.
//

import SwiftUI

struct DeleteFilesSheet: View {
    let library: Library
    let shoot: Photoshoot
    let close: () -> Void
    @State private var plan: PhotoshootFiles.Plan?
    @State private var choice = PhotoshootFiles.Choice()
    @State private var running = false
    @State private var result: String?

    private var refusal: String? { plan.map { PhotoshootFiles.confirmRefusal($0, choice) } ?? nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(PhotoshootFilesWords.title).font(Theme.TypeScale.pageTitle)
            Text(PhotoshootFilesWords.intro(shoot.record.name)).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    place(.workbench)
                    place(.vault)
                    Divider()
                    place(.finals)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 200)
            Toggle(PhotoshootFilesWords.card, isOn: $choice.cardHasPhotos).disabled(plan == nil || result != nil)
            VStack(alignment: .leading, spacing: 2) {
                ForEach(plan.map(PhotoshootFilesWords.warnings) ?? [PhotoshootFilesWords.cardNeverTouched], id: \.self) { line in
                    Text(line).font(Theme.TypeScale.caption).foregroundStyle(.orange)
                }
            }
            .frame(height: 48, alignment: .top)
            Text(PhotoshootFilesWords.typePrompt(shoot.record.name)).font(Theme.TypeScale.caption).foregroundStyle(.secondary)
            TextField(shoot.record.name, text: $choice.typedName).disabled(plan == nil || result != nil)
            Text(result ?? (choice.ticked.isEmpty ? " " : refusal ?? " ")).foregroundStyle(.red).font(Theme.TypeScale.caption)
                .lineLimit(3).frame(height: 44, alignment: .top)
            HStack {
                Spacer()
                Button(result == nil ? "Cancel" : "Done", role: .cancel) { close() }.keyboardShortcut(.cancelAction)
                Button(PhotoshootFilesWords.button, role: .destructive) { move() }
                    .disabled(plan == nil || refusal != nil || running || result != nil)
            }
        }
        .frame(height: 560, alignment: .top)
        .navigationTag("sheet.deleteFiles")
        .task { plan = await library.filesPlan(shoot) }
    }

    private func place(_ place: PhotoshootFiles.Place) -> some View {
        let option = plan?.option(place)
        let ticked = Binding(get: { choice.ticked.contains(place) },
                             set: { if $0 { choice.ticked.insert(place) } else { choice.ticked.remove(place) } })
        return VStack(alignment: .leading, spacing: 3) {
            Toggle(PhotoshootFilesWords.label(place), isOn: ticked).disabled(option == nil || option?.refusal != nil || result != nil)
            Group {
                if let option {
                    if let why = option.refusal { Text(why) }
                    ForEach(option.items, id: \.url) { Text(PhotoshootFilesWords.line($0)).textSelection(.enabled) }
                    ForEach(option.notes, id: \.self) { Text($0) }
                } else {
                    Text("Counting\u{2026}")
                }
            }
            .font(Theme.TypeScale.caption).foregroundStyle(.secondary).padding(.leading, 20).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func move() {
        running = true
        Task {
            result = PhotoshootFilesWords.summary(await library.trashFiles(shoot, choice))
            running = false
        }
    }
}
