import Foundation

public protocol DriveListing: Sendable {
    func externalDrives() async throws -> [Drive]
    func macDrive() -> Drive
    /// True while the drive's device node still exists, even if `diskutil` failed to describe it.
    func isAttached(_ drive: Drive) -> Bool
}

/// Discovers external volumes (via `diskutil`) and describes the Mac's own storage.
public final class DriveService: DriveListing {
    private let runner: CommandRunning
    private let probe: VolumeProbing
    private let homeDirectory: URL
    private static let diskutil = "/usr/sbin/diskutil"

    public init(runner: CommandRunning = ProcessCommandRunner(),
                probe: VolumeProbing = StatfsVolumeProbe(),
                homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.runner = runner; self.probe = probe; self.homeDirectory = homeDirectory
    }

    public func externalDrives() async throws -> [Drive] {
        let list = try await runner.output(Self.diskutil, ["list", "-plist", "external"])
        let ids = try DiskutilParser.parseVolumeIdentifiers(list)
        var drives: [Drive] = []
        for id in ids {
            guard let data = try? await runner.output(Self.diskutil, ["info", "-plist", id]),
                  let info = try? DiskutilParser.parseInfo(data),
                  let drive = makeDrive(info) else { continue }
            drives.append(drive)
        }
        return drives
    }

    public func isAttached(_ drive: Drive) -> Bool {
        drive.deviceNode.map { FileManager.default.fileExists(atPath: $0) } ?? false
    }

    public func macDrive() -> Drive {
        let stats = probe.stats(at: homeDirectory)
        return Drive(id: Drive.macID, name: Host.current().localizedName ?? "This Mac", kind: .mac,
                     fileSystem: .apfs, mountPoint: homeDirectory, deviceNode: nil, wholeDisk: nil,
                     busProtocol: nil, totalBytes: stats?.totalBytes ?? 0, freeBytes: stats?.freeBytes ?? 0,
                     isWritable: true)
    }

    private func makeDrive(_ info: DiskInfo) -> Drive? {
        guard !info.isInternal, info.busProtocol != "Disk Image", let fileSystem = info.fileSystem else { return nil }
        let mountPoint = info.mountPoint.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let stats = mountPoint.flatMap { probe.stats(at: $0) }
        return Drive(
            id: info.deviceIdentifier,
            name: info.volumeName ?? info.deviceIdentifier,
            kind: .external,
            fileSystem: fileSystem,
            mountPoint: mountPoint,
            deviceNode: info.deviceNode,
            wholeDisk: info.parentWholeDisk ?? info.deviceIdentifier,
            busProtocol: info.busProtocol,
            totalBytes: stats?.totalBytes ?? info.totalBytes,
            freeBytes: stats?.freeBytes ?? info.freeBytes,
            isWritable: mountPoint != nil && (stats.map { !$0.isReadOnly } ?? info.isWritableVolume))
    }
}
