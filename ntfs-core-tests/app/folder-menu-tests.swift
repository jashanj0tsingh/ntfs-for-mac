import XCTest
@testable import NTFSCore

/// A right-click works as in Finder: on items it offers what to do with them; on the folder's empty space,
/// what to make in it (New Folder, Paste).
final class FolderMenuTests: XCTestCase {
    func test_emptySpaceOffersNewFolderAndPaste() {
        XCTAssertEqual(FolderMenu.entries(itemCount: 0, inCurrentFolder: true, isWritable: true, canSkip: false),
                       [.newFolder, .paste])
        // Dim, don't hide: still there on a read-only drive (the view greys them out).
        XCTAssertEqual(FolderMenu.entries(itemCount: 0, inCurrentFolder: true, isWritable: false, canSkip: false),
                       [.newFolder, .paste])
    }

    func test_emptySpaceInAnotherColumnOffersNothing() {
        XCTAssertEqual(FolderMenu.entries(itemCount: 0, inCurrentFolder: false, isWritable: true, canSkip: false), [])
    }

    func test_anItemsMenuActsOnTheItemAndDoesNotMakeThings() {
        let entries = FolderMenu.entries(itemCount: 1, inCurrentFolder: true, isWritable: true, canSkip: false)
        XCTAssertEqual(entries, [.open, .getInfo, .rename, .divider, .copy, .compress, .divider, .delete])
        XCTAssertFalse(entries.contains(.newFolder))
        XCTAssertFalse(entries.contains(.paste))
    }

    func test_severalItemsOnAReadOnlyDrive() {
        XCTAssertEqual(FolderMenu.entries(itemCount: 3, inCurrentFolder: true, isWritable: false, canSkip: false),
                       [.copy, .compress])
    }

    func test_skipShowsOnlyWhileACopyHasNotReachedTheItems() {
        XCTAssertEqual(FolderMenu.entries(itemCount: 2, inCurrentFolder: true, isWritable: true, canSkip: true),
                       [.copy, .compress, .skip, .divider, .delete])
    }

    func test_anItemInAnotherColumn() {
        XCTAssertEqual(FolderMenu.entries(itemCount: 1, inCurrentFolder: false, isWritable: true, canSkip: false),
                       [.open, .rename, .divider, .copy, .compress])
    }
}
