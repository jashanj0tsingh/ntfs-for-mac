import Foundation
internal import ZipBridge

/// Compress: streams files from any FileStore into a .zip on any FileStore (the Mac, or an NTFS drive open for
/// writing), the way Finder's Compress does. Standard deflate, UTF-8 names, ZIP64 past 4 GB (miniz, vendored).
public enum ZipArchiver {
    /// Already compressed: deflating these costs time and saves nothing, so they're stored as they are.
    static let storedExtensions: Set<String> = [
        "jpg", "jpeg", "png", "gif", "heic", "heif", "webp", "avif",
        "mp4", "m4v", "mov", "mkv", "avi", "webm", "wmv", "mp3", "m4a", "aac", "flac", "ogg", "opus",
        "zip", "gz", "tgz", "bz2", "xz", "zst", "7z", "rar", "dmg", "pkg",
        "docx", "xlsx", "pptx", "pages", "numbers", "key", "epub", "jar", "apk", "ipa",
    ]

    /// Where Finder would put the archive: "Name.zip" beside one item, "Archive.zip" for several, then
    /// "Name 2.zip", "Name 3.zip"… if taken.
    public static func archivePath(for sources: [String], on store: FileStore) -> String {
        let parent = (sources[0] as NSString).deletingLastPathComponent
        let base = sources.count == 1 ? (sources[0] as NSString).lastPathComponent : "Archive"
        var candidate = store.join(parent, base + ".zip")
        var n = 2
        while store.exists(candidate) { candidate = store.join(parent, "\(base) \(n).zip"); n += 1 }
        return candidate
    }

    /// Zips `sources` (files or folders in `source`, each at the top of the archive) into `zipPath`. Runs
    /// synchronously; call it from a background task. A cancelled or failed archive is deleted.
    public static func run(sources: [String], from source: FileStore, to zipPath: String, on destination: FileStore,
                           progress: TransferProgress) throws {
        do {
            if progress.isCancelled { throw TransferError.cancelled }
            guard destination.isWritable else { throw TransferError.destinationReadOnly }
            progress.beginScanning()
            let entries = try plan(sources, in: source, isCancelled: { progress.isCancelled })
            let files = entries.filter { !$0.isDirectory }
            progress.begin(totalBytes: files.reduce(0) { $0 + $1.size }, totalFiles: files.count)
            let writer = try destination.createForWriting(zipPath, size: 0, modified: nil)
            progress.added(to: (zipPath as NSString).deletingLastPathComponent)
            do {
                try write(entries, from: source, into: writer, progress: progress)
                try writer.finish(modified: nil)
            } catch {
                writer.abort()
                throw error
            }
            progress.end(.finished)
        } catch {
            progress.end(error as? TransferError == .cancelled ? .cancelled : .failed(error.localizedDescription))
            throw error
        }
    }

    // MARK: Planning

    struct Entry {
        let name: String            // path inside the archive
        let path: String            // path in the source store
        let isDirectory: Bool
        let size: Int64
        let modified: Date?
    }

    /// Every folder and file to add, folders before what's in them. Symlinks are left out.
    static func plan(_ sources: [String], in store: FileStore, isCancelled: () -> Bool) throws -> [Entry] {
        var entries: [Entry] = []
        func add(_ item: FileItem, as name: String) throws {
            if isCancelled() { throw TransferError.cancelled }
            if item.isSymlink { return }
            entries.append(Entry(name: name, path: item.path, isDirectory: item.isDirectory,
                                 size: item.isDirectory ? 0 : item.size ?? 0, modified: item.modified))
            guard item.isDirectory else { return }
            for child in try store.list(item.path, showHidden: true).sorted(by: { $0.name < $1.name }) {
                try add(child, as: name + "/" + child.name)
            }
        }
        for path in sources { try add(try store.item(at: path), as: (path as NSString).lastPathComponent) }
        return entries
    }

    // MARK: Writing

    private static func write(_ entries: [Entry], from source: FileStore, into writer: ByteWriter,
                              progress: TransferProgress) throws {
        let output = Output(writer)
        var archive: OpaquePointer?
        try check(zb_create(zipWrite, Unmanaged.passUnretained(output).toOpaque(), &archive), output, nil)
        var finished = false
        defer { if !finished { zb_discard(archive) } }
        try withExtendedLifetime(output) {
            for entry in entries {
                if progress.isCancelled { throw TransferError.cancelled }
                let mtime = Int64(entry.modified?.timeIntervalSince1970 ?? 0)
                if entry.isDirectory {
                    try check(zb_add_folder(archive, entry.name, mtime), output, nil)
                    continue
                }
                progress.startFile(entry.name)
                let input = Input(try source.openForReading(entry.path), progress: progress)
                defer { input.reader.close() }
                let ext = (entry.name as NSString).pathExtension.lowercased()
                let rc = withExtendedLifetime(input) {
                    zb_add_file(archive, entry.name, entry.size, mtime, storedExtensions.contains(ext) ? 0 : 1,
                                zipRead, Unmanaged.passUnretained(input).toOpaque())
                }
                try check(rc, output, input)
                progress.finishFile()
            }
            finished = true
            try check(zb_finish(archive), output, nil)
            try output.flush()
        }
    }

    /// Turns a failed miniz call into the error behind it: a cancel, a read or write error, or EIO.
    private static func check(_ rc: Int32, _ output: Output, _ input: Input?) throws {
        guard rc != 0 else { return }
        if let error = input?.error ?? output.error { throw error }
        throw NTFSError(code: rc, operation: "compress")
    }
}

// MARK: - Callbacks

/// The archive being written, buffered into large sequential writes (miniz hands over small pieces).
private final class Output {
    let writer: ByteWriter
    var buffer = [UInt8]()
    var bufferStart: UInt64 = 0
    var error: Error?
    static let capacity = 8 << 20

    init(_ writer: ByteWriter) { self.writer = writer; buffer.reserveCapacity(Self.capacity) }

    func append(_ bytes: UnsafeRawBufferPointer, at offset: UInt64) throws {
        if offset != bufferStart + UInt64(buffer.count) {        // not contiguous: write what's buffered first
            try flush()
            bufferStart = offset
        }
        buffer.append(contentsOf: bytes)
        if buffer.count >= Self.capacity { try flush() }
    }

    func flush() throws {
        guard !buffer.isEmpty else { return }
        try buffer.withUnsafeBytes { try writer.write($0.baseAddress!, count: $0.count, at: Int64(bufferStart)) }
        bufferStart += UInt64(buffer.count)
        buffer.removeAll(keepingCapacity: true)
    }
}

/// One file being read, in large chunks (miniz asks for 64 KiB at a time), counting progress as it goes.
private final class Input {
    let reader: ByteReader
    let progress: TransferProgress
    var error: Error?
    private let chunk = UnsafeMutableRawPointer.allocate(byteCount: 8 << 20, alignment: 4096)
    private var chunkStart: UInt64 = 0
    private var chunkCount = 0

    init(_ reader: ByteReader, progress: TransferProgress) { self.reader = reader; self.progress = progress }
    deinit { chunk.deallocate() }

    func read(into buffer: UnsafeMutableRawPointer, count: Int, at offset: UInt64) throws -> Int {
        if progress.isCancelled { throw TransferError.cancelled }
        if offset < chunkStart || offset >= chunkStart + UInt64(chunkCount) {
            chunkStart = offset
            chunkCount = 0
            while chunkCount < 8 << 20 {
                let n = try reader.read(into: chunk + chunkCount, count: (8 << 20) - chunkCount,
                                        at: Int64(offset) + Int64(chunkCount))
                if n == 0 { break }
                chunkCount += n
            }
        }
        let available = Int(chunkStart + UInt64(chunkCount) - offset)
        let n = min(count, max(0, available))
        if n > 0 {
            buffer.copyMemory(from: chunk + Int(offset - chunkStart), byteCount: n)
            progress.advance(bytes: Int64(n))
        }
        return n
    }
}

private let zipWrite: zb_write_fn = { ctx, offset, buf, n in
    let output = Unmanaged<Output>.fromOpaque(ctx!).takeUnretainedValue()
    do {
        try output.append(UnsafeRawBufferPointer(start: buf, count: n), at: offset)
        return n
    } catch {
        output.error = error
        return 0
    }
}

private let zipRead: zb_read_fn = { ctx, offset, buf, n in
    let input = Unmanaged<Input>.fromOpaque(ctx!).takeUnretainedValue()
    do {
        return try input.read(into: buf!, count: n, at: offset)
    } catch {
        input.error = error
        return 0
    }
}
