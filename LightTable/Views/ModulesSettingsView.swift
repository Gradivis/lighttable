//
//  ModulesSettingsView.swift
//  LightTable
//
//  ED1: Settings › Modules, one switch per part of LightTable that can be hidden. A switch only
//  hides its part's views; nothing it saved is read differently, changed or removed. Each switch is a ModuleSwitch
//  case, kept in preferences.json's `ui` map (UISettings); a new case shows here by itself.
//

import SwiftUI

struct ModulesSettingsView: View {
    @Bindable private var ui = UISettings.shared
    private var depthModel = LensBlurDepthDownload.shared

    var body: some View {
        Form {
            Section(ModuleSwitch.heading) {
                ForEach(ModuleSwitch.allCases) { module in
                    Toggle(module.label, isOn: Binding(get: { ui.isOn(module) }, set: { ui.set(module, on: $0) }))
                    Text(module.help)
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if module == .analyseFinals, !ArtemisBridge.isHarnessLaunch {
                        // SCAN1: the progress line and Cancel always take their place (Cancel invisible and inert when no pass is working).
                        let working = FinalsCaptionWords.progress(FinalsCaptions.shared.state)
                        HStack {
                            Text(working ?? Self.captionStatus(FinalsCaptions.shared.state))
                                .font(.caption).foregroundStyle(.secondary).monospacedDigit().fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            Button(FinalsCaptionWords.cancel) { FinalsCaptions.shared.cancelPass() }
                                .controlSize(.small)
                                .opacity(working == nil ? 0 : 1).disabled(working == nil)
                        }
                    }
                }
            }
            // LB3: the one model LightTable fetches itself, on a click, pinned and checked.
            Section(LensBlurDepthWords.heading) {
                LabeledContent(LensBlurDepthWords.title) {
                    switch depthModel.state {
                    case .installed: Text(LensBlurDepthWords.installed).foregroundStyle(.secondary)
                    case .downloading: HStack { ProgressView().controlSize(.small); Text(LensBlurDepthWords.downloading) }
                    case .missing, .failed: Button(LensBlurDepthWords.download) { Task { await depthModel.download() } }
                    }
                }
                Text(depthModel.state == .failed ? LensBlurDepthWords.failed : LensBlurDepthWords.help)
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 580, minHeight: 240)
    }

    /// AN1, CAP1: where the background run of Analyse Finals is.
    static func captionStatus(_ state: FinalsCaptions.State) -> String {
        switch state {
        case .off: "Not running."
        case let .waiting(reason): reason
        case let .working(done, total): "Looked at \(done) of \(total) finals so far."
        case let .finished(described): "\(described) \(described == 1 ? "final has" : "finals have") an analysis. New finals are analysed while the Mac is idle."
        }
    }
}
