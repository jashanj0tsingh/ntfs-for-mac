import Foundation

/// An NTFS volume opened in-process (write session).
public final class NTFSFileStore: FileStore {
    public let id: String
    public let volume: NTFSVolume

    /// Read once: a mount's read-only state never changes, and the UI reads this constantly, so it must
    /// not wait for the volume lock behind a copy's chunk writes.
    public let isWritable: Bool

    public init(volume: NTFSVolume, id: String) {
        self.volume = volume; self.id = id
        isWritable = (try? volume.info().isReadOnly == false) ?? false
    }

    public func list(_ path: String, showHidden: Bool) throws -> [FileItem] {
        let items = try volume.list(path)
        return showHidden ? items : items.filter { !$0.isHidden }
    }

    public func item(at path: String) throws -> FileItem { try volume.stat(path) }

    public func exists(_ path: String) -> Bool { (try? volume.stat(path)) != nil }

    public func createDirectory(_ path: String) throws { try volume.createDirectory(path) }

    public func remove(_ path: String) throws { try volume.removeRecursively(path) }

    public func rename(_ path: String, to name: String) throws { try volume.rename(path, to: name) }

    public func openForReading(_ path: String) throws -> ByteReader { NTFSReaderAdapter(try volume.openFile(path)) }

    public func createForWriting(_ path: String, size: Int64, modified: Date?) throws -> ByteWriter {
        NTFSWriterAdapter(try volume.createFile(path, size: size, modified: modified), volume: volume, path: path)
    }
}

private final class NTFSReaderAdapter: ByteReader {
    let file: NTFSFileReader
    init(_ file: NTFSFileReader) { self.file = file }
    var size: Int64 { file.size }
    func read(into buffer: UnsafeMutableRawPointer, count: Int, at offset: Int64) throws -> Int {
        try file.read(into: buffer, count: count, at: offset)
    }
    func close() { file.close() }
}

private final class NTFSWriterAdapter: ByteWriter {
    let file: NTFSFileWriter
    let volume: NTFSVolume
    let path: String
    init(_ file: NTFSFileWriter, volume: NTFSVolume, path: String) { self.file = file; self.volume = volume; self.path = path }
    func write(_ buffer: UnsafeRawPointer, count: Int, at offset: Int64) throws { try file.write(buffer, count: count, at: offset) }
    func finish(modified: Date?) throws { try file.close(modified: modified) }
    func abort() {
        try? file.close(modified: nil)
        try? volume.remove(path)
    }
}
