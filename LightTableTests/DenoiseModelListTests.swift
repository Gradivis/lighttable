import XCTest

final class DenoiseModelListTests: XCTestCase {
    /// The engine's `denoise.models.list` answer, field names as the engine writes them (LightCraft cmd/denoise.rs).
    private func answer(model: String?, models: [[String: Any]]) -> String {
        let object: [String: Any] = ["dir": "/tmp/denoise-models", "productsDir": NSNull(), "model": model ?? NSNull(),
                                     "runtime": true, "auto": false, "cacheGb": 20, "threads": NSNull(), "runOn": "auto",
                                     "models": models]
        let data = try! JSONSerialization.data(withJSONObject: object)
        return String(decoding: data, as: UTF8.self)
    }

    private func row(_ id: String, _ name: String, installed: Bool, selected: Bool = false, size: Int = 1000) -> [String: Any] {
        ["id": id, "name": name, "version": "1", "licence": ["name": "GPL-3.0", "commercial": false, "url": "", "notice": ""],
         "provenance": "", "source": "", "sizeBytes": size, "sha256": "", "tile": 256, "known": true, "downloadHost": NSNull(),
         "installed": installed, "selected": selected, "accepted": NSNull()]
    }

    func testClassicComesFirstThenInstalledThenTheRest() {
        let list = DenoiseModelList.parse(json: answer(model: nil, models: [
            row("rawnind-bayer", "RawNIND Bayer", installed: false),
            row("own", "My Model", installed: true),
        ]))
        XCTAssertEqual(list.map(\.id), [DenoiseModelChoice.classicID, "own", "rawnind-bayer"])
        XCTAssertTrue(list[0].isClassic)
        XCTAssertTrue(list[0].installed)
        XCTAssertEqual(list[2].licenceName, "GPL-3.0")
        XCTAssertEqual(list[2].sizeBytes, 1000)
        XCTAssertFalse(list[2].installed)
    }

    func testClassicIsSelectedWhenNoModelIsChosen() {
        for model in [nil, ""] as [String?] {
            let list = DenoiseModelList.parse(json: answer(model: model, models: [row("own", "My Model", installed: true)]))
            XCTAssertEqual(list.filter(\.selected).map(\.id), [DenoiseModelChoice.classicID])
        }
    }

    func testAChosenInstalledModelIsTheOneSelected() {
        let list = DenoiseModelList.parse(json: answer(model: "own", models: [row("own", "My Model", installed: true, selected: true)]))
        XCTAssertEqual(list.filter(\.selected).map(\.id), ["own"])
        XCTAssertEqual(DenoiseModelList.installedLine(list), "Installed: My Model")
    }

    func testNothingInstalledSaysSo() {
        let list = DenoiseModelList.parse(json: answer(model: nil, models: [row("rawnind-bayer", "RawNIND Bayer", installed: false)]))
        XCTAssertEqual(DenoiseModelList.installedLine(list), "Installed: none")
    }

    func testABrokenAnswerStillOffersClassic() {
        let list = DenoiseModelList.parse(json: "not json")
        XCTAssertEqual(list.map(\.id), [DenoiseModelChoice.classicID])
        XCTAssertTrue(list[0].selected)
    }

    func testSelectCommandSendsNullForClassicAndTheIdOtherwise() {
        let classic = DenoiseModelList.selectCommand(DenoiseModelChoice.classicID)
        XCTAssertEqual(classic.id, "denoise.models.select")
        XCTAssertTrue(classic.params["id"] is NSNull)
        XCTAssertEqual(DenoiseModelList.selectCommand("own").params["id"] as? String, "own")
    }
}
