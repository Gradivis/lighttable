//
//  DormantBridgeTests.swift
//  LightTableTests
//
//  The assistant bridge is not part of this version. Nothing in the app creates its server, and no settings file, one
//  from an earlier version with everything switched on included, can turn it on.
//

import XCTest

@MainActor
final class DormantBridgeTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!

    override func setUpWithError() throws {
        root = fm.testTemporaryDirectory.appending(path: "db-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? fm.removeItem(at: root) }

    /// A settings folder as an earlier version left it, with every assistant switch on.
    private func settingsWithTheAssistantOn() throws -> (store: PreferencesStore, file: URL, bytes: Data) {
        let file = root.appending(path: PreferencesStore.fileName)
        var settings: [String: Any] = ["version": 1, "migratedFromDefaults": true]
        for key in SetupRules.assistantKeys { settings[key] = true }
        try JSONSerialization.data(withJSONObject: settings, options: .sortedKeys).write(to: file)
        return (PreferencesStore(folder: root), file, try Data(contentsOf: file))
    }

    func testNoSettingTurnsTheBridgeOnAndTheFileIsLeftAsItWas() throws {
        let (store, file, bytes) = try settingsWithTheAssistantOn()
        XCTAssertEqual(store.bool(ArtemisSwitches.enabledKey), true, "positive control: the file does say on")
        let switches = ArtemisSwitches(preferences: store)
        XCTAssertFalse(switches.enabled || switches.devPublish || switches.ingest || switches.editExport || switches.localWorkbench)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }

    /// Only `ControlServer` opens a socket, and the app's own source never makes one.
    func testNothingInTheAppCreatesTheServerOrOpensASocket() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "LightTable")
        let walk = try XCTUnwrap(fm.enumerator(at: app, includingPropertiesForKeys: nil))
        var seen = 0
        for case let file as URL in walk where file.pathExtension == "swift" && file.lastPathComponent != "ControlServer.swift" {
            seen += 1
            let text = try String(contentsOf: file, encoding: .utf8)
            for made in ["ControlServer(", "ControlServer.init", "ArtemisTools(library", "sockaddr_un", "AF_UNIX", "AF_INET", "NWListener"] {
                XCTAssertFalse(text.contains(made), "\(file.lastPathComponent) has \(made)")
            }
        }
        XCTAssertGreaterThan(seen, 100, "the app's source was read")
    }

    /// Even a server made by hand (which the app never does) answers nothing with those settings.
    func testWithThoseSettingsEvenARunningServerRefusesEveryRequest() throws {
        let switches = ArtemisSwitches(preferences: try settingsWithTheAssistantOn().store)
        // Beside the run's own folder, whose path is too long for a Unix socket (about 100 characters). Its name starts as that
        // folder's does, so the next run clears it away (LightTestRunRoot).
        let socketURL = LightTestRunRoot.realTemp.appending(path: "\(LightTestRunRoot.prefix)\(getpid())-db/s.sock")
        let server = ControlServer(configuration: .init(socketURL: socketURL, appName: "LightTable", appVersion: "1") { switches.enabled },
                                   registry: ToolRegistry(), audit: JSONLinesAuditLog(fileURL: root.appending(path: "audit.jsonl")))
        try server.start()
        defer { server.stop() }
        let token = try String(contentsOf: server.tokenFileURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let answered = expectation(description: "answered")
        nonisolated(unsafe) var answer = ""
        Thread.detachNewThread {
            answer = Self.ask(socketURL.path, #"{"id": 1, "token": "\#(token)", "method": "verify_connection", "params": {}}"#)
            answered.fulfill()
        }
        wait(for: [answered], timeout: 10)
        XCTAssertTrue(answer.contains("switch_off"), answer)
        XCTAssertFalse(answer.contains(#""ok":true"#), answer)
    }

    nonisolated private static func ask(_ path: String, _ line: String) -> String {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(fd) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { room in for (i, byte) in path.utf8.enumerated() { room[i] = byte } }
        let joined = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard joined == 0 else { return "no connection" }
        var limit = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        _ = (line + "\n").withCString { write(fd, $0, strlen($0)) }
        var room = [UInt8](repeating: 0, count: 4096)
        let count = read(fd, &room, room.count)
        return count > 0 ? String(decoding: room[..<count], as: UTF8.self) : "no answer"
    }
}
