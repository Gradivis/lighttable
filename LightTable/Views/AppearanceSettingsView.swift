//
//  AppearanceSettingsView.swift
//  LightTable
//
//  Settings › Appearance: the accent colour, the RGB glitch edge and how light the neutral greys run. Every change is
//  applied at once (the views read `Theme`, which reads `AppearanceStore`) and saved to preferences.json.
//  SK2: the skin comes first; everything under it applies on top of the chosen skin.
//

import LightTableKit
import SwiftUI
import UniformTypeIdentifiers

struct AppearanceSettingsView: View {
    @Bindable private var store = AppearanceStore.shared
    private let active = ActiveSkin.shared
    private let defaultAccentHex = "#2F7D78"
    @State private var listing = SkinLibrary.Listing()
    @State private var importNote: String?

    var body: some View {
        let look = store.settings
        Form {
            Section("Preview") { preview }
            // PLACEHOLDER WORDING: The user to change.
            Section("Skin") { skinSection }
            Section("Accent") {
                HStack(spacing: 8) {
                    ForEach(Array(AppearanceSettings.accentPresets.enumerated()), id: \.offset) { _, preset in
                        swatch(preset.name, hex: preset.hex)
                    }
                    ColorPicker("Custom", selection: customAccent, supportsOpacity: false)
                        .labelsHidden()
                        .help("Choose any other accent colour")
                }
            }
            Section("Warning") {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
                    ColorPicker("Custom", selection: customWarning, supportsOpacity: false)
                        .labelsHidden()
                        .help("Colour of the warning symbol, such as a photo whose drive is not connected")
                    Button("Reset") { store.settings.warningHex = AppearanceSettings.defaultWarningHex }
                        .disabled(look.warningHex.uppercased() == AppearanceSettings.defaultWarningHex)
                }
            }
            // PLACEHOLDER WORDING: The user to change.
            Section("Controls") {
                Toggle("Roomier controls", isOn: $store.settings.roomyControls)
                    .help("Larger, rounder buttons, menus and filters, with a little more space between them. Off is the standard look.")
            }
            Section("Glitch edge") {
                Toggle("RGB ghost edge on selected controls", isOn: $store.settings.glitchEnabled)
                slider("Intensity", value: $store.settings.glitchIntensity, range: AppearanceSettings.intensityRange,
                       low: "Off", high: "Strong")
                    .disabled(!look.glitchEnabled)
                Toggle("Glitchy Buttons", isOn: $store.settings.glitchyButtons)
                    .disabled(!look.glitchEnabled)
                    .help("The same ghost edge on the main accent-coloured buttons")
            }
            Section("Greys") {
                slider("Background", value: $store.settings.backgroundLightness, range: AppearanceSettings.lightnessRange,
                       low: "Darker", high: "Lighter")
                slider("Panels and tiles", value: $store.settings.panelLightness, range: AppearanceSettings.lightnessRange,
                       low: "Darker", high: "Lighter")
                slider("Sidebars", value: $store.settings.sidebarLightness, range: AppearanceSettings.lightnessRange,
                       low: "Darker", high: "Lighter")
            }
            Section {
                Button("Reset appearance") { store.reset() }
                    .disabled(look == AppearanceSettings())
                    .help("Back to the default look")
            }
        }
        .formStyle(.grouped)
        .font(.system(size: ChromeStyle.subheadingSize + 1))
        .tint(Theme.accent)
        .frame(minWidth: 580, minHeight: 420)
        .padding(.vertical, 8)
        .onAppear { listing = store.skins.list() }
    }

    // MARK: Skin

    private var chosen: SkinLibrary.Entry? { listing.skins.first { $0.fileName == store.settings.skinFile } }

    @ViewBuilder private var skinSection: some View {
        Picker("Skin", selection: $store.settings.skinFile) {
            Text("LightTable (standard)").tag(String?.none)
            ForEach(listing.skins) { entry in Text(entry.name).tag(Optional(entry.fileName)) }
            if let missing = store.settings.skinFile, chosen == nil { Text("\(missing) (can't be read)").tag(Optional(missing)) }
        }
        .help("A skin sets the colours, type, spacing and shapes. The settings below apply on top of it.")
        if let entry = chosen {
            let manifest = entry.file.manifest
            let byline = [manifest.author.isEmpty ? nil : "by \(manifest.author)", manifest.version.isEmpty ? nil : "version \(manifest.version)",
                          manifest.licence.isEmpty ? nil : manifest.licence].compactMap { $0 }.joined(separator: ", ")
            if !byline.isEmpty { Text(byline).foregroundStyle(.secondary) }
            if !entry.file.problems.isEmpty {
                Label("\(entry.file.problems.count) value\(entry.file.problems.count == 1 ? "" : "s") in this skin can't be used; the standard ones show instead.",
                      systemImage: "info.circle")
                    .foregroundStyle(.secondary)
                    .help(entry.file.problems.joined(separator: "\n"))
            }
            if let layout = entry.file.panelLayout.flatMap(PanelLayout.init(json:)) {
                Button("Use This Skin's Panel Layout") { DockLayoutStore.shared.change(layout) }
                    .help("Arrange the loupe's side panels as this skin does. You can drag them again afterwards.")
            }
        } else if store.settings.skinFile != nil {
            Label("This skin can't be read, so the standard look is showing. Put the file back in the Skins folder and press Reload.",
                  systemImage: "exclamationmark.triangle")
                .foregroundStyle(.secondary)
        }
        let warnings = contrastWarnings
        if !warnings.isEmpty {
            Label("Some text may be hard to read with this look: \(warnings.map(\.message).joined(separator: "; ")). Choose another skin or accent, or Reset appearance.",
                  systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange)
        }
        HStack(spacing: 8) {
            Button("Show Skins Folder") {
                listing = store.skins.list()
                NSWorkspace.shared.activateFileViewerSelecting([store.skins.folder])
            }
            Button("Add Skin\u{2026}") { importSkins() }
            Button("Reload") {
                listing = store.skins.list()
                store.reloadSkin()
            }
            .help("Read the Skins folder again, after you add or edit a skin there")
        }
        if let importNote { Text(importNote).foregroundStyle(.secondary) }
        ForEach(listing.unreadable, id: \.fileName) { bad in
            Text("Can't read \(bad.fileName): \(bad.reason)").foregroundStyle(.secondary)
        }
    }

    /// The active skin with the accent actually drawn (the person's, if set).
    private var contrastWarnings: [SkinContrastWarning] {
        var skin = active.skin
        skin[.accent] = store.settings.accent(on: skin)
        return skin.contrastWarnings()
    }

    private func importSkins() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [UTType(filenameExtension: SkinFile.fileExtension) ?? .json, .json]
        panel.prompt = "Add"
        guard panel.runModal() == .OK else { return }
        let result = store.skins.importSkins(panel.urls)
        listing = store.skins.list()
        var lines: [String] = []
        if !result.imported.isEmpty { lines.append("Added \(result.imported.joined(separator: ", ")).") }
        lines += result.refused.map { "Not added \($0.fileName): \($0.reason)" }
        importNote = lines.isEmpty ? nil : lines.joined(separator: " ")
        if result.imported.count == 1 { store.settings.skinFile = result.imported[0] }
    }

    private var preview: some View {
        HStack(spacing: 10) {
            sample("Background", Theme.well)
            sample("Bar", Theme.bar)
            sample("Panel", Theme.card)
            sample("Raised", Theme.raised)
            RoundedRectangle(cornerRadius: ChromeStyle.chipCorner).fill(Theme.accent).frame(width: 34, height: 34)
            Text("Selected")
                .font(.system(size: ChromeStyle.subheadingSize))
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: ChromeStyle.corner))
                .glitchHighlight(true)
                .padding(.leading, 4)
        }
    }

    private func sample(_ name: String, _ colour: Color) -> some View {
        RoundedRectangle(cornerRadius: ChromeStyle.chipCorner)
            .fill(colour)
            .overlay(RoundedRectangle(cornerRadius: ChromeStyle.chipCorner).strokeBorder(Color.primary.opacity(ChromeStyle.hairlineOpacity)))
            .frame(width: 34, height: 34)
            .help(name)
    }

    private func swatch(_ name: String, hex: String?) -> some View {
        let chosen = store.settings.accentHex?.uppercased() == hex?.uppercased()
        let rgb = AppearanceSettings.rgb(hex: hex ?? defaultAccentHex)!
        return Button { store.settings.accentHex = hex } label: {
            Circle().fill(Color(.sRGB, red: rgb.r, green: rgb.g, blue: rgb.b))
                .frame(width: 18, height: 18)
                .overlay(Circle().strokeBorder(Color.primary.opacity(chosen ? 0.9 : ChromeStyle.hairlineOpacity), lineWidth: chosen ? 1.5 : 1))
        }
        .buttonStyle(.plain)
        .help(name)
    }

    private var customAccent: Binding<Color> {
        Binding {
            let rgb = store.settings.accentRGB ?? AppearanceSettings.rgb(hex: defaultAccentHex)!
            return Color(.sRGB, red: rgb.r, green: rgb.g, blue: rgb.b)
        } set: { colour in
            guard let c = NSColor(colour).usingColorSpace(.sRGB) else { return }
            store.settings.accentHex = AppearanceSettings.hex(r: Double(c.redComponent), g: Double(c.greenComponent), b: Double(c.blueComponent))
        }
    }

    private var customWarning: Binding<Color> {
        Binding {
            let rgb = store.settings.warningRGB
            return Color(.sRGB, red: rgb.r, green: rgb.g, blue: rgb.b)
        } set: { colour in
            guard let c = NSColor(colour).usingColorSpace(.sRGB) else { return }
            store.settings.warningHex = AppearanceSettings.hex(r: Double(c.redComponent), g: Double(c.greenComponent), b: Double(c.blueComponent))
        }
    }

    private func slider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, low: String, high: String) -> some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                Text(low).font(.system(size: ChromeStyle.subheadingSize)).foregroundStyle(.secondary)
                // Sliders keep their size when Roomier controls is on (UI1).
                Slider(value: value, in: range).frame(width: 170).controlSize(.regular)
                Text(high).font(.system(size: ChromeStyle.subheadingSize)).foregroundStyle(.secondary)
            }
        }
    }
}
