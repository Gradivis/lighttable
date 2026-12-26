//
//  FinalsGallerySheet.swift
//  LightTable
//
//  FIN3: the confirm sheet of Send finals to gallery (FinalsGalleryPlan's words). The confirm button makes and links
//  the gallery, or opens the linked one (Library.sendFinalsToGallery); Cancel writes nothing.
//

import SwiftUI

struct FinalsGallerySheet: View {
    let library: Library
    let shoot: Photoshoot
    let plan: FinalsGalleryPlan
    let onDone: (Gallery) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(plan.title).font(Theme.TypeScale.pageTitle)
            Text(plan.message).font(Theme.TypeScale.body).fixedSize(horizontal: false, vertical: true)
            if let problem { Text(problem).font(Theme.TypeScale.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(plan.confirm) { send() }
                    .glitchyButton().keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
        .navigationTag("sheet.sendFinalsToGallery")
    }

    private func send() {
        do {
            let gallery = try library.sendFinalsToGallery(library.photoshoot(shoot.id) ?? shoot)
            dismiss()
            onDone(gallery)
        } catch {
            problem = error.localizedDescription
        }
    }
}
