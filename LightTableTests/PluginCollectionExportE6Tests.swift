//
//  PluginCollectionExportE6Tests.swift
//  LightTableTests
//
//  E6: the Lightroom plugin's Export LightTable collection to Finals also exports any other collection selected in
//  Lightroom's Collections panel, into a folder chosen each time (the picker opens on the last-sent photoshoot's
//  Finals folder). The plugin's Lua runs with the stock `lua` (never Lightroom); the Lightroom calls are checked as
//  text, each with a VERIFY note for the hand check.
//

import XCTest

final class PluginCollectionExportE6Tests: XCTestCase {
    private let fm = FileManager.default
    private let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    private var plugin: URL { repo.appending(path: "tools/lightroom/LightTable.lrdevplugin", directoryHint: .isDirectory) }

    private func lua(_ script: String) throws -> String {
        let path = "/opt/homebrew/bin/lua"
        guard fm.isExecutableFile(atPath: path) else { throw XCTSkip("lua is not installed") }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["-", plugin.path]
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = output
        try process.run()
        input.fileHandleForWriting.write(Data(("package.path = arg[1] .. '/?.lua;' .. package.path\n" + script).utf8))
        try input.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertEqual(process.terminationStatus, 0, text)
        return text
    }

    func testTheSelectedSourceDecidesWhichCollectionIsExported() throws {
        let out = try lua("""
            local Finals = require 'Finals'
            local function show(sources, handoffId)
              local which, detail = Finals.source(sources, handoffId)
              print(tostring(which), tostring(detail))
            end
            local handoff = { kind = 'collection', id = 7 }
            local other = { kind = 'collection', id = 9 }
            show({ handoff }, 7)
            show({ other }, 7)
            show({ other }, nil)
            show({}, 7)
            show({ { kind = 'other' } }, 7)
            show({ { kind = 'other' }, { kind = 'other' } }, 7)
            show({ { kind = 'smart' } }, 7)
            show({ { kind = 'set' } }, 7)
            show({ handoff, other }, 7)
            show({ { kind = 'other' }, other }, 7)
            """)
        XCTAssertEqual(out, """
            handoff\t1
            other\t1
            other\t1
            handoff\tnil
            handoff\tnil
            handoff\tnil
            nil\tA smart collection can't be exported from here: select a collection. Nothing was exported.
            nil\tA collection set can't be exported from here: select one collection in it. Nothing was exported.
            nil\tSeveral collections are selected: select one. Nothing was exported.
            other\t2

            """)
    }

    func testAnotherCollectionGoesThroughAFolderPickerAndTheSameExport() throws {
        let export = try String(contentsOf: plugin.appending(path: "ExportToFinals.lua"), encoding: .utf8)
        for needed in ["catalog:getActiveSources()", "Finals.source(", "isSmartCollection()", "localIdentifier",
                       "LrDialogs.runOpenPanel(", "canChooseDirectories = true", "canChooseFiles = false",
                       "allowsMultipleSelection = false", "initialDirectory =",
                       // The same export for both: one function, the same settings and no-overwrite rules.
                       "local function exportInto(collection, finals)", "LR_collisionHandling = 'rename'",
                       "Finals.place(pathOrMessage, temporary, finals)", "Handoff.catalogProblem(handoff, catalog:getPath())"] {
            XCTAssertTrue(export.contains(needed), needed)
        }
        XCTAssertEqual(export.components(separatedBy: "LrExportSession({").count, 2, "one export session for every collection")
        XCTAssertFalse(export.contains("'overwrite'"))
        XCTAssertFalse(export.contains("withWriteAccessDo"), "exporting changes nothing in Lightroom's records")
        let lines = export.components(separatedBy: "\n")
        for call in ["getActiveSources", "isSmartCollection", "runOpenPanel", ":type()"] {
            var found = false
            for (at, line) in lines.enumerated() where line.contains(call) && !line.trimmingCharacters(in: .whitespaces).hasPrefix("--") {
                found = true
                XCTAssertTrue(lines[max(0, at - 4)..<at].contains { $0.contains("-- VERIFY:") }, "\(call) has a VERIFY note above it")
            }
            XCTAssertTrue(found, call)
        }
        for text in [export, try String(contentsOf: plugin.appending(path: "Finals.lua"), encoding: .utf8)] {
            XCTAssertFalse(text.lowercased().contains("catalogue"), "LightTable's word rules")
        }
    }
}
