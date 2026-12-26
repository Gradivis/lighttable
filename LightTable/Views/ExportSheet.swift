//
//  ExportSheet.swift
//  LightTable
//
//  E2: the one Export sheet, opened by every entry point through `library.exportRequest` and by the Quick RAW window.
//  EXPORT-SCREEN: three fixed columns, the photos with their ticks (ExportPhotoList), the preview (ExportPreviewPane) and
//  the settings, over a footer with the totals, the folder, the progress and the result.
//  Its size is set once, from the screen it opens on, and nothing in it moves while it runs (docs/UI-STABILITY.md): a
//  control that does not apply is shown disabled where it is. A line with nothing to say takes no space. The folder is
//  always in the footer; the picker opens on the folder last chosen for the persona, else the photoshoot's Finals folder.
//  Wording is PLACEHOLDER (ExportWords).
//

import AppKit
import LightTableKit
import SwiftUI

struct ExportSheet: View {
    @State private var model: ExportSheetModel
    @State private var preview: ExportPreviewModel
    @State private var size: CGSize
    @State private var editingOwn: ExportPreset?
    @State private var soldOutLine: String?
    private var soldOut: (() async -> String?)?
    @Environment(\.dismiss) private var dismiss

    /// SP3: for print, the printer setup is Soft Proof's, and a change made here is kept as Soft Proof's.
    /// LIC4: `delivered` notes each photo made on its licences.
    /// EXP1: `presets`, the customers' and the ones with no customer (`Library.exportPresets`).
    /// EDN1d: `soldOut`, for print, names the photos whose edition is sold out. A warning only: nothing is refused.
    init(request: ExportAsk, presets: [ExportPreset] = [], soldOut: (() async -> String?)? = nil,
         delivered: @escaping ExportSheetModel.Delivered = { _, _ in }) {
        self.soldOut = request.forPrint ? soldOut : nil
        let proof = SoftProofModel.shared
        _model = State(initialValue: ExportSheetModel(request: request, proof: request.forPrint ? proof.settings : nil,
                                                      saveProof: { proof.settings = $0 }, delivered: delivered, presets: presets,
                                                      remembersIn: request.finalsPlace?.shootFolder))
        let layers = request.forPrint ? request.files.map { ($0, request.printLayers[$0] ?? PrintLayer()) } : []
        _preview = State(initialValue: ExportPreviewModel(engine: EmbeddedRenderEngine.shared, layers: Dictionary(layers) { first, _ in first }))
        _size = State(initialValue: Self.size(on: NSScreen.main?.visibleFrame.size))
    }

    /// For tests and snapshots: models made elsewhere, at a size of the caller's.
    init(model: ExportSheetModel, preview: ExportPreviewModel? = nil, size: CGSize = ExportSheet.largest) {
        _model = State(initialValue: model)
        _preview = State(initialValue: preview ?? ExportPreviewModel(engine: nil))
        _size = State(initialValue: size)
    }

    static let largest = CGSize(width: 1320, height: 860)
    static let smallest = CGSize(width: 960, height: 560)
    static let listWidth: CGFloat = 290
    static let settingsWidth: CGFloat = 340

    /// The largest size that leaves room round the sheet on a screen whose usable part is `visible`.
    static func size(on visible: CGSize?) -> CGSize {
        guard let visible else { return smallest }
        return CGSize(width: min(largest.width, max(smallest.width, visible.width - 40)),
                      height: min(largest.height, max(smallest.height, visible.height - 60)))
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HStack(spacing: 0) {
                ExportPhotoList(model: model, selected: preview.shown?.item.key, select: { preview.show($0) })
                    .frame(width: Self.listWidth)
                Divider()
                ExportPreviewPane(preview: preview)
                Divider()
                settingsColumn.frame(width: Self.settingsWidth)
            }
            .frame(maxHeight: .infinity)
            Divider()
            footer
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .interactiveDismissDisabled(model.running)
        .task { if let soldOut { soldOutLine = await soldOut() } }
        .task {
            preview.show(model.request.items.first)
            await model.readPhotos()
        }
        .onChange(of: model.running) { _, running in if !running { preview.refreshDenoise() } }
        .onDisappear {
            model.close()
            preview.close()
        }
    }

    private var header: some View {
        HStack(spacing: 16) {
            Text(model.forPrint ? PrintWords.heading(model.request.items.count) : ExportWords.heading(model.request.items.count))
                .font(Theme.TypeScale.sheetTitle).lineLimit(1).layoutPriority(1)
            Spacer(minLength: 0)
            Text(soldOutLine ?? " ").font(.callout).foregroundStyle(Theme.warning).lineLimit(2).help(soldOutLine ?? "")
        }
        .padding(.horizontal, 16)
        .frame(height: 48)
    }

    private var settingsLocked: Bool { model.phase != .setting }

    // MARK: The settings column

    private var settingsColumn: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if model.forPrint { section(ExportWords.printing) { printRows } }
                section(ExportWords.fileSettings) { fileRows }
                section(ExportWords.imageSize) { sizeRows }
                section(ExportWords.colourSpace) {
                    row(ExportWords.convertTo) {
                        Picker("", selection: $model.colourSpace) {
                            ForEach(ExportSettings.ColourSpace.allCases, id: \.self) { Text(ExportWords.colour($0)).tag($0) }
                        }
                        .pickerStyle(.menu).labelsHidden()
                        .disabled(model.forPrint)
                    }
                }
                section(ExportWords.metadata) { metadataRows }
                section(ExportWords.fileName) { nameRows }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .disabled(settingsLocked)
        }
    }

    private func section<Rows: View>(_ title: String, @ViewBuilder _ rows: () -> Rows) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(Theme.TypeScale.caption).fontWeight(.semibold).foregroundStyle(.secondary)
            rows()
        }
    }

    private func row<Control: View>(_ label: String, @ViewBuilder _ control: () -> Control) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label).foregroundStyle(.secondary).lineLimit(1).frame(width: 92, alignment: .trailing)
            control().frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// One line under a control, in the controls' column, whole in its tooltip; with nothing to say there is none.
    @ViewBuilder private func note(_ text: String?, colour: Color = .secondary, help: String? = nil) -> some View {
        if let text, !text.trimmingCharacters(in: .whitespaces).isEmpty {
            row(" ") {
                Text(text).font(Theme.TypeScale.caption).foregroundStyle(colour).lineLimit(1)
                    .truncationMode(.middle).help(help ?? text)
            }
        }
    }

    @ViewBuilder private var fileRows: some View {
        if !model.presets.isEmpty { presetRows }
        row(ExportWords.format) {
            Picker("", selection: $model.format) {
                ForEach(ExportSettings.Format.allCases, id: \.self) { Text(ExportWords.formatName($0)).tag($0) }
            }
            .pickerStyle(.menu).labelsHidden()
            .disabled(model.forPrint)
        }
        row(ExportWords.quality) {
            HStack(spacing: 8) {
                Slider(value: $model.quality, in: ExportSheetModel.qualityRange)
                Text("\(Int(model.quality.rounded()))").monospacedDigit().frame(width: 30, alignment: .trailing)
            }
            .modifier(DimmedWhenDisabled())
            .disabled(!model.qualityEnabled)
        }
        row(ExportWords.bitDepth) {
            Picker("", selection: $model.bitDepth) {
                Text(ExportWords.eightBit).tag(8)
                Text(ExportWords.sixteenBit).tag(16)
            }
            .pickerStyle(.segmented).labelsHidden()
            // macOS draws one disabled segment as if it were enabled; with 8-bit the only depth there is nothing to pick.
            .disabled(model.forPrint || !model.sixteenBitEnabled)
        }
        row(ExportWords.compression) {
            Picker("", selection: $model.compression) {
                ForEach(ExportSettings.Compression.allCases, id: \.self) { Text(ExportWords.compressionName($0)).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden()
            .disabled(!model.compressionEnabled)
        }
        row(" ") { Toggle(ExportWords.lowResPNGs, isOn: $model.alsoLowRes).disabled(model.forPrint) }
    }

    /// EXP1: the preset picker; a preset with no customer is edited here, a customer's on its page.
    @ViewBuilder private var presetRows: some View {
        row(ExportPresetWords.preset) {
            HStack(spacing: 8) {
                Picker("", selection: $model.presetID) {
                    Text(ExportPresetWords.none).tag(String?.none)
                    ForEach(model.presets) { Text(ExportPresetWords.pickerName($0)).tag(String?.some($0.id)) }
                }
                .pickerStyle(.menu).labelsHidden()
                .buttonSizing(.flexible)
                .frame(maxWidth: .infinity)
                .help(model.preset.map(ExportPresetWords.pickerName) ?? "")
                Button(ExportPresetWords.editPreset, systemImage: "pencil") { editingOwn = model.preset }
                    .labelStyle(.iconOnly)
                    .disabled({ if case .own = model.preset?.owner { false } else { true } }())
                    .fixedSize()
                    .help(ExportPresetWords.editPreset)
                    .accessibilityLabel(ExportPresetWords.editPreset)
            }
        }
        .sheet(item: $editingOwn) { preset in
            ExportTargetEditor(name: preset.name, target: preset.target) { edited in
                if case let .own(id) = preset.owner { OwnExportPreset.save(OwnExportPreset(id: id, name: preset.name, target: edited)) }
                model.replacePreset(ExportPreset(owner: preset.owner, name: preset.name, target: edited))
            }
        }
    }

    /// Width and height are the one photo's; with several they show the selected photo's and only the long edge and the
    /// scale are set, as those can be shared.
    @ViewBuilder private var sizeRows: some View {
        let sized = model.sizedItem?.key
        let out = (sized ?? preview.shown?.item.key).flatMap { model.outputSize(of: $0) }
        let tied = sized.flatMap { model.frames[$0] } != nil
        row(ExportWords.width) {
            pixelField(out.map { String($0.width) } ?? "") { model.setSide(.width, $0) }.disabled(!tied)
        }
        row(ExportWords.height) {
            pixelField(out.map { String($0.height) } ?? "") { model.setSide(.height, $0) }.disabled(!tied)
        }
        row(ExportWords.scale) {
            Menu(model.shownScale.map(ExportWords.scaled) ?? "–") {
                ForEach([100, 75, 66, 50, 33, 25, 10], id: \.self) { percent in
                    Button(ExportWords.scaled(percent)) { model.setScale(percent) }
                }
            }
        }
        row(ExportWords.longEdge) {
            pixelField(model.shownLongEdge, prompt: ExportWords.fullSize) { model.setLongEdge($0) }
        }
        row(" ") {
            let range = model.longEdgeRange
            Slider(value: $model.sliderEdge, in: range.map { Double($0.lowerBound)...Double($0.upperBound) } ?? 0...1)
                .modifier(DimmedWhenDisabled())
                .disabled(!model.sliderEnabled || range == nil)
                .help(range == nil ? model.sliderNote : model.sliderWords)
        }
        if model.request.items.count > 1 {
            Text(ExportWords.oneSizeForAll).font(Theme.TypeScale.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func pixelField(_ value: String, prompt: String = "", set: @escaping (String) -> Void) -> some View {
        HStack(spacing: 6) {
            ExportNumberField(value: value, prompt: prompt, set: set)
            Text(ExportWords.px).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var metadataRows: some View {
        row(" ") { Toggle(ExportWords.credit, isOn: $model.addCredit).disabled(!model.creditAvailable) }
        // One line in one place: why there is no credit, else what is always left out.
        note(model.creditAvailable ? ExportWords.location : model.creditNote,
             help: model.creditAvailable ? nil : model.creditNote + " " + ExportWords.location)
    }

    @ViewBuilder private var nameRows: some View {
        row(ExportWords.subfolder) {
            HStack(spacing: 6) {
                nameField($model.subfolder, prompt: ExportWords.subfolderPrompt)
                Image(systemName: "questionmark.circle").foregroundStyle(.secondary)
                    .accessibilityLabel(ExportWords.subfolderTokens)
                    .hoverMessage(ExportWords.subfolderTokens)
            }
        }
        row(ExportWords.namePrefix) { nameField($model.namePrefix, prompt: ExportWords.nameNone) }
        row(ExportWords.nameSuffix) { nameField($model.nameSuffix, prompt: ExportWords.nameNone) }
        note(ExportWords.fileNameExample(model.fileNameExample))
        // Last, so that nothing is under it to move when a subfolder is typed.
        note(model.subfolderPreview)
    }

    private func nameField(_ text: Binding<String>, prompt: String) -> some View {
        TextField("", text: text, prompt: Text(prompt)).labelsHidden().textFieldStyle(.roundedBorder).autocorrectionDisabled()
            .modifier(DimmedWhenDisabled(applies: text.wrappedValue.isEmpty))
    }

    /// SP3: the printer profile, intent and black point compensation (Soft Proof's own, SoftProofWords).
    @ViewBuilder private var printRows: some View {
        let proof = Binding { model.printSettings ?? SoftProofSettings() } set: { model.printSettings = $0 }
        Text(PrintWords.explainer).font(Theme.TypeScale.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        row(PrintWords.profile) {
            Menu {
                Button(SoftProofWords.genericProfile) { proof.wrappedValue.profilePath = nil }
                Divider()
                Button(SoftProofWords.chooseProfile) { chooseProfile { proof.wrappedValue.profilePath = $0.path } }
            } label: {
                Text(proof.wrappedValue.profilePath == nil ? SoftProofWords.genericProfile : proof.wrappedValue.profile.lastPathComponent)
                    .lineLimit(1).truncationMode(.middle)
            }
            .hoverMessage(SoftProofWords.profileHelp)
        }
        note(model.printProblem, colour: .orange)
        row(PrintWords.intent) {
            Picker("", selection: proof.intent) {
                ForEach(ProofIntent.allCases, id: \.self) { Text(SoftProofWords.intentName($0)).tag($0) }
            }
            .pickerStyle(.menu).labelsHidden()
            .hoverMessage(SoftProofWords.intentHelp)
        }
        row(" ") {
            Toggle(SoftProofWords.blackPoint, isOn: proof.blackPointCompensation)
                .disabled(proof.wrappedValue.intent != .relative)
                .hoverMessage(SoftProofWords.blackPointHelp)
        }
    }

    // MARK: The footer

    private var footer: some View {
        HStack(alignment: .center, spacing: 16) {
            status
            buttons
        }
        .padding(.horizontal, 16)
        .frame(height: 92)
    }

    /// The totals, the progress or the result; under it the folder, always in the same place, and beside the folder what
    /// needs a word. Always the same height.
    private var status: some View {
        VStack(alignment: .leading, spacing: 4) {
            headline.frame(maxWidth: .infinity, minHeight: 26, maxHeight: 26, alignment: .topLeading)
            HStack(alignment: .top, spacing: 16) {
                destinationRow.frame(maxWidth: .infinity, alignment: .leading)
                remarks.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .frame(height: 42, alignment: .top)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private var destinationRow: some View {
        HStack(spacing: 8) {
            Text(ExportWords.folder).foregroundStyle(.secondary)
            Text(model.destination.map(ExportWords.shortPath) ?? ExportWords.noDestination).lineLimit(1).truncationMode(.middle)
                .foregroundStyle(model.destination == nil ? .secondary : .primary)
                .help(model.destination?.path ?? "")
            Button(ExportWords.choose) { chooseFolder() }.fixedSize().disabled(settingsLocked)
        }
    }

    private var headline: some View {
        Group {
            switch model.phase {
            case .setting:
                Text(totals).lineLimit(1).truncationMode(.tail).help(totalsHelp)
            case let .running(done, total):
                // JOBS1: the shared job style; this export blocks the sheet, so it shows here. Cancel stays in the buttons.
                JobFocus(job: BackgroundJob(id: "export", name: JobWords.exporting,
                                            step: model.cancelling ? ExportWords.cancelling : JobWords.exportStep(done, of: total),
                                            fraction: JobWords.fraction(done, of: total) ?? 0, stop: nil))
            case let .finished(summary):
                Text(summary.line).font(.body.weight(.medium)).foregroundStyle(summary.withoutDenoise > 0 ? Color.orange : Color.primary)
                    .lineLimit(1).help(summary.line)
            }
        }
    }

    /// What keeps Export off and how the photos meet the preset, then the step under way, then each photo that needs a word.
    private var remarks: some View {
        Group {
            switch model.phase {
            case .setting:
                Text(model.settingRemark ?? " ").font(Theme.TypeScale.caption)
                    .foregroundStyle(!model.canStart ? Color.orange : model.presetUnmet ? Color.yellow : Color.secondary)
                    .lineLimit(3).help(model.settingRemark ?? "")
            case .running:
                // A line of its own: the job's step has a narrow fixed width.
                Text(model.stage ?? " ").font(Theme.TypeScale.caption).foregroundStyle(.secondary).monospacedDigit()
                    .lineLimit(1).truncationMode(.middle)
            case let .finished(summary):
                ScrollView {
                    Text(summary.details.joined(separator: "\n")).font(Theme.TypeScale.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private var totalsHelp: String {
        model.qualityEnabled && model.totalEstimatedBytes != nil ? totals + "\n" + ExportWords.estimateBasis : totals
    }

    private var totals: String {
        guard !model.runnable.isEmpty else { return " " }
        var parts = [ExportWords.totals(files: model.runnable.count, bytes: model.totalEstimatedBytes, lowRes: model.makesLowRes), ExportWords.neverOverwrites]
        if model.denoisedFirst > 0 { parts.append(ExportWords.denoisedFirst(model.denoisedFirst)) }
        return parts.joined(separator: " ")
    }

    private var buttons: some View {
        HStack(spacing: 12) {
            // One button in one place: it closes the sheet, or stops an export under way. Escape only ever closes.
            Button { model.running ? model.cancel() : dismiss() } label: {
                Text(finished ? ExportWords.close : ExportWords.cancel).frame(minWidth: 52)
            }
            .disabled(model.cancelling)
            .keyboardShortcut(model.running ? nil : .cancelAction)
            Button { model.start() } label: {
                Text(ExportWords.exportFiles(settingsLocked ? 0 : model.fileCount)).monospacedDigit().frame(minWidth: 104)
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(!model.canStart).keyboardShortcut(.defaultAction)
        }
        .fixedSize()
    }

    private var finished: Bool { if case .finished = model.phase { true } else { false } }

    // MARK: Pickers

    private func chooseProfile(_ chosen: (URL) -> Void) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.init(filenameExtension: "icc"), .init(filenameExtension: "icm")].compactMap { $0 }
        panel.directoryURL = URL(fileURLWithPath: "/Library/ColorSync/Profiles")
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { chosen(url) }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = ExportWords.pickerMessage
        panel.prompt = ExportWords.pickerButton
        panel.directoryURL = model.pickerStart
        if panel.runModal() == .OK, let folder = panel.url { model.chooseDestination(folder) }
    }
}

/// A whole number that others follow as it is typed. While it is being typed in it keeps its own text; otherwise it shows
/// `value`, which the other fields may have moved.
private struct ExportNumberField: View {
    let value: String
    let prompt: String
    let set: (String) -> Void
    @State private var typed = ""
    @FocusState private var focused: Bool

    var body: some View {
        let shown = focused ? typed : value
        TextField("", text: Binding { shown } set: { new in
            // AppKit also hands back unchanged text when the field is entered or left.
            guard new != shown else { return }
            typed = new
            set(new)
        }, prompt: Text(prompt))
        .labelsHidden().textFieldStyle(.roundedBorder).monospacedDigit().autocorrectionDisabled()
        .modifier(DimmedWhenDisabled(applies: shown.isEmpty))
        .focused($focused)
        .onChange(of: value, initial: true) { _, now in if !focused { typed = now } }
        .onChange(of: focused) { typed = value }
    }
}

/// For what macOS draws the same when disabled: a slider's knob, and the prompt of an empty text field.
private struct DimmedWhenDisabled: ViewModifier {
    var applies = true
    @Environment(\.isEnabled) private var enabled

    func body(content: Content) -> some View { content.opacity(enabled || !applies ? 1 : 0.4) }
}
