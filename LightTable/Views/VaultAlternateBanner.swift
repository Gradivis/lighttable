//
//  VaultAlternateBanner.swift
//  LightTable
//
//  Slice 3: the line at the top of a photoshoot while the Photography Vault can't be written to, with "Select a
//  different backup location" (AlternateBackup.swift). A small view of its own so PhotoshootView's body stays light.
//

import AppKit
import SwiftUI

struct VaultAlternateBanner: View {
    let library: Library
    let shoot: Photoshoot
    /// From the folder being chosen until its checks have answered, so a second press can't start a second run.
    @State private var starting = false

    /// The folder picker; the model only takes the chosen URL, so the tests need no panel.
    static var chooseFolder: @MainActor () -> URL? = {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = AlternateBackupWords.pickerMessage
        panel.prompt = AlternateBackupWords.prompt
        return panel.runModal() == .OK ? panel.url : nil
    }

    var body: some View {
        let line = library.vaultBanner(for: shoot)
        let job = library.alternateBackupJob(for: shoot).flatMap { $0.running ? $0 : nil }
        if line != nil || job != nil {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: "externaldrive.badge.exclamationmark").foregroundStyle(.orange)
                    Text(line.map { $0 + "." } ?? AlternateBackupWords.backingUp).font(Theme.TypeScale.caption).fontWeight(.semibold)
                    Spacer(minLength: 8)
                    actions(job)
                }
                if let notice = library.alternateBackupNotice(for: shoot) {
                    Text(notice).font(Theme.TypeScale.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.orange.opacity(0.12))
        }
    }

    @ViewBuilder private func actions(_ job: BackupJob?) -> some View {
        if job != nil {
            // JOBS-UNIFY: its progress is the window's top line and jobs pill, like every other backup.
            Button("Stop") { library.stopAlternateBackup(shoot) }
        } else {
            Button(AlternateBackupWords.button) {
                guard let folder = Self.chooseFolder() else { return }
                starting = true
                Task {
                    await library.backUpElsewhere(shoot, to: folder)
                    starting = false
                }
            }
            .disabled(starting || library.alternateBackupRunning(for: shoot.id))
            .help(AlternateBackupWords.help)
        }
    }
}
