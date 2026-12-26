//
//  ArtemisCollageClientToolsTests.swift
//  LightTableTests
//
//  TOOLS2 group 4: make_collage, list_clients and create_client through the registry, on fake photoshoots whose finals are
//  plain colours drawn here, in this run's own temporary folder. Nothing is deleted.
//

import CollageKit
import ImageIO
import XCTest

@MainActor
final class ArtemisCollageClientToolsTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        let real = realpath(fm.testTemporaryDirectory.path, nil)!
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            .appending(path: "LightTableCollageClient/\(UUID().uuidString)", directoryHint: .isDirectory)
        for folder in ["Photography/Fixture Studio", "Bench", "Clients"] {
            try fm.createDirectory(at: root.appending(path: folder), withIntermediateDirectories: true)
        }
    }

    private func library(clientsFolder: Bool = true) -> Library {
        let registry = PersonaRegistry(folder: root.appending(path: "Settings/Registry-\(UUID().uuidString)"), keys: KeyStore.memory().store)
        var p = registry.add(name: "Fixture Studio", id: "fx-studio")
        p.finalsFolder = FolderRef(root.appending(path: "Photography/Fixture Studio"))
        p.photoDumpFolder = FolderRef(root.appending(path: "Bench"))
        if clientsFolder { p.clientsFolder = FolderRef(root.appending(path: "Clients")) }
        registry.update(p)
        return Library(persist: false, showDemo: false, personas: registry, places: StoragePlaces(folder: root.appending(path: "Settings/\(UUID().uuidString)")))
    }

    private func jpeg(red: CGFloat, green: CGFloat, blue: CGFloat) throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: 60, height: 40, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(srgbRed: red, green: green, blue: blue, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 60, height: 40))
        return try XCTUnwrap(CollageFiles.jpeg(try XCTUnwrap(context.makeImage())))
    }

    private func shoot(_ library: Library, _ name: String, _ finals: [String: Data]) throws -> Photoshoot {
        let p = try XCTUnwrap(library.personas.persona("fx-studio"))
        let record = try library.createPhotoshoot(PhotoshootPlan.make(name: name, kind: .portfolio, persona: p, client: nil, places: library.places))
        let shoot = try XCTUnwrap(library.photoshoots.first { $0.record.id == record.id })
        try fm.createDirectory(at: URL(fileURLWithPath: shoot.record.finalsPath), withIntermediateDirectories: true)
        for (file, data) in finals { try data.write(to: URL(fileURLWithPath: shoot.record.finalsPath).appending(path: file)) }
        return shoot
    }

    private func registry(_ library: Library) throws -> ToolRegistry {
        try ArtemisTools(library: library, navigator: Navigator(start: .personas), switches: ArtemisSwitches(values: ArtemisSwitches.Values())).makeRegistry()
    }

    private func ok(_ registry: ToolRegistry, _ name: String, _ a: [String: JSON]) async throws -> JSON {
        guard case let .ok(out) = try await XCTUnwrap(registry.tools[name]).run(a) else { XCTFail("\(name) asked"); return .null }
        return out
    }

    private func asks(_ registry: ToolRegistry, _ name: String, _ a: [String: JSON]) async throws -> PendingItem {
        guard case let .needsConfirmation(pending) = try await XCTUnwrap(registry.tools[name]).run(a) else { XCTFail("\(name) ran without asking"); return PendingItem(summary: "") }
        return pending
    }

    private func refused(_ registry: ToolRegistry, _ name: String, _ a: [String: JSON]) async -> String? {
        do { _ = try await registry.tools[name]!.run(a); return nil } catch let error as ToolError { return error.message } catch { return "\(error)" }
    }

    /// The pixel at a share of the picture's width and height, from its top left.
    private func pixel(_ url: URL, _ x: Double, _ y: Double) throws -> [Int] {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        var bytes = [UInt8](repeating: 0, count: 4)
        let context = try XCTUnwrap(CGContext(data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.draw(image, in: CGRect(x: -x * Double(image.width), y: -(1 - y) * Double(image.height), width: Double(image.width), height: Double(image.height)))
        return bytes.prefix(3).map(Int.init)
    }

    // MARK: make_collage

    func testAsksThenSavesTheFinalsInOrderInEachPhotoshoot() async throws {
        let library = library()
        let a = try shoot(library, "Red", ["R-1.jpg": try jpeg(red: 1, green: 0, blue: 0)])
        let b = try shoot(library, "Blue", ["B-1.jpg": try jpeg(red: 0, green: 0, blue: 1)])
        let registry = try registry(library)
        let pending = try await asks(registry, "make_collage", ["photoshoot": "Red", "finals": ["R-1", ["photoshoot": "Blue", "final": "B-1.jpg"]], "layout": "diptych-landscape",
                                                               "canvas": "1:1", "long_edge": 1000, "border": 10, "gutter": 0, "background": "#00ff00"])
        XCTAssertTrue(pending.summary.contains("Red: R-1.jpg") && pending.summary.contains("1000 by 1000") && pending.summary.contains("#00FF00"), pending.summary)
        XCTAssertEqual(Collages.list(in: a.folder) ?? [], [])
        XCTAssertEqual(library.artemisRequest?.safety.preTicked, false)
        let problem = await library.confirmArtemisRequest()
        XCTAssertNil(problem)
        let copies = [a, b].map { shoot -> [URL] in (Collages.list(in: shoot.folder) ?? []).map { Collages.folder(in: shoot.folder).appending(path: $0) } }
        XCTAssertEqual(copies.map(\.count), [1, 1])
        let made = copies[0][0]
        XCTAssertEqual(try Data(contentsOf: made), try Data(contentsOf: copies[1][0]))
        for (x, channel) in [(0.02, 1), (0.3, 0), (0.7, 2)] {
            let colour = try pixel(made, x, 0.5)
            for index in 0..<3 { XCTAssertEqual(colour[index], index == channel ? 255 : 0, accuracy: 12, "\(x): \(colour)") }
        }
        let recipe = made.deletingLastPathComponent().appending(path: made.deletingPathExtension().lastPathComponent + CollageFiles.recipeSuffix)
        let saved = try JSONDecoder().decode(CollageDocument.self, from: Data(contentsOf: recipe))
        XCTAssertEqual(saved.sources, [CollageSource(photoshoot: a.record.id, final: "R-1.jpg"), CollageSource(photoshoot: b.record.id, final: "B-1.jpg")])
        let ended = try await ok(registry, "get_request", ["id": .string(pending.id)])
        XCTAssertTrue(ended["note"]?.stringValue?.contains("Saved:") == true, "\(ended)")
    }

    func testAFinalThatCannotBeReadMakesNoCollage() async throws {
        let library = library()
        let a = try shoot(library, "Red", ["R-1.jpg": try jpeg(red: 1, green: 0, blue: 0), "R-2.jpg": Data("not a picture".utf8)])
        let registry = try registry(library)
        _ = try await asks(registry, "make_collage", ["photoshoot": "Red", "finals": ["R-1", "R-2"]])
        let broken = await library.confirmArtemisRequest()
        XCTAssertTrue(broken?.contains("R-2.jpg") == true, broken ?? "")
        _ = try await asks(registry, "make_collage", ["photoshoot": "Red", "finals": ["R-1", "R-1"]])
        try fm.moveItem(atPath: a.record.finalsPath + "/R-1.jpg", toPath: root.path + "/moved.jpg")
        let gone = await library.confirmArtemisRequest()
        XCTAssertTrue(gone?.contains("not in its Finals folder") == true, gone ?? "")
        XCTAssertEqual(Collages.list(in: a.folder) ?? [], [])
    }

    func testCollagesAskedWronglyAreRefused() async throws {
        let library = library()
        _ = try shoot(library, "Red", ["R-1.jpg": try jpeg(red: 1, green: 0, blue: 0), "R-2.png": Data([1])])
        let registry = try registry(library)
        let bad: [[String: JSON]] = [["finals": ["R-1"]], ["finals": ["R-1", "R-1"], "layout": "grid4-square"], ["finals": ["R-1", "R-9"]], ["finals": ["R-1", "R-2"]],
                                     ["finals": ["R-1", "R-1"], "canvas": "7:5"], ["finals": ["R-1", "R-1"], "border": 11], ["finals": ["R-1", "R-1"], "background": "pink"],
                                     ["finals": ["R-1", "R-1"], "layout": "mosaic"]]
        for a in bad {
            let why = await refused(registry, "make_collage", ["photoshoot": "Red"].merging(a) { $1 })
            XCTAssertNotNil(why, "\(a)")
        }
        XCTAssertNil(library.artemisRequest)
    }

    // MARK: Clients

    func testCreatesAClientAfterDoItAndListsItWithoutItsEmail() async throws {
        let library = library(), registry = try registry(library)
        let pending = try await asks(registry, "create_client", ["name": "Anna Example", "persona": "fx-studio", "email": "anna@example.com"])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path + "/Clients"), [])
        XCTAssertEqual(library.artemisRequest?.safety.preTicked, false)
        let problem = await library.confirmArtemisRequest()
        XCTAssertNil(problem)
        let made = try XCTUnwrap(ClientStore.load(from: root.appending(path: "Clients")).first)
        XCTAssertEqual([made.name, made.email, made.persona, made.category.rawValue], ["Anna Example", "anna@example.com", "fx-studio", "client"])
        let ended = try await ok(registry, "get_request", ["id": .string(pending.id)])
        XCTAssertTrue(ended["note"]?.stringValue?.contains(made.id) == true, "\(ended)")

        let out = try await ok(registry, "list_clients", ["persona": "fx-studio"])
        XCTAssertEqual(out["clients"], [["id": .string(made.id), "name": "Anna Example", "persona": "fx-studio", "category": "client", "has_folder": true, "has_email": true,
                                         "galleries": 0, "photoshoots": 0]])
        XCTAssertFalse("\(out)".contains("example.com"))
        let every = try await ok(registry, "list_clients", [:])
        XCTAssertEqual(every["clients"]?.arrayValue?.count, 1)

        let again = try await ok(registry, "create_client", ["name": "ANNA example", "persona": "fx-studio"])
        XCTAssertEqual([again["created"], again["id"]], [false, .string(made.id)])
    }

    func testABuyersNameNoPersonaOrNoClientsFolderIsRefused() async throws {
        let library = library()
        let saved = await library.changeLicences(.saveBuyer(LicenceFile.Buyer(name: "Pexels", category: .freeSite)))
        XCTAssertNil(saved)
        let registry = try registry(library)
        for a: [String: JSON] in [["name": "pexels", "persona": "fx-studio"], ["name": "Anna", "persona": "nobody"], ["name": " ", "persona": "fx-studio"],
                                  ["name": "Anna", "persona": "fx-studio", "category": "friend"], ["name": "Anna", "persona": "fx-studio", "email": "anna"]] {
            let why = await refused(registry, "create_client", a)
            XCTAssertNotNil(why, "\(a)")
        }
        let without = try self.registry(self.library(clientsFolder: false))
        let none = await refused(without, "create_client", ["name": "Anna", "persona": "fx-studio"])
        XCTAssertTrue(none?.contains("no Clients folder") == true, none ?? "")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path + "/Clients"), [])
    }

    func testAClientMadeMeanwhileIsNotMadeTwice() async throws {
        let library = library(), registry = try registry(library)
        _ = try await asks(registry, "create_client", ["name": "Anna", "persona": "fx-studio"])
        _ = try library.createClient(Client(id: "anna", name: "Anna"), persona: "fx-studio", in: root.appending(path: "Clients"))
        let problem = await library.confirmArtemisRequest()
        XCTAssertTrue(problem?.contains("already") == true, problem ?? "")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path + "/Clients"), ["anna"])
    }
}
