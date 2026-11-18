import Foundation

/// Lists a directory with the metadata the browser shows, in one pass.
public struct DirectoryLister: Sendable {
    private static let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isHiddenKey, .fileSizeKey, .contentModificationDateKey]

    public init() {}

    public func list(_ directory: URL, showHidden: Bool = false, sort: FileSort = FileSort()) throws -> [FileItem] {
        let urls = try FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: Self.keys, options: showHidden ? [] : [.skipsHiddenFiles])
        let parent = directory.path
        return urls.map { url in
            let values = try? url.resourceValues(forKeys: Set(Self.keys))
            let isDirectory = values?.isDirectory ?? false
            return FileItem(
                path: (parent as NSString).appendingPathComponent(url.lastPathComponent), name: url.lastPathComponent, isDirectory: isDirectory,
                isSymlink: values?.isSymbolicLink ?? false,
                isHidden: values?.isHidden ?? url.lastPathComponent.hasPrefix("."),
                size: isDirectory ? nil : values?.fileSize.map(Int64.init),
                modified: values?.contentModificationDate)
        }.sorted(by: sort)
    }
}
