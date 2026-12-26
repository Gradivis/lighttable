//
//  EditPresetFolder.swift
//  LightTable
//
//  Presets slice: the Mac's folder of `.lcpreset` presets, `Application Support/LightTable/Presets`, seeded from the
//  app's bundled Presets (two examples). Kit seam S4: the reading and seeding are LightTableKit's EditPresetFolder; this is
//  the folder provider the Mac gives it.
//

import Foundation
import LightTableKit

extension EditPresetFolder {
    /// Tests, snapshots and the checks get a throwaway folder, never the user's own (as ContractTemplates does).
    private static let offlineFolder: URL? = {
        #if DEBUG
        let offline = NSClassFromString("XCTestCase") != nil
            || CommandLine.arguments.contains { ["--snapshot", "--check-top-bar", "--check-navigation", "--publish-dev-test"].contains($0) }
        if offline { return FileManager.default.runTemporaryDirectory.appending(path: "LightTablePresets-\(UUID().uuidString)") }
        #endif
        return nil
    }()

    /// Once per launch, and never for an offline run, so no test or check can move a real folder.
    private static let migratedLegacyFolder: Void = {
        PresetsFolderSetting.migrateLegacyFolder(in: AppSettings.defaultFolder, chosenPath: PresetsFolderSetting.chosenPath(.shared))
    }()

    private static var userFolder: URL {
        _ = migratedLegacyFolder
        return PresetsFolderSetting.defaultFolder
    }

    static var app: EditPresetFolder {
        EditPresetFolder(folder: offlineFolder ?? userFolder, bundled: bundledPresets(in: .main))
    }

    /// The bundled examples, under their old folder name too for a bundle built before the rename.
    static func bundledPresets(in bundle: Bundle) -> URL? {
        bundle.url(forResource: PresetsFolderSetting.folderName, withExtension: nil)
            ?? bundle.url(forResource: PresetsFolderSetting.legacyFolderName, withExtension: nil)
    }

    static func list() -> EditPresetListing { app.list() }
}
