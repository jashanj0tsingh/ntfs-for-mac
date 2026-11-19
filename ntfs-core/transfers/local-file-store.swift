import Foundation

/// The Mac's own file systems, via POSIX I/O tuned for big sequential transfers.
public final class LocalFileStore: FileStore {
    public let id = "local"
    public let isWritable: Bool

    /// `isWritable: false` for volumes macOS mounted read-only (e.g. NTFS before a write session).
    public init(isWritable: Bool = true) { self.isWritable = isWritable }

    public func list(_ path: String, showHidden: Bool) throws -> [FileItem] {
        try DirectoryLister().list(URL(fileURLWithPath: path, isDirectory: true), showHidden: showHidden)
    }

    public func item(at path: String) throws -> FileItem {
        let url = URL(fileURLWithPath: path)
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isHiddenKey, .fileSizeKey, .contentModificationDateKey])
        let isDirectory = values.isDirectory ?? false
        return FileItem(path: path, name: url.lastPathComponent, isDirectory: isDirectory, isSymlink: values.isSymbolicLink ?? false,
                        isHidden: values.isHidden ?? false, size: isDirectory ? nil : values.fileSize.map(Int64.init),
                        modified: values.contentModificationDate)
    }

    public func exists(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0
    }

    public func createDirectory(_ path: String) throws {
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    }

    public func remove(_ path: String) throws {
        try FileManager.default.removeItem(atPath: path)
    }

    public func rename(_ path: String, to name: String) throws {
        guard !name.isEmpty, !name.contains("/"), name != ".", name != ".." else { throw POSIXError(.EINVAL) }
        guard exists(path) else { throw POSIXError(.ENOENT) }
        let url = URL(fileURLWithPath: path)
        let parent = url.deletingLastPathComponent().path
        let siblings = try FileManager.default.contentsOfDirectory(atPath: parent)
        // Same rule as NTFS: a name another item has, ignoring case, is taken (even on a case-sensitive disk).
        if siblings.contains(where: { $0 != url.lastPathComponent && $0.caseInsensitiveCompare(name) == .orderedSame }) {
            throw POSIXError(.EEXIST)
        }
        guard Foundation.rename(path, join(parent, name)) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    public func openForReading(_ path: String) throws -> ByteReader {
        let fd = Darwin.open(path, O_RDONLY)
        guard fd >= 0 else { throw posixError("open \((path as NSString).lastPathComponent)") }
        var st = stat()
        guard fstat(fd, &st) == 0 else { let e = posixError("read"); Darwin.close(fd); throw e }
        _ = fcntl(fd, F_RDAHEAD, 1)       // let the kernel read ahead…
        _ = fcntl(fd, F_NOCACHE, 1)       // …without flooding the page cache with a one-shot copy
        return LocalReader(fd: fd, size: Int64(st.st_size))
    }

    /// (The date is set when the file is finished.)
    public func createForWriting(_ path: String, size: Int64, modified: Date?) throws -> ByteWriter {
        let fd = Darwin.open(path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        guard fd >= 0 else { throw posixError("create \((path as NSString).lastPathComponent)") }
        _ = fcntl(fd, F_NOCACHE, 1)
        if size > 0 {
            // Contiguous preallocation; best effort (not every file system supports it).
            var store = fstore_t(fst_flags: UInt32(F_ALLOCATECONTIG | F_ALLOCATEALL), fst_posmode: F_PEOFPOSMODE,
                                 fst_offset: 0, fst_length: off_t(size), fst_bytesalloc: 0)
            if fcntl(fd, F_PREALLOCATE, &store) == -1 {
                store.fst_flags = UInt32(F_ALLOCATEALL)
                _ = fcntl(fd, F_PREALLOCATE, &store)
            }
        }
        return LocalWriter(fd: fd, path: path)
    }
}

func posixError(_ operation: String, _ code: Int32 = errno) -> NTFSError {
    NTFSError(code: code, operation: operation)
}

private final class LocalReader: ByteReader {
    private var fd: Int32
    let size: Int64

    init(fd: Int32, size: Int64) { self.fd = fd; self.size = size }
    deinit { close() }

    func read(into buffer: UnsafeMutableRawPointer, count: Int, at offset: Int64) throws -> Int {
        while true {
            let n = pread(fd, buffer, count, off_t(offset))
            if n >= 0 { return n }
            if errno != EINTR { throw posixError("read file") }
        }
    }

    func close() {
        if fd >= 0 { Darwin.close(fd); fd = -1 }
    }
}

private final class LocalWriter: ByteWriter {
    private var fd: Int32
    private let path: String
    private var highWater: Int64 = 0

    init(fd: Int32, path: String) { self.fd = fd; self.path = path }
    deinit { if fd >= 0 { abort() } }

    func write(_ buffer: UnsafeRawPointer, count: Int, at offset: Int64) throws {
        var done = 0
        while done < count {
            let n = pwrite(fd, buffer + done, count - done, off_t(offset) + off_t(done))
            if n < 0 { if errno == EINTR { continue }; throw posixError("write file") }
            done += n
        }
        highWater = max(highWater, offset + Int64(count))
    }

    func finish(modified: Date?) throws {
        guard fd >= 0 else { return }
        defer { Darwin.close(fd); fd = -1 }
        guard ftruncate(fd, off_t(highWater)) == 0 else { throw posixError("finish file") }
        if let modified {
            let seconds = modified.timeIntervalSince1970
            let whole = seconds.rounded(.down)
            let spec = timespec(tv_sec: Int(whole), tv_nsec: Int((seconds - whole) * 1e9))
            var times = [timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT)), spec]
            _ = futimens(fd, &times)
        }
    }

    func abort() {
        if fd >= 0 { Darwin.close(fd); fd = -1 }
        unlink(path)
    }
}
