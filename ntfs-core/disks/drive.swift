import Foundation

/// A browsable location shown in the sidebar: the Mac itself or an external volume.
public struct Drive: Identifiable, Hashable, Sendable {
    public enum Kind: Hashable, Sendable { case mac, external }

    public static let macID = "this-mac"

    public var id: String
    public var name: String
    public var kind: Kind
    public var fileSystem: FileSystemKind
    public var mountPoint: URL?
    public var deviceNode: String?
    public var wholeDisk: String?
    public var busProtocol: String?
    public var totalBytes: Int64
    public var freeBytes: Int64
    public var isWritable: Bool

    public init(id: String, name: String, kind: Kind, fileSystem: FileSystemKind, mountPoint: URL?,
                deviceNode: String?, wholeDisk: String?, busProtocol: String?,
                totalBytes: Int64, freeBytes: Int64, isWritable: Bool) {
        self.id = id; self.name = name; self.kind = kind; self.fileSystem = fileSystem
        self.mountPoint = mountPoint; self.deviceNode = deviceNode; self.wholeDisk = wholeDisk
        self.busProtocol = busProtocol; self.totalBytes = totalBytes; self.freeBytes = freeBytes
        self.isWritable = isWritable
    }

    /// The character device (`/dev/rdiskNsM`): unbuffered, much faster for large sequential I/O.
    public var rawDeviceNode: String? {
        deviceNode.map { $0.replacingOccurrences(of: "/dev/disk", with: "/dev/rdisk") }
    }

    public var isMounted: Bool { mountPoint != nil }
    public var usedBytes: Int64 { max(0, totalBytes - freeBytes) }
    public var usedFraction: Double { totalBytes > 0 ? Double(usedBytes) / Double(totalBytes) : 0 }

    /// NTFS that macOS has mounted read-only (or not at all) and that we can remount read/write.
    public var needsWriteEnable: Bool { fileSystem == .ntfs && !isWritable }
}
