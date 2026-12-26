//
//  CompanionsTests.swift
//  LightTableTests
//
//  RF3: the Super Denoise result travels with its RAW: copied to the Vault beside the XMPs, and moved to the Trash with
//  its RAW. Each test in its own unique temporary folder; the stand-in Trash only records, nothing is deleted.
//

import Foundation
import XCTest

final class CompanionsTests: XCTestCase {
    private var folder: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        folder = fm.testTemporaryDirectory.appending(path: "LightTableCompanionsTests/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private static func record(_ workbench: URL) -> PhotoshootRecord {
        PhotoshootRecord(id: "x", name: "Test", kind: .portfolio, persona: "p", client: nil, created: .now,
                         finalsPath: "", photoDumpPath: workbench.path, backups: [], galleries: [])
    }

    func testDerivedNamesFindsOnlyTheRawsOwnResultInAnyCase() {
        let names = ["IMG_0001.CR2", "IMG_0001.xmp", "IMG_0001.superdenoise.dng", "IMG_0002.SuperDenoise.DNG", "IMG_0001.dng"]
        XCTAssertEqual(Companions.derivedNames(of: "IMG_0001.CR2", in: names), ["IMG_0001.superdenoise.dng"])
        XCTAssertEqual(Companions.derivedNames(of: "IMG_0002.CR2", in: names), ["IMG_0002.SuperDenoise.DNG"])
        XCTAssertEqual(Companions.derivedNames(of: "IMG_0003.CR2", in: names), [])
    }

    func testTheVaultCopyListsTheResultBesideTheXMPsWithTheSameFolders() throws {
        let workbench = folder.appending(path: "Workbench", directoryHint: .isDirectory)
        let day = workbench.appending(path: "Day one", directoryHint: .isDirectory)
        try fm.createDirectory(at: day, withIntermediateDirectories: true)
        try Data("raw".utf8).write(to: day.appending(path: "IMG_0001.CR2"))
        try Data("xmp".utf8).write(to: day.appending(path: "IMG_0001.xmp"))
        try Data("dng".utf8).write(to: day.appending(path: "IMG_0001.superdenoise.dng"))
        let record = Self.record(workbench)
        let vault = folder.appending(path: "Vault", directoryHint: .isDirectory)
        let items = VaultCopy.items(record, vaultShoot: vault, catalog: false).items
        XCTAssertEqual(items.map(\.label).sorted(), ["Originals/Day one/IMG_0001.superdenoise.dng", "Originals/Day one/IMG_0001.xmp"])
        XCTAssertEqual(items.first { $0.label.hasSuffix(".dng") }?.target.path,
                       vault.appending(path: "Originals/Day one/IMG_0001.superdenoise.dng").path)
    }

    func testTheVaultCopyCountsAMissingOrStaleResultAsAChange() throws {
        let workbench = folder.appending(path: "Workbench", directoryHint: .isDirectory)
        try fm.createDirectory(at: workbench, withIntermediateDirectories: true)
        try Data("dng".utf8).write(to: workbench.appending(path: "IMG_0001.superdenoise.dng"))
        let record = Self.record(workbench)
        let vault = folder.appending(path: "Vault", directoryHint: .isDirectory)
        XCTAssertEqual(VaultCopy.changes(record, vaultShoot: vault), 1)
        let there = vault.appending(path: "Originals", directoryHint: .isDirectory)
        try fm.createDirectory(at: there, withIntermediateDirectories: true)
        try fm.copyItem(at: workbench.appending(path: "IMG_0001.superdenoise.dng"), to: there.appending(path: "IMG_0001.superdenoise.dng"))
        let source = workbench.appending(path: "IMG_0001.superdenoise.dng")
        let copy = there.appending(path: "IMG_0001.superdenoise.dng")
        try fm.setAttributes([.modificationDate: try XCTUnwrap(fm.attributesOfItem(atPath: source.path)[.modificationDate] as? Date)], ofItemAtPath: copy.path)
        XCTAssertEqual(VaultCopy.changes(record, vaultShoot: vault), 0)
    }

    func testDerivedOfFindsAFileAndNothingElse() throws {
        let raw = folder.appending(path: "IMG_0001.CR2")
        XCTAssertNil(Companions.derived(of: raw))
        let derived = SuperDenoisePaths.derived(for: raw)
        try Data("dng".utf8).write(to: derived)
        XCTAssertEqual(Companions.derived(of: raw), derived)
    }
}
