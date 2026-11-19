import Foundation

/// The on-disk format of a volume.
public enum FileSystemKind: Hashable, Sendable {
    case ntfs, apfs, hfs, exfat, fat
    case other(String)

    /// Maps `diskutil`'s `FilesystemType` (and, as a fallback, the partition `Content`) to a kind.
    public init?(diskutilType: String?, content: String? = nil) {
        if content == "Windows_NTFS" { self = .ntfs; return }
        guard let raw = diskutilType?.lowercased(), !raw.isEmpty else { return nil }
        switch raw {
        case "ntfs": self = .ntfs
        case "apfs": self = .apfs
        case "hfs": self = .hfs
        case "exfat": self = .exfat
        case "msdos": self = .fat
        default: self = .other(raw)
        }
    }

    public var displayName: String {
        switch self {
        case .ntfs: "NTFS"
        case .apfs: "APFS"
        case .hfs: "Mac OS Extended"
        case .exfat: "exFAT"
        case .fat: "FAT32"
        case .other(let name): name.uppercased()
        }
    }
}
