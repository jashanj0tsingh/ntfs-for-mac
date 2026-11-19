import XCTest
@testable import NTFSCore

final class DriveServiceTests: XCTestCase {
    func test_listsExternalVolumesAndSkipsDiskImagesAndContainers() async throws {
        let runner = FakeCommandRunner()
        runner.respond(["list", "-plist", "external"], with: try Fixture.data("diskutil-list-external.plist"))
        for id in ["disk4s1", "disk4s2", "disk5s1"] {
            runner.respond(["info", "-plist", id], with: try Fixture.data("diskutil-info-\(id).plist"))
        }
        runner.respond(["info", "-plist", "disk2s1"], with: plist(["DeviceIdentifier": "disk2s1", "BusProtocol": "Disk Image", "Content": "Apple_APFS"]))
        runner.respond(["info", "-plist", "disk3s1"], with: plist(["DeviceIdentifier": "disk3s1", "BusProtocol": "Disk Image", "FilesystemType": "apfs", "MountPoint": "/Library/x"]))

        let sut = DriveService(runner: runner, probe: FakeProbe())
        let drives = try await sut.externalDrives()

        XCTAssertEqual(drives.map(\.id), ["disk4s1", "disk4s2", "disk5s1"])
        XCTAssertEqual(drives.map(\.fileSystem), [.fat, .ntfs, .ntfs])
        XCTAssertEqual(drives[2].name, "Seagate Backup Plus Drive")
        XCTAssertEqual(drives[2].kind, .external)
        XCTAssertEqual(drives[2].wholeDisk, "disk5")
        XCTAssertFalse(drives[2].isWritable)
        XCTAssertTrue(drives[2].needsWriteEnable)
    }

    func test_mountedVolumeStatsOverrideDiskutil() async throws {
        // After an ntfs-3g remount diskutil may not know about writability/free space; statfs does.
        let runner = FakeCommandRunner()
        runner.respond(["list", "-plist", "external"], with: plist(["AllDisksAndPartitions": [["DeviceIdentifier": "disk5", "Partitions": [["DeviceIdentifier": "disk5s1"]]]]]))
        runner.respond(["info", "-plist", "disk5s1"], with: try Fixture.data("diskutil-info-disk5s1.plist"))
        let probe = FakeProbe(stats: VolumeStats(isReadOnly: false, totalBytes: 2_000, freeBytes: 500, fileSystemTypeName: "macfuse"))

        let drives = try await DriveService(runner: runner, probe: probe).externalDrives()

        XCTAssertEqual(drives.first?.isWritable, true)
        XCTAssertEqual(drives.first?.totalBytes, 2_000)
        XCTAssertEqual(drives.first?.freeBytes, 500)
        XCTAssertEqual(drives.first?.needsWriteEnable, false)
    }

    func test_unmountedNTFSIsListedWithoutMountPoint() async throws {
        let runner = FakeCommandRunner()
        runner.respond(["list", "-plist", "external"], with: plist(["AllDisksAndPartitions": [["DeviceIdentifier": "disk7", "Partitions": [["DeviceIdentifier": "disk7s1"]]]]]))
        runner.respond(["info", "-plist", "disk7s1"], with: plist(["DeviceIdentifier": "disk7s1", "Content": "Windows_NTFS", "BusProtocol": "USB", "Size": 42]))

        let drives = try await DriveService(runner: runner, probe: FakeProbe()).externalDrives()

        XCTAssertEqual(drives.count, 1)
        XCTAssertNil(drives[0].mountPoint)
        XCTAssertEqual(drives[0].name, "disk7s1")
        XCTAssertEqual(drives[0].totalBytes, 42)
    }

    func test_oneBrokenPartitionDoesNotHideTheRest() async throws {
        let runner = FakeCommandRunner()
        runner.respond(["list", "-plist", "external"], with: plist(["AllDisksAndPartitions": [["DeviceIdentifier": "disk7", "Partitions": [["DeviceIdentifier": "disk7s1"], ["DeviceIdentifier": "disk7s2"]]]]]))
        runner.respond(["info", "-plist", "disk7s2"], with: plist(["DeviceIdentifier": "disk7s2", "FilesystemType": "ntfs", "BusProtocol": "USB"]))

        let drives = try await DriveService(runner: runner, probe: FakeProbe()).externalDrives()
        XCTAssertEqual(drives.map(\.id), ["disk7s2"])
    }

    func test_unpartitionedDiskIsListedAsAVolume() async throws {
        let runner = FakeCommandRunner()
        runner.respond(["list", "-plist", "external"], with: plist(["AllDisksAndPartitions": [["DeviceIdentifier": "disk8", "Content": "Windows_NTFS", "Partitions": [[String: Any]]()]]]))
        runner.respond(["info", "-plist", "disk8"], with: plist(["DeviceIdentifier": "disk8", "FilesystemType": "ntfs", "BusProtocol": "USB", "WholeDisk": true]))

        let drives = try await DriveService(runner: runner, probe: FakeProbe()).externalDrives()
        XCTAssertEqual(drives.map(\.id), ["disk8"])
        XCTAssertEqual(drives.first?.wholeDisk, "disk8")
    }

    func test_listFailurePropagates() async {
        let sut = DriveService(runner: FakeCommandRunner(), probe: FakeProbe())
        do { _ = try await sut.externalDrives(); XCTFail("expected throw") } catch {}
    }

    func test_macDriveDescribesStartupVolume() throws {
        let probe = FakeProbe(stats: VolumeStats(isReadOnly: true, totalBytes: 1_000, freeBytes: 400, fileSystemTypeName: "apfs"))
        let home = try makeTemporaryDirectory()
        let mac = DriveService(runner: FakeCommandRunner(), probe: probe, homeDirectory: home).macDrive()

        XCTAssertEqual(mac.id, Drive.macID)
        XCTAssertEqual(mac.kind, .mac)
        XCTAssertEqual(mac.mountPoint, home)
        XCTAssertEqual(mac.fileSystem, .apfs)
        XCTAssertEqual(mac.totalBytes, 1_000)
        XCTAssertTrue(mac.isWritable, "home folder is writable even though / is sealed")
        XCTAssertFalse(mac.needsWriteEnable)
    }

    func test_isAttachedChecksTheDeviceNodeStillExists() {
        let sut = DriveService(runner: FakeCommandRunner(), probe: FakeProbe())
        XCTAssertTrue(sut.isAttached(.stub(id: "null")))                 // /dev/null always exists
        XCTAssertFalse(sut.isAttached(.stub(id: "disk-unplugged-\(UUID())")))
    }

    func test_doesNotLeak() {
        let sut = DriveService(runner: FakeCommandRunner(), probe: FakeProbe())
        trackForMemoryLeaks(sut)
    }

    private func plist(_ dict: [String: Any]) -> Data {
        try! PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
    }
}

final class FakeCommandRunner: CommandRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var responses: [[String]: CommandResult] = [:]
    private(set) var calls: [(String, [String])] = []
    private(set) var launches: [[String]] = []

    func launch(_ executable: String, _ arguments: [String]) { lock.withLock { launches.append(arguments) } }

    func respond(_ args: [String], with stdout: Data, status: Int32 = 0) {
        lock.withLock { responses[args] = CommandResult(status: status, stdout: stdout, stderr: Data()) }
    }

    func run(_ executable: String, _ arguments: [String]) async throws -> CommandResult {
        try lock.withLock {
            calls.append((executable, arguments))
            guard let response = responses[arguments] else { throw CommandError.failed(status: 1, message: "no fake for \(arguments)") }
            return response
        }
    }
}

struct FakeProbe: VolumeProbing {
    var stats: VolumeStats?
    func stats(at url: URL) -> VolumeStats? { stats }
}
