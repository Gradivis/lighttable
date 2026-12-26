//
//  PublishTests.swift
//  LightTableTests
//
//  Publishing, outside in: a whole publish of a throwaway gallery (generated JPEGs in the temporary directory) to a
//  local folder standing in for the server, then the parts under it, and the rsync target's passes with a stand-in
//  for rsync and ssh. Nothing here uses the network or the user's galleries, credentials or Keychain.
//

import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest

@MainActor
final class PublishTests: XCTestCase {
    private var root: URL!
    private var finals: URL { root.appending(path: "Finals") }
    private var server: URL { root.appending(path: "server") }
    private var staging: URL { root.appending(path: "staging") }
    private var credentials: CredentialStore!

    override func setUpWithError() throws {
        try XCTSkipIf(WebVariants.encoder == nil, "cwebp is not installed")
        root = FileManager.default.testTemporaryDirectory.appending(path: "LightTablePublishTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: finals, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: server, withIntermediateDirectories: true)
        credentials = CredentialStore(keys: KeyStore.memory().store, legacyFile: nil)
    }

    override func tearDownWithError() throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    // MARK: Fixtures

    /// A JPEG of `width` by `height` stored pixels, with an EXIF orientation, a GPS position and a camera make.
    private func jpeg(_ path: String, width: Int, height: Int, orientation: Int = 1, shade: CGFloat = 0.5) throws {
        let url = finals.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: shade, green: 0.4, blue: 1 - shade, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width / 4, height: height / 4))
        let image = try XCTUnwrap(context.makeImage())
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        let props: [CFString: Any] = [kCGImagePropertyOrientation: orientation,
                                      kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 38.8, kCGImagePropertyGPSLatitudeRef: "N",
                                                                      kCGImagePropertyGPSLongitude: 9.4, kCGImagePropertyGPSLongitudeRef: "W"],
                                      kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "TestCam"]]
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    /// Two sets, a rejected photo, two profiles and a Master PIN, consent on.
    private func gallery() throws -> Gallery {
        try jpeg("Ceremony/IMG_0001.jpg", width: 2400, height: 1600)
        try jpeg("Ceremony/IMG_0002.jpg", width: 1600, height: 1000, orientation: 6)
        try jpeg("Ceremony/IMG_0003.jpg", width: 2400, height: 1600, shade: 0.9)
        try jpeg("Portraits/IMG_0100.jpg", width: 600, height: 400)
        let g = Gallery(folder: finals)
        g.name = "Anna & Tomás"
        g.proofCode = "ANNATOMAS"
        g.slug = "anna-tomas"
        g.consent = true
        g.master.pin = "111111"
        g.profiles = [Profile(id: "anna", name: "Anna", email: "anna@example.com", pin: "222222", linkToken: Gallery.freshToken()),
                      Profile(id: "tomas", name: "Tomás", pin: "333333")]
        g.toggleFlag(.reject, for: ["Ceremony/IMG_0003.jpg"])
        credentials.store(g)
        return g
    }

    /// Files the engine owns, already on the "server", which no publish may touch.
    private let engineFiles = ["index.php": "<?php // page", "favourites/anna.json": "{\"favourites\":{}}",
                               "release-state.json": "{\"signed\":false}", "logs/downloads.jsonl": "{}\n",
                               "consents/c1.json": "{}", "release/signed.pdf": "%PDF"]

    private func placeEngineFiles() throws {
        for (path, text) in engineFiles {
            let url = server.appending(path: "ANNATOMAS/\(path)")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
    }

    private func publish(_ g: Gallery, _ environment: PublishEnvironment = .dev, target: PublishTarget? = nil,
                         confirmedLive: Bool = false) async -> PublishJob {
        let job = PublishJob(environment: environment)
        await job.run(gallery: g, target: target ?? LocalFolderTarget(root: server, environment: environment), staging: staging,
                      confirmedLive: confirmedLive, credentials: credentials, hasher: PublishPlan.bcrypt)
        return job
    }

    private func json(_ path: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: server.appending(path: path))) as? [String: Any])
    }

    private func files(_ sub: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: server.appending(path: "ANNATOMAS/\(sub)").path)) ?? []).sorted()
    }

    // MARK: The whole publish

    func testPublishToDevWritesTheContractLayoutAndLeavesEngineFilesAlone() async throws {
        let g = try gallery()
        try placeEngineFiles()
        try FileManager.default.createDirectory(at: server.appending(path: "ANNATOMAS/img"), withIntermediateDirectories: true)
        try Data("old".utf8).write(to: server.appending(path: "ANNATOMAS/img/gone-800.webp"))

        let job = await publish(g)

        XCTAssertEqual(job.phase, .done(nil), "a local folder has no web address")
        XCTAssertEqual(job.count, 3, "the rejected photo is left out")
        XCTAssertEqual(g.state, .dev)
        for (path, text) in engineFiles {
            XCTAssertEqual(try String(contentsOf: server.appending(path: "ANNATOMAS/\(path)"), encoding: .utf8), text, "\(path) is the engine's")
        }
        XCTAssertEqual(files("img"), ["ceremony-img-0001-1200.webp", "ceremony-img-0001-2000.webp", "ceremony-img-0001-800.webp",
                                      "ceremony-img-0002-800.webp", "portraits-img-0100-800.webp"],
                       "variants no wider than the original, the stale one removed, the reject never made")
        XCTAssertEqual(files("full"), [], "nothing goes to full/")

        let manifest = try json("ANNATOMAS/manifest.json")
        XCTAssertEqual(manifest["contract_version"] as? Int, 1)
        XCTAssertEqual(manifest["variants"] as? [Int], [800, 1200, 2000])
        let sets = try XCTUnwrap(manifest["sets"] as? [[String: Any]])
        XCTAssertEqual(sets.map { $0["key"] as? String }, ["ceremony", "portraits", "consent"])
        XCTAssertEqual(sets.last?["action"] as? String, "consent")
        let ceremony = try XCTUnwrap(sets.first?["images"] as? [[String: Any]])
        XCTAssertEqual(ceremony.map { $0["name"] as? String }, ["ceremony-img-0001", "ceremony-img-0002"])
        XCTAssertEqual(ceremony.first?["download_name"] as? String, "IMG_0001.jpg")
        XCTAssertEqual(ceremony.first?["widths"] as? [Int], [800, 1200, 2000])
        XCTAssertEqual(ceremony.last?["aspect"] as? Double, 0.625, "the EXIF orientation turns 1600 by 1000 upright")
        XCTAssertNil(ceremony.first?["full"])

        let configText = try String(contentsOf: server.appending(path: "ANNATOMAS/config.json"), encoding: .utf8)
        for secret in ["111111", "222222", "333333", g.profiles[0].linkToken] {
            XCTAssertFalse(configText.contains(secret), "no plaintext PIN or link on the server")
        }
        let config = try json("ANNATOMAS/config.json")
        XCTAssertEqual(config["contract_version"] as? Int, 1)
        XCTAssertEqual(config["code"] as? String, "ANNATOMAS")
        XCTAssertEqual(config["slug"] as? String, "anna-tomas")
        let profiles = try XCTUnwrap(config["profiles"] as? [[String: Any]])
        XCTAssertEqual(profiles.first?["link_hash"] as? String, PublishPlan.sha256(g.profiles[0].linkToken))
        XCTAssertTrue((profiles.first?["pin_hash"] as? String)?.hasPrefix("$2y$10$") == true)
        XCTAssertNil(profiles.last?["link_hash"])
        XCTAssertEqual(profiles.map { $0["credential_rev"] as? Int }, [1, 1])
        let master = try XCTUnwrap(config["master"] as? [String: Any])
        XCTAssertTrue((master["pin_hash"] as? String)?.hasPrefix("$2y$") == true)
        XCTAssertEqual((config["downloads"] as? [String: Any])?["master"] as? String, "none")
        XCTAssertNil((config["downloads"] as? [String: Any])?["originals_url"], "no originals link set, none written")
    }

    func testRepublishRemakesOnlyWhatChangedAndKeepsTheConfigStable() async throws {
        let g = try gallery()
        _ = await publish(g)
        let firstConfig = try Data(contentsOf: server.appending(path: "ANNATOMAS/config.json"))

        let again = await publish(g)
        XCTAssertEqual(again.phase, .done(nil))
        XCTAssertEqual(again.unchanged, 3, "nothing changed, nothing remade")
        XCTAssertEqual(try Data(contentsOf: server.appending(path: "ANNATOMAS/config.json")), firstConfig,
                       "PIN hashes are kept, so the same config goes up")

        let touched = finals.appending(path: "Ceremony/IMG_0001.jpg")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 60)], ofItemAtPath: touched.path)
        try jpeg("Portraits/IMG_0100.jpg", width: 600, height: 400, shade: 0.1)
        let third = await publish(g)
        XCTAssertEqual(third.status["Ceremony/IMG_0001.jpg"], .unchanged, "a new date with the same bytes is not remade")
        XCTAssertEqual(third.status["Portraits/IMG_0100.jpg"], .made)
    }

    func testChangingAPINBumpsItsRevision() async throws {
        let g = try gallery()
        _ = await publish(g)
        g.profiles[1].pin = "444444"
        credentials.store(g)
        _ = await publish(g)
        let profiles = try XCTUnwrap(try json("ANNATOMAS/config.json")["profiles"] as? [[String: Any]])
        XCTAssertEqual(profiles.map { $0["credential_rev"] as? Int }, [1, 2])
    }

    func testVariantsAreUprightSRGBWithNoMetadata() async throws {
        let g = try gallery()
        _ = await publish(g)
        let url = server.appending(path: "ANNATOMAS/img/ceremony-img-0002-800.webp")
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertEqual(props[kCGImagePropertyPixelWidth] as? Int, 800)
        XCTAssertEqual(props[kCGImagePropertyPixelHeight] as? Int, 1280)
        XCTAssertNil(props[kCGImagePropertyGPSDictionary])
        XCTAssertNil(props[kCGImagePropertyExifDictionary])
        XCTAssertNil((props[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFMake])
        XCTAssertEqual(props[kCGImagePropertyOrientation] as? Int ?? 1, 1)
    }

    func testNothingGoesToFullAndStaleFullSizeFilesArePruned() async throws {
        let g = try gallery()
        g.profiles[0].downloads = .full
        g.masterDownloads = .full
        try placeEngineFiles()
        // What an alpha 11 publish left: full-size files on the server and in the staging folder.
        for folder in [server.appending(path: "ANNATOMAS/full"), staging.appending(path: "upload/full")] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("old original".utf8).write(to: folder.appending(path: "ceremony-img-0001.jpg"))
        }
        // Beside full/, not in it: never touched.
        try Data("not ours".utf8).write(to: server.appending(path: "ANNATOMAS/full-notes.txt"))

        let job = await publish(g)

        XCTAssertEqual(job.phase, .done(nil))
        XCTAssertEqual(files("full"), [], "nothing uploaded to full/, and what an older publish left there is deleted")
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: staging.appending(path: "upload/full").path)) ?? [], [])
        XCTAssertEqual(try String(contentsOf: server.appending(path: "ANNATOMAS/full-notes.txt"), encoding: .utf8), "not ours")
        for (path, text) in engineFiles {
            XCTAssertEqual(try String(contentsOf: server.appending(path: "ANNATOMAS/\(path)"), encoding: .utf8), text, "\(path) is the engine's")
        }
        let sets = try XCTUnwrap(try json("ANNATOMAS/manifest.json")["sets"] as? [[String: Any]])
        XCTAssertFalse(sets.flatMap { $0["images"] as? [[String: Any]] ?? [] }.contains { $0["full"] != nil }, "no image names a full-size file")
        let downloads = try XCTUnwrap(try json("ANNATOMAS/config.json")["downloads"] as? [String: Any])
        XCTAssertEqual(downloads["master"] as? String, "full", "the permission keeps its stored name")
    }

    // MARK: The originals link (alpha 12)

    func testOriginalsLinkValidation() {
        for good in ["https://drive.proton.me/urls/ABC123#key", "https://proton.me/drive", "https://drive.proton.me/urls/X9Y8-Z7?a=b#k", ""] {
            XCTAssertNil(OriginalsLink.problem(good), good)
        }
        XCTAssertEqual(OriginalsLink.normalised("HTTPS://Drive.Proton.ME/urls/X"), "https://drive.proton.me/urls/X",
                       "upper-case scheme and host accepted, published in lower case; the path is kept as it is")
        XCTAssertEqual(OriginalsLink.normalised("https://drive.proton.me/urls/ABC#key"), "https://drive.proton.me/urls/ABC#key")
        XCTAssertNil(OriginalsLink.normalised(""))
        let bad = ["https://evil.com\\@drive.proton.me/urls/x",   // browsers read \ as /: evil.com
                   "https://proton.me@evil.com/x", "https://user:pw@drive.proton.me/x", "https://@drive.proton.me/x",
                   "https://proton.me.evil.com/x", "https://evil.com/.proton.me", "https://evilproton.me/x",
                   "https://drive.proton.me/urls/\"onmouseover=x", "https://drive.proton.me/urls/'x'", "https://drive.proton.me/<script>",
                   "https://drive.proton.me/urls/x>", "https://drive.proton.me/`x`",
                   "https://drive%2Eproton.me/x", "https://evil.com%2F.proton.me/x", "https://%64rive.proton.me/x",
                   "https://drive.proton.me/urls/x\n", "https://drive.proton.me/urls/a b", "https://drive.proton.me/urls/\u{7}",
                   "https://drive.proton.me:8443/urls/x", "https://drive.proton.me:443/urls/x",
                   "https://drive.proton.me./urls/x", "https://drive..proton.me/x", "https://xn--prton-wua.proton.me/x",
                   "https://dríve.proton.me/x", "https://drive.proton.me/ü",
                   "http://drive.proton.me/urls/x", "drive.proton.me/urls/x", "ftp://proton.me/x", "https://", "javascript:alert(1)",
                   "https://drive.proton.me/" + String(repeating: "a", count: 2048)]
        for text in bad {
            XCTAssertNotNil(OriginalsLink.problem(text), text)
            XCTAssertNil(OriginalsLink.normalised(text), text)
        }
        let atLimit = "https://drive.proton.me/" + String(repeating: "a", count: 2048 - 24)
        XCTAssertEqual(atLimit.utf8.count, 2048)
        XCTAssertNil(OriginalsLink.problem(atLimit), "2048 bytes is allowed")
    }

    func testTheOriginalsLinkGoesToConfigAndTheSidecar() async throws {
        let g = try gallery()
        g.originalsURL = "https://drive.proton.me/urls/ABC123#key"
        g.save()
        XCTAssertEqual(Gallery(folder: finals).originalsURL, "https://drive.proton.me/urls/ABC123#key", "kept in gallery.json")
        let sidecar = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: finals.appending(path: "gallery.json"))) as? [String: Any])
        XCTAssertEqual(sidecar["originals_url"] as? String, "https://drive.proton.me/urls/ABC123#key")

        _ = await publish(g)
        let config = try json("ANNATOMAS/config.json")
        XCTAssertEqual((config["downloads"] as? [String: Any])?["originals_url"] as? String, "https://drive.proton.me/urls/ABC123#key")
        XCTAssertEqual(config["contract_version"] as? Int, 1, "an added field: the version stays 1")
        XCTAssertEqual(try json("ANNATOMAS/manifest.json")["contract_version"] as? Int, 1)

        g.originalsURL = ""
        g.save()
        XCTAssertNil((try JSONSerialization.jsonObject(with: Data(contentsOf: finals.appending(path: "gallery.json"))) as? [String: Any])?["originals_url"])
    }

    func testAnInvalidOriginalsLinkIsNeverPublished() async throws {
        let g = try gallery()
        g.originalsURL = "https://drive.proton.me.example.com/urls/x"
        XCTAssertThrowsError(try PublishPlan.check(g)) { XCTAssertTrue($0.localizedDescription.contains("originals link")) }
        let job = await publish(g)
        guard case let .failed(message) = job.phase else { return XCTFail("\(job.phase)") }
        XCTAssertTrue(message.contains("proton.me"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: server.appending(path: "ANNATOMAS").path), "nothing uploaded")
    }

    func testThePublishSheetWarnsWhenSomeoneMaySeeAnOriginalsLinkButNoneIsSet() throws {
        let g = try gallery()
        XCTAssertNil(PublishPlan.originalsWarning(g), "nobody may see one")
        g.profiles[1].downloads = .full
        XCTAssertEqual(PublishPlan.originalsWarning(g),
                       "Tomás can see an originals link, but none is set. Add the Proton Drive link in Settings › Downloads.")
        g.downloads = .full
        g.masterDownloads = .full
        XCTAssertEqual(PublishPlan.originalsWarning(g)?.hasPrefix("Anna, Tomás and the Master PIN can see"), true)
        g.originalsURL = "https://example.com/x"
        XCTAssertNotNil(PublishPlan.originalsWarning(g), "an invalid link counts as none")
        g.originalsURL = ""
        XCTAssertNoThrow(try PublishPlan.check(g), "the warning never blocks")
        g.originalsURL = "https://drive.proton.me/urls/x"
        XCTAssertNil(PublishPlan.originalsWarning(g))
    }

    func testClosingTheGalleryBumpsTheMastersRevisionInConfig() async throws {
        let g = try gallery()
        g.master.open = true
        credentials.store(g)
        _ = await publish(g)
        XCTAssertEqual((try json("ANNATOMAS/config.json")["master"] as? [String: Any])?["credential_rev"] as? Int, 1)
        g.master.open = false
        credentials.store(g)
        _ = await publish(g)
        let master = try XCTUnwrap(try json("ANNATOMAS/config.json")["master"] as? [String: Any])
        XCTAssertEqual(master["open"] as? Bool, false)
        XCTAssertEqual(master["credential_rev"] as? Int, 2, "sessions from while it was open no longer match")
        g.master.open = true
        credentials.store(g)
        g.master.enabled = false
        credentials.store(g)
        _ = await publish(g)
        XCTAssertEqual((try json("ANNATOMAS/config.json")["master"] as? [String: Any])?["credential_rev"] as? Int, 3,
                       "turning the Master PIN off while open closes the gallery too")
    }

    private func masterRev() throws -> Int? { (try json("ANNATOMAS/config.json")["master"] as? [String: Any])?["credential_rev"] as? Int }

    func testANeverSavedOpenGalleryClosedLaterStillEndsOldSessions() async throws {
        let g = try gallery()
        g.master.open = true
        // Nothing was ever stored for this gallery: the publish itself makes the entries.
        credentials = CredentialStore(keys: KeyStore.memory().store, legacyFile: nil)
        _ = await publish(g)
        XCTAssertEqual(try masterRev(), 1)
        XCTAssertEqual(g.publishedMasterRev, 1, "the sidecar remembers what went up")

        g.master.open = false
        _ = await publish(g)
        XCTAssertEqual(try masterRev(), 2, "closed, with no save in between: still bumped")
        g.save()
        XCTAssertEqual(Gallery(folder: finals).publishedMasterRev, 2)

        // The Keychain item is lost (or this is another Mac): the new entry starts above what was published.
        credentials = CredentialStore(keys: KeyStore.memory().store, legacyFile: nil)
        _ = await publish(g)
        XCTAssertEqual(try masterRev(), 3, "never a number an old session could carry")
    }

    func testAGalleryPublishedBeforeAlphaThirteenStartsANewMasterEntryAt2() {
        let g = Gallery(folder: finals)
        g.state = .dev
        let store = CredentialStore(keys: KeyStore.memory().store, legacyFile: nil)
        store.store(g)
        XCTAssertEqual(store.secrets(for: g).master?.rev, 2, "the published revision is unknown, so assume the default 1 went up")
        let draft = Gallery(folder: root.appending(path: "Other"))
        store.store(draft)
        XCTAssertEqual(store.secrets(for: draft).master?.rev, 1, "a draft was never published")
    }

    // MARK: Revisions live on the server are the floor (alpha 14)

    /// A config.json as an earlier publish (say alpha 12, from a Keychain this Mac no longer has) left it.
    private func placeLiveConfig(master: Any, profiles: [(String, Any)], open: Bool = false, in folder: URL? = nil) throws {
        let dir = (folder ?? server).appending(path: "ANNATOMAS")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let config: [String: Any] = [
            "contract_version": 1,
            "master": ["enabled": true, "open": open, "credential_rev": master, "pin_hash": "$2y$10$someoneelsesmasterhash"],
            "profiles": profiles.map { ["id": $0.0, "name": $0.0, "credential_rev": $0.1, "pin_hash": "$2y$10$old-\($0.0)"] },
        ]
        try JSONSerialization.data(withJSONObject: config).write(to: dir.appending(path: "config.json"))
    }

    private func revs() throws -> (master: Int?, profiles: [Int?]) {
        let config = try json("ANNATOMAS/config.json")
        return ((config["master"] as? [String: Any])?["credential_rev"] as? Int,
                (config["profiles"] as? [[String: Any]] ?? []).map { $0["credential_rev"] as? Int })
    }

    func testAMissedKeychainEntryNeverRepublishesARevisionAtOrBelowTheLiveOne() async throws {
        let g = try gallery()
        g.state = .dev
        try placeLiveConfig(master: 3, profiles: [("anna", 5), ("tomas", 1), ("gone", 9)])
        // The Keychain entry is missed (folder moved, item lost, another Mac): every entry is made new, at 1 or 2.
        credentials = CredentialStore(keys: KeyStore.memory().store, legacyFile: nil)
        let job = await publish(g)
        XCTAssertEqual(job.phase, .done(nil))
        let first = try revs()
        XCTAssertEqual(first.master, 4, "above the live 3, not the sidecar guess of 2")
        XCTAssertEqual(first.profiles, [6, 2], "anna above 5; tomas level with 1 but a new PIN hash, so above it too")
        XCTAssertEqual(g.publishedMasterRev, 4)

        _ = await publish(g)
        let again = try revs()
        XCTAssertEqual(again.master, 4, "republishing what is live raises nothing")
        XCTAssertEqual(again.profiles, [6, 2])
    }

    func testClosingAfterAMissedEntryStillBumpsAboveTheLiveRevision() async throws {
        let g = try gallery()
        try placeLiveConfig(master: 1, profiles: [], open: true)
        credentials = CredentialStore(keys: KeyStore.memory().store, legacyFile: nil)
        g.master.pin = ""
        g.master.enabled = false
        _ = await publish(g)
        XCTAssertEqual(try revs().master, 2, "live was open at 1; publishing it closed at 1 would keep those sessions")
    }

    func testAConfigOnTheServerThatCannotBeReadStopsThePublish() async throws {
        let g = try gallery()
        for bad in ["not json", "[]", #"{"master":{"credential_rev":true}}"#, #"{"master":{"credential_rev":1.5}}"#,
                    #"{"master":{"credential_rev":0}}"#, #"{"master":{"credential_rev":9223372036854775807}}"#, #"{"master":{}}"#,
                    #"{"profiles":[{"id":"anna"}]}"#, #"{"profiles":[{"credential_rev":2}]}"#, #"{"profiles":{"anna":2}}"#, ""] {
            let dir = server.appending(path: "ANNATOMAS")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data(bad.utf8).write(to: dir.appending(path: "config.json"))
            let job = await publish(g)
            guard case let .failed(message) = job.phase else { XCTFail("\(bad): \(job.phase)"); continue }
            XCTAssertTrue(message.contains("config.json on the server could not be read"), bad)
            XCTAssertEqual(try String(contentsOf: dir.appending(path: "config.json"), encoding: .utf8), bad, "left as it was")
            XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appending(path: "manifest.json").path), "\(bad): nothing uploaded")
        }
        XCTAssertNil(try PublishPlan.liveConfig(nil), "no file: a first publish")
        XCTAssertNotNil(try PublishPlan.liveConfig(Data(#"{"master":{"credential_rev":2147483647},"profiles":[]}"#.utf8)))
    }

    /// Hands everything to a local folder, then fails, as an rsync pass after config.json can.
    private struct FailingAfterConfig: PublishTarget {
        let inner: LocalFolderTarget
        var environment: PublishEnvironment { inner.environment }
        func link(slug: String) -> URL? { nil }
        func engine() async throws -> EngineInfo { try await inner.engine() }
        func liveConfig(code: String) async throws -> Data? { try await inner.liveConfig(code: code) }
        func upload(_ folder: URL, code: String, step: @escaping (String) -> Void) async throws {
            try await inner.upload(folder, code: code, step: step)
            throw PublishFailure(message: "Removing images no longer published failed")
        }
        func confirmApartFromLive(code: String) async throws {}
    }

    func testThePublishRecordIsWrittenBeforeTheUploadSoAFailureCannotLeaveTheServerAhead() async throws {
        let g = try gallery()
        g.master.open = true
        credentials.store(g)
        _ = await publish(g)
        XCTAssertEqual(try revs().master, 1)
        g.master.open = false
        let job = await publish(g, target: FailingAfterConfig(inner: LocalFolderTarget(root: server)))
        XCTAssertEqual(job.phase, .failed("Removing images no longer published failed"))
        XCTAssertEqual(try revs().master, 2, "config.json went up before the failure")
        XCTAssertEqual(Gallery.masterRev(in: try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: finals.appending(path: "gallery.json"))) as? [String: Any])).rev,
                       2, "and the sidecar on disk already says so")
    }

    func testAnInvalidPublishRecordIsRefusedNeverTrusted() async throws {
        let g = try gallery()
        g.save()
        let sidecarURL = finals.appending(path: "gallery.json")
        for bad: Any in [Int64.max, 0, -3, 2147483648, 2.5, "3", true] {
            var sidecar = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: sidecarURL)) as? [String: Any])
            sidecar["publish"] = ["state": "dev", "master_rev": bad]
            try JSONSerialization.data(withJSONObject: sidecar).write(to: sidecarURL)
            let read = Gallery(folder: finals)
            XCTAssertNil(read.publishedMasterRev, "\(bad)")
            XCTAssertNotNil(read.masterRevProblem, "\(bad)")
            XCTAssertThrowsError(try PublishPlan.check(read), "\(bad)")
            let job = await publish(g)
            guard case let .failed(message) = job.phase else { XCTFail("\(bad): \(job.phase)"); continue }
            XCTAssertTrue(message.contains("publish.master_rev"), "\(bad): \(message)")
        }
        XCTAssertEqual(CredentialStore.after(Int.max), Int.max, "never overflows")
        XCTAssertEqual(Gallery.masterRev(in: ["publish": ["master_rev": 2147483647]]).rev, 2147483647)
    }

    func testThePublishRecordIsReadAgainFromDiskBeforePublishing() async throws {
        let g = try gallery()
        g.save()
        XCTAssertNil(g.publishedMasterRev)
        // Another Mac published this gallery (to a server this test can't see) and recorded master revision 7.
        var sidecar = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: finals.appending(path: "gallery.json"))) as? [String: Any])
        sidecar["publish"] = ["state": "dev", "master_rev": 7]
        try JSONSerialization.data(withJSONObject: sidecar).write(to: finals.appending(path: "gallery.json"))
        credentials = CredentialStore(keys: KeyStore.memory().store, legacyFile: nil)
        _ = await publish(g)
        XCTAssertEqual(try revs().master, 8, "above the record on disk, not the stale one in memory")
    }

    func testLiveNeedsItsOwnConfirmation() async throws {
        let g = try gallery()
        let refused = await publish(g, .live)
        XCTAssertEqual(refused.phase, .failed("Publishing LIVE needs its own confirmation first."))
        XCTAssertFalse(FileManager.default.fileExists(atPath: server.appending(path: "ANNATOMAS").path))
        XCTAssertEqual(g.state, .draft)

        let confirmed = await publish(g, .live, confirmedLive: true)
        XCTAssertEqual(confirmed.phase, .done(nil))
        XCTAssertEqual(g.state, .live)

        let wrongTarget = await publish(g, .dev, target: LocalFolderTarget(root: server, environment: .live))
        XCTAssertEqual(wrongTarget.phase, .failed("The target is LIVE, not DEV."))
    }

    func testAKeychainProblemStopsPublishing() async throws {
        let g = try gallery()
        credentials = CredentialStore(keys: KeyStore.memory([CredentialStore.account: "{broken"]).store, legacyFile: nil)
        let job = await publish(g)
        XCTAssertEqual(job.phase, .failed(CredentialStore.Problem.unreadable.message))
        XCTAssertFalse(FileManager.default.fileExists(atPath: server.appending(path: "ANNATOMAS").path))
    }

    func testTheEnginesOwnReservedListIsObeyed() async throws {
        let g = try gallery()
        let job = await publish(g, target: LocalFolderTarget(root: server, reservedSlugs: ["anna-tomas"]))
        guard case let .failed(message) = job.phase else { return XCTFail("\(job.phase)") }
        XCTAssertTrue(message.contains("reserved by the gallery engine"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: server.appending(path: "ANNATOMAS").path))
        g.profiles[0].pin = String(repeating: "9", count: 73)
        XCTAssertThrowsError(try PublishPlan.check(g)) { XCTAssertTrue($0.localizedDescription.contains("longer than 72 bytes")) }
    }

    func testAnEngineOnAnotherContractGetsNothing() async throws {
        let g = try gallery()
        let job = await publish(g, target: LocalFolderTarget(root: server, contract: 2...3))
        guard case let .failed(message) = job.phase else { return XCTFail("\(job.phase)") }
        XCTAssertTrue(message.contains("accepts contract 2 to 3"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: server.appending(path: "ANNATOMAS").path))
    }

    func testAPhotoThatCannotBeMadeStopsTheUpload() async throws {
        let g = try gallery()
        try Data("not a jpeg".utf8).write(to: finals.appending(path: "Ceremony/IMG_0001.jpg"))
        let job = await publish(g)
        XCTAssertEqual(job.phase, .failed("1 of 3 photos could not be made, so nothing was uploaded."))
        XCTAssertEqual(job.failures.map(\.0), ["Ceremony/IMG_0001.jpg"])
        XCTAssertEqual(job.status["Ceremony/IMG_0002.jpg"], .made)
        XCTAssertFalse(FileManager.default.fileExists(atPath: server.appending(path: "ANNATOMAS").path))
    }

    func testChecksRefuseWhatTheEngineCouldNotServe() throws {
        let g = try gallery()
        g.profiles[1].pin = "222222"
        XCTAssertThrowsError(try PublishPlan.check(g)) {
            XCTAssertEqual($0.localizedDescription, "Anna and Tomás have the same PIN; each needs its own.")
            XCTAssertFalse($0.localizedDescription.contains("222222"), "the PIN itself is never shown")
        }
        g.profiles[1].pin = "111111"
        XCTAssertThrowsError(try PublishPlan.check(g)) { XCTAssertEqual($0.localizedDescription, "Tomás and the Master PIN have the same PIN; each needs its own.") }
        g.profiles[1].pin = ""
        XCTAssertThrowsError(try PublishPlan.check(g)) { XCTAssertTrue($0.localizedDescription.contains("neither a PIN nor a link")) }
        g.profiles[1].pin = "333333"
        g.proofCode = "../X"
        XCTAssertThrowsError(try PublishPlan.check(g))
        g.proofCode = "ANNATOMAS"
        XCTAssertNoThrow(try PublishPlan.check(g))
    }

    func testSlugsAreASCIIOnly() {
        XCTAssertEqual(Gallery.slugify("Łódź Café"), "lodz-cafe")
        XCTAssertEqual(Gallery.slugify("Straße"), "strasse")
        XCTAssertEqual(Gallery.slugify("日本"), "ri-ben")
        XCTAssertEqual(Gallery.slugify("Ærø — 2026!"), "aero-2026")
        XCTAssertEqual(Gallery.slugify("—"), "")
        XCTAssertEqual(Gallery.uniqueSlug(for: "—", taken: [], fallback: "photo"), "photo")
        for text in ["Łódź Café", "日本", "a__b", "-x-", "Ελλάδα", "🙂 smile"] {
            let slug = Gallery.slugify(text)
            XCTAssertTrue(slug.isEmpty || Gallery.isSlug(slug), "\(text) gave \(slug)")
        }
    }

    func testReservedAndMalformedSlugsAreRefused() throws {
        let g = try gallery()
        for bad in ["press", "test", "editorial", "engine", "favourites", "route"] {
            g.slug = bad
            XCTAssertThrowsError(try PublishPlan.check(g)) { XCTAssertTrue($0.localizedDescription.contains("already used by the gallery engine")) }
        }
        for bad in ["Anna", "a--b", "-a", "a-", "café", ""] {
            g.slug = bad
            XCTAssertThrowsError(try PublishPlan.check(g), bad)
        }
        g.slug = "anna-tomas"
        XCTAssertNoThrow(try PublishPlan.check(g))
    }

    func testFolderSetsNeverTakeAGeneratedKey() throws {
        for path in ["loose.jpg", "All/a.jpg", "Consent/b.jpg", "consent!/c.jpg", "日本/d.jpg"] {
            let url = finals.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([0xFF, 0xD8, 0xFF]).write(to: url)
        }
        let g = Gallery(folder: finals)
        g.consent = true
        let items = PublishPlan.items(of: g)
        let keys = PublishPlan.sets(of: g, items: items).map(\.key)
        XCTAssertEqual(keys, ["all", "all-2", "consent-2", "consent-3", "ri-ben"])
        let images = Dictionary(uniqueKeysWithValues: items.map { ($0.name, PublishPlan.Image(aspect: 1, widths: [800])) })
        let manifestKeys = (PublishPlan.manifest(gallery: g, items: items, images: images)["sets"] as? [[String: Any]])?.compactMap { $0["key"] as? String }
        XCTAssertEqual(manifestKeys, keys + ["consent"])
        XCTAssertEqual(Set(manifestKeys ?? []).count, manifestKeys?.count, "every key once")
    }

    func testNamesComeFromPathsAndStayUnique() {
        let names = PublishPlan.names(for: ["IMG_1.jpg", "IMG_1.png", "Day One/Café 2.HEIC", "_.jpg"])
        XCTAssertEqual(names["IMG_1.jpg"], "img-1")
        XCTAssertEqual(names["IMG_1.png"], "img-1-2")
        XCTAssertEqual(names["Day One/Café 2.HEIC"], "day-one-cafe-2")
        XCTAssertEqual(names["_.jpg"], "photo")
        for name in names.values { XCTAssertNotNil(name.range(of: "^[a-z0-9]+(-[a-z0-9]+)*$", options: .regularExpression)) }
    }
}

// MARK: rsync over SSH, with a stand-in for rsync and ssh

final class RsyncTargetTests: XCTestCase {
    private let server: WebServer = {
        var s = WebServer(host: "gallery.example.com", user: "photos", port: 2222, keyPath: "/Keys/my key", siteAddress: "gallery.example.com")
        s.devPath = "public_html/dev/proofs"
        s.devAddress = "dev.example.com"
        return s
    }()

    private final class Calls: @unchecked Sendable {
        var all: [(String, [String])] = []
    }

    private func target(failing: Int? = nil, version: String = #"{"engine":"1.0.0","contract":{"min":1,"max":1}}"#) -> (RsyncTarget, Calls) {
        let calls = Calls()
        var t = try! XCTUnwrap(server.target(.dev).get() as? RsyncTarget)
        t.runner = { executable, arguments in
            calls.all.append((executable, arguments))
            if calls.all.count == failing { return .init(status: 255, stderr: "Permission denied (publickey).") }
            return .init(status: 0, stdout: executable.hasSuffix("ssh") ? version : "")
        }
        return (t, calls)
    }

    func testPassesAddFirstAndDeleteOnlyInsideImgAndFull() async throws {
        let (t, calls) = target()
        try await t.upload(URL(fileURLWithPath: "/stage/upload"), code: "ANNATOMAS") { _ in }
        let passes = calls.all.map(\.1)
        XCTAssertEqual(passes.count, 4)
        XCTAssertTrue(passes[0].contains("--exclude=/config.json") && passes[0].contains("--exclude=/manifest.json"), "images before the manifest")
        XCTAssertEqual(Array(passes[1].suffix(3)), ["/stage/upload/config.json", "/stage/upload/manifest.json",
                                                   "photos@gallery.example.com:public_html/dev/proofs/ANNATOMAS/"])
        for (index, pass) in passes.enumerated() where pass.contains("--delete") {
            XCTAssertTrue(index >= 2)
            XCTAssertTrue(pass.last!.hasSuffix("/ANNATOMAS/img/") || pass.last!.hasSuffix("/ANNATOMAS/full/"), "never --delete at <CODE>/")
        }
        XCTAssertEqual(passes.filter { $0.contains("--delete") }.count, 2)
        for pass in passes {
            XCTAssertTrue(pass.contains("--chmod=Du=rwx,Dgo=rx,Fu=rw,Fgo=r"), "the engine must be able to write inside <CODE>/ and read every file")
        }
        XCTAssertFalse(passes.joined().contains("--delete-excluded"))
        let shell = try XCTUnwrap(passes[0].firstIndex(of: "-e").map { passes[0][$0 + 1] })
        XCTAssertTrue(shell.contains("BatchMode=yes") && shell.contains("ControlMaster=auto") && shell.contains("'/Keys/my key'"))
        XCTAssertEqual(t.link(slug: "anna-tomas"), URL(string: "https://dev.example.com/proofs/anna-tomas/"))
    }

    func testTheFirstFailureStopsWithNoRetry() async {
        let (t, calls) = target(failing: 1)
        do {
            try await t.upload(URL(fileURLWithPath: "/stage/upload"), code: "ANNATOMAS") { _ in }
            XCTFail("should have failed")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("not retried"))
        }
        XCTAssertEqual(calls.all.count, 1)
    }

    func testANoisyChildNeverStallsOnAFullPipe() async {
        // About 1 MB on each pipe, far past a pipe's 64 KB; read only at the end, this would hang until the timeout.
        let script = "head -c 1000000 /dev/zero | tr '\\0' a; head -c 1000000 /dev/zero | tr '\\0' b >&2"
        let started = Date()
        let output = await ConnectionTest.process("/bin/sh", ["-c", script], timeout: 20)
        XCTAssertEqual(output.status, 0)
        XCTAssertEqual(output.stdout, String(repeating: "a", count: 1_000_000))
        XCTAssertEqual(output.stderr.count, 1_000_000)
        XCTAssertLessThan(Date().timeIntervalSince(started), 10)
    }

    func testEngineVersionIsAskedOverSSH() async throws {
        let (t, calls) = target()
        let info = try await t.engine()
        XCTAssertEqual(info, EngineInfo(contract: 1...1, reservedSlugs: nil), "an engine without the list")
        XCTAssertEqual(calls.all.first?.0, "/usr/bin/ssh")
        XCTAssertEqual(calls.all.first?.1.last, "cd && php -d log_errors=0 public_html/dev/proofs/bin/version.php",
                       "PHP runs from home, never the docroot, with no error_log written")
        let (old, _) = target(version: "Could not open input file")
        do { _ = try await old.engine(); XCTFail("an engine with no version must be refused") } catch {}
        let (listing, _) = target(version: #"{"engine":"1.0.0-alpha.3","contract":{"min":1,"max":1},"reserved_slugs":["press","anna-tomas"]}"#)
        let listed = try await listing.engine()
        XCTAssertEqual(listed.reservedSlugs, ["press", "anna-tomas"])
    }

    func testTheLiveConfigIsReadOverTheSameSSHLoginReadOnly() async throws {
        func reading(_ output: ConnectionTest.Output) -> (RsyncTarget, Calls) {
            let calls = Calls()
            var t = try! XCTUnwrap(server.target(.dev).get() as? RsyncTarget)
            t.runner = { executable, arguments in
                calls.all.append((executable, arguments))
                return output
            }
            return (t, calls)
        }
        let (present, calls) = reading(.init(status: 0, stdout: #"{"master":{"credential_rev":3}}"#))
        let data = try await present.liveConfig(code: "ANNATOMAS")
        XCTAssertEqual(data.map { String(decoding: $0, as: UTF8.self) }, #"{"master":{"credential_rev":3}}"#)
        XCTAssertEqual(calls.all.count, 1, "one ssh call, nothing else")
        XCTAssertEqual(calls.all.first?.0, "/usr/bin/ssh")
        let arguments = try XCTUnwrap(calls.all.first?.1)
        XCTAssertTrue(arguments.contains("ControlMaster=auto") && arguments.contains("BatchMode=yes"), "the shared login, never a prompt")
        XCTAssertEqual(arguments.last, "cd && if [ -e public_html/dev/proofs/ANNATOMAS/config.json ] || [ -L public_html/dev/proofs/ANNATOMAS/config.json ];"
                       + " then cat -- public_html/dev/proofs/ANNATOMAS/config.json; else exit 44; fi")
        for word in ["rm", "mv", ">", "rsync", "php"] {
            XCTAssertFalse(arguments.last!.split(separator: " ").contains { $0 == word }, "read-only: no \(word)")
        }

        let (absent, _) = reading(.init(status: 44))
        let none = try await absent.liveConfig(code: "ANNATOMAS")
        XCTAssertNil(none, "nothing there: a first publish")
        for failure in [ConnectionTest.Output(status: 255, stderr: "Permission denied (publickey)."), .init(status: 1, stderr: "cat: Permission denied")] {
            let (broken, _) = reading(failure)
            do { _ = try await broken.liveConfig(code: "ANNATOMAS"); XCTFail("status \(failure.status) must never count as no file") }
            catch { XCTAssertTrue(error.localizedDescription.contains("Nothing was uploaded")) }
        }
        let (unsafe, unsafeCalls) = reading(.init(status: 0))
        do { _ = try await unsafe.liveConfig(code: "ANNA;rm"); XCTFail("an unsafe code is refused") } catch {}
        XCTAssertTrue(unsafeCalls.all.isEmpty, "refused before anything is sent")
    }

    func testDevNeverGoesToTheLiveFolder() throws {
        var s = server
        s.livePath = "~/public_html/dev/proofs/"
        for environment in PublishEnvironment.allCases {
            XCTAssertThrowsError(try s.target(environment).get()) { XCTAssertTrue($0.localizedDescription.contains("same folder on gallery.example.com")) }
        }
        s.livePath = "public_html/Dev/proofs"
        XCTAssertNoThrow(try s.target(.dev).get(), "a Linux server tells case apart")

        let local = FileManager.default.testTemporaryDirectory.appending(path: "LightTableDevLive-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: local) }
        var mac = WebServer()
        mac.devPath = local.path + "/Proofs"
        mac.livePath = local.path + "/proofs//"
        let caseSensitive = try local.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames ?? false
        XCTAssertEqual(mac.devAndLiveAreOneFolder, !caseSensitive, "on this Mac, as the volume compares names")
        mac.livePath = local.path + "/live"
        XCTAssertFalse(mac.devAndLiveAreOneFolder)
    }

    func testUnsafePathsAndMissingSettingsAreRefused() {
        var s = server
        s.devPath = "public_html/proofs; rm -rf ~"
        XCTAssertNotNil((try? s.target(.dev).get() as? RsyncTarget)?.problem(code: "ANNATOMAS"))
        XCTAssertNil((try? server.target(.dev).get() as? RsyncTarget)?.problem(code: "ANNATOMAS"))
        XCTAssertNotNil((try? server.target(.dev).get() as? RsyncTarget)?.problem(code: "../x"))
        XCTAssertThrowsError(try server.target(.live).get(), "no LIVE folder set")
        var local = WebServer()
        local.devPath = "/tmp/somewhere"
        XCTAssertTrue((try? local.target(.dev).get()) is LocalFolderTarget, "no host: DEV is a folder on this Mac")
    }
}
