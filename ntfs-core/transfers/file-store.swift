import Foundation

/// Sequential/positional reader for one file.
public protocol ByteReader: AnyObject {
    var size: Int64 { get }
    /// Reads up to `count` bytes at `offset`; 0 means end of file.
    func read(into buffer: UnsafeMutableRawPointer, count: Int, at offset: Int64) throws -> Int
    func close()
}

/// Writer for one file being created.
public protocol ByteWriter: AnyObject {
    func write(_ buffer: UnsafeRawPointer, count: Int, at offset: Int64) throws
    /// Trims to the bytes written, applies `modified`, closes.
    func finish(modified: Date?) throws
    /// Closes and deletes the partial file.
    func abort()
}

/// Somewhere files live: the Mac's file system or an NTFS volume opened in-process.
/// Paths are absolute within the store ("/Users/me/x" locally, "/Photos/x" on NTFS).
public protocol FileStore: AnyObject, Sendable {
    var id: String { get }
    var isWritable: Bool { get }
    func list(_ path: String, showHidden: Bool) throws -> [FileItem]
    func item(at path: String) throws -> FileItem
    func exists(_ path: String) -> Bool
    /// Creates a folder; an existing folder is fine (merge).
    func createDirectory(_ path: String) throws
    /// Deletes a file or a folder and everything in it.
    func remove(_ path: String) throws
    /// Gives a file or folder a new name in the same folder. Throws if another item already has that name
    /// (ignoring case); changing only the case is allowed.
    func rename(_ path: String, to name: String) throws
    func openForReading(_ path: String) throws -> ByteReader
    /// Creates or replaces a file, preallocating `size` bytes where the file system allows. `modified` is the date
    /// it will be finished with, if known: NTFS records it now instead of rewriting the file's bookkeeping at the end.
    func createForWriting(_ path: String, size: Int64, modified: Date?) throws -> ByteWriter
}

extension FileStore {
    public func createForWriting(_ path: String, size: Int64) throws -> ByteWriter {
        try createForWriting(path, size: size, modified: nil)
    }
}

extension FileStore {
    public func join(_ directory: String, _ name: String) -> String {
        directory.hasSuffix("/") ? directory + name : directory + "/" + name
    }
}
