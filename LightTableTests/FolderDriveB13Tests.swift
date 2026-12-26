//
//  FolderDriveB13Tests.swift
//  LightTableTests
//
//  B13: the Add sheet names the drive each chosen folder is on: iCloud Drive, the internal drive, an external drive by
//  its name, or offline when the folder can't be found (with the drive's name when the path names one).
//

import Foundation
import XCTest

final class FolderDriveB13Tests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!

    override func setUpWithError() throws {
        root = fm.testTemporaryDirectory.appending(path: "LightTableFolderDriveB13/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    func testAFolderOnTheStartupDiskIsInternal() {
        XCTAssertEqual(FolderDrive.of(root, home: root), .internalDrive)
        XCTAssertEqual(FolderDrive.of(URL(fileURLWithPath: "/System"), home: root), .internalDrive)
    }

    func testAFolderInICloudDriveIsICloud() throws {
        let home = root.appending(path: "home", directoryHint: .isDirectory)
        let cloud = home.appending(path: "Library/Mobile Documents/com~apple~CloudDocs/Photos/Finals", directoryHint: .isDirectory)
        try fm.createDirectory(at: cloud, withIntermediateDirectories: true)
        XCTAssertEqual(FolderDrive.of(cloud, home: home), .iCloud)
    }

    func testAMissingFolderIsOfflineWithItsDrivesName() {
        XCTAssertEqual(FolderDrive.of(URL(fileURLWithPath: "/Volumes/LTB13 No Such Drive/Photos/Originals"), home: root), .offline("LTB13 No Such Drive"))
        XCTAssertEqual(FolderDrive.of(root.appending(path: "gone"), home: root), .offline(nil))
    }

    func testTheWords() {
        XCTAssertEqual(FolderDrive.internalDrive.label, FolderDriveWords.internalDrive)
        XCTAssertEqual(FolderDrive.iCloud.label, FolderDriveWords.iCloud)
        XCTAssertEqual(FolderDrive.external("Backup Drive").label, "Backup Drive")
        XCTAssertEqual(FolderDrive.offline("Backup Drive").label, FolderDriveWords.offline("Backup Drive"))
        XCTAssertEqual(FolderDrive.offline(nil).label, FolderDriveWords.offline(nil))
        for text in FolderDriveWords.all {
            for banned in ["project", "shoot", "session", "import", "catalog", "draft", "—"] {
                XCTAssertFalse(text.lowercased().contains(banned), "\(text): \(banned)")
            }
        }
    }
}
