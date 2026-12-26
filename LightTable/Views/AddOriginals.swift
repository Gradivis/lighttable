//
//  AddOriginals.swift
//  LightTable
//
//  Alpha 36. Add from a Card or Folder, one sheet for both ways in: the button on a photoshoot's screen, and Create and
//  Add in New Photoshoot (which opens the new photoshoot's screen with this sheet). He chooses a card or any folder,
//  ticks the files that belong to this photoshoot, and Ingest copies and verifies them into the working copy off the
//  main thread. The source is only ever read; nothing here offers to change or clear it.
//  Alpha 50: the copy is the library's IngestJob, not this sheet's: Close leaves it running, and opening the sheet
//  again shows its progress (by bytes, with an ETA, in a fixed-size slot), its summary, or Resume for a run that was
//  stopped, ran out of space or lost its card.
//

import SwiftUI

struct AddOriginalsSheet: View {
    let library: Library
    let shoot: Photoshoot
    /// The folder picker. The navigation check puts a fake card of its own here, so no real picker opens in a check.
    static var choose: @MainActor () -> URL? = {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose a card or a folder to copy originals from. Nothing on it is changed."
        panel.prompt = "Choose"
        return panel.runModal() == .OK ? panel.url : nil
    }

    @State private var source: URL?
    /// Alpha 50: the card's image files, each marked from originals.json; nil while they are listed.
    @State private var cardFiles: [CardFile]?
    /// Alpha 55: originals.json can't be read yet, so the card can't be compared with this photoshoot.
    @State private var cardProblem: String?
    @State private var ticks = CardTicks()
    @State private var grouping: CardGrouping = .day
    /// Review fix: the grouped list, made again only when the files or the grouping change, never on a tick.
    @State private var layout = CardLayout(files: [], grouping: .day)
    /// A run ingest-run.json left to resume, read when the sheet opens.
    @State private var resumable: IngestJournal.Run?
    @State private var resumeProblem: String?
    @Environment(\.dismiss) private var dismiss

    /// The files in the order shown, for ⇧-click ranges and for Copy.
    private var shownOrder: [CardFile] { layout.order }
    private var inspected: CardFile? { layout.file(ticks.last) }
    private var job: IngestJob? { library.ingestJob(for: shoot) }
    private var copying: Bool { job?.running == true }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "sdcard").font(.system(size: 17)).foregroundStyle(.tint)
                    .frame(width: 40, height: 40).background(Theme.accent.opacity(0.12), in: Circle())
                VStack(alignment: .leading, spacing: 3) {
                    Text("Import a Card or Folder").font(Theme.TypeScale.sheetTitle)
                    Text("Copies the files you tick into this photoshoot's RAW Workbench folder and checks each copy against the original. Nothing on the card or folder is changed.")
                        .font(Theme.TypeScale.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            if let job, job.running {
                copyingView(job)
            } else if let result = job?.result {
                summary(result)
            } else if let resumable, source == nil {
                resumeView(resumable)
            } else {
                choosing
            }
            footer
        }
        .padding(20)
        .frame(width: 900)
        .task {
            guard !shoot.isDemo, job == nil else { return }
            let folder = shoot.folder
            resumable = await Task.detached(priority: .userInitiated) { IngestJournal.resumable(in: folder) }.value
        }
    }

    // MARK: Choosing

    @ViewBuilder
    private var choosing: some View {
        HStack(spacing: 10) {
            Button(source == nil ? "Choose Card or Folder…" : "Choose Another…", action: chooseSource)
                .navigationTag("addOriginals.choose")
            if let source {
                Text(PhotoshootPlan.shown(source)).font(Theme.TypeScale.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.head)
            }
            Spacer(minLength: 0)
        }
        if let cardFiles {
            if cardFiles.isEmpty {
                Text("No photos or video clips in this folder.").font(Theme.TypeScale.body).foregroundStyle(.secondary)
            } else {
                // One row, every control in a fixed place: the grouping switch at the left, Tick All and Tick None at
                // the right, whatever is ticked or chosen.
                HStack(spacing: 10) {
                    Picker("Group", selection: $grouping) {
                        ForEach(CardGrouping.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 200)
                    .onChange(of: grouping) { layout = CardLayout(files: cardFiles ?? [], grouping: grouping) }
                    .help("Group the card's photos and clips by the day they were taken or by the card's own folders")
                    Spacer()
                    Button("Tick All") { ticks.tickAll(cardFiles) }
                        .help("Ticks every photo and clip not already in this photoshoot and not deleted earlier")
                    Button("Tick None") { ticks.tickNone() }
                }
                .controlSize(.small)
                HStack(alignment: .top, spacing: 12) {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 14, pinnedViews: []) {
                            ForEach(layout.groups) { group in groupView(group) }
                        }
                    }
                    .frame(maxWidth: .infinity)
                    previewPanel
                }
                .frame(height: 380)
            }
        } else if let cardProblem {
            Text(cardProblem).font(Theme.TypeScale.body).foregroundStyle(.secondary)
        } else if source != nil {
            ProgressView().controlSize(.small)
        }
        if let resumeProblem {
            Text(resumeProblem).font(Theme.TypeScale.caption).foregroundStyle(.orange)
        }
        if shoot.isDemo {
            Text("The examples take no originals. Make a photoshoot of your own to add some.")
                .font(Theme.TypeScale.caption).foregroundStyle(.secondary)
        }
    }

    private func groupView(_ group: CardGroup) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text(group.title).font(Theme.TypeScale.headline).lineLimit(1).truncationMode(.middle)
                Text("\(group.files.count)").font(Theme.TypeScale.caption).foregroundStyle(.tertiary)
                Spacer()
                let tickable = group.files.filter { $0.mark == .none }
                let all = !tickable.isEmpty && tickable.allSatisfy { ticks.contains($0.url) }
                Button(all ? "Untick This Group" : "Tick This Group") {
                    if all { ticks.untick(group.files) } else { ticks.tickAll(group.files) }
                }
                .controlSize(.small)
                .disabled(tickable.isEmpty)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104, maximum: 130), spacing: 10, alignment: .top)], spacing: 10) {
                ForEach(group.files) { file in tile(file) }
            }
        }
    }

    private func tile(_ file: CardFile) -> some View {
        let ticked = ticks.contains(file.url)
        return VStack(spacing: 4) {
            CardPicture(file: file).aspectRatio(1.2, contentMode: .fit)
                .opacity(file.mark == .none || ticked ? 1 : 0.55)
            HStack(spacing: 4) {
                Image(systemName: ticked ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(ticked ? Theme.accent : Color.secondary.opacity(0.5))
                Text(file.name).font(.system(size: 10)).lineLimit(1).truncationMode(.middle)
            }
            // Always the same height, so a marked tile is no taller than another.
            Label(file.mark.label ?? " ", systemImage: file.mark.symbol ?? "circle")
                .labelStyle(.titleAndIcon).font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1)
                .opacity(file.mark == .none ? 0 : 1)
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: ChromeStyle.corner).fill(ticked ? Theme.accent.opacity(0.12) : Theme.tile))
        .overlay(RoundedRectangle(cornerRadius: ChromeStyle.corner).stroke(ticks.last == file.url ? Theme.accent.opacity(0.6) : .clear, lineWidth: 1.5))
        .contentShape(Rectangle())
        .onTapGesture { ticks.click(file, extending: NSEvent.modifierFlags.contains(.shift), order: shownOrder) }
        .help(file.mark.label.map { "\(file.rel): \($0)" } ?? file.rel)
    }

    /// A fixed column at the right: the last photo clicked, larger, with what is known of it.
    private var previewPanel: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let file = inspected {
                CardPicture(file: file).frame(width: 220, height: 165)
                Text(file.name).font(Theme.TypeScale.headline).lineLimit(1).truncationMode(.middle)
                Text(file.folder.isEmpty ? CardListing.topFolder : file.folder).lineLimit(1).truncationMode(.middle)
                Text(IngestJob.bytes(file.size))
                // Combined pass C: a clip has no EXIF to read; its file date is what it has.
                if file.isVideo { Text("File date \(file.modified.formatted(date: .abbreviated, time: .shortened))") } else { CaptureLine(url: file.url, modified: file.modified) }
                if let label = file.mark.label { Label(label, systemImage: file.mark.symbol ?? "circle").foregroundStyle(.orange) }
            } else {
                Text("Click a photo or clip to see it larger here. ⇧-click ticks everything between it and the last one clicked.")
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .font(Theme.TypeScale.caption)
        .frame(width: 220, alignment: .topLeading)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func chooseSource() {
        guard let url = Self.choose() else { return }
        source = url
        cardFiles = nil
        cardProblem = nil
        ticks = CardTicks()
        let shoot = shoot
        Task {
            let found = await Task.detached(priority: .userInitiated) { CardListing.read(url, shoot: shoot) }.value
            guard source == url else { return }
            guard let found else { return cardProblem = OriginalsIndex.notReady("the card can't be compared with it") }
            cardFiles = found
            layout = CardLayout(files: found, grouping: grouping)
        }
    }

    // MARK: Copying

    /// One fixed-size slot: the shared job line and words (JOBS-UNIFY; Stop stays in the footer), then the files and
    /// the file in hand. Nothing in it appears or goes, so nothing moves while it runs.
    private func copyingView(_ job: IngestJob) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            JobFocus(job: .ingest(job, stop: false))
            Text(job.line).font(Theme.TypeScale.caption).foregroundStyle(.secondary).monospacedDigit()
            Text(job.stopping ? "Stopping. Every file already checked is kept; the card is untouched."
                              : "\(job.filesDone.formatted()) of \(job.filesTotal.formatted()) files · \(job.name)")
                .font(Theme.TypeScale.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).monospacedDigit()
            // Alpha 52: what the RAW Workbench is, with its folder.
            RawWorkbenchLine(folder: RawWorkbench.folderToReveal(shoot, places: library.places))
            Text("You can close this; the copy carries on, and its progress is on the photoshoot's screen. Previews are made once it is done.")
                .font(Theme.TypeScale.caption).foregroundStyle(.tertiary).lineLimit(2)
        }
        .frame(height: 118, alignment: .top)
    }

    private func resumeView(_ run: IngestJournal.Run) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("An import from \(run.card) stopped with \(run.verified.formatted()) of \(run.rows.count.formatted()) files copied and checked.")
                .font(Theme.TypeScale.body)
            if let message = resumeProblem ?? run.message {
                Text(message).font(Theme.TypeScale.body).foregroundStyle(.orange)
            }
            Text("Resume copies the rest from the same card, without reading again what is already checked.")
                .font(Theme.TypeScale.caption).foregroundStyle(.secondary)
            Button("Choose Another Card or Folder…", action: chooseSource).navigationTag("addOriginals.choose")
        }
        .frame(height: 120, alignment: .top)
    }

    private func copy() {
        guard let source else { return }
        if library.startIngest(ticks.chosen(in: shownOrder), from: source, into: shoot) == nil { resumeProblem = library.ingestRefusal }
    }

    private func resume() {
        resumeProblem = nil
        Task { if case let .refused(problem) = await library.resumeIngest(shoot) { resumeProblem = problem } }
    }

    /// Ends the stopped run without resuming it; everything copied and checked stays. The journal is written off the
    /// main thread.
    private func dontResume() {
        let folder = shoot.folder
        Task {
            await IngestJournal.dontResume(in: folder)
            resumable = nil
        }
    }

    // MARK: The summary

    private func summary(_ result: IngestResult) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(result.lines, id: \.self) { Text($0).font(Theme.TypeScale.body) }
                if let resumeProblem { Text(resumeProblem).font(Theme.TypeScale.body).foregroundStyle(.orange) }
                list("Skipped", result.skipped.map { "\($0.name): \($0.reason)" })
                list("Not copied", result.failed.map { "\($0.name): \($0.reason)" })
                ForEach(result.warnings, id: \.self) { warning in
                    Label(warning, systemImage: "number").font(Theme.TypeScale.body).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: 360)
    }

    @ViewBuilder
    private func list(_ title: String, _ lines: [String]) -> some View {
        if !lines.isEmpty {
            DisclosureGroup("\(title): \(lines.count)") {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(lines, id: \.self) { Text($0).font(Theme.TypeScale.caption).foregroundStyle(.secondary).textSelection(.enabled) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(Theme.TypeScale.body)
        }
    }

    // MARK: Buttons

    private var footer: some View {
        HStack {
            Spacer()
            if let job, job.running {
                Button("Stop") { job.stop() }.disabled(job.stopping)
                    .help("Stop copying; what is copied and checked stays, and Resume carries on from there")
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction).navigationTag("sheet.cancel")
                    .help("The copy carries on")
            } else if job?.result != nil {
                if job?.result?.stopped == true {
                    Button("Resume") { resume() }.disabled(library.isResuming(shoot))
                }
                Button("Done") { library.forgetIngest(shoot); dismiss() }.keyboardShortcut(.cancelAction).navigationTag("sheet.cancel")
            } else if resumable != nil, source == nil {
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction).navigationTag("sheet.cancel")
                Button("Don't Resume") { dontResume() }
                    .help("Ends that import. Everything it copied and checked stays.")
                Button("Resume") { resume() }.glitchyButton().keyboardShortcut(.defaultAction).disabled(library.isResuming(shoot))
            } else {
                // Exactly what Copy takes: how many are ticked and their size, in a fixed width so the buttons stay put.
                Text(cardFiles == nil ? " " : ticks.summary(of: cardFiles ?? []))
                    .font(Theme.TypeScale.caption).foregroundStyle(.secondary).monospacedDigit()
                    .frame(width: 240, alignment: .trailing)
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction).navigationTag("sheet.cancel")
                Button(ticks.count == 1 ? "Copy 1 File" : "Copy \(ticks.count.formatted()) Files", action: copy)
                    .glitchyButton().frame(minWidth: 130)
                    .keyboardShortcut(.defaultAction)
                    .disabled(ticks.count == 0 || shoot.isDemo)
            }
        }
    }
}

/// Combined pass C: a photo's thumbnail; a video clip's film symbol and "Video" (clips are copied and backed up as they
/// are, never decoded or shown as pictures).
private struct CardPicture: View {
    let file: CardFile

    var body: some View {
        if file.isVideo {
            ZStack {
                RoundedRectangle(cornerRadius: 4).fill(Color.secondary.opacity(0.12))
                VStack(spacing: 4) {
                    Image(systemName: "film").font(.system(size: 22, weight: .regular))
                    Text("Video").font(.system(size: 10, weight: .medium))
                }
                .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Video clip")
        } else {
            Thumbnail(url: file.url, unreadable: "No preview")
        }
    }
}

/// The capture time from the photo's own EXIF, read off the main thread; its file date until then, or when it has none.
private struct CaptureLine: View {
    let url: URL
    let modified: Date
    /// Review fix: cleared when the photo changes, and a slow read for a photo clicked before never lands.
    @State private var captured = LatestLoad<URL, String>()

    var body: some View {
        Text((captured.key == url ? captured.value : nil).map { "Taken \($0.replacingOccurrences(of: "T", with: " "))" }
             ?? "File date \(modified.formatted(date: .abbreviated, time: .shortened))")
            .task(id: url) {
                await captured.load(url) { url in await Task.detached(priority: .userInitiated) { CaptureFacts.read(url).captured }.value }
            }
    }
}
