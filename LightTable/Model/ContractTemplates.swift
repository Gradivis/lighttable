//
//  ContractTemplates.swift
//  LightTable
//
//  The templates "+ New contract" offers (alpha 28): plain Markdown shells in
//  `~/Library/Application Support/LightTable/Templates/`, one file per template, named by the file (Wedding.md is
//  "Wedding"). The folder is seeded from the app bundle's Templates folder the first time it is missing and never
//  written to again, so the user can replace the wording, or drop in more templates, without a new build. Every word in
//  the bundled shells is a PLACEHOLDER: LightTable writes no terms.
//

import Foundation

struct ContractTemplate: Identifiable, Hashable {
    let url: URL
    var id: URL { url }
    var name: String { url.deletingPathExtension().lastPathComponent }
    /// The title of a contract made from it, until the user's own wording replaces the placeholder.
    var contractTitle: String { "\(name) contract (PLACEHOLDER)" }
}

enum ContractTemplates {
    static let fileExtension = "md"

    /// Tests, snapshots and the checks get a throwaway folder, never the user's own (as CredentialStore does).
    static var folder: URL = {
        #if DEBUG
        let offline = NSClassFromString("XCTestCase") != nil
            || CommandLine.arguments.contains { ["--snapshot", "--check-top-bar", "--check-navigation", "--publish-dev-test"].contains($0) }
        if offline { return FileManager.default.runTemporaryDirectory.appending(path: "LightTableTemplates-\(UUID().uuidString)") }
        #endif
        return AppSettings.defaultFolder.appending(path: "Templates", directoryHint: .isDirectory)
    }()

    static var bundled: URL? { Bundle.main.url(forResource: "Templates", withExtension: nil) }

    /// Copies the bundled templates into `folder` only when `folder` does not exist yet. Once it exists, nothing in it is
    /// ever added, replaced or removed here. Returns whether it seeded.
    @discardableResult
    static func seedIfMissing(_ folder: URL = folder, from source: URL? = bundled) -> Bool {
        let fm = FileManager.default
        guard (try? fm.attributesOfItem(atPath: folder.path)) == nil, let source else { return false }
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            for file in files(in: source) { try fm.copyItem(at: file, to: folder.appending(path: file.lastPathComponent)) }
            return true
        } catch {
            return false
        }
    }

    /// The templates in `folder`, by name, after seeding it if it is missing.
    static func list(in folder: URL = folder, seeding source: URL? = bundled) -> [ContractTemplate] {
        seedIfMissing(folder, from: source)
        return files(in: folder).map(ContractTemplate.init(url:))
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func files(in folder: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [])
            .filter { $0.pathExtension.lowercased() == fileExtension }
    }
}
