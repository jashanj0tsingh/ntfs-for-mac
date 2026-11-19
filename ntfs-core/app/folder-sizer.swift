import Foundation

public struct FolderSummary: Equatable, Sendable {
    public var files: Int
    public var folders: Int
    public var bytes: Int64
}

/// Recursively totals a folder for the info panel (hidden items included, like Finder's Get Info).
public enum FolderSizer {
    public static func measure(_ path: String, in store: FileStore, isCancelled: () -> Bool = { false }) throws -> FolderSummary {
        var summary = FolderSummary(files: 0, folders: 0, bytes: 0)
        func walk(_ path: String) throws {
            if isCancelled() { throw TransferError.cancelled }
            for item in try store.list(path, showHidden: true) where !item.isSymlink {
                if item.isDirectory {
                    summary.folders += 1
                    try walk(item.path)
                } else {
                    summary.files += 1
                    summary.bytes += item.size ?? 0
                }
            }
        }
        try walk(path)
        return summary
    }
}
