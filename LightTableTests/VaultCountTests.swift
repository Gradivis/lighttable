//
//  VaultCountTests.swift
//  LightTableTests
//
//  VAULT-COUNT: Send Finals to Vault copies every file in Finals, a final's -bw copy and
//  other alternates included, so the count shown beside it is of files ("126 files (63 photos)"), never of photos only.
//  A temporary Finals folder only; nothing is deleted here.
//

import XCTest

final class VaultCountTests: XCTestCase {
    private let fm = FileManager.default
    private var finals: URL!

    /// Three photos, each a colour final and its -bw copy, one also a warm alternate: seven files. A dot file and the
    /// gallery's sidecar are not finals.
    override func setUpWithError() throws {
        finals = fm.testTemporaryDirectory.appending(path: "LightTableVaultCount/\(UUID().uuidString)/Finals", directoryHint: .isDirectory)
        try fm.createDirectory(at: finals, withIntermediateDirectories: true)
        let names = ["Juniper-IMG_0001.png", "Juniper-IMG_0001-bw.png", "Juniper-IMG_0001-warm.png",
                     "Juniper-IMG_0002.png", "Juniper-IMG_0002-bw.png", "Juniper-IMG_0003.png", "Juniper-IMG_0003-bw.png",
                     ".DS_Store", Gallery.sidecarName]
        for name in names { try Data(name.utf8).write(to: finals.appending(path: name)) }
    }

    private var record: PhotoshootRecord { PhotoshootRecord(json: ["id": "vault-count", "name": "Juniper", "finalsPath": finals.path]) }

    /// What the matching finds for the folder above: every file matched, three photos.
    private var matching: FinalsMatching {
        var matched: [String: String] = [:]
        for name in VaultCopy.finalsFiles(record).map({ ($0.label as NSString).lastPathComponent }) {
            let stem = ["IMG_0001", "IMG_0002", "IMG_0003"].first { name.contains($0) }!
            matched[name] = "2026-12-01/\(stem).CR2"
        }
        return FinalsMatching(matched: matched, updated: .now)
    }

    func testTheSendSheetCountsEveryFileTheCopyTakesWithThePhotosBeside() throws {
        let files = VaultCopy.finalsFiles(record)
        XCTAssertEqual(files.count, 7, "colour, -bw and the alternate each count; the dot file and the sidecar do not")
        let copied = VaultCopy.items(record, vaultShoot: finals.deletingLastPathComponent().appending(path: "Vault"), catalog: false).items
        XCTAssertEqual(copied.map(\.label), files.map(\.label), "the count is exactly what the copy takes")
        XCTAssertEqual(matching.photosExported, 3)

        XCTAssertEqual(VaultCopyWords.confirmation(matching, files: files.count), ["Finals to send: 7 files (3 photos)", "3 originals, 3 exported"])
        XCTAssertEqual(VaultCopyWords.confirmation(matching, files: nil), ["3 originals, 3 exported"], "no count while not known")
        XCTAssertEqual(VaultCopyWords.finalsCount(126, photos: 63), "126 files (63 photos)")
        XCTAssertEqual(VaultCopyWords.finalsCount(3, photos: 3), "3 files", "photos only when they differ")
        XCTAssertEqual(VaultCopyWords.finalsCount(1, photos: nil), "1 file")
        XCTAssertEqual(VaultCopyWords.finalsCount(2, photos: 1), "2 files (1 photo)")
        XCTAssertEqual(VaultCopyWords.finalsCount(1_260, photos: 630), "\(1_260.formatted()) files (\(630.formatted()) photos)")
    }

    func testTheResultLineSaysFiles() {
        var outcome = VaultCopy.Outcome()
        outcome.copied = (1...6).map { "Finals/\($0).png" }
        outcome.replaced = ["Finals/7.png"]
        XCTAssertTrue(outcome.line.hasPrefix("Copied 7 files to the Photography Vault; 1 replaced"), outcome.line)
        outcome.copied = []
        XCTAssertTrue(outcome.line.hasPrefix("Copied 1 file to the Photography Vault;"), outcome.line)
        outcome.replaced = []
        outcome.unchanged = 7
        XCTAssertEqual(outcome.line, "Nothing new to copy to the Photography Vault; 7 unchanged.")
    }

    func testTheWordsKeepTheHouseRules() {
        let words = VaultCopyWords.confirmation(matching, files: 7) + [VaultCopyWords.finalsCount(126, photos: 63)]
        for text in words {
            for banned in ["shoot", "import", "working copy", "the card's copy"] {
                XCTAssertNil(text.range(of: "\\b\(banned)\\b", options: [.regularExpression, .caseInsensitive]), "\(banned) in \(text)")
            }
        }
    }
}
