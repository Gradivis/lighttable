//
//  PhotoMenu.swift
//  LightTable
//
//  OPEN1 (2, 5): the editor's right-click actions on a photo, made once as a list so the filmstrip's
//  menu, the picture's own menu and the menu bar's Photo menu (for the photo on screen) can never differ. The photo on
//  screen also carries its version strip's chip menu (Duplicate, Rename, Delete, New Version from Original, Deleted
//  Versions › Restore) under Version, led (ALT-SWITCH-KEY) by the photo's versions to switch to and Previous Version and Next
//  Version on ⌥[ and ⌥]. An action with no `run` is shown greyed. Show in Finder selects the original in
//  Finder and changes nothing.
//

import AppKit
import SwiftUI

struct PhotoMenuCommands {
    struct Entry: Identifiable {
        let id: String
        let title: String
        var systemImage: String?
        var run: (() -> Void)?
        /// A rule goes above this entry.
        var startsGroup = false
        /// A submenu instead of an action.
        var children: [Entry]?
        /// A tick beside it: on for the version shown.
        var checked: Bool?
        var key: KeyboardShortcut?
    }

    var duplicate: (() -> Void)?
    var copySettings: (() -> Void)?
    var pasteSettings: (() -> Void)?
    /// MATCH1: this photo as the frame the checked photos (or, asked first, the whole photoshoot) are matched to.
    var matchToFrame: (() -> Void)?
    var export: (() -> Void)?
    var resetToOriginal: (() -> Void)?
    var showInFinder: (() -> Void)?
    /// The version strip's chip menu for the version shown, as `PhotoMenuCommands.version`; nil where none is offered.
    var version: [Entry]?
    /// 207-A: the photo's file name, so Match to This Frame says which frame; nil outside the editor.
    var photoName: String?

    /// The right-click menus' entries and the Photo menu's, in their order.
    var entries: [Entry] {
        [Entry(id: "duplicate", title: VersionStripWords.duplicatePhoto, systemImage: VersionStripWords.stackSymbol, run: duplicate),
         Entry(id: "copySettings", title: EditWords.copySettings, run: copySettings),
         Entry(id: "pasteSettings", title: EditWords.pasteSettings, run: pasteSettings),
         Entry(id: "matchToFrame", title: photoName.map(MatchFrameWords.menuItem) ?? MatchFrameWords.menuItem, run: matchToFrame),
         Entry(id: "export", title: ExportWords.menuItem, run: export, startsGroup: true),
         Entry(id: "resetToOriginal", title: EditWords.resetToOriginal, run: resetToOriginal),
         Entry(id: "showInFinder", title: PhotoMenuWords.showInFinder, run: showInFinder, startsGroup: true)]
            + (version.map { [Entry(id: "version", title: PhotoMenuWords.version, startsGroup: true, children: $0)] } ?? [])
    }

    /// The chip menu of the version strip (VersionStripView) for the version shown: the same actions, the same order. ALT-SWITCH-KEY:
    /// led by the photo's versions (the one shown ticked) and Previous Version and Next Version on their keys.
    static func version(duplicate: (() -> Void)?, rename: (() -> Void)?, delete: (() -> Void)?, newFromOriginal: (() -> Void)?,
                        deleted: [(name: String, restore: () -> Void)],
                        versions: [(name: String, shown: Bool, select: (() -> Void)?)] = [],
                        previous: (() -> Void)? = nil, next: (() -> Void)? = nil, keys: Bool = true) -> [Entry] {
        let restores = deleted.enumerated().map { Entry(id: "restore\($0.offset)", title: VersionStripWords.restore($0.element.name), run: $0.element.restore) }
        let list = versions.enumerated().map { Entry(id: "switch\($0.offset)", title: $0.element.name, run: $0.element.select, checked: $0.element.shown) }
        let steps = versions.isEmpty ? [] : [
            Entry(id: "versionPrevious", title: VersionStripWords.previousVersion, run: previous, startsGroup: true, key: keys ? VersionSwitchKey.previous : nil),
            Entry(id: "versionNext", title: VersionStripWords.nextVersion, run: next, key: keys ? VersionSwitchKey.next : nil)]
        return list + steps + [Entry(id: "versionDuplicate", title: VersionStripWords.duplicate, run: duplicate, startsGroup: !versions.isEmpty),
                Entry(id: "versionRename", title: VersionStripWords.rename, run: rename),
                Entry(id: "versionDelete", title: VersionStripWords.delete, run: delete),
                Entry(id: "versionNewFromOriginal", title: VersionStripWords.newFromOriginal, run: newFromOriginal, startsGroup: true),
                Entry(id: "deletedVersions", title: VersionStripWords.deletedVersions,
                      children: restores.isEmpty ? [Entry(id: "noneDeleted", title: VersionStripWords.noneDeleted)] : restores)]
    }


    static func revealInFinder(_ file: URL) { NSWorkspace.shared.activateFileViewerSelecting([file]) }
}

enum PhotoMenuWords {
    static let menu = "Photo"
    static let showInFinder = "Show in Finder"
    static let version = "Version"
}

/// The entries as buttons, for a right-click menu or the menu bar.
struct PhotoMenuItems: View {
    let entries: [PhotoMenuCommands.Entry]

    var body: some View {
        ForEach(entries) { entry in
            if entry.startsGroup { Divider() }
            if let children = entry.children {
                Menu(entry.title) { AnyView(PhotoMenuItems(entries: children)) }
            } else if let checked = entry.checked {
                Toggle(entry.title, isOn: Binding(get: { checked }, set: { _ in entry.run?() }))
                    .disabled(entry.run == nil)
            } else if let symbol = entry.systemImage {
                Button(entry.title, systemImage: symbol) { entry.run?() }.disabled(entry.run == nil)
            } else {
                Button(entry.title) { entry.run?() }.keyboardShortcut(entry.key).disabled(entry.run == nil)
            }
        }
    }
}

struct PhotoMenuCommandsKey: FocusedValueKey { typealias Value = PhotoMenuCommands }

extension FocusedValues {
    var photoMenuCommands: PhotoMenuCommands? {
        get { self[PhotoMenuCommandsKey.self] }
        set { self[PhotoMenuCommandsKey.self] = newValue }
    }
}
