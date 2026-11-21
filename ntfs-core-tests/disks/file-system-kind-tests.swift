import XCTest
@testable import NTFSCore

final class FileSystemKindTests: XCTestCase {
    func test_parsesDiskutilFilesystemTypes() {
        XCTAssertEqual(FileSystemKind(diskutilType: "ntfs"), .ntfs)
        XCTAssertEqual(FileSystemKind(diskutilType: "apfs"), .apfs)
        XCTAssertEqual(FileSystemKind(diskutilType: "hfs"), .hfs)
        XCTAssertEqual(FileSystemKind(diskutilType: "exfat"), .exfat)
        XCTAssertEqual(FileSystemKind(diskutilType: "msdos"), .fat)
        XCTAssertEqual(FileSystemKind(diskutilType: "NTFS"), .ntfs)
        XCTAssertEqual(FileSystemKind(diskutilType: "zfs"), .other("zfs"))
        XCTAssertNil(FileSystemKind(diskutilType: nil))
        XCTAssertNil(FileSystemKind(diskutilType: ""))
    }

    func test_partitionContentFallbackRecognisesNTFS() {
        XCTAssertEqual(FileSystemKind(diskutilType: nil, content: "Windows_NTFS"), .ntfs)
        XCTAssertEqual(FileSystemKind(diskutilType: "macfuse", content: "Windows_NTFS"), .ntfs)
        XCTAssertEqual(FileSystemKind(diskutilType: "msdos", content: "DOS_FAT_32"), .fat)
        XCTAssertNil(FileSystemKind(diskutilType: nil, content: "Apple_APFS"))
    }

    /// MBR type 0x07 is shared by NTFS and exFAT, so diskutil calls an exFAT partition "Windows_NTFS".
    /// The mounted file system's own type is the truth when macOS recognises it.
    func test_exFATOnAWindowsNTFSPartitionIsExFAT() {
        XCTAssertEqual(FileSystemKind(diskutilType: "exfat", content: "Windows_NTFS"), .exfat)
        XCTAssertEqual(FileSystemKind(diskutilType: "msdos", content: "Windows_NTFS"), .fat)
        XCTAssertEqual(FileSystemKind(diskutilType: "ntfs", content: "Windows_NTFS"), .ntfs)
    }

    func test_displayNames() {
        XCTAssertEqual(FileSystemKind.ntfs.displayName, "NTFS")
        XCTAssertEqual(FileSystemKind.apfs.displayName, "APFS")
        XCTAssertEqual(FileSystemKind.hfs.displayName, "Mac OS Extended")
        XCTAssertEqual(FileSystemKind.exfat.displayName, "exFAT")
        XCTAssertEqual(FileSystemKind.fat.displayName, "FAT32")
        XCTAssertEqual(FileSystemKind.other("zfs").displayName, "ZFS")
    }
}
