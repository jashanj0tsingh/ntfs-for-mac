import Foundation

public struct VolumeStats: Equatable, Sendable {
    public var isReadOnly: Bool
    public var totalBytes: Int64
    public var freeBytes: Int64
    public var fileSystemTypeName: String

    public init(isReadOnly: Bool, totalBytes: Int64, freeBytes: Int64, fileSystemTypeName: String) {
        self.isReadOnly = isReadOnly; self.totalBytes = totalBytes
        self.freeBytes = freeBytes; self.fileSystemTypeName = fileSystemTypeName
    }
}

public protocol VolumeProbing: Sendable {
    func stats(at url: URL) -> VolumeStats?
}

/// Live mount state straight from the kernel via statfs(2) — authoritative after an ntfs-3g remount.
public struct StatfsVolumeProbe: VolumeProbing {
    public init() {}

    public func stats(at url: URL) -> VolumeStats? {
        var info = statfs()
        guard statfs(url.path, &info) == 0 else { return nil }
        let typeName = withUnsafeBytes(of: info.f_fstypename) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        let blockSize = Int64(info.f_bsize)
        return VolumeStats(
            isReadOnly: (info.f_flags & UInt32(MNT_RDONLY)) != 0,
            totalBytes: Int64(info.f_blocks) * blockSize,
            freeBytes: Int64(info.f_bavail) * blockSize,
            fileSystemTypeName: typeName)
    }
}
