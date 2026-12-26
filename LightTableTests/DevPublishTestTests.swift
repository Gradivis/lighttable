//
//  DevPublishTestTests.swift
//  LightTableTests
//
//  The DEV publish test's guards: it removes nothing but its own gallery folder, takes the port only when the SSH
//  alias resolves to the expected user, makes images that carry GPS for the strip to remove, and writes its
//  throwaway credentials file mode 600. Nothing here uses the network.
//

import XCTest

@MainActor
final class DevPublishTestTests: XCTestCase {
    func testRemovalIsOnlyEverTheTestGalleryFolder() {
        let command = DevPublishTest.removalCommand(base: "~/dev.example.com/proofs", code: "LIGHTTABLETEST", configured: "~/dev.example.com/proofs")
        XCTAssertEqual(command, "cd && test -f ~/dev.example.com/proofs/bin/version.php"
                       + " && test -d ~/dev.example.com/proofs/LIGHTTABLETEST"
                       + " && rm -r -- ~/dev.example.com/proofs/LIGHTTABLETEST && echo REMOVED")
        for (base, code) in [("~/dev.example.com/proofs", ""), ("~/dev.example.com/proofs", "ANNATOMAS"),
                             ("", "LIGHTTABLETEST"), ("~", "LIGHTTABLETEST"), ("/dev.example.com/proofs", "LIGHTTABLETEST"), ("~/a b; c", "LIGHTTABLETEST"),
                             ("~/dev.example.com/proofs/..", "LIGHTTABLETEST"), ("~/dev.example.com/proofs\n", "LIGHTTABLETEST")] {
            XCTAssertNil(DevPublishTest.removalCommand(base: base, code: code, configured: base), "\(base) \(code)")
        }
        XCTAssertNil(DevPublishTest.removalCommand(base: "~/example.com/proofs", code: "LIGHTTABLETEST", configured: "~/dev.example.com/proofs"),
                     "another site's folder")
        XCTAssertTrue(DevPublishTest.flag == "--publish-dev-test" && !DevPublishTest.isRunning)
    }

    func testThePortComesOnlyWithTheExpectedUser() {
        let config = "host example\nuser gallery\nhostname example.invalid\nport 88\nidentityfile ~/.ssh/x\n"
        XCTAssertEqual(DevPublishTest.port(fromSSHConfig: config, user: "gallery"), 88)
        XCTAssertNil(DevPublishTest.port(fromSSHConfig: config, user: "someoneelse"))
        XCTAssertEqual(DevPublishTest.port(fromSSHConfig: "User gallery\nport 88\n", user: "gallery"), 88, "as macOS's ssh -G prints it")
        XCTAssertNil(DevPublishTest.port(fromSSHConfig: "user gallery\n", user: "gallery"))
        XCTAssertNil(DevPublishTest.port(fromSSHConfig: "user gallery\nport 0\n", user: "gallery"))
    }

    func testImagesCarryGPSAndCredentialsAreMode600() throws {
        let root = FileManager.default.testTemporaryDirectory.appending(path: "LightTableDevPublishTestTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let image = root.appending(path: "Finals/Neon/neon-1.jpg")
        try DevPublishTest.makeImage(image, index: 1)
        XCTAssertTrue(DevPublishTest.hasGPS(image))
        XCTAssertEqual(try WebVariants.size(of: image), CGSize(width: 1600, height: 2400))

        let gallery = Gallery(folder: root.appending(path: "Finals"))
        gallery.slug = "lighttable-test"
        gallery.master.pin = "111111"
        gallery.profiles = [Profile(id: "ben", name: "Ben", pin: "222222", linkToken: "ab12", downloads: .full)]
        let file = root.appending(path: "credentials.txt")
        try DevPublishTest.writeCredentials(gallery, to: file)
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(text.contains("ben_link=https://\(DevPublishTest.address)/proofs/lighttable-test/?k=ab12"))
        XCTAssertTrue(text.contains("ben_downloads=full") && text.contains("master_pin=111111"))
    }

    func testTheCredentialsFileReplacesOnlyAnOrdinaryFile() throws {
        let fm = FileManager.default
        let root = fm.testTemporaryDirectory.appending(path: "LightTableDevPublishTestTests-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let gallery = Gallery(folder: root)
        gallery.master.pin = "111111"

        let folder = root.appending(path: "a-folder")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: folder.appending(path: "inside.txt"))
        XCTAssertThrowsError(try DevPublishTest.writeCredentials(gallery, to: folder))
        XCTAssertThrowsError(try DevPublishTest.writeCredentials(gallery, to: URL(fileURLWithPath: folder.path + "/")))
        XCTAssertEqual(try String(contentsOf: folder.appending(path: "inside.txt"), encoding: .utf8), "keep", "the folder is untouched")

        let target = root.appending(path: "target.txt")
        try Data("target".utf8).write(to: target)
        let link = root.appending(path: "link.txt")
        try fm.createSymbolicLink(at: link, withDestinationURL: target)
        XCTAssertThrowsError(try DevPublishTest.writeCredentials(gallery, to: link))
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "target", "a link is never followed")
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: link.path), target.path, "nor removed")
        let dangling = root.appending(path: "dangling.txt")
        try fm.createSymbolicLink(at: dangling, withDestinationURL: root.appending(path: "nowhere.txt"))
        XCTAssertThrowsError(try DevPublishTest.writeCredentials(gallery, to: dangling))
        XCTAssertFalse(fm.fileExists(atPath: root.appending(path: "nowhere.txt").path), "nothing written through a dangling link")

        let file = root.appending(path: "credentials.txt")
        try Data("old".utf8).write(to: file)
        XCTAssertNoThrow(try DevPublishTest.writeCredentials(gallery, to: file))
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains("master_pin=111111"), "an ordinary file is replaced")
        XCTAssertNoThrow(try DevPublishTest.writeCredentials(gallery, to: root.appending(path: "new.txt")), "a missing path is made")
    }

    func testTheVisitorChecksFollowTheOriginalsLinkRules() throws {
        let root = FileManager.default.testTemporaryDirectory.appending(path: "LightTableDevPublishTestTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let gallery = Gallery(folder: root)
        gallery.slug = "lighttable-test"
        gallery.originalsURL = DevPublishTest.originalsURL
        gallery.profiles = [Profile(id: "anna", name: "Anna", pin: "111111"), Profile(id: "ben", name: "Ben", pin: "222222", downloads: .full)]
        XCTAssertNil(OriginalsLink.problem(DevPublishTest.originalsURL))
        XCTAssertNil(PublishPlan.originalsWarning(gallery), "Ben has a link to see")
        let text = DevPublishTest.credentialsText(gallery, address: DevPublishTest.address)
        XCTAssertTrue(text.contains("originals_url=https://drive.proton.me/urls/lighttable-test-placeholder"))
        XCTAssertTrue(text.contains("# - Anna: web-size downloads work; no originals link anywhere on the page."))
        XCTAssertTrue(text.contains("# - Ben: web-size downloads work; the originals link is shown and opens https://drive.proton.me/urls/lighttable-test-placeholder."))
        XCTAssertTrue(text.contains("no download.php?size=full link"))
    }
}
