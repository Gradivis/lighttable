import XCTest

/// Where the tests that need the approved real CR2 and the real `lightcraft-cli` find them. Each one throws an XCTSkip
/// that names the missing path, so a skipped run says what to set (LT_RAW_SAMPLE for the sample, LT_CLI for the CLI).
enum RealSample {
    /// PERF0: the public pixls.us CR2, the measurement default; never a private photo.
    static let publicCR2 = TestSamples.folder + "/0-lrtest/pixls/5G4A9394.CR2"

    static func cr2() throws -> URL {
        let path = ProcessInfo.processInfo.environment["LT_RAW_SAMPLE"] ?? publicCR2
        try XCTSkipUnless(FileManager.default.fileExists(atPath: path), "no raw sample at \(path): set LT_RAW_SAMPLE to the approved CR2")
        return URL(fileURLWithPath: path)
    }

    static func cli() throws -> String {
        let path = ProcessInfo.processInfo.environment["LT_CLI"] ?? "/opt/homebrew/bin/lightcraft-cli"
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: path), "no lightcraft-cli at \(path): set LT_CLI to it")
        return path
    }
}
