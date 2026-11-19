import Foundation
import Synchronization
internal import NTFSBridge

public struct NTFSError: Error, Equatable, LocalizedError {
    public let code: Int32
    public let operation: String

    public init(code: Int32, operation: String) { self.code = code; self.operation = operation }

    public var errorDescription: String? {
        let reason: String
        switch code {
        case EACCES where operation == "authorize": reason = "Administrator authorization was cancelled or denied."
        case EPERM where operation == "mount": reason = "Windows left this drive in use (Fast Startup or hibernation). Shut Windows down fully, then try again."
        case EROFS: reason = "The drive is open read-only."
        case ENOTEMPTY: reason = "The folder isn’t empty."
        case ENOSPC: reason = "There isn’t enough free space on the drive."
        case ECANCELED: reason = "Cancelled."
        case EBUSY: reason = "Files on the drive are still in use."
        default: reason = String(cString: strerror(code))
        }
        return "Couldn’t \(operation): \(reason)"
    }
}

public struct NTFSVolumeInfo: Equatable, Sendable {
    public var label: String
    public var version: String
    public var clusterSize: Int
    public var sectorSize: Int
    public var mftRecordSize: Int
    public var totalBytes: Int64
    public var freeBytes: Int64
    public var isReadOnly: Bool
    public var wasDirty: Bool
}

public struct NTFSIOStats: Equatable, Sendable {
    public var reads: Int64, writes: Int64, readBytes: Int64, writeBytes: Int64
}

/// An NTFS volume opened in-process on a raw device (or image file) via libntfs-3g.
/// libntfs-3g isn't thread-safe, so every bridge call holds `lock`; callers may use it from any thread.
public final class NTFSVolume: @unchecked Sendable {
    public let name: String
    let lock = NSLock()
    private let lastInfo = Mutex<NTFSVolumeInfo?>(nil)
    private let closing = Mutex(false)
    private var handle: OpaquePointer?
    private var openFiles = 0

    private init(name: String, handle: OpaquePointer) {
        self.name = name; self.handle = handle
    }

    deinit {
        if let handle { _ = nb_unmount(handle) }
    }

    /// Mounts an open descriptor (raw device or image). Takes ownership of `fd`.
    public static func mount(fileDescriptor fd: Int32, name: String, readOnly: Bool) throws -> NTFSVolume {
        var handle: OpaquePointer?
        let rc = nb_mount(fd, name, readOnly ? 1 : 0, &handle)
        guard rc == 0, let handle else { throw NTFSError(code: rc == 0 ? EIO : rc, operation: "mount") }
        return NTFSVolume(name: name, handle: handle)
    }

    /// Gets a descriptor through authopen (system admin prompt when needed) and mounts it.
    /// macOS must have unmounted the volume first.
    public static func open(device path: String, writable: Bool) async throws -> NTFSVolume {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var fd: Int32 = -1
                let rc = nb_authopen(path, writable ? 1 : 0, &fd)
                guard rc == 0 else { return continuation.resume(throwing: NTFSError(code: rc, operation: "authorize")) }
                continuation.resume(with: Result { try mount(fileDescriptor: fd, name: path, readOnly: !writable) })
            }
        }
    }

    // MARK: Serialised access

    func withHandle<T>(_ operation: String, _ body: (OpaquePointer) throws -> T) throws -> T {
        // Once closing has started, fail at once rather than queue: the lock isn't fair, so a busy walker
        // (e.g. folder totals) could otherwise keep winning it and hold up close() indefinitely.
        if isClosing { throw NTFSError(code: ECANCELED, operation: operation) }
        return try lock.withLock {
            if isClosing { throw NTFSError(code: ECANCELED, operation: operation) }
            guard let handle else { throw NTFSError(code: EBADF, operation: operation) }
            return try body(handle)
        }
    }

    /// True while close() is in progress.
    var isClosing: Bool { closing.withLock { $0 } }

    static func check(_ rc: Int32, _ operation: String) throws {
        if rc != 0 { throw NTFSError(code: rc, operation: operation) }
    }

    func fileClosed() { lock.withLock { openFiles -= 1 } }

    // MARK: Volume

    /// libntfs-3g's per-operation debug/trace logging (on only if it was built with DEBUG).
    static var isLibraryTraceLoggingEnabled: Bool { nb_trace_logging_enabled() != 0 }

    public func info() throws -> NTFSVolumeInfo {
        let info = try withHandle("read drive info", Self.readInfo)
        lastInfo.withLock { $0 = info }
        return info
    }

    /// For the UI: fresh figures when the volume is idle, otherwise the last known ones. It never waits for
    /// the lock, which a copy holds for each chunk it writes. Nil once the volume is closed.
    public func latestInfo() -> NTFSVolumeInfo? {
        guard lock.try() else { return lastInfo.withLock { $0 } }
        defer { lock.unlock() }
        guard let handle, let info = try? Self.readInfo(handle) else { return nil }
        lastInfo.withLock { $0 = info }
        return info
    }

    private static func readInfo(_ h: OpaquePointer) throws -> NTFSVolumeInfo {
        var i = nb_info()
        try check(nb_get_info(h, &i), "read drive info")
        let label = withUnsafeBytes(of: i.label) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return NTFSVolumeInfo(label: label, version: "\(i.major_ver).\(i.minor_ver)", clusterSize: Int(i.cluster_size),
                              sectorSize: Int(i.sector_size), mftRecordSize: Int(i.mft_record_size),
                              totalBytes: i.total_bytes, freeBytes: i.free_bytes,
                              isReadOnly: i.read_only != 0, wasDirty: i.was_dirty != 0)
    }

    public func ioStats() -> NTFSIOStats {
        (try? withHandle("read stats") { h in
            var s = nb_io_stats()
            nb_get_io_stats(h, &s)
            return NTFSIOStats(reads: s.reads, writes: s.writes, readBytes: s.read_bytes, writeBytes: s.write_bytes)
        }) ?? NTFSIOStats(reads: 0, writes: 0, readBytes: 0, writeBytes: 0)
    }

    public func sync() throws {
        try withHandle("flush") { try Self.check(nb_sync($0), "flush") }
    }

    /// Flushes and unmounts. Safe to call more than once; refuses while files are open.
    /// Flushes and unmounts. Other operations fail with ECANCELED from the moment this starts; it waits only for
    /// the one in progress. Throws EBUSY (and leaves the volume usable) while files are open.
    public func close() throws {
        closing.withLock { $0 = true }
        try lock.withLock {
            defer { closing.withLock { $0 = false } }   // done: closed (EBADF from now on) or still open (EBUSY)
            guard let handle else { return }
            guard openFiles == 0 else { throw NTFSError(code: EBUSY, operation: "unmount") }
            self.handle = nil
            try Self.check(nb_unmount(handle), "unmount")
        }
    }

    // MARK: Browsing

    public func list(_ path: String, showSystem: Bool = false) throws -> [FileItem] {
        try withHandle("list folder") { try Self.list($0, path, showSystem) }
    }

    public func stat(_ path: String) throws -> FileItem {
        try withHandle("read item") { h in
            let collector = EntryCollector(parent: (path as NSString).deletingLastPathComponent)
            try withExtendedLifetime(collector) {
                try Self.check(nb_stat(h, path, collectEntry, Unmanaged.passUnretained(collector).toOpaque()), "read item")
            }
            guard let item = collector.items.first else { throw NTFSError(code: ENOENT, operation: "read item") }
            return item
        }
    }

    private static func list(_ h: OpaquePointer, _ path: String, _ showSystem: Bool) throws -> [FileItem] {
        let collector = EntryCollector(parent: path)
        try withExtendedLifetime(collector) {
            try check(nb_list(h, path, showSystem ? 1 : 0, collectEntry, Unmanaged.passUnretained(collector).toOpaque()), "list folder")
        }
        return collector.items.sorted(by: FileSort())
    }

    public func createDirectory(_ path: String) throws {
        try withHandle("create folder") { try Self.check(nb_mkdir($0, path), "create folder") }
    }

    /// Removes a file or an empty folder.
    public func remove(_ path: String) throws {
        try withHandle("delete") { try Self.check(nb_remove($0, path), "delete") }
    }

    /// Renames a file or folder within its folder. `name` is the new name, not a path.
    public func rename(_ path: String, to name: String) throws {
        try withHandle("rename") { try Self.check(nb_rename($0, path, name), "rename") }
    }

    public func removeRecursively(_ path: String) throws {
        try withHandle("delete") { h in
            func remove(_ path: String) throws {
                for child in try Self.list(h, path, true) where child.isDirectory { try remove(child.path) }
                for child in try Self.list(h, path, true) where !child.isDirectory { try Self.check(nb_remove(h, child.path), "delete") }
                try Self.check(nb_remove(h, path), "delete")
            }
            var isDirectory = false
            let collector = EntryCollector(parent: "/")
            try withExtendedLifetime(collector) {
                try Self.check(nb_stat(h, path, collectEntry, Unmanaged.passUnretained(collector).toOpaque()), "delete")
            }
            isDirectory = collector.items.first?.isDirectory ?? false
            if isDirectory { try remove(path) } else { try Self.check(nb_remove(h, path), "delete") }
        }
    }

    // MARK: Files

    public func openFile(_ path: String) throws -> NTFSFileReader {
        try withHandle("open file") { h in
            var file: OpaquePointer?
            var size: Int64 = 0
            try Self.check(nb_open(h, path, &file, &size), "open file")
            openFiles += 1
            return NTFSFileReader(volume: self, file: file!, size: size)
        }
    }

    /// Creates or replaces `path`, preallocating `size` bytes. Giving the date now (the one it will be closed
    /// with) saves rewriting the file's bookkeeping when it's closed.
    public func createFile(_ path: String, size: Int64, modified: Date? = nil) throws -> NTFSFileWriter {
        try withHandle("create file") { h in
            var file: OpaquePointer?
            try Self.check(nb_create(h, path, size, modified.map(unixSeconds) ?? 0, &file), "create file")
            openFiles += 1
            return NTFSFileWriter(volume: self, file: file!)
        }
    }
}

public final class NTFSFileReader: @unchecked Sendable {
    private let volume: NTFSVolume
    private var file: OpaquePointer?
    public let size: Int64

    init(volume: NTFSVolume, file: OpaquePointer, size: Int64) {
        self.volume = volume; self.file = file; self.size = size
    }

    deinit { close() }

    /// Reads up to `count` bytes at `offset`; returns the number read (0 at end of file).
    public func read(into buffer: UnsafeMutableRawPointer, count: Int, at offset: Int64) throws -> Int {
        try volume.withHandle("read file") { _ in
            guard let file else { throw NTFSError(code: EBADF, operation: "read file") }
            let n = nb_pread(file, buffer, Int64(count), offset)
            if n < 0 { throw NTFSError(code: Int32(-n), operation: "read file") }
            return Int(n)
        }
    }

    public func close() {
        let wasOpen: Bool = volume.lock.withLock {
            guard let file else { return false }
            _ = nb_close(file, 0)
            self.file = nil
            return true
        }
        if wasOpen { volume.fileClosed() }
    }
}

public final class NTFSFileWriter: @unchecked Sendable {
    private let volume: NTFSVolume
    private var file: OpaquePointer?

    init(volume: NTFSVolume, file: OpaquePointer) {
        self.volume = volume; self.file = file
    }

    deinit { try? close(modified: nil) }

    public func write(_ buffer: UnsafeRawPointer, count: Int, at offset: Int64) throws {
        try volume.withHandle("write file") { _ in
            guard let file else { throw NTFSError(code: EBADF, operation: "write file") }
            let n = nb_pwrite(file, buffer, Int64(count), offset)
            if n < 0 { throw NTFSError(code: Int32(-n), operation: "write file") }
            if n != count { throw NTFSError(code: ENOSPC, operation: "write file") }
        }
    }

    /// Trims to the bytes written and stamps the modification date.
    public func close(modified: Date?) throws {
        let rc: Int32? = volume.lock.withLock {
            guard let file else { return nil }
            self.file = nil
            return nb_close(file, modified.map(unixSeconds) ?? 0)
        }
        guard let rc else { return }
        volume.fileClosed()
        try NTFSVolume.check(rc, "finish file")
    }
}

/// Whole seconds, as the bridge stores them (create and close must agree).
private func unixSeconds(_ date: Date) -> Int64 { Int64(date.timeIntervalSince1970) }

// MARK: - Listing callback

private final class EntryCollector {
    let parent: String
    var items: [FileItem] = []
    init(parent: String) { self.parent = parent }
}

private let collectEntry: nb_list_cb = { context, entry in
    guard let context, let entry else { return 0 }
    let collector = Unmanaged<EntryCollector>.fromOpaque(context).takeUnretainedValue()
    let e = entry.pointee
    let name = String(cString: e.name)
    let path = collector.parent == "/" ? "/" + name : collector.parent + "/" + name
    let reparsePoint: UInt32 = 0x400
    collector.items.append(FileItem(
        path: path, name: name, isDirectory: e.is_dir != 0, isSymlink: (e.attributes & reparsePoint) != 0,
        isHidden: e.hidden != 0 || name.hasPrefix("."), size: e.is_dir != 0 ? nil : e.size,
        modified: Date(timeIntervalSince1970: TimeInterval(e.mtime))))
    return 0
}
