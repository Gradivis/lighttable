//
//  ShootRenameSheet.swift
//  LightTable
//
//  LT-RENAME-UI: Settings › About's name field, on Return: the rename job's own plan (Library.planRename, written
//  nowhere) in words, the folder name on disk editable (by default the new name without brackets, as rename_photoshoot
//  gives it), then Start runs the job (Library.startRename) and the photoshoot's banner shows how far it has got.
//  Cancel changes nothing.
//

import SwiftUI

struct ShootRenameSheet: View {
    let library: Library
    let shoot: Photoshoot
    let newName: String
    @Environment(\.dismiss) private var dismiss
    @State private var folderName: String
    @State private var plan: ShootRename.Plan?
    @State private var planning = false
    @State private var starting = false
    @State private var problem: String?

    init(library: Library, shoot: Photoshoot, newName: String) {
        self.library = library
        self.shoot = shoot
        self.newName = newName
        _folderName = State(initialValue: ShootRename.defaultFolderName(newName))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Rename Photoshoot").font(Theme.TypeScale.pageTitle)
            Text("\u{201C}\(shoot.record.name)\u{201D} to \u{201C}\(newName)\u{201D}").font(Theme.TypeScale.body)
            VStack(alignment: .leading, spacing: 3) {
                Text("Folder name on disk").font(Theme.TypeScale.caption).foregroundStyle(.secondary)
                TextField("Folder name", text: $folderName).textFieldStyle(.roundedBorder)
                    .help("The folder in iCloud, on the RAW Workbench and on the Vault is renamed to this.")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    if planning || plan == nil {
                        Text("Working out what would change\u{2026}").foregroundStyle(.secondary)
                    } else if let refusal = plan?.refusal {
                        Text(refusal).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                    } else if let journal = plan?.journal {
                        ForEach(ShootRenameWords.planLines(journal), id: \.self) { Text($0).fixedSize(horizontal: false, vertical: true) }
                    }
                    if let problem { Text(problem).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(Theme.TypeScale.caption)
            .frame(height: 220)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Start") { start() }
                    .glitchyButton().keyboardShortcut(.defaultAction)
                    .disabled(planning || starting || plan?.journal == nil)
            }
        }
        .padding(20)
        .frame(width: 560)
        .navigationTag("sheet.renamePhotoshoot")
        .task(id: folderName) {
            planning = true
            problem = nil
            // Each plan hashes every final: wait for the typing to stop first.
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            let typed = folderName.trimmingCharacters(in: .whitespaces)
            plan = await library.planRename(shoot, newName: newName, folderName: typed)
            planning = false
        }
    }

    private func start() {
        starting = true
        let typed = folderName.trimmingCharacters(in: .whitespaces)
        Task {
            problem = await library.startRename(shoot, newName: newName, folderName: typed)
            starting = false
            if problem == nil { dismiss() }
        }
    }
}
