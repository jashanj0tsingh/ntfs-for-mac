import Foundation

public enum WriteSessionError: Error, Equatable, LocalizedError {
    case notNTFS
    case noDevice
    case volumeBusy(String)

    public var errorDescription: String? {
        switch self {
        case .notNTFS: "Only NTFS drives need write access enabled."
        case .noDevice: "This drive has no usable device."
        case .volumeBusy(let name): "“\(name)” is in use by another app. Close any open files on it and try again."
        }
    }
}

public protocol NTFSVolumeOpening: Sendable {
    func open(device: String, writable: Bool) async throws -> NTFSVolume
}

/// Opens raw devices through authopen (system password prompt).
public struct AuthopenVolumeOpener: NTFSVolumeOpening {
    public init() {}
    public func open(device: String, writable: Bool) async throws -> NTFSVolume {
        try await NTFSVolume.open(device: device, writable: writable)
    }
}

/// Takes NTFS drives over from macOS's read-only driver for writing, and hands them back.
@MainActor
public final class WriteSessionManager {
    private static let diskutil = "/usr/sbin/diskutil"
    private let runner: CommandRunning
    private let opener: NTFSVolumeOpening
    private var sessions: [String: NTFSVolume] = [:]

    public init(runner: CommandRunning = ProcessCommandRunner(), opener: NTFSVolumeOpening = AuthopenVolumeOpener()) {
        self.runner = runner; self.opener = opener
    }

    public func isWriting(_ driveID: String) -> Bool { sessions[driveID] != nil }
    public func volume(for driveID: String) -> NTFSVolume? { sessions[driveID] }

    /// Unmounts the drive from macOS, then opens it read/write in-process.
    /// If Windows left it hibernated, the returned volume is read-only (check `info().isReadOnly`).
    public func enableWriting(_ drive: Drive) async throws -> NTFSVolume {
        if let existing = sessions[drive.id] { return existing }
        guard drive.fileSystem == .ntfs else { throw WriteSessionError.notNTFS }
        guard let device = drive.deviceNode, let raw = drive.rawDeviceNode else { throw WriteSessionError.noDevice }

        if drive.isMounted {
            let result = try await runner.run(Self.diskutil, ["unmount", device])
            guard result.status == 0 else { throw WriteSessionError.volumeBusy(drive.name) }
        }
        do {
            let volume = try await opener.open(device: raw, writable: true)
            sessions[drive.id] = volume
            return volume
        } catch {
            _ = try? await runner.run(Self.diskutil, ["mount", device])
            throw error
        }
    }

    /// Flushes, unmounts and gives the drive back to macOS (read-only, visible in Finder again).
    public func finishWriting(_ driveID: String, deviceNode: String? = nil) async throws {
        guard let volume = sessions[driveID] else { return }
        try volume.close()
        sessions[driveID] = nil
        let device = deviceNode ?? "/dev/\(driveID)"
        _ = try? await runner.run(Self.diskutil, ["mount", device])
    }

    public func eject(_ drive: Drive) async throws {
        if let volume = sessions[drive.id] {
            try volume.close()
            sessions[drive.id] = nil
        }
        guard let whole = drive.wholeDisk else { throw WriteSessionError.noDevice }
        _ = try await runner.output(Self.diskutil, ["eject", whole])
    }

    /// Forgets a session whose drive was unplugged (nothing to flush or remount).
    public func discard(_ driveID: String) {
        try? sessions[driveID]?.close()
        sessions[driveID] = nil
    }

    /// Best-effort synchronous release (app termination).
    public func closeAll() {
        for volume in sessions.values { try? volume.close() }
        sessions.removeAll()
    }
}
