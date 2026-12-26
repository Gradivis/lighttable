//
//  SettingsPresetsSection.swift
//  LightTable
//
//  Where the presets are: always this Mac's Presets folder (ST1d retired Choose… and Use default). The Mac is the only
//  place they are edited; LightTable on iPhone reads the copy in iCloud Drive.
//

import SwiftUI

struct SettingsPresetsSection: View {
    private let folder = PresetsFolderSetting.defaultFolder

    var body: some View {
        Section {
            LabeledContent("Presets folder") {
                Text(PhotoshootPlan.shown(folder)).lineLimit(1).truncationMode(.middle).help(folder.path)
            }
        } header: {
            Text("Presets")
        } footer: {
            Text("Your presets are kept on this Mac and copied to iCloud Drive for LightTable on iPhone, which only reads them. A preset deleted here is taken off the iPhone too.")
                .foregroundStyle(.secondary)
        }
    }
}
