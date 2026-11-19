import Foundation

public enum WriteSessionError: Error, Equatable, LocalizedError {
    case notNTFS
    case noDevice
    case volumeBusy(String)
    /// Opening for writing failed, and so did giving the drive back to macOS.
    case remountFailed(String)

    public var errorDescription: String? {
        switch self {
        case .remountFailed(let why): "macOS couldn’t mount the drive again (\(why))."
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
    private var sessions: [String: (volume: NTFSVolume, device: String)] = [:]

    public init(runner: CommandRunning = ProcessCommandRunner(), opener: NTFSVolumeOpening = AuthopenVolumeOpener()) {
        self.runner = runner; self.opener = opener
    }

    public func isWriting(_ driveID: String) -> Bool { sessions[driveID] != nil }
    public func volume(for driveID: String) -> NTFSVolume? { sessions[driveID]?.volume }

    /// Unmounts the drive from macOS, then opens it read/write in-process.
    /// If Windows left it hibernated, the returned volume is read-only (check `info().isReadOnly`).
    /// If opening fails (e.g. the password prompt was cancelled), a drive that was mounted is mounted again;
    /// `onRestoring` is called first so the UI can say so. If that remount fails, throws `remountFailed`.
    public func enableWriting(_ drive: Drive, onRestoring: () -> Void = {}) async throws -> NTFSVolume {
        if let existing = sessions[drive.id] { return existing.volume }
        guard drive.fileSystem == .ntfs else { throw WriteSessionError.notNTFS }
        guard let device = drive.deviceNode, let raw = drive.rawDeviceNode else { throw WriteSessionError.noDevice }

        if drive.isMounted {
            let result = try await runner.run(Self.diskutil, ["unmount", device])
            guard result.status == 0 else { throw WriteSessionError.volumeBusy(drive.name) }
        }
        do {
            let volume = try await opener.open(device: raw, writable: true)
            sessions[drive.id] = (volume, device)
            return volume
        } catch {
            if drive.isMounted {
                onRestoring()
                do { _ = try await runner.output(Self.diskutil, ["mount", device]) }
                catch { throw WriteSessionError.remountFailed(error.localizedDescription) }
            }
            throw error
        }
    }

    /// Flushes and closes the volume, then asks macOS to mount it again (read-only, visible in Finder). macOS may
    /// take a while: it checks the volume first. If that mount fails, this throws, but the changes are already saved
    /// and the session is over.
    public func finishWriting(_ driveID: String, deviceNode: String? = nil) async throws {
        guard let session = sessions[driveID] else { return }
        try await Self.close(session.volume)
        sessions[driveID] = nil
        _ = try await runner.output(Self.diskutil, ["mount", deviceNode ?? session.device])
    }

    /// Flushing can take a while on a USB drive; never do it on the main thread.
    private static func close(_ volume: NTFSVolume) async throws {
        try await Task.detached(priority: .userInitiated) { try volume.close() }.value
    }

    /// Asks macOS to mount a drive it left unmounted.
    public func mount(_ drive: Drive) async throws {
        guard let device = drive.deviceNode else { throw WriteSessionError.noDevice }
        _ = try await runner.output(Self.diskutil, ["mount", device])
    }

    public func eject(_ drive: Drive) async throws {
        if let session = sessions[drive.id] {
            try await Self.close(session.volume)
            sessions[drive.id] = nil
        }
        guard let whole = drive.wholeDisk else { throw WriteSessionError.noDevice }
        _ = try await runner.output(Self.diskutil, ["eject", whole])
    }

    /// Forgets a session whose drive was unplugged (nothing to flush or remount).
    public func discard(_ driveID: String) {
        try? sessions[driveID]?.volume.close()
        sessions[driveID] = nil
    }

    /// Best-effort synchronous release (app termination): flushes and closes every volume, then hands each drive
    /// back to macOS without waiting, since the app is about to exit.
    public func closeAll() {
        for session in sessions.values where (try? session.volume.close()) != nil {
            runner.launch(Self.diskutil, ["mount", session.device])
        }
        sessions.removeAll()
    }
}
