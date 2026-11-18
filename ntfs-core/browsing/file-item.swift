import Foundation
import UniformTypeIdentifiers

/// One row in the file browser.
public struct FileItem: Identifiable, Hashable, Sendable {
    public var path: String
    public var name: String
    public var isDirectory: Bool
    public var isSymlink: Bool
    public var isHidden: Bool
    public var size: Int64?
    public var modified: Date?

    public init(path: String, name: String, isDirectory: Bool, isSymlink: Bool, isHidden: Bool, size: Int64?, modified: Date?) {
        self.path = path; self.name = name; self.isDirectory = isDirectory; self.isSymlink = isSymlink
        self.isHidden = isHidden; self.size = size; self.modified = modified
    }

    public var id: String { path }
    public var url: URL { URL(fileURLWithPath: path, isDirectory: isDirectory) }

    public var kind: String {
        if isDirectory { return "Folder" }
        let ext = (name as NSString).pathExtension
        guard !ext.isEmpty, let type = UTType(filenameExtension: ext), let description = type.localizedDescription else { return "Document" }
        return description
    }
}

public struct FileSort: Hashable, Sendable {
    public enum Key: Hashable, Sendable { case name, size, modified }
    public var key: Key
    public var ascending: Bool

    public init(key: Key = .name, ascending: Bool = true) { self.key = key; self.ascending = ascending }

    /// Folders always come first; within a group, order by `key`.
    public func areInIncreasingOrder(_ a: FileItem, _ b: FileItem) -> Bool {
        if a.isDirectory != b.isDirectory { return a.isDirectory }
        let order: ComparisonResult
        switch key {
        case .name: order = a.name.localizedStandardCompare(b.name)
        case .size: order = compare(a.size ?? -1, b.size ?? -1)
        case .modified: order = compare(a.modified ?? .distantPast, b.modified ?? .distantPast)
        }
        let resolved = order == .orderedSame ? a.name.localizedStandardCompare(b.name) : order
        return ascending ? resolved == .orderedAscending : resolved == .orderedDescending
    }

    private func compare<T: Comparable>(_ a: T, _ b: T) -> ComparisonResult {
        a < b ? .orderedAscending : (a > b ? .orderedDescending : .orderedSame)
    }
}

extension Sequence where Element == FileItem {
    public func sorted(by sort: FileSort) -> [FileItem] { sorted(by: sort.areInIncreasingOrder) }
}
