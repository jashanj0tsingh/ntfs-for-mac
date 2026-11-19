import XCTest
@testable import NTFSCore

final class VolumeStatProbeTests: XCTestCase {
    func test_temporaryDirectoryIsWritableWithCapacity() throws {
        let stats = try XCTUnwrap(StatfsVolumeProbe().stats(at: makeTemporaryDirectory()))
        XCTAssertFalse(stats.isReadOnly)
        XCTAssertGreaterThan(stats.totalBytes, 0)
        XCTAssertGreaterThan(stats.freeBytes, 0)
        XCTAssertLessThanOrEqual(stats.freeBytes, stats.totalBytes)
        XCTAssertFalse(stats.fileSystemTypeName.isEmpty)
    }

    func test_sealedSystemVolumeIsReadOnly() throws {
        let stats = try XCTUnwrap(StatfsVolumeProbe().stats(at: URL(fileURLWithPath: "/")))
        XCTAssertTrue(stats.isReadOnly)
        XCTAssertEqual(stats.fileSystemTypeName, "apfs")
    }

    func test_missingPathReturnsNil() {
        XCTAssertNil(StatfsVolumeProbe().stats(at: URL(fileURLWithPath: "/definitely/not/here/\(UUID())")))
    }
}
