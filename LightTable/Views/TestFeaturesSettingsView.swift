//
//  TestFeaturesSettingsView.swift
//  LightTable
//
//  Settings › Editor Features (S3b-2 slice B): the one switch for the linked-in
//  engine, bound to EngineChoice.key. Since S4 the linked-in engine is the default
//  and the switch, when on, goes back to the older CLI engine; the stored key keeps its meaning (true is linked-in).
//

import SwiftUI

struct TestFeaturesSettingsView: View {
    /// SET1: the switches, kept in preferences.json (UISettings).
    @Bindable private var ui = UISettings.shared
    private var embedded: Bool {
        get { ui.embeddedEngine }
        nonmutating set { ui.embeddedEngine = newValue }
    }

    var body: some View {
        Form {
            Section(EditorFeaturesTab.engineHeading) {
                Toggle(TestFeatureWords.switchLabel, isOn: Binding(get: { !embedded }, set: { embedded = !$0 }))
                if let notice = EngineChoice.unavailableNotice(chosen: embedded, started: EmbeddedRenderEngine.shared != nil) {
                    Text(notice).font(.caption.weight(.semibold)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                Text(TestFeatureWords.warning)
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text(TestFeatureWords.timing)
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text(TestFeatureWords.startingLook)
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Section(EditorFeaturesTab.loupeHeading) {
                Toggle(SuperLoupeWords.switchLabel, isOn: $ui.superLoupe)
                Text(SuperLoupeWords.help)
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Section(EditorFeaturesTab.cropHeading) {
                Toggle(EditorFeaturesTab.cropLabel, isOn: $ui.cropSuggestions)
                Text(EditorFeaturesTab.cropHelp)
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Section(EditorFeaturesTab.neuralHeading) {
                Toggle(EditorFeaturesTab.neuralLabel, isOn: $ui.neuralBrush)
                Text(EditorFeaturesTab.neuralHelp)
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 580, minHeight: 420)
    }
}
