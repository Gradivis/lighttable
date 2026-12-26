//
//  CombinedSigningTests.swift
//  LightTableTests
//
//  Combined pass, phase B: every app build is signed with one local certificate,
//  so the Keychain stops asking after each rebuild; the script that makes it only ever adds.
//

import XCTest

final class CombinedSigningTests: XCTestCase {
    private let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

    /// Each build configuration's signing identity, by target (the app is the one with a display name), from the project.
    private func identities() throws -> [String: [String]] {
        let project = try String(contentsOf: repo.appending(path: "LightTable.xcodeproj/project.pbxproj"), encoding: .utf8)
        let block = try NSRegularExpression(pattern: #"buildSettings = \{(.*?)\n\t\t\t\};\n\t\t\tname = (\w+);"#, options: [.dotMatchesLineSeparators])
        var found: [String: [String]] = [:]
        for match in block.matches(in: project, range: NSRange(project.startIndex..., in: project)) {
            let settings = (project as NSString).substring(with: match.range(at: 1))
            let name = (project as NSString).substring(with: match.range(at: 2))
            let target = settings.contains("INFOPLIST_KEY_CFBundleDisplayName = LightTable") ? "app"
                : settings.contains("lighttable.tests") ? "tests" : "project"
            guard let line = settings.split(separator: "\n").first(where: { $0.contains("CODE_SIGN_IDENTITY") }) else { continue }
            let value = line.split(separator: "=").last.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " ;\"")) } ?? ""
            found["\(target) \(name)", default: []].append(value)
        }
        return found
    }

    private let teamIdentity = "Apple Development: info@gradivis.com"

    func testTheInstalledAppIsSignedWithTheTeamIdentityAndTestBuildsNeedNone() throws {
        let yml = try String(contentsOf: repo.appending(path: "project.yml"), encoding: .utf8)
        XCTAssertTrue(yml.contains("CODE_SIGN_IDENTITY: \"\(teamIdentity)\""), "the full common name in project.yml, never just \"Apple Development\"")
        let ids = try identities()
        XCTAssertEqual(ids["app Release"], [teamIdentity])
        // Debug signs with the same stable certificate by default; LT_DEBUG_SIGN_IDENTITY=- goes back to ad hoc (docs/SIGNING.md).
        XCTAssertEqual(ids["app Debug"], ["$(LT_DEBUG_SIGN_IDENTITY)"])
        XCTAssertEqual(ids["project Debug"], ["-"], "the tests, with no host app, stay ad-hoc")
        XCTAssertEqual(ids["project Release"], ["-"], "the project-level Release default stays ad hoc")
        let project = try String(contentsOf: repo.appending(path: "LightTable.xcodeproj/project.pbxproj"), encoding: .utf8)
        XCTAssertTrue(project.contains("LT_DEBUG_SIGN_IDENTITY = \"\(teamIdentity)\";"))
    }

    func testTheInstallScriptsNameTheTeamIdentityAndTheReleaseScriptChecksTheTeamID() throws {
        let release = try String(contentsOf: repo.appending(path: "scripts/release-install.sh"), encoding: .utf8)
        XCTAssertTrue(release.contains(teamIdentity))
        XCTAssertTrue(release.contains("CFWYNR2SLG"))
        XCTAssertTrue(release.contains("grep -x \"TeamIdentifier=$TEAM_ID\""))
        XCTAssertTrue(release.contains("security find-identity -v -p codesigning"))
        let install = try String(contentsOf: repo.appending(path: "scripts/install-mac.sh"), encoding: .utf8)
        XCTAssertTrue(install.contains(teamIdentity))
        XCTAssertTrue(install.contains("grep -x \"TeamIdentifier=$TEAM_ID\""))
        XCTAssertTrue(install.contains("TEAM_ID=\"CFWYNR2SLG\""))
        XCTAssertTrue(install.contains("security find-identity -v -p codesigning"))
        XCTAssertFalse(install.contains("find-certificate"))
    }

    func testTheCertificateScriptOnlyAddsToTheKeychain() throws {
        let script = try String(contentsOf: repo.appending(path: "scripts/make-dev-cert.sh"), encoding: .utf8)
        for word in ["delete-certificate", "delete-identity", "delete-keychain", "remove-trusted-cert", "sudo", "rm -rf", "set-key-partition-list"] {
            XCTAssertFalse(script.contains(word), word)
        }
        XCTAssertTrue(script.contains("security import"))
        XCTAssertTrue(script.contains("\"LightTable Local Signing\""))
    }
}
