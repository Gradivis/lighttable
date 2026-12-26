//
//  ReelVideoTests.swift
//  LightTableTests
//
//  REEL-1: the reel's timing, shapes and names, the flow's direction and size, a shape midway at the half-way frame, a
//  dissolve for photos that differ, real MP4s read back, and the Videos folder's guards. Synthetic pictures in temporary
//  folders only; nothing is deleted here.
//

import AVFoundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest

final class ReelVideoTests: XCTestCase {
    private let fm = FileManager.default
    private let day = Date(timeIntervalSince1970: 1_798_036_200) // 2026-12-23 14:30 UTC
    private let utc = TimeZone(identifier: "UTC")!

    // MARK: Fixtures

    private struct Random {
        var seed: UInt64
        mutating func next(_ low: CGFloat = 0, _ high: CGFloat = 1) -> CGFloat {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return low + (high - low) * CGFloat(seed >> 33) / CGFloat(1 << 31)
        }
    }

    private static func context(_ w: Int, _ h: Int) -> CGContext {
        CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    }

    /// Dark blobs from `background`, and a green disc with its centre at `disc` (from the top left).
    private static func scene(_ w: Int, _ h: Int, background: UInt64, disc: CGPoint?) -> CGImage {
        let c = context(w, h)
        var random = Random(seed: background)
        c.setFillColor(CGColor(srgbRed: 0.2, green: 0.1, blue: 0.25, alpha: 1))
        c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        for _ in 0..<250 {
            c.setFillColor(CGColor(srgbRed: random.next(0, 0.6), green: random.next(0, 0.3), blue: random.next(0, 0.6), alpha: 0.8))
            let size = random.next(20, 160)
            c.fillEllipse(in: CGRect(x: random.next(-80, CGFloat(w)), y: random.next(-80, CGFloat(h)), width: size, height: size))
        }
        if let disc {
            c.setFillColor(CGColor(srgbRed: 0.1, green: 1, blue: 0.1, alpha: 1))
            c.fillEllipse(in: CGRect(x: disc.x - 110, y: CGFloat(h) - disc.y - 110, width: 220, height: 220))
        }
        return c.makeImage()!
    }

    private static func plain(_ w: Int, _ h: Int, _ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGImage {
        let c = context(w, h)
        c.setFillColor(CGColor(srgbRed: r, green: g, blue: b, alpha: 1))
        c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        return c.makeImage()!
    }

    private func write(_ image: CGImage, _ url: URL, facts: [CFString: Any] = [:]) throws {
        let out = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(out, image, facts.merging([kCGImageDestinationLossyCompressionQuality: 0.95]) { a, _ in a } as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(out))
    }

    /// A photoshoot's folder with photoshoot.json, Finals and (unless told not to) Videos.
    private func place(videos: Bool = true) throws -> ReelPlace {
        let shoot = fm.testTemporaryDirectory.appending(path: "reel-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: shoot.appending(path: "Finals"), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: shoot.appending(path: PhotoshootRecord.fileName))
        if videos { try VideosFolder.make(in: shoot) }
        return ReelPlace(shootFolder: shoot, record: PhotoshootRecord(json: ["id": "shoot-reel", "name": "Reel", "finalsPath": shoot.appending(path: "Finals").path]))
    }

    private func finals(_ images: [CGImage], in place: ReelPlace) throws -> [URL] {
        try images.enumerated().map { index, image in
            let url = place.shootFolder.appending(path: "Finals/F\(index + 1).jpg")
            try write(image, url)
            return url
        }
    }

    /// The names in the Videos folder, hidden ones too.
    private func videos(_ place: ReelPlace) throws -> [String] {
        try fm.contentsOfDirectory(atPath: VideosFolder.folder(in: place.shootFolder).path).sorted()
    }

    /// This run's unfinished reels in the temp folder.
    private func temps() throws -> [String] {
        try fm.contentsOfDirectory(atPath: XCTUnwrap(ExportWriteGuard.tempFolder).path).filter { $0.contains(".lt-reel-") }
    }

    private struct Pixels {
        var width: Int, height: Int, bytes: [UInt8]
        func rgb(_ x: Int, _ y: Int) -> [Int] { let i = (y * width + x) * 4; return [Int(bytes[i + 2]), Int(bytes[i + 1]), Int(bytes[i])] }
        /// Where the green disc is, by the middle of its pixels.
        var disc: CGPoint {
            var (x, y, n) = (0, 0, 0)
            for j in stride(from: 0, to: height, by: 2) { for i in stride(from: 0, to: width, by: 2) {
                let p = rgb(i, j)
                if p[1] > 200, p[0] < 90, p[2] < 90 { x += i; y += j; n += 1 }
            } }
            return n == 0 ? .zero : CGPoint(x: x / n, y: y / n)
        }
    }

    private func pixels(_ buffer: CVPixelBuffer) -> Pixels {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let (w, h, row) = (CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer), CVPixelBufferGetBytesPerRow(buffer))
        let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
        var bytes: [UInt8] = []
        for y in 0..<h { bytes += UnsafeBufferPointer(start: base + y * row, count: w * 4) }
        return Pixels(width: w, height: h, bytes: bytes)
    }

    /// Every frame of the video, in order, given to `look` one at a time.
    private func frames(_ url: URL, _ look: (Int, CVPixelBuffer) -> Void) async throws -> Int {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var count = 0
        while let sample = output.copyNextSampleBuffer() {
            guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            look(count, buffer)
            count += 1
        }
        return count
    }

    private func buffer(_ w: Int, _ h: Int) throws -> CVPixelBuffer {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [String: Any]()] as CFDictionary, &made)
        return try XCTUnwrap(made)
    }

    // MARK: Timing, shapes, names

    func testSecondsPerPhotoIncludesTheMorphAndEveryPhotoIsStillAtLeastOnce() {
        let timing = ReelTiming(photos: 3, options: ReelOptions())
        XCTAssertEqual(timing.total, 135, "3 photos of 1.5 seconds at 30 frames a second")
        let all = (0..<timing.total).map(timing.frame)
        func still(_ photo: Int) -> Int { all.filter { $0 == .still(photo) }.count }
        XCTAssertEqual([still(0), still(1), still(2)], [33, 21, 33], "the first and last hold longer: one morph each")
        XCTAssertEqual(all.first, .still(0))
        XCTAssertEqual(all.last, .still(2))
        let first = all.compactMap { if case let .morph(0, t) = $0 { t } else { nil } }
        XCTAssertEqual(first.count, 24)
        XCTAssertEqual(first, first.sorted())
        XCTAssertGreaterThan(first[0], 0)
        XCTAssertLessThan(first[23], 1)

        let long = ReelTiming(photos: 4, options: ReelOptions(seconds: 0.5, morph: 5))
        XCTAssertEqual(long.morph, long.slot - 1, "a morph longer than the photo's time is cut to it")
        let shown = (0..<long.total).map(long.frame)
        for photo in 0..<4 { XCTAssertTrue(shown.contains(.still(photo))) }
    }

    func testShapesAndTheFirstPhotosOwnSizeAreEven() {
        let photo = CGSize(width: 6001, height: 4001)
        func size(_ shape: ReelShape, _ first: CGSize) -> [Int] { let s = shape.size(first: first); return [s.width, s.height] }
        XCTAssertEqual(ReelOptions().shape, .story)
        XCTAssertEqual(size(.story, photo), [1080, 1920])
        XCTAssertEqual(size(.portrait, photo), [1080, 1350])
        XCTAssertEqual(size(.square, photo), [1080, 1080])
        XCTAssertEqual(size(.wide, photo), [1920, 1080])
        XCTAssertEqual(size(.first, photo), [3840, 2560])
        XCTAssertEqual(size(.first, CGSize(width: 801, height: 1203)), [800, 1202], "never made larger")
        XCTAssertEqual(ReelVideo.decodeEdge(CGSize(width: 6000, height: 4000), for: (1080, 1920), fit: false), 2880)
        XCTAssertEqual(ReelVideo.decodeEdge(CGSize(width: 6000, height: 4000), for: (1080, 1920), fit: true), 1080)
    }

    func testTheNameIsTheDayAndTime() {
        XCTAssertEqual(ReelVideo.name(at: day, timeZone: utc), "Reel 2026-12-23 1430.mp4")
    }

    @MainActor func testTheOrderIsTheGridsUntilDragged() throws {
        let run = ReelRun()
        let files = ["a", "b", "c", "d"].map { URL(fileURLWithPath: "/f/\($0).jpg") }
        let place = try place()
        run.ask([files[0]], place: place)
        XCTAssertFalse(run.isShown, "one final is no reel")
        run.ask(files, place: place)
        XCTAssertEqual(run.order, files)
        run.move(from: [0], to: 3)
        XCTAssertEqual(run.order.map(\.lastPathComponent), ["b.jpg", "c.jpg", "a.jpg", "d.jpg"])
        run.move(from: [3], to: 0)
        XCTAssertEqual(run.order.map(\.lastPathComponent), ["d.jpg", "b.jpg", "c.jpg", "a.jpg"])
        XCTAssertEqual(run.length, 6, accuracy: 0.001)
    }

    func testTheMenuNeedsTwoCheckedJPEGFinalsThatAreThere() {
        let folder = URL(fileURLWithPath: "/f")
        let (a, b, tif) = (folder.appending(path: "a.jpg"), folder.appending(path: "b.JPEG"), folder.appending(path: "c.tif"))
        func can(_ url: URL, _ files: Set<URL>, missing: [URL] = []) -> Bool {
            var checked = CheckedSet()
            for file in files { checked.click(file, extending: false, shown: [a, b, tif]) }
            return GridPass(shown: [a, b, tif], folder: folder, checked: checked, picks: [], flags: [], finalPicked: [], ratings: [:], content: [:],
                     missing: missing, staleOriginals: []).canReel(url)
        }
        XCTAssertTrue(can(a, [a, b]))
        XCTAssertFalse(can(a, [a]))
        XCTAssertFalse(can(a, [a, tif]), "only JPEG finals count")
        XCTAssertFalse(can(tif, [a, b]), "the clicked one is not checked")
        XCTAssertFalse(can(a, [a, b], missing: [b]))
    }

    // MARK: The morph

    /// The flow is in true pixels, x to the right and y down, at more than one size (Vision's own unit changes with it).
    func testTheFlowHasTheRightDirectionAndSizeInXAndY() throws {
        for (w, h) in [(360, 640), (640, 427)] {
            let unit = try ReelFlow.unit(width: w, height: h)
            let from = CGPoint(x: 150, y: 180), to = CGPoint(x: 180, y: 230)
            let flow = try ReelFlow.between(Self.scene(w, h, background: 5, disc: from), Self.scene(w, h, background: 5, disc: to), unit: unit)
            let disc = flow.move(at: SIMD2(190, 220))
            XCTAssertEqual(disc.x, 30, accuracy: 3, "\(w)x\(h)")
            XCTAssertEqual(disc.y, 50, accuracy: 3, "\(w)x\(h)")
            let still = flow.move(at: SIMD2(Float(w) - 30, Float(h) - 30))
            XCTAssertEqual(still.x, 0, accuracy: 1)
            XCTAssertEqual(still.y, 0, accuracy: 1)
        }
    }

    func testAMoveThatIsNotANumberIsRefused() throws {
        XCTAssertNoThrow(try ReelFlow(checking: [0, 1, 2, 3], width: 2, height: 1))
        for bad in [Float.nan, .infinity, -.infinity] {
            XCTAssertThrowsError(try ReelFlow(checking: [0, 1, bad, 3], width: 2, height: 1)) { error in
                XCTAssertEqual(error as? ReelVideo.Problem, .failed("The movement between two photos could not be read."))
            }
        }
        // And in a reel's change it is a dissolve that is not blamed on the photos.
        var sight = ReelSight()
        sight.unit = { _, _ in SIMD2(1, 1) }
        sight.flow = { a, _, _ in try ReelFlow(checking: Array(repeating: .nan, count: a.width * a.height * 2), width: a.width, height: a.height) }
        let morph = try ReelMorph(width: 640, height: 640, sight: sight)
        try morph.prepare()
        let photo = try morph.picture(Self.plain(640, 640, 0.5, 0.5, 0.5), fit: false, white: false)
        let change = morph.change(from: photo, to: photo)
        XCTAssertTrue(change.isDissolve)
        XCTAssertTrue(change.failed)
    }

    /// The flow's edge is 8 px inside the blue half; the colours meet at 64.
    func testAMotionBoundaryMovesOntoTheColourEdge() {
        let (w, h) = (128, 64)
        let c = Self.context(w, h)
        c.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        c.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        c.fill(CGRect(x: 0, y: 0, width: 64, height: h))
        var moves: [Float] = []
        for _ in 0..<h { for x in 0..<w { moves += [x < 72 ? 20 : 0, 0] } }
        let flow = ReelFlow(width: w, height: h, moves: moves)
        XCTAssertEqual(flow.move(at: SIMD2(68.5, 32.5)).x, 20, accuracy: 0.001, "wrong before: the blue there does not move")
        let clean = flow.alongEdges(of: c.makeImage()!)
        XCTAssertEqual([clean.width, clean.height], [64, 32], "half the size, and its moves with it")
        for y in [4, 16, 28] {
            for x in [2, 20, 30] { XCTAssertEqual(clean.moves[(y * 64 + x) * 2], 10, accuracy: 0.001, "red moves, at \(x)") }
            for x in [33, 34, 36, 60] { XCTAssertEqual(clean.moves[(y * 64 + x) * 2], 0, accuracy: 0.001, "blue is still, at \(x)") }
        }
    }

    func testAMovedShapeIsMidwayAtTheHalfWayFrameInXAndY() throws {
        let morph = try ReelMorph(width: 1080, height: 1920)
        try morph.prepare()
        let from = CGPoint(x: 400, y: 700), to = CGPoint(x: 580, y: 1000)
        let a = try morph.picture(Self.scene(1080, 1920, background: 5, disc: from), fit: false, white: false)
        let b = try morph.picture(Self.scene(1080, 1920, background: 5, disc: to), fit: false, white: false)
        let change = morph.change(from: a, to: b)
        XCTAssertFalse(change.isDissolve)
        for t in [0.25, 0.5, 0.75] as [CGFloat] {
            let out = try buffer(1080, 1920)
            try morph.draw(a, b, change, at: Float(t), into: out)
            let seen = pixels(out)
            XCTAssertEqual(seen.disc.x, from.x + (to.x - from.x) * t, accuracy: 12, "\(t)")
            XCTAssertEqual(seen.disc.y, from.y + (to.y - from.y) * t, accuracy: 12, "\(t)")
            guard t == 0.5 else { continue }
            // Green there, not a half blend (about 150), and nothing of the disc left where only one photo has it.
            XCTAssertGreaterThan(seen.rgb(490, 850)[1], 230)
            XCTAssertLessThan(seen.rgb(310, 660)[1], 130)
            XCTAssertLessThan(seen.rgb(670, 1040)[1], 130)
        }
    }

    func testPhotosThatDifferTakeAPlainDissolve() throws {
        let morph = try ReelMorph(width: 1080, height: 1350)
        try morph.prepare()
        let one = Self.scene(1080, 1350, background: 21, disc: nil), two = Self.scene(1080, 1350, background: 99, disc: CGPoint(x: 300, y: 300))
        let a = try morph.picture(one, fit: false, white: false), b = try morph.picture(two, fit: false, white: false)
        let change = morph.change(from: a, to: b)
        XCTAssertFalse(change.failed, "for what the photos are, not for want of a flow")
        XCTAssertGreaterThan(change.disagreement, ReelMorph.dissolveAbove)
        XCTAssertTrue(change.isDissolve)
        let (from, to, half) = (try buffer(1080, 1350), try buffer(1080, 1350), try buffer(1080, 1350))
        try morph.draw(a, b, change, at: 0, into: from)
        try morph.draw(a, b, change, at: 1, into: to)
        try morph.draw(a, b, change, at: 0.5, into: half)
        let (p, q, m) = (pixels(from), pixels(to), pixels(half))
        for (x, y) in [(300, 300), (40, 1300), (900, 700), (540, 60)] {
            for c in 0..<3 { XCTAssertEqual(m.rgb(x, y)[c], (p.rgb(x, y)[c] + q.rgb(x, y)[c]) / 2, accuracy: 2) }
        }
    }

    // MARK: The file

    func testAReelIsWrittenSilentTaggedAndInOrderAndTheVideosFolderRegistersIt() async throws {
        let place = try place(videos: false)
        let files = try finals([Self.plain(900, 600, 0.8, 0.2, 0.2), Self.plain(600, 900, 0.2, 0.7, 0.2), Self.plain(600, 600, 0.25, 0.25, 0.8)], in: place)
        let order = [files[2], files[0], files[1]]
        var asked: [Int] = []
        let options = ReelOptions(shape: .square, seconds: 0.5, morph: 0.2)
        let made = try await ReelVideo.make(order, options: options, place: place, at: day, timeZone: utc) { done, _ in
            asked.append(done)
            // While it is made, the folder's registration and listing see nothing.
            XCTAssertEqual(VideosFolder.files(in: place.shootFolder), [])
            return true
        }.get()
        XCTAssertEqual(made.url.lastPathComponent, "Reel 2026-12-23 1430.mp4")
        XCTAssertEqual(made.changes, 2)
        XCTAssertEqual(asked, Array(0...45) + [45], "asked before every frame, before the file is closed and before it gets its name")
        XCTAssertEqual(try videos(place), ["Reel 2026-12-23 1430.mp4"], "the folder was made, and no temp is left")
        XCTAssertEqual(try temps(), [])

        var shown: [[Int]] = []
        let count = try await frames(made.url) { _, buffer in shown.append(self.pixels(buffer).rgb(540, 540)) }
        XCTAssertEqual(count, 45)
        for (frame, colour) in [(0, [64, 64, 204]), (22, [204, 51, 51]), (44, [51, 178, 51])] {
            for c in 0..<3 { XCTAssertEqual(shown[frame][c], colour[c], accuracy: 6, "frame \(frame)") }
        }
        let asset = AVURLAsset(url: made.url)
        let duration = try await asset.load(.duration)
        XCTAssertEqual(duration.seconds, 1.5, accuracy: 0.01)
        let sound = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(sound.count, 0)
        let track = try await asset.loadTracks(withMediaType: .video)[0]
        let formats = try await track.load(.formatDescriptions)
        let tags = try XCTUnwrap(CMFormatDescriptionGetExtensions(formats[0]) as? [String: Any])
        XCTAssertEqual(tags[kCMFormatDescriptionExtension_ColorPrimaries as String] as? String, kCMFormatDescriptionColorPrimaries_ITU_R_709_2 as String)
        XCTAssertEqual(tags[kCMFormatDescriptionExtension_TransferFunction as String] as? String, kCMFormatDescriptionTransferFunction_ITU_R_709_2 as String)
        XCTAssertEqual(tags[kCMFormatDescriptionExtension_YCbCrMatrix as String] as? String, kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2 as String)

        XCTAssertEqual(VideosIndex.unlistedReels(in: place.shootFolder).map(\.path), ["Reel 2026-12-23 1430.mp4"], "noted as made here")
        XCTAssertEqual(VideosIndex.register(in: place.shootFolder, photoshoot: "shoot-reel"), VideosIndex.Registration(), "and listed only by a backup")
        XCTAssertEqual(VideosIndex.read(in: place.shootFolder), [:])
    }

    func testEachShapeIsWrittenAtItsSizeUpToTheLargestFirstPhoto() async throws {
        for (shape, first, size) in [(ReelShape.story, (900, 600), (1080, 1920)), (.portrait, (900, 600), (1080, 1350)), (.square, (900, 600), (1080, 1080)),
                                     (.wide, (900, 600), (1920, 1080)), (.first, (901, 601), (900, 600)), (.first, (4200, 2800), (3840, 2560)),
                                     (.first, (2800, 4200), (2560, 3840)), (.first, (4000, 4000), (3840, 3840))] {
            let place = try place()
            let files = try finals([Self.plain(first.0, first.1, 0.5, 0.5, 0.5), Self.plain(600, 400, 0.3, 0.3, 0.3)], in: place)
            let made = try await ReelVideo.make(files, options: ReelOptions(shape: shape, seconds: 0.1, morph: 0.03), place: place).get()
            let track = try await AVURLAsset(url: made.url).loadTracks(withMediaType: .video)[0]
            let written = try await track.load(.naturalSize)
            XCTAssertEqual(written, CGSize(width: size.0, height: size.1), "\(shape) from \(first)")
        }
    }

    func testFitShowsTheWholePhotoOnTheBackgroundAndATurnedPhotoIsUpright() async throws {
        let place = try place()
        // Stored lying down, red on its left half; orientation 6 turns that half to the top.
        let c = Self.context(600, 400)
        c.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0.8, alpha: 1))
        c.fill(CGRect(x: 0, y: 0, width: 600, height: 400))
        c.setFillColor(CGColor(srgbRed: 0.8, green: 0, blue: 0, alpha: 1))
        c.fill(CGRect(x: 0, y: 0, width: 300, height: 400))
        let turned = place.shootFolder.appending(path: "Finals/T.jpg")
        try write(c.makeImage()!, turned, facts: [kCGImagePropertyOrientation: 6])
        XCTAssertEqual(CollageFiles.uprightSize(turned), CGSize(width: 400, height: 600))
        let made = try await ReelVideo.make([turned, turned], options: ReelOptions(shape: .square, seconds: 0.1, morph: 0, fit: true, whiteBackground: true), place: place).get()
        var first: Pixels?
        _ = try await frames(made.url) { index, buffer in if index == 0 { first = self.pixels(buffer) } }
        let seen = try XCTUnwrap(first)
        XCTAssertGreaterThan(seen.rgb(60, 540)[1], 245, "white beside it")
        XCTAssertGreaterThan(seen.rgb(540, 200)[0], 180, "red above")
        XCTAssertGreaterThan(seen.rgb(540, 880)[2], 180, "blue below")
    }

    func testAReelNeverGoesOverAnythingAndALinkCountsAsTaken() async throws {
        let place = try place()
        let folder = VideosFolder.folder(in: place.shootFolder)
        let mine = folder.appending(path: "Reel 2026-12-23 1430.mp4")
        try Data("his own".utf8).write(to: mine)
        try fm.createSymbolicLink(at: folder.appending(path: "Reel 2026-12-23 1430-2.mp4"), withDestinationURL: folder.appending(path: "nowhere.mp4"))
        let files = try finals([Self.plain(300, 300, 0, 0, 0), Self.plain(300, 300, 1, 1, 1)], in: place)
        let made = try await ReelVideo.make(files, options: ReelOptions(shape: .first, seconds: 0.1, morph: 0), place: place, at: day, timeZone: utc).get()
        XCTAssertEqual(made.url.lastPathComponent, "Reel 2026-12-23 1430-3.mp4")
        XCTAssertEqual(try Data(contentsOf: mine), Data("his own".utf8))
        XCTAssertEqual(try videos(place).count, 3)
    }

    func testCancelAndAFailureLeaveNothingBehind() async throws {
        let place = try place()
        var files = try finals([Self.plain(300, 300, 0, 0, 0), Self.plain(300, 300, 1, 1, 1)], in: place)
        let options = ReelOptions(shape: .first, seconds: 0.5, morph: 0.2)
        for stop in [0, 5, 14, 30] {
            let result = await ReelVideo.make(files, options: options, place: place) { done, _ in done < stop }
            XCTAssertEqual(result, .failure(.cancelled))
            XCTAssertEqual(try videos(place), [], "stopped at \(stop)")
            XCTAssertEqual(try temps(), [], "stopped at \(stop)")
        }
        // The last moment: the file is closed and whole, and has no name yet.
        var ends = 0
        let late = await ReelVideo.make(files, options: options, place: place) { done, total in
            if done == total { ends += 1 }
            return ends < 2
        }
        XCTAssertEqual(late, .failure(.cancelled))
        XCTAssertEqual(ends, 2)
        XCTAssertEqual(try videos(place), [])
        let broken = place.shootFolder.appending(path: "Finals/broken.jpg")
        try Data("not a picture".utf8).write(to: broken)
        files.append(broken)
        let result = await ReelVideo.make(files, options: options, place: place)
        XCTAssertEqual(result, .failure(.failed("broken.jpg could not be read.")))
        XCTAssertEqual(try videos(place), [])
        XCTAssertEqual(try temps(), [])
        XCTAssertEqual(VideosIndex.read(in: place.shootFolder), [:])
    }

    func testAnExampleAnArchivedAnUnreachableOrALinkedPlaceIsRefusedWithWhy() async throws {
        let good = try place()
        let files = try finals([Self.plain(300, 300, 0, 0, 0), Self.plain(300, 300, 1, 1, 1)], in: good)
        func refusal(_ place: ReelPlace) async -> String? {
            if case let .failure(problem) = await ReelVideo.make(files, options: ReelOptions(), place: place) { return problem.words }
            return nil
        }
        var place = good
        place.isDemo = true
        var why = await refusal(place)
        XCTAssertEqual(why?.contains("example"), true)
        place = good
        place.isArchived = true
        why = await refusal(place)
        XCTAssertEqual(why?.contains("archived"), true)
        place = good
        place.shootFolder = good.shootFolder.appending(path: "gone")
        why = await refusal(place)
        XCTAssertEqual(why?.contains("can't be reached"), true)
        XCTAssertFalse(fm.fileExists(atPath: place.shootFolder.path), "nothing is made")

        let linked = try self.place(videos: false)
        let elsewhere = good.shootFolder.appending(path: "Elsewhere")
        try fm.createDirectory(at: elsewhere, withIntermediateDirectories: false)
        try fm.createSymbolicLink(at: VideosFolder.folder(in: linked.shootFolder), withDestinationURL: elsewhere)
        why = await refusal(linked)
        XCTAssertEqual(why?.contains("not a folder"), true)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: elsewhere.path), [])
        XCTAssertEqual(try videos(good), [])
    }

    func testTheHiddenMarkIsTakenOffTheReelOnly() throws {
        let folder = VideosFolder.folder(in: try place().shootFolder)
        let reel = folder.appending(path: "Reel.mp4")
        try Data("reel".utf8).write(to: reel)
        // Beside it, his own hidden video, and a hidden link to it with a reel's name.
        let (his, link) = (folder.appending(path: "His.mp4"), folder.appending(path: "Reel-2.mp4"))
        try Data("his".utf8).write(to: his)
        try fm.createSymbolicLink(at: link, withDestinationURL: his)
        for url in [reel, his, link] { XCTAssertEqual(lchflags(url.path, UInt32(UF_HIDDEN)), 0) }
        ReelVideo.unhide(reel)
        ReelVideo.unhide(link)
        func hidden(_ url: URL) -> Bool {
            var info = stat()
            XCTAssertEqual(lstat(url.path, &info), 0)
            return info.st_flags & UInt32(UF_HIDDEN) != 0
        }
        XCTAssertFalse(hidden(reel))
        XCTAssertTrue(hidden(his))
        XCTAssertTrue(hidden(link), "a link is never followed or changed")
    }

    // MARK: Before it starts, and what it reports

    func testTheTempIsInTheAppsFolderOnTheSameVolumeElseHiddenBesideTheReel() throws {
        let target = URL(fileURLWithPath: "/shoot/Videos/Reel.mp4"), own = URL(fileURLWithPath: "/temp", isDirectory: true)
        var seams = ReelVideo.Seams()
        seams.tempFolder = own
        seams.volume = { _ in "one" as NSString }
        XCTAssertEqual(ReelVideo.temp(for: target, seams: seams).deletingLastPathComponent().path, "/temp")
        seams.volume = { ($0.path == "/temp" ? "one" : "two") as NSString }
        let beside = ReelVideo.temp(for: target, seams: seams)
        XCTAssertEqual(beside.deletingLastPathComponent().path, "/shoot/Videos")
        XCTAssertTrue(beside.lastPathComponent.hasPrefix(".Reel.lt-reel-"), "hidden, so nothing registers it")
        seams.volume = { _ in nil }
        XCTAssertEqual(ReelVideo.temp(for: target, seams: seams).deletingLastPathComponent().path, "/shoot/Videos", "not known is not the same volume")
        seams.tempFolder = nil
        XCTAssertEqual(ReelVideo.temp(for: target, seams: seams).deletingLastPathComponent().path, "/shoot/Videos")
        // The real answers, for the tests' own folder.
        XCTAssertEqual(ReelVideo.temp(for: fm.testTemporaryDirectory.appending(path: "Reel.mp4")).deletingLastPathComponent().path,
                       try XCTUnwrap(ExportWriteGuard.tempFolder).path)
    }

    func testAReelWrittenBesideItsTargetEndsTheSame() async throws {
        let place = try place()
        let files = try finals([Self.plain(300, 300, 0, 0, 0), Self.plain(300, 300, 1, 1, 1)], in: place)
        var seams = ReelVideo.Seams()
        seams.tempFolder = nil
        var during: [String] = []
        let made = try await ReelVideo.make(files, options: ReelOptions(shape: .first, seconds: 0.1, morph: 0), place: place, seams: seams) { _, _ in
            during = (try? self.videos(place)) ?? []
            return true
        }.get()
        XCTAssertEqual(during.count, 1)
        XCTAssertTrue(during.allSatisfy { $0.hasPrefix(".Reel ") })
        XCTAssertEqual(try videos(place), [made.url.lastPathComponent])
    }

    func testADriveThatCannotPromiseNeverToReplaceIsRefusedBeforeAnythingIsDrawn() async throws {
        let place = try place()
        let files = try finals([Self.plain(300, 300, 0, 0, 0), Self.plain(300, 300, 1, 1, 1)], in: place)
        XCTAssertTrue(ReelVideo.renamesExclusively(VideosFolder.folder(in: place.shootFolder)))
        var seams = ReelVideo.Seams()
        seams.renamesExclusively = { _ in false }
        let result = await ReelVideo.make(files, options: ReelOptions(), place: place, seams: seams) { _, _ in
            XCTFail("nothing is drawn")
            return true
        }
        XCTAssertEqual(result, .failure(.failed(ReelWords.noExclusiveRename)))
        XCTAssertEqual(try videos(place), [])
    }

    func testFinalsStillInICloudAreCountedAndNoneIsRead() async throws {
        let place = try place(videos: false)
        // Not there at all: reading any would fail with another reason.
        let files = (1...3).map { place.shootFolder.appending(path: "Finals/Away\($0).jpg") }
        var seams = ReelVideo.Seams()
        seams.isInICloud = { $0.lastPathComponent != "Away2.jpg" }
        let result = await ReelVideo.make(files, options: ReelOptions(), place: place, seams: seams)
        XCTAssertEqual(result, .failure(.failed("2 of these 3 finals are still in iCloud, not on this Mac. Download them in Finder, then make the reel.")))
        XCTAssertNil(VideosFolder.files(in: place.shootFolder), "nor is a Videos folder made for it")
    }

    func testAFlowThatCannotBeMeasuredStopsTheReelAndOnePairThatCannotIsCountedApart() async throws {
        struct Broken: Error {}
        let place = try place()
        let disc = Self.scene(600, 600, background: 5, disc: CGPoint(x: 200, y: 200)), moved = Self.scene(600, 600, background: 5, disc: CGPoint(x: 260, y: 240))
        let files = try finals([disc, moved, disc, Self.scene(600, 600, background: 70, disc: nil)], in: place)
        let options = ReelOptions(shape: .square, seconds: 0.3, morph: 0.1)
        var seams = ReelVideo.Seams()
        seams.sight.unit = { _, _ in throw Broken() }
        let none = await ReelVideo.make(files, options: options, place: place, seams: seams)
        XCTAssertEqual(none, .failure(.failed(ReelWords.noUnit)))
        XCTAssertEqual(try videos(place), [])

        seams = ReelVideo.Seams()
        var asked = 0
        seams.sight.flow = { a, b, unit in
            asked += 1
            if asked == 1 { throw Broken() }
            return try ReelFlow.between(a, b, unit: unit)
        }
        let made = try await ReelVideo.make(files, options: options, place: place, seams: seams).get()
        XCTAssertEqual([made.changes, made.dissolves, made.unmeasured], [3, 1, 1], "one could not be worked out, one morphed, one differs too much")
        XCTAssertEqual(ReelWords.unmeasured(1, of: 3), "1 of 3 changes is a plain dissolve because the movement could not be worked out this time. Making the reel again may help.")
    }

    // MARK: The whole reel

    func testTheDiscIsMidwayInBothMorphsOfAFinishedReel() async throws {
        let place = try place()
        let at = [CGPoint(x: 400, y: 700), CGPoint(x: 580, y: 1000), CGPoint(x: 420, y: 1200)]
        let files = try finals(at.map { Self.scene(1080, 1920, background: 5, disc: $0) }, in: place)
        // 30 frames a photo and 21 a morph: the half-way frames are 30 and 60.
        let made = try await ReelVideo.make(files, options: ReelOptions(seconds: 1, morph: 0.7), place: place).get()
        XCTAssertEqual([made.changes, made.dissolves, made.unmeasured], [2, 0, 0])
        var seen: [Int: CGPoint] = [:]
        let count = try await frames(made.url) { index, buffer in if [0, 30, 45, 60, 89].contains(index) { seen[index] = self.pixels(buffer).disc } }
        XCTAssertEqual(count, 90)
        func middle(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
        for (frame, point) in [(0, at[0]), (30, middle(at[0], at[1])), (45, at[1]), (60, middle(at[1], at[2])), (89, at[2])] {
            let disc = try XCTUnwrap(seen[frame])
            XCTAssertEqual(disc.x, point.x, accuracy: 12, "frame \(frame)")
            XCTAssertEqual(disc.y, point.y, accuracy: 12, "frame \(frame)")
        }
    }

    @MainActor func testARunMakesTheReelAndACancelledOneLeavesNothing() async throws {
        let place = try place()
        let files = try finals([Self.plain(300, 300, 0, 0, 0), Self.plain(300, 300, 1, 1, 1)], in: place)
        let run = ReelRun()
        run.options = ReelOptions(shape: .first, seconds: 0.2, morph: 0.1)
        run.ask(files, place: place)
        let made = await run.start()
        let url = try XCTUnwrap(made?.url)
        XCTAssertEqual(try videos(place), [url.lastPathComponent])
        XCTAssertEqual(run.state?.finished, true)
        XCTAssertEqual(run.state?.made, made)
        XCTAssertNil(run.state?.problem)
        XCTAssertFalse(run.isRunning)
        run.dismiss()
        XCTAssertFalse(run.isShown)

        run.options = ReelOptions(shape: .story, seconds: 10, morph: 5)
        run.ask(files, place: place)
        let task = Task { await run.start() }
        while run.state?.done ?? 0 == 0, run.state?.finished != true { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(run.isRunning)
        run.dismiss()
        XCTAssertTrue(run.isShown, "a running reel is not dismissed")
        run.stop()
        let none = await task.value
        XCTAssertNil(none)
        XCTAssertEqual(run.state?.problem, ReelVideo.Problem.cancelled.words)
        XCTAssertNil(run.state?.made)
        XCTAssertEqual(try videos(place), [url.lastPathComponent], "only the first one")
        XCTAssertEqual(try temps(), [])
    }

    func testTheWordsHaveNoEmDashes() {
        for word in [ReelWords.menuItem, ReelWords.order, ReelWords.timing, ReelWords.layoutHelp, ReelWords.needsTwo, ReelWords.preparingNote,
                     ReelWords.made("Reel.mp4"), ReelWords.dissolves(1, of: 1), ReelWords.dissolves(2, of: 5), VideosFolder.help,
                     ReelWords.noUnit, ReelWords.noExclusiveRename, ReelWords.inICloud(1, of: 4), ReelWords.unmeasured(2, of: 5), BackupWords.reelNotListed] {
            XCTAssertFalse(word.contains("\u{2014}"), word)
        }
        XCTAssertEqual(ReelWords.dissolves(1, of: 5), "1 of 5 changes is a plain dissolve: those photos differ too much to morph.")
    }
}
