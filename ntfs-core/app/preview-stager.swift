import Foundation

public enum PreviewError: Error, Equatable, LocalizedError {
    case notAFile
    case tooLarge(limit: Int64)

    public var errorDescription: String? {
        switch self {
        case .notAFile: "Only files can be previewed."
        case .tooLarge(let limit): "Files larger than \(ByteCountFormatter.string(fromByteCount: limit, countStyle: .file)) can’t be previewed. Copy it to your Mac instead."
        }
    }
}

/// Makes any file Quick Look–able: local files preview in place; files on an NTFS volume
/// opened in-process are first copied into a private cache (Quick Look needs a real path).
public final class PreviewStager: Sendable {
    public let cacheDirectory: URL
    public let maxBytes: Int64

    public static let defaultCache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("io.github.ntfs-for-mac/previews", isDirectory: true)

    public init(cacheDirectory: URL = PreviewStager.defaultCache, maxBytes: Int64 = 512 << 20) {
        self.cacheDirectory = cacheDirectory; self.maxBytes = maxBytes
    }

    public func previewURL(for item: FileItem, in store: FileStore) throws -> URL {
        guard !item.isDirectory else { throw PreviewError.notAFile }
        if store is LocalFileStore { return URL(fileURLWithPath: item.path) }
        guard (item.size ?? 0) <= maxBytes else { throw PreviewError.tooLarge(limit: maxBytes) }

        let folder = cacheDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let local = LocalFileStore()
        let plan = try TransferPlanner.plan(sources: [item.path], from: store, into: folder.path, on: local, policy: .replace)
        try TransferEngine(chunkSize: 4 << 20, depth: 2).run(plan, from: store, to: local, progress: TransferProgress())
        return folder.appendingPathComponent(item.name)
    }

    /// Deletes every staged preview (call on quit and when a drive is closed).
    public func purge() {
        try? FileManager.default.removeItem(at: cacheDirectory)
    }
}
