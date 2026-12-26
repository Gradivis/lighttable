//
//  QuickRawView.swift
//  LightTable
//
//  QUICK-RAW: the one Quick RAW window. Its strip (QuickRawQueue, this session only) is
//  shown in the photoshoot loupe's own editor (OriginalLoupe: picture, editing panel, filmstrip, Copy and Paste
//  Settings), with no sidebar, photoshoot, ingest or catalogue. Only the photo on screen is rendered in full; the strip's
//  tiles are the RAWs' own small previews, loaded as they scroll in. Export takes the photo on screen, Export All the
//  strip, through the one Export sheet. Closing the window saves the edits as leaving the loupe does, after one question
//  when edits made here were not exported.
//

import AppKit
import LightTableKit
import SwiftUI

struct QuickRawView: View {
    let library: Library
    /// File › Open LightTable's action: the only way from here to the main window.
    let openMain: () -> Void
    private var queue: QuickRawQueue { .shared }
    @State private var model: OriginalLoupeModel?
    @State private var editor: LoupeEditor?
    @State private var engine: (any EditorEngine)?
    @State private var exportAsk: ExportAsk?
    @State private var closeGuard: QuickRawCloseGuard?

    var body: some View {
        Group {
            if let model, let editor {
                OriginalLoupe(model: model, stage: .editing, source: { _ in .original }, preview: { url, _ in url },
                              marks: { _ in OriginalLoupeModel.Marks() }, command: { _, _ in },
                              exportPhoto: { exportAsk = QuickRaw.exportAsk(for: [$0], in: library) },
                              isEdited: { key in queue.isUnexported(key: key) },
                              pasteSettings: { paste(onto: $0) },
                              render: { _, _, _ in },
                              fullSize: { [engine] file, _ in await FullSizePictures.load(file, engine: engine) },
                              publicHidden: QuickRaw.publicHidden(in: library),
                              // The loupe's own close (Esc, Space, Return) has nothing to go back to here: only the window closes it.
                              close: {}, editor: editor, engine: engine, photoshootName: QuickRaw.title)
                    .id(queue.revision)
                    .onChange(of: editor.session?.revision) { _, revision in
                        if let revision, revision > 0, let file = editor.session?.original { queue.edited(file) }
                    }
            } else {
                Color.black
            }
        }
        .navigationTitle(model.map { $0.current.lastPathComponent } ?? QuickRaw.title)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(QuickRaw.exportAll, systemImage: "square.and.arrow.up.on.square") {
                    exportAsk = QuickRaw.exportAsk(for: queue.files, in: library)
                }
                .help(QuickRaw.exportAllHelp)
                .disabled(queue.files.isEmpty || exportAsk != nil)
            }
            ToolbarItem(placement: .primaryAction) {
                Button(QuickRaw.openMainMenuItem, systemImage: "square.grid.2x2", action: openMain).help(QuickRaw.openMainHelp)
            }
        }
        // Another RAW dropped on the window joins the strip and is shown.
        .dropDestination(for: URL.self) { urls, _ in queue.add(urls) }
        .background(WindowAttachHook { window in
            if closeGuard == nil { closeGuard = QuickRawCloseGuard(window: window) }
        })
        .task(id: queue.revision) { await rebuild() }
        // PUBLIC-BLUR: the main window, which asks for this too, may be closed.
        .task(id: UISettings.shared.publicMode ? library.photoshoots.map(\.id) : nil) {
            if UISettings.shared.publicMode { await library.loadPicksForPublicMode() }
        }
        .onDisappear { queue.clear() }
        .sheet(item: $exportAsk) { ask in
            ExportSheet(request: ask, presets: library.exportPresets(), delivered: { made, forPrint in
                queue.exported(made.map(\.file))
                await library.recordExport(made, forPrint: forPrint)
            })
        }
    }

    /// The editor over the strip as it is now, on the photo selected; the editing panel opens with it whatever the main
    /// window's preference.
    private func rebuild() async {
        guard let selected = queue.selected,
              let opened = OriginalLoupeModel.open(shown: queue.files, pointer: selected, inspected: nil, folder: QuickRawQueue.root)
        else { return }
        let context = QuickRaw.editorContext(for: queue.files, in: library) {
            await EditPrompt.ask(EditWords.lightroomTitle, EditWords.lightroomMessage, EditWords.lightroomEdit)
        }
        let panel = LoupeEditor(sessions: .shared, context: context, presets: EditPresetPanel(browse: .shared))
        engine = EngineChoice.engine(cli: library.places.lightCraft.cli)
        await panel.open(selected)
        editor = panel
        model = opened
    }

    /// The Photo menu's and the strip's Paste Settings: onto the photo on screen through its own session, else as Paste
    /// to Selection pastes onto one photo.
    private func paste(onto file: URL) {
        if let session = editor?.session, session.original.standardizedFileURL == file.standardizedFileURL {
            Task { _ = try? await EditCopyPaste.shared.paste(into: session) }
            return
        }
        guard let clip = EditCopyPaste.shared.clipboard else { return }
        let context = QuickRaw.editorContext(for: [file], in: library) { false }
        Task {
            await BatchPaste.shared.paste(clip, to: [file], context: context, saved: nil)
            queue.edited(file)
        }
    }
}

/// QUICK-RAW: asks before the window closes with edits made here that were not exported. It stands in as the window's
/// delegate and hands every other call to SwiftUI's own.
@MainActor
final class QuickRawCloseGuard: NSObject, NSWindowDelegate {
    private weak var inner: NSWindowDelegate?

    init(window: NSWindow) {
        inner = window.delegate
        super.init()
        window.delegate = self
    }

    override func responds(to selector: Selector!) -> Bool { super.responds(to: selector) || inner?.responds(to: selector) == true }
    override func forwardingTarget(for selector: Selector!) -> Any? { inner?.responds(to: selector) == true ? inner : nil }

    func windowShouldClose(_ window: NSWindow) -> Bool {
        guard QuickRawCloseGuard.confirmed() else { return false }
        return inner?.windowShouldClose?(window) ?? true
    }

    /// True when nothing unexported is left, or he chose Close (the strip is then cleared, so a quit that follows does
    /// not ask again).
    static func confirmed() -> Bool {
        let count = QuickRawQueue.shared.unexported.count
        guard count > 0 else { return true }
        let alert = NSAlert()
        alert.messageText = QuickRaw.closeTitle
        alert.informativeText = QuickRaw.closeMessage(count)
        alert.addButton(withTitle: QuickRaw.closeAnyway)
        alert.addButton(withTitle: EditWords.cancel)
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        QuickRawQueue.shared.clear()
        return true
    }
}
