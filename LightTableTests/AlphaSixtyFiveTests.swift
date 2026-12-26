//
//  AlphaSixtyFiveTests.swift
//  LightTableTests
//
//  Alpha 65: a Debug build, and so every harness run, has its own bundle id and so its own
//  defaults suite; Release keeps the installed app's id.
//

import XCTest

final class AlphaSixtyFiveTests: XCTestCase {
    private let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

    /// The app target's bundle id in each build configuration, read from the generated project.
    private func appBundleIDs() throws -> [String: String] {
        let project = try String(contentsOf: repo.appending(path: "LightTable.xcodeproj/project.pbxproj"), encoding: .utf8)
        let block = try NSRegularExpression(pattern: #"buildSettings = \{(.*?)\n\t\t\t\};\n\t\t\tname = (\w+);"#, options: [.dotMatchesLineSeparators])
        var ids: [String: String] = [:]
        for match in block.matches(in: project, range: NSRange(project.startIndex..., in: project)) {
            let settings = (project as NSString).substring(with: match.range(at: 1))
            let name = (project as NSString).substring(with: match.range(at: 2))
            guard settings.contains("INFOPLIST_KEY_CFBundleDisplayName = LightTable"),
                  let id = settings.split(separator: "\n").first(where: { $0.contains("PRODUCT_BUNDLE_IDENTIFIER") }) else { continue }
            ids[name] = id.split(separator: "=").last.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " ;\"")) }
        }
        return ids
    }

    func testDebugHasItsOwnBundleIDAndReleaseKeepsTheInstalledOne() throws {
        let ids = try appBundleIDs()
        XCTAssertEqual(ids["Release"], "com.hyperhumans.lighttable")
        XCTAssertEqual(ids["Debug"], "com.hyperhumans.lighttable.debug")
    }

    func testNothingNamesTheInstalledAppsDefaultsSuite() throws {
        for folder in ["LightTable/App", "LightTable/Views", "LightTable/Model", "LightTable/Artemis"] {
            let walk = try XCTUnwrap(FileManager.default.enumerator(at: repo.appending(path: folder), includingPropertiesForKeys: nil))
            for case let file as URL in walk where file.pathExtension == "swift" {
                let text = try String(contentsOf: file, encoding: .utf8)
                XCTAssertFalse(text.contains("UserDefaults(suiteName"), "\(file.lastPathComponent) names a defaults suite")
            }
        }
    }
}
