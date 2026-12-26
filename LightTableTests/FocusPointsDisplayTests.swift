//
//  FocusPointsDisplayTests.swift
//  LightTableTests
//
//  FP1, from the loupe's side: which framing the boxes are drawn through for each picture the
//  loupe can show, the rail's word and help, the switch kept in preferences.json (off by default), and the real X-T2
//  sample read end to end. The readers themselves are tested in LightTableKit (FocusPointsTests). Temporary folders only.
//

import LightTableKit
import XCTest

@MainActor
final class FocusPointsDisplayTests: XCTestCase {
    private let fm = FileManager.default
    private let settings = #"{"crop":{"geometry":{"rect":{"x0":0.1,"y0":0,"x1":0.9,"y1":1}}}}"#

    private func frame(_ look: OriginalLoupeModel.Look, _ source: OriginalLoupeModel.Source, session: String? = nil,
                       sidecar: FocusPointsSidecar = FocusPointsSidecar(), overlaid: Bool = false) -> FocusPointsFrame {
        FocusPointsDisplay.frame(look: look, source: source, sessionDocument: session, sidecar: sidecar, overlaid: overlaid)
    }

    func testTheBoxesFollowThePictureOnScreen() {
        let developed = OriginalLoupeModel.Source.developed(URL(fileURLWithPath: "/tmp/a.jpg"))
        // The open edit's render: through its settings; a print layer or a preset preview over it: not drawn.
        XCTAssertEqual(frame(.engineRender, .original, session: settings), .edited(settings))
        XCTAssertEqual(frame(.engineRender, .original, session: nil), .camera)
        XCTAssertEqual(frame(.engineRender, .original, session: settings, overlaid: true), .hidden)
        // The file's own preview: as the camera framed it.
        XCTAssertEqual(frame(.source, .original), .camera)
        // A developed preview: through the sidecar's settings; a Lightroom crop LightTable can't follow: not drawn.
        XCTAssertEqual(frame(.source, developed, sidecar: FocusPointsSidecar(settings: settings)), .edited(settings))
        XCTAssertEqual(frame(.source, developed, sidecar: FocusPointsSidecar(lightroomCrop: true)), .hidden)
        XCTAssertEqual(frame(.source, developed), .camera)
        // Stand-ins and photos that can't be read: never drawn.
        XCTAssertEqual(frame(.standIn, .original), .hidden)
        XCTAssertEqual(frame(.source, .developing(URL(fileURLWithPath: "/tmp/a.jpg"))), .hidden)
        XCTAssertEqual(frame(.source, .offline), .hidden)
        XCTAssertEqual(frame(.source, .missing), .hidden)
    }

    func testTheSidecarSaysWhetherLightroomCropped() {
        let xmp = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        <rdf:Description xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/" crs:HasCrop="True" crs:CropLeft="0.1"/>
        </rdf:RDF></x:xmpmeta>
        """
        XCTAssertEqual(FocusPointsSidecar(reader: SidecarReader.read(Data(xmp.utf8))), FocusPointsSidecar(lightroomCrop: true))
        XCTAssertEqual(FocusPointsSidecar(reader: SidecarReader.read(Data(xmp.replacingOccurrences(of: "True", with: "False").utf8))),
                       FocusPointsSidecar())
        XCTAssertEqual(FocusPointsSidecar(reader: nil), FocusPointsSidecar())
    }

    func testTheRailSaysWhenThereIsNothingToShow() {
        let manual = FocusPointsLoad(key: "a", points: FocusPoints(areas: [], frame: CGSize(width: 1, height: 1)), sidecar: FocusPointsSidecar())
        let unreadable = FocusPointsLoad(key: "a", points: nil, sidecar: FocusPointsSidecar())
        let live = FocusPointsLoad(key: "a", points: FocusPoints(areas: [.init(rect: CGRect(x: 0.45, y: 0.4, width: 0.1, height: 0.2), mark: .liveView)],
                                                                 frame: CGSize(width: 1, height: 1)), sidecar: FocusPointsSidecar())
        XCTAssertEqual(FocusPointsDisplay.railName(on: false, load: manual), FocusPointsWords.railName, "off: what the switch does")
        XCTAssertEqual(FocusPointsDisplay.railName(on: true, load: nil), FocusPointsWords.railName, "still reading")
        XCTAssertEqual(FocusPointsDisplay.railName(on: true, load: manual), FocusPointsWords.noData)
        XCTAssertEqual(FocusPointsDisplay.railName(on: true, load: unreadable), FocusPointsWords.noData)
        XCTAssertEqual(FocusPointsDisplay.railName(on: true, load: live), FocusPointsWords.railName)
        XCTAssertEqual(FocusPointsDisplay.help(on: true, load: live), FocusPointsWords.liveViewHelp)
        XCTAssertEqual(FocusPointsDisplay.help(on: true, load: manual), FocusPointsWords.noDataHelp)
        XCTAssertEqual(FocusPointsDisplay.help(on: false, load: live), FocusPointsWords.offHelp)
    }

    func testTheSwitchIsOffUntilTurnedOnAndThenKept() throws {
        let folder = fm.testTemporaryDirectory.appending(path: "LightTableFocusPoints/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let ui = UISettings(store: PreferencesStore(folder: folder))
        XCTAssertFalse(ui.focusPoints)
        ui.focusPoints = true
        XCTAssertTrue(UISettings(store: PreferencesStore(folder: folder)).focusPoints)
        let json = try XCTUnwrap(JSONFile.read(folder.appending(path: PreferencesStore.fileName)))
        XCTAssertEqual((json["ui"] as? [String: Any])?[FocusPointsDisplay.preferencesKey] as? Bool, true)
        XCTAssertEqual(UISettings.kinds[FocusPointsDisplay.preferencesKey].map { "\($0)" }, "bool")
    }

    func testTheRealXT2SampleHasItsFocusPixel() throws {
        let path = ProcessInfo.processInfo.environment["LT_RAF_SAMPLE"] ?? TestSamples.folder + "/lt-raf-sample/DSCF6996.RAF"
        try XCTSkipUnless(fm.fileExists(atPath: path), "no sample at \(path)")
        let load = FocusPointsLoad.read(URL(fileURLWithPath: path), key: "k")
        let points = try XCTUnwrap(load.points)
        // exiftool: FocusPixel 559 641, AF-S, Rotate 90 CW; the embedded JPEG is 1920 x 1280.
        XCTAssertEqual(points.frame, CGSize(width: 1920, height: 1280))
        XCTAssertEqual(points.orientation, .rotate90)
        XCTAssertEqual(points.areas.map(\.mark), [.inFocus])
        XCTAssertEqual(points.areas[0].rect.midX * 1920, 559, accuracy: 1e-6)
        XCTAssertEqual(points.areas[0].rect.midY * 1280, 641, accuracy: 1e-6)
        XCTAssertFalse(load.noData)
    }
}
