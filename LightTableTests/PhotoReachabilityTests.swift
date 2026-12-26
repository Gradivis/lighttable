import XCTest

/// Slice 1: a photo on a drive that is not connected gets a warning symbol; one drive check per drive.
final class PhotoReachabilityTests: XCTestCase {
    private var root: URL!
    private var volumes: URL!
    private var checked: [String] = []

    override func setUpWithError() throws {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let real = realpath(LightTestRunRoot.path, &buffer) != nil ? String(cString: buffer) : LightTestRunRoot.path
        root = URL(fileURLWithPath: real, isDirectory: true).appending(path: "PhotoReachability/\(UUID().uuidString)", directoryHint: .isDirectory)
        volumes = root.appending(path: "Volumes", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: volumes, withIntermediateDirectories: true)
        checked = []
    }

    /// A probe where only the named drives are mounted; counts every drive it is asked about.
    private func guardian(mounted: [String]) -> VolumeGuard {
        let present = Set(mounted.map { volumes.appending(path: $0).path })
        let probe = VolumeProbe(volumesRoot: volumes, bootRoot: root.appending(path: "boot"), facts: { [self] url in
            checked.append(url.path)
            return present.contains(url.path) ? VolumeFacts(mountPoint: url.path, uuid: "U-\(url.lastPathComponent)", isLocal: true) : nil
        })
        return VolumeGuard(name: "RAW Workbench", probe: probe)
    }

    private func photo(_ drive: String, _ name: String) -> String {
        volumes.appending(path: "\(drive)/Shoot/\(name)").path
    }

    func testAPhotoOnAConnectedDriveIsReachable() {
        let g = guardian(mounted: ["Bench"])
        let reach = PhotoReachability.scan([photo("Bench", "a.CR2")], guard: g)
        XCTAssertNil(reach.unreachableDrive(for: photo("Bench", "a.CR2"), guard: g))
    }

    func testAPhotoOnAMissingDriveIsUnreachableAndNamesTheDrive() {
        let g = guardian(mounted: ["Bench"])
        let reach = PhotoReachability.scan([photo("Bench", "a.CR2"), photo("Vault", "b.CR2")], guard: g)
        XCTAssertNil(reach.unreachableDrive(for: photo("Bench", "a.CR2"), guard: g))
        XCTAssertEqual(reach.unreachableDrive(for: photo("Vault", "b.CR2"), guard: g), "Vault")
    }

    func testAPhotoOffTheVolumesFolderIsNeverUnreachable() throws {
        // An iCloud placeholder (dataless) lives on the startup disk: no drive, so no warning.
        let local = root.appending(path: "Photography/placeholder.CR2")
        try FileManager.default.createDirectory(at: local.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: local.path, contents: Data())
        let g = guardian(mounted: [])
        let reach = PhotoReachability.scan([local.path], guard: g)
        XCTAssertNil(reach.unreachableDrive(for: local.path, guard: g))
        XCTAssertTrue(checked.isEmpty)
    }

    func testTheDriveIsCheckedOncePerDriveNotPerPhoto() {
        let g = guardian(mounted: ["Bench"])
        let paths = (0..<50).map { photo("Bench", "\($0).CR2") } + (0..<50).map { photo("Vault", "\($0).CR2") }
        _ = PhotoReachability.scan(paths, guard: g)
        XCTAssertEqual(checked.filter { $0.hasSuffix("/Bench") }.count, 1)
        XCTAssertEqual(checked.filter { $0.hasSuffix("/Vault") }.count, 1)
    }
}
