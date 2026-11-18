import XCTest
@testable import NTFSCore

final class DriveTests: XCTestCase {
    func test_usageMath() {
        let drive = Drive.stub(total: 1_000, free: 250)
        XCTAssertEqual(drive.usedBytes, 750)
        XCTAssertEqual(drive.usedFraction, 0.75, accuracy: 0.0001)
    }

    func test_usageFractionIsZeroForUnknownCapacity() {
        XCTAssertEqual(Drive.stub(total: 0, free: 0).usedFraction, 0)
        XCTAssertEqual(Drive.stub(total: 10, free: 20).usedBytes, 0)
    }

    func test_readOnlyMountedNTFSNeedsWriteEnable() {
        XCTAssertTrue(Drive.stub(fileSystem: .ntfs, writable: false).needsWriteEnable)
        XCTAssertFalse(Drive.stub(fileSystem: .ntfs, writable: true).needsWriteEnable)
        XCTAssertFalse(Drive.stub(fileSystem: .fat, writable: false).needsWriteEnable)
        XCTAssertTrue(Drive.stub(fileSystem: .ntfs, writable: false, mountPoint: nil).needsWriteEnable)
    }

    func test_isMounted() {
        XCTAssertTrue(Drive.stub().isMounted)
        XCTAssertFalse(Drive.stub(mountPoint: nil).isMounted)
    }
}

extension Drive {
    static func stub(
        id: String = "disk9s1",
        name: String = "Stub",
        kind: Kind = .external,
        fileSystem: FileSystemKind = .ntfs,
        total: Int64 = 100,
        free: Int64 = 50,
        writable: Bool = false,
        mountPoint: URL? = URL(fileURLWithPath: "/Volumes/Stub")
    ) -> Drive {
        Drive(id: id, name: name, kind: kind, fileSystem: fileSystem, mountPoint: mountPoint,
              deviceNode: "/dev/\(id)", wholeDisk: "disk9", busProtocol: "USB",
              totalBytes: total, freeBytes: free, isWritable: writable)
    }
}

final class DriveDeviceNodeTests: XCTestCase {
    func test_rawDeviceNodeUsesCharacterDevice() {
        XCTAssertEqual(Drive.stub(id: "disk5s1").rawDeviceNode, "/dev/rdisk5s1")
        var drive = Drive.stub()
        drive.deviceNode = nil
        XCTAssertNil(drive.rawDeviceNode)
    }
}
