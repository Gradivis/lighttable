//
//  SettingsLocationSection.swift
//  LightTable
//
//  Alpha 59: Settings › Photoshoots, last section: where the personas are kept. ST1d retired Copy to iCloud Drive…
//  (`settingsICloudPath`): the settings live on this Mac and the mirror copies them to iCloud Drive.
//

import SwiftUI

struct SettingsLocationSection: View {
    let library: Library

    var body: some View {
        Section {
            LabeledContent("Personas") {
                Text(library.settingsShown).lineLimit(1).truncationMode(.middle).help(library.personas.folder.path)
            }
            // ST1c: the copy of LightTable's records in iCloud Drive.
            Text(MirrorStatus.shared.line).font(Theme.TypeScale.small).foregroundStyle(.secondary).lineLimit(2)
                .help("Your ratings, picks, analysis and licences are kept on this Mac and copied to iCloud Drive, into each photoshoot's folder")
        } header: {
            Text("Your settings")
        } footer: {
            Text("Personas, their categories, images and web servers, kept on this Mac. Backup destinations, the RAW Workbench and the previews stay on this Mac too.")
                .foregroundStyle(.secondary)
        }
    }
}
