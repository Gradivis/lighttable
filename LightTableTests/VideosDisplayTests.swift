//
//  VideosDisplayTests.swift
//  LightTableTests
//
//  Showing the finished videos under Collages ("Shown, not played"): the listing, the
//  duration and codec words, the info lines, and one real read of a tiny clip written here. Nothing is deleted; the
//  temporary folders are left for the job-end cleanup.
//

import AVFoundation
import XCTest

final class VideosDisplayTests: XCTestCase {
    private var shoot: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        shoot = fm.testTemporaryDirectory.appending(path: "LightTableVideosDisplay/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: shoot, withIntermediateDirectories: true)
    }

    private func put(_ path: String) throws {
        let url = shoot.appending(path: path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([0]).write(to: url)
    }

    // MARK: Listing

    func testTheListingTakesTheVideosFolderAndOneLevelDownSortedByPath() throws {
        for path in ["Videos/b.MP4", "Videos/a.mov", "Videos/c.m4v", "Videos/notes.txt", "Videos/.hidden.mov", "Videos/photo.jpg",
                     "Videos/Edit/z.mov", "Videos/Edit/.partial.mov", "Videos/Edit/readme.txt", "Videos/Edit/Deep/deeper.mov", "Videos/.Hidden/h.mov"] {
            try put(path)
        }
        let names = VideosFolder.finished(in: shoot).map { $0.path.replacingOccurrences(of: VideosFolder.folder(in: shoot).path + "/", with: "") }
        XCTAssertEqual(names, ["Edit/z.mov", "a.mov", "b.MP4", "c.m4v"])
    }

    func testAMissingOrEmptyVideosFolderIsAnEmptyListAndNothingIsMade() throws {
        XCTAssertEqual(VideosFolder.finished(in: shoot), [])
        XCTAssertFalse(fm.fileExists(atPath: VideosFolder.folder(in: shoot).path))
        try fm.createDirectory(at: VideosFolder.folder(in: shoot), withIntermediateDirectories: true)
        XCTAssertEqual(VideosFolder.finished(in: shoot), [])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: shoot.path), ["Videos"])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: VideosFolder.folder(in: shoot).path), [])
    }

    func testListingWritesNothingBesideTheVideos() throws {
        try put("Videos/a.mov")
        _ = VideoItem.items(in: shoot)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: shoot.path), ["Videos"])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: VideosFolder.folder(in: shoot).path), ["a.mov"])
    }

    func testItemsCarrySizeAndAreDownloadedForAnOrdinaryFile() throws {
        try put("Videos/a.mov")
        let items = VideoItem.items(in: shoot)
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].size, 1)
        XCTAssertFalse(items[0].notDownloaded)
    }

    // MARK: Words

    func testDurationFormat() {
        XCTAssertEqual(VideoWords.duration(0), "0:00")
        XCTAssertEqual(VideoWords.duration(5.4), "0:05")
        XCTAssertEqual(VideoWords.duration(65), "1:05")
        XCTAssertEqual(VideoWords.duration(59.6), "1:00")
        XCTAssertEqual(VideoWords.duration(3599), "59:59")
        XCTAssertEqual(VideoWords.duration(3600), "1:00:00")
        XCTAssertEqual(VideoWords.duration(3725), "1:02:05")
        XCTAssertEqual(VideoWords.duration(.nan), "0:00")
        XCTAssertEqual(VideoWords.duration(-3), "0:00")
    }

    func testCodecNames() {
        XCTAssertEqual(VideoWords.codecName("avc1"), "H.264")
        XCTAssertEqual(VideoWords.codecName("hvc1"), "HEVC")
        XCTAssertEqual(VideoWords.codecName("hev1"), "HEVC")
        XCTAssertEqual(VideoWords.codecName("mp4a"), "AAC")
        XCTAssertEqual(VideoWords.codecName("apch"), "Apple ProRes 422 HQ")
        XCTAssertEqual(VideoWords.codecName("ac-3"), "Dolby Digital")
        XCTAssertEqual(VideoWords.codecName("zzzz"), "zzzz")
    }

    func testFourCCText() {
        XCTAssertEqual(VideoWords.fourCC(kCMVideoCodecType_H264), "avc1")
        XCTAssertEqual(VideoWords.fourCC(kAudioFormatMPEG4AAC), "aac ")
    }

    func testFormatNamesTheTypeAndTheExtension() {
        XCTAssertTrue(VideoWords.format(extension: "MOV").hasSuffix("(.mov)"))
        XCTAssertTrue(VideoWords.format(extension: "mp4").hasSuffix("(.mp4)"))
    }

    // MARK: Info lines

    func testInfoLinesForAReadVideo() {
        let facts = VideoFacts(duration: 125, videoCodec: "avc1", audioCodec: "mp4a", width: 1920, height: 1080)
        let lines = VideoWords.infoLines(name: "Reel.mov", extension: "mov", size: 2_000_000, state: .read(facts))
        XCTAssertEqual(lines[0], "Reel.mov")
        XCTAssertTrue(lines[1].hasPrefix("Format: ") && lines[1].hasSuffix("(.mov)"))
        XCTAssertEqual(lines[2], "Duration: 2:05")
        XCTAssertEqual(lines[3], "Codec: H.264, AAC")
        XCTAssertEqual(lines[4], "Frame size: 1920 x 1080")
        XCTAssertTrue(lines[5].hasPrefix("Size: "))
    }

    func testInfoLinesForTheOtherStates() {
        XCTAssertTrue(VideoWords.infoLines(name: "a.mov", extension: "mov", size: nil, state: .reading).contains("Reading..."))
        XCTAssertTrue(VideoWords.infoLines(name: "a.mov", extension: "mov", size: nil, state: .unavailable).contains("Not available"))
        let off = VideoWords.infoLines(name: "a.mov", extension: "mov", size: 10, state: .notDownloaded)
        XCTAssertTrue(off.contains("Not downloaded"))
        XCTAssertFalse(off.contains { $0.hasPrefix("Duration") })
    }

    func testInfoLinesWithPartialFactsSayNotAvailableForTheMissingParts() {
        let lines = VideoWords.infoLines(name: "a.mp4", extension: "mp4", size: nil, state: .read(VideoFacts(duration: 3)))
        XCTAssertTrue(lines.contains("Duration: 0:03"))
        XCTAssertTrue(lines.contains("Codec: Not available"))
        XCTAssertFalse(lines.contains { $0.hasPrefix("Frame size") })
    }

    // MARK: A real read

    func testReadingATinyGeneratedClip() async throws {
        let url = shoot.appending(path: "tiny.mov")
        try await writeClip(url, frames: 6)
        let read = await VideoReader.read(url)
        let facts = try XCTUnwrap(read.facts)
        XCTAssertEqual(try XCTUnwrap(facts.duration), 1.0, accuracy: 0.3)
        XCTAssertEqual(facts.videoCodec, "avc1")
        XCTAssertEqual(facts.width, 64)
        XCTAssertEqual(facts.height, 64)
        XCTAssertNil(facts.audioCodec)
        XCTAssertNotNil(read.poster)
    }

    func testReadingANonVideoGivesNoFactsAndNoPoster() async throws {
        try put("junk.mov")
        let read = await VideoReader.read(shoot.appending(path: "junk.mov"))
        XCTAssertNil(read.facts)
        XCTAssertNil(read.poster)
    }

    private func writeClip(_ url: URL, frames: Int) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 64])
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for i in 0..<frames {
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA, nil, &buffer)
            let pixels = try XCTUnwrap(buffer)
            CVPixelBufferLockBaseAddress(pixels, [])
            memset(CVPixelBufferGetBaseAddress(pixels), Int32(40 * i), CVPixelBufferGetBytesPerRow(pixels) * 64)
            CVPixelBufferUnlockBaseAddress(pixels, [])
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 5_000_000) }
            XCTAssertTrue(adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: 6)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)
    }
}
