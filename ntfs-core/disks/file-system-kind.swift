import Foundation

/// The on-disk format of a volume.
public enum FileSystemKind: Hashable, Sendable {
    case ntfs, apfs, hfs, exfat, fat
    case other(String)

    /// Maps `diskutil`'s `FilesystemType` to a kind. A format macOS recognises wins; otherwise (not mounted, or a
    /// third-party driver such as macfuse) a "Windows_NTFS" partition `Content` means NTFS. The content alone can't
    /// decide, because MBR type 0x07 is shared by NTFS and exFAT.
    public init?(diskutilType: String?, content: String? = nil) {
        let known: FileSystemKind? = switch diskutilType?.lowercased() {
        case "ntfs": .ntfs
        case "apfs": .apfs
        case "hfs": .hfs
        case "exfat": .exfat
        case "msdos": .fat
        default: nil
        }
        if let known { self = known; return }
        if content == "Windows_NTFS" { self = .ntfs; return }
        guard let raw = diskutilType?.lowercased(), !raw.isEmpty else { return nil }
        self = .other(raw)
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
