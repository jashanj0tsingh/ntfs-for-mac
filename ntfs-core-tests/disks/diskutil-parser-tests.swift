import XCTest
@testable import NTFSCore

final class DiskutilParserTests: XCTestCase {
    func test_parsesNTFSPartitionInfo() throws {
        let info = try DiskutilParser.parseInfo(Fixture.data("diskutil-info-disk5s1.plist"))

        XCTAssertEqual(info.deviceIdentifier, "disk5s1")
        XCTAssertEqual(info.deviceNode, "/dev/disk5s1")
        XCTAssertEqual(info.parentWholeDisk, "disk5")
        XCTAssertEqual(info.volumeName, "Seagate Backup Plus Drive")
        XCTAssertEqual(info.mountPoint, "/Volumes/Seagate Backup Plus Drive")
        XCTAssertEqual(info.fileSystem, .ntfs)
        XCTAssertEqual(info.busProtocol, "USB")
        XCTAssertEqual(info.totalBytes, 1_500_300_857_344)
        XCTAssertEqual(info.freeBytes, 1_101_662_920_704)
        XCTAssertFalse(info.isWritableVolume)
        XCTAssertFalse(info.isInternal)
        XCTAssertTrue(info.isEjectable)
    }

    func test_parsesFATPartitionInfo() throws {
        let info = try DiskutilParser.parseInfo(Fixture.data("diskutil-info-disk4s1.plist"))
        XCTAssertEqual(info.fileSystem, .fat)
        XCTAssertEqual(info.volumeName, "MACDATA")
        XCTAssertTrue(info.isWritableVolume)
    }

    func test_parseInfoRejectsGarbage() {
        XCTAssertThrowsError(try DiskutilParser.parseInfo(Data("nope".utf8)))
        XCTAssertThrowsError(try DiskutilParser.parseInfo(plist(["Size": 1])))  // no DeviceIdentifier
    }

    func test_missingOptionalFieldsFallBackSafely() throws {
        let info = try DiskutilParser.parseInfo(plist(["DeviceIdentifier": "disk9s1"]))
        XCTAssertEqual(info.deviceNode, "/dev/disk9s1")
        XCTAssertNil(info.mountPoint)
        XCTAssertNil(info.volumeName)
        XCTAssertNil(info.fileSystem)
        XCTAssertEqual(info.totalBytes, 0)
        XCTAssertEqual(info.freeBytes, 0)
    }

    func test_emptyMountPointIsTreatedAsUnmounted() throws {
        let info = try DiskutilParser.parseInfo(plist(["DeviceIdentifier": "disk9s1", "MountPoint": "", "VolumeName": ""]))
        XCTAssertNil(info.mountPoint)
        XCTAssertNil(info.volumeName)
    }

    func test_listsVolumeIdentifiersFromExternalList() throws {
        let ids = try DiskutilParser.parseVolumeIdentifiers(Fixture.data("diskutil-list-external.plist"))
        XCTAssertEqual(ids, ["disk2s1", "disk3s1", "disk4s1", "disk4s2", "disk5s1"])
    }

    func test_listRejectsGarbage() {
        XCTAssertThrowsError(try DiskutilParser.parseVolumeIdentifiers(Data("nope".utf8)))
    }

    private func plist(_ dict: [String: Any]) -> Data {
        try! PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
    }
}
