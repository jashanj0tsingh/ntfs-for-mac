import XCTest
@testable import NTFSCore

@MainActor
final class BrowserModelTests: XCTestCase {
    private var root: URL!

    override func setUp() async throws {
        root = try makeTemporaryDirectory()
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Photos/2024"), withIntermediateDirectories: true)
        try Data(count: 3).write(to: root.appendingPathComponent("b.txt"))
        try Data(count: 9).write(to: root.appendingPathComponent("a.txt"))
        try Data().write(to: root.appendingPathComponent(".secret"))
    }

    func test_loadsRootSortedFoldersFirst() async {
        let sut = makeSUT()
        await sut.reload()
        XCTAssertEqual(sut.visibleItems.map(\.name), ["Photos", "a.txt", "b.txt"])
        XCTAssertEqual(sut.breadcrumbs.map(\.name), ["Stub"])
        XCTAssertFalse(sut.canGoUp)
        XCTAssertFalse(sut.isLoading)
        XCTAssertTrue(sut.isWritable)
    }

    func test_openFolderNavigatesAndTracksHistory() async throws {
        let sut = makeSUT()
        await sut.reload()
        let opened = await sut.open(try XCTUnwrap(sut.visibleItems.first))
        XCTAssertTrue(opened)
        XCTAssertEqual(sut.currentPath, root.path + "/Photos")
        XCTAssertEqual(sut.visibleItems.map(\.name), ["2024"])
        XCTAssertEqual(sut.breadcrumbs.map(\.name), ["Stub", "Photos"])
        XCTAssertTrue(sut.canGoUp)

        await sut.goBack()
        XCTAssertEqual(sut.currentPath, root.path)
        XCTAssertTrue(sut.canGoForward)
        await sut.goForward()
        XCTAssertEqual(sut.currentPath, root.path + "/Photos")
        await sut.goUp()
        XCTAssertEqual(sut.currentPath, root.path)
        XCTAssertTrue(sut.canGoBack)
    }

    func test_openFileDoesNotNavigate() async throws {
        let sut = makeSUT()
        await sut.reload()
        let opened = await sut.open(try XCTUnwrap(sut.visibleItems.last))
        XCTAssertFalse(opened)
        XCTAssertEqual(sut.currentPath, root.path)
    }

    func test_cannotNavigateAboveTheDriveRoot() async {
        let sut = makeSUT()
        await sut.navigate(to: "/")
        XCTAssertEqual(sut.currentPath, root.path)
        await sut.goUp()
        XCTAssertEqual(sut.currentPath, root.path)
    }

    func test_filterSortAndHidden() async {
        let sut = makeSUT()
        await sut.reload()
        sut.filter = "A."
        XCTAssertEqual(sut.visibleItems.map(\.name), ["a.txt"])
        sut.filter = ""
        sut.sort = FileSort(key: .size, ascending: false)
        XCTAssertEqual(sut.visibleItems.map(\.name), ["Photos", "a.txt", "b.txt"])
        sut.showHidden = true
        await sut.reload()
        XCTAssertTrue(sut.visibleItems.map(\.name).contains(".secret"))
    }

    func test_selectionResolvesToItems() async {
        let sut = makeSUT()
        await sut.reload()
        sut.selection = [root.path + "/a.txt"]
        XCTAssertEqual(sut.selectedItems.map(\.name), ["a.txt"])
    }

    func test_createFolderPicksAFreeNameAndSelectsIt() async throws {
        let sut = makeSUT()
        await sut.reload()
        let first = await sut.createFolder()
        let second = await sut.createFolder()
        XCTAssertEqual(first.map { ($0 as NSString).lastPathComponent }, "untitled folder")
        XCTAssertEqual(second.map { ($0 as NSString).lastPathComponent }, "untitled folder 2")
        XCTAssertEqual(sut.selection, [try XCTUnwrap(second)])
        XCTAssertTrue(sut.visibleItems.contains { $0.name == "untitled folder 2" })
    }

    func test_renameShowsAndSelectsTheNewName() async throws {
        let sut = makeSUT()
        await sut.reload()
        let photos = try XCTUnwrap(sut.visibleItems.first { $0.name == "Photos" })
        sut.selection = [photos.id]

        let renamed = await sut.rename(photos, to: "Pictures")
        XCTAssertTrue(renamed)
        XCTAssertEqual(sut.visibleItems.map(\.name), ["Pictures", "a.txt", "b.txt"])
        XCTAssertEqual(sut.selection, [root.path + "/Pictures"])
        XCTAssertNil(sut.errorMessage)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.path + "/Pictures/2024"))
    }

    func test_renameToATakenNameSaysSoAndChangesNothing() async throws {
        let sut = makeSUT()
        await sut.reload()
        let a = try XCTUnwrap(sut.visibleItems.first { $0.name == "a.txt" })

        let renamed = await sut.rename(a, to: "B.TXT")
        XCTAssertFalse(renamed)
        XCTAssertEqual(sut.errorMessage, "The name “B.TXT” is already taken. Please choose a different name.")
        XCTAssertEqual(sut.visibleItems.map(\.name), ["Photos", "a.txt", "b.txt"])
    }

    func test_renameToTheSameNameOrABlankOneDoesNothing() async throws {
        let sut = makeSUT()
        await sut.reload()
        let a = try XCTUnwrap(sut.visibleItems.first { $0.name == "a.txt" })
        let start = sut.revision
        let same = await sut.rename(a, to: "a.txt")
        XCTAssertTrue(same)
        XCTAssertNil(sut.errorMessage)
        let blank = await sut.rename(a, to: "   ")
        XCTAssertFalse(blank)
        XCTAssertEqual(sut.errorMessage, "Please enter a name.", "never fails silently")
        XCTAssertEqual(sut.revision, start, "no re-listing")
    }

    func test_renameIgnoresSpacesAroundTheName() async throws {
        let sut = makeSUT()
        await sut.reload()
        let renamed = await sut.rename(try XCTUnwrap(sut.visibleItems.first { $0.name == "a.txt" }), to: "  notes.txt \n")
        XCTAssertTrue(renamed)
        XCTAssertTrue(sut.visibleItems.contains { $0.name == "notes.txt" })
    }

    func test_aNameWindowsCantUseSaysWhy() async throws {
        let store = NTFSFileStore(volume: try NTFSImage.make(in: self).mount(), id: "n")
        try store.createDirectory("/Docs")
        let sut = BrowserModel(store: store, rootPath: "/", rootName: "WIN")
        await sut.reload()
        let docs = sut.visibleItems[0]
        _ = await sut.rename(docs, to: "Docs.")
        XCTAssertEqual(sut.errorMessage, "Names on Windows drives can’t end with a dot.")
        _ = await sut.rename(docs, to: "a:b")
        XCTAssertEqual(sut.errorMessage, "“a:b” can’t be used as a name here. Avoid characters like : * ? \" < > | \\.")
    }

    func test_renamingTheFolderYouAreInOrOneAboveItFollowsTheNewName() async throws {
        let sut = makeSUT()
        await sut.reload()
        let photos = try XCTUnwrap(sut.visibleItems.first { $0.name == "Photos" })
        await sut.open(photos)
        await sut.open(try XCTUnwrap(sut.visibleItems.first))                 // now in Photos/2024
        await sut.goBack()                                                     // in Photos, 2024 is Forward
        await sut.goBack()                                                     // at the root

        let renamed = await sut.rename(photos, to: "Pictures")
        XCTAssertTrue(renamed)
        await sut.goForward()
        XCTAssertEqual(sut.currentPath, root.path + "/Pictures")
        XCTAssertEqual(sut.visibleItems.map(\.name), ["2024"])
        await sut.goForward()
        XCTAssertEqual(sut.currentPath, root.path + "/Pictures/2024")
        XCTAssertNil(sut.errorMessage)

        let rootListing = await sut.listing(of: root.path)
        let pictures = try XCTUnwrap(rootListing.first { $0.name == "Pictures" })
        let again = await sut.rename(pictures, to: "Albums")                   // the folder above, from a column
        XCTAssertTrue(again)
        XCTAssertEqual(sut.currentPath, root.path + "/Albums/2024")
        XCTAssertEqual(sut.breadcrumbs.map(\.name), ["Stub", "Albums", "2024"])
        await sut.goBack()
        XCTAssertEqual(sut.currentPath, root.path + "/Albums")
    }

    func test_renameInAColumnBesideTheCurrentFolderReListsThatColumn() async throws {
        let sut = makeSUT()
        await sut.reload()
        await sut.open(try XCTUnwrap(sut.visibleItems.first { $0.name == "Photos" }))
        let rootListing = await sut.listing(of: root.path)
        let b = try XCTUnwrap(rootListing.first { $0.name == "b.txt" })

        let renamed = await sut.rename(b, to: "c.txt")
        XCTAssertTrue(renamed)
        let listed = await sut.listing(of: root.path)
        XCTAssertEqual(listed.map(\.name), ["Photos", "a.txt", "c.txt"])
    }

    func test_renameStartsForOneSelectedItemOnAWritableDrive() async throws {
        let sut = makeSUT()
        await sut.reload()
        let items = sut.visibleItems
        XCTAssertFalse(sut.canRename, "nothing selected")
        sut.selection = [items[0].id, items[1].id]
        XCTAssertFalse(sut.canRename, "more than one")
        sut.beginRename()
        XCTAssertNil(sut.renaming)

        sut.selection = [items[1].id]
        XCTAssertTrue(sut.canRename)
        sut.beginRename()
        XCTAssertEqual(sut.renaming, items[1])
        sut.beginRename(items[2])                                   // right-clicked item
        XCTAssertEqual(sut.renaming, items[2])

        let readOnly = BrowserModel(store: LocalFileStore(isWritable: false), rootPath: root.path, rootName: "RO")
        await readOnly.reload()
        readOnly.selection = [items[1].id]
        XCTAssertFalse(readOnly.canRename)
        readOnly.beginRename(items[1])
        XCTAssertNil(readOnly.renaming)
    }

    func test_compressIsOfferedForASelectionOnAWritableDrive() async throws {
        let sut = makeSUT()
        await sut.reload()
        XCTAssertFalse(sut.canCompress, "nothing selected")
        sut.selection = [sut.visibleItems[0].id, sut.visibleItems[1].id]
        XCTAssertTrue(sut.canCompress, "several items go into Archive.zip")
        let readOnly = BrowserModel(store: LocalFileStore(isWritable: false), rootPath: root.path, rootName: "RO")
        await readOnly.reload()
        readOnly.selection = [readOnly.visibleItems[0].id]
        XCTAssertFalse(readOnly.canCompress)
    }

    func test_readOnlyStoreRefusesRename() async throws {
        let sut = BrowserModel(store: LocalFileStore(isWritable: false), rootPath: root.path, rootName: "RO")
        await sut.reload()
        let renamed = await sut.rename(try XCTUnwrap(sut.visibleItems.first), to: "x")
        XCTAssertFalse(renamed)
        XCTAssertNotNil(sut.errorMessage)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.path + "/Photos"))
    }

    /// The window title says where you are, like Finder: the folder's name, the path to it underneath, and the
    /// enclosing folders (nearest first) to jump to. At the top of the drive the header already names it.
    func test_titleShowsTheFolderAndThePathToIt() async throws {
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Photos/2024"), withIntermediateDirectories: true)
        let sut = BrowserModel(store: LocalFileStore(), rootPath: root.path, rootName: "Drive")
        await sut.reload()
        XCTAssertEqual(sut.locationTitle, "")
        XCTAssertEqual(sut.locationSubtitle, "")
        XCTAssertEqual(sut.enclosingFolders.map(\.name), [])

        await sut.navigate(to: root.appendingPathComponent("Photos/2024").path)
        XCTAssertEqual(sut.locationTitle, "2024")
        XCTAssertEqual(sut.locationSubtitle, "Drive › Photos")
        XCTAssertEqual(sut.enclosingFolders.map(\.name), ["Photos", "Drive"])
    }

    /// Arrow keys in the icon grid, as in Finder: one item left or right, a row up or down; nothing selected picks
    /// the first item; past the last row, down lands on the last item.
    func test_arrowKeysMoveTheSelectionAroundTheIconGrid() async throws {
        let dir = try makeTemporaryDirectory()
        for name in ["a", "b", "c", "d", "e", "f", "g"] { try Data().write(to: dir.appendingPathComponent(name)) }
        let sut = BrowserModel(store: LocalFileStore(), rootPath: dir.path, rootName: "D")
        await sut.reload()
        let selected = { sut.selectedItems.map(\.name) }

        sut.moveSelection(.right, columns: 3); XCTAssertEqual(selected(), ["a"])
        sut.moveSelection(.left, columns: 3);  XCTAssertEqual(selected(), ["a"], "already first")
        sut.moveSelection(.right, columns: 3); XCTAssertEqual(selected(), ["b"])
        sut.moveSelection(.down, columns: 3);  XCTAssertEqual(selected(), ["e"])
        sut.moveSelection(.down, columns: 3);  XCTAssertEqual(selected(), ["g"], "the row below is short: its last item")
        sut.moveSelection(.down, columns: 3);  XCTAssertEqual(selected(), ["g"], "already on the last row")
        sut.moveSelection(.up, columns: 3);    XCTAssertEqual(selected(), ["d"])
        sut.moveSelection(.up, columns: 3);    XCTAssertEqual(selected(), ["a"])
        sut.moveSelection(.up, columns: 3);    XCTAssertEqual(selected(), ["a"], "already on the first row")
        sut.click(try XCTUnwrap(sut.visibleItems.first { $0.name == "f" }))
        sut.moveSelection(.right, columns: 3); XCTAssertEqual(selected(), ["g"], "moves on from the last click")
    }

    /// Arrow keys in columns: up and down within the folder, right into the selected folder (its first item),
    /// left back out with that folder selected.
    func test_arrowKeysGoIntoAndOutOfFoldersInColumns() async throws {
        let dir = try makeTemporaryDirectory()
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("F"), withIntermediateDirectories: true)
        for name in ["x", "y"] { try Data().write(to: dir.appendingPathComponent("F/\(name)")) }
        try Data().write(to: dir.appendingPathComponent("z.txt"))
        let sut = BrowserModel(store: LocalFileStore(), rootPath: dir.path, rootName: "D")
        await sut.reload()

        await sut.moveInColumns(.down)
        XCTAssertEqual(sut.selectedItems.map(\.name), ["F"])
        await sut.moveInColumns(.right)
        XCTAssertEqual(URL(fileURLWithPath: sut.currentPath).lastPathComponent, "F")
        XCTAssertEqual(sut.selectedItems.map(\.name), ["x"])
        await sut.moveInColumns(.down)
        XCTAssertEqual(sut.selectedItems.map(\.name), ["y"])
        await sut.moveInColumns(.right)
        XCTAssertEqual(sut.selectedItems.map(\.name), ["y"], "a file has nothing to go into")
        await sut.moveInColumns(.left)
        XCTAssertEqual(URL(fileURLWithPath: sut.currentPath).standardizedFileURL.path, dir.standardizedFileURL.path)
        XCTAssertEqual(sut.selectedItems.map(\.name), ["F"])
        await sut.moveInColumns(.left)
        XCTAssertEqual(sut.selectedItems.map(\.name), ["F"], "already at the top")
    }

    func test_deleteSelection() async {
        let sut = makeSUT()
        await sut.reload()
        sut.selection = [root.path + "/a.txt", root.path + "/Photos"]
        await sut.deleteSelection()
        XCTAssertEqual(sut.visibleItems.map(\.name), ["b.txt"])
        XCTAssertTrue(sut.selection.isEmpty)
    }

    func test_worksOnNTFSStoresToo() async throws {
        let store = NTFSFileStore(volume: try NTFSImage.make(in: self).mount(), id: "n")
        try store.createDirectory("/Docs")
        let sut = BrowserModel(store: store, rootPath: "/", rootName: "WIN")
        await sut.reload()
        XCTAssertEqual(sut.visibleItems.map(\.name), ["Docs"])
        _ = await sut.open(sut.visibleItems[0])
        XCTAssertEqual(sut.currentPath, "/Docs")
        XCTAssertEqual(sut.breadcrumbs.map(\.name), ["WIN", "Docs"])
    }

    func test_errorsAreSurfaced() async {
        let sut = BrowserModel(store: LocalFileStore(), rootPath: "/nope/\(UUID())", rootName: "Gone")
        await sut.reload()
        XCTAssertNotNil(sut.errorMessage)
        XCTAssertEqual(sut.visibleItems, [])
    }

    func test_readOnlyStoreBlocksWrites() async {
        let sut = BrowserModel(store: LocalFileStore(isWritable: false), rootPath: root.path, rootName: "RO")
        await sut.reload()
        XCTAssertFalse(sut.isWritable)
        let created = await sut.createFolder()
        XCTAssertNil(created)
        XCTAssertNotNil(sut.errorMessage)
    }

    func test_doesNotLeak() async {
        let sut = makeSUT()
        await sut.reload()
        trackForMemoryLeaks(sut)
    }

    func test_slowListingOfAFolderYouLeftDoesNotReplaceTheCurrentOne() async throws {
        let store = GatedStore(gating: root.path)                  // listing the root hangs until released
        let sut = BrowserModel(store: store, rootPath: root.path, rootName: "Stub")
        let slowRootListing = Task { await sut.reload() }
        await store.waitUntilGateIsHit()

        let photos = root.appendingPathComponent("Photos").path
        await sut.navigate(to: photos)                              // fast, finishes first
        store.openGate()
        await slowRootListing.value                                 // the stale root listing lands last

        XCTAssertEqual(sut.currentPath, photos)
        XCTAssertEqual(sut.visibleItems.map(\.name), ["2024"])
        XCTAssertFalse(sut.isLoading)
    }

    // MARK: Icons and columns

    func test_clickSelectsCommandClickTogglesShiftClickExtends() async throws {
        let sut = makeSUT()
        await sut.reload()
        let items = sut.visibleItems                                    // Photos, a.txt, b.txt
        sut.click(items[0])
        XCTAssertEqual(sut.selection, [items[0].id])
        sut.click(items[2], extending: true)
        XCTAssertEqual(sut.selection, Set(items.map(\.id)), "shift-click selects the run from the last click")
        sut.click(items[1], toggling: true)
        XCTAssertEqual(sut.selection, [items[0].id, items[2].id])
        sut.click(items[1])
        XCTAssertEqual(sut.selection, [items[1].id])
        sut.click(items[0], extending: true)
        XCTAssertEqual(sut.selection, [items[0].id, items[1].id])
    }

    func test_columnsRunFromTheRootToTheCurrentFolderPlusASelectedFolder() async throws {
        let sut = makeSUT()
        await sut.reload()
        XCTAssertEqual(sut.columnPaths, [root.path])

        let photos = try XCTUnwrap(sut.visibleItems.first { $0.name == "Photos" })
        sut.click(photos)
        XCTAssertEqual(sut.columnPaths, [root.path, photos.path], "a selected folder shows its contents next to it")
        sut.click(try XCTUnwrap(sut.visibleItems.first { $0.name == "a.txt" }), toggling: true)
        XCTAssertEqual(sut.columnPaths, [root.path], "only for a single folder")

        await sut.open(photos)
        XCTAssertEqual(sut.columnPaths, [root.path, photos.path])
    }

    func test_choosingInAnotherColumnMovesThereAndSelects() async throws {
        let sut = makeSUT()
        await sut.reload()
        let photos = try XCTUnwrap(sut.visibleItems.first { $0.name == "Photos" })
        sut.click(photos)
        let photosListing = await sut.listing(of: photos.path)
        let year = try XCTUnwrap(photosListing.first)

        await sut.choose(year, in: photos.path)                          // click in the column to the right
        XCTAssertEqual(sut.currentPath, photos.path)
        XCTAssertEqual(sut.selection, [year.id])
        XCTAssertEqual(sut.columnPaths, [root.path, photos.path, year.path])

        let rootListing = await sut.listing(of: root.path)
        let a = try XCTUnwrap(rootListing.first { $0.name == "a.txt" })
        await sut.choose(a, in: root.path)                               // click back in the first column
        XCTAssertEqual(sut.currentPath, root.path)
        XCTAssertEqual(sut.selection, [a.id])
        XCTAssertEqual(sut.columnPaths, [root.path])
    }

    func test_otherColumnsListLikeTheCurrentFolderAndRefreshWithIt() async throws {
        let sut = makeSUT()
        await sut.reload()
        await sut.open(try XCTUnwrap(sut.visibleItems.first { $0.name == "Photos" }))   // root is now another column
        var listed = await sut.listing(of: root.path)
        XCTAssertEqual(listed.map(\.name), ["Photos", "a.txt", "b.txt"], "sorted, hidden files left out")
        try Data().write(to: root.appendingPathComponent("c.txt"))
        listed = await sut.listing(of: root.path)
        XCTAssertEqual(listed.count, 3, "kept until the folder is reloaded")
        let revision = sut.revision
        await sut.reload()
        XCTAssertGreaterThan(sut.revision, revision)
        listed = await sut.listing(of: root.path)
        XCTAssertEqual(listed.count, 4)
    }

    func test_aCopysChangesReListOnlyTheFoldersOnScreenThatGotSomething() async throws {
        let sut = makeSUT()
        await sut.reload()
        let photos = root.appendingPathComponent("Photos")
        await sut.open(try XCTUnwrap(sut.visibleItems.first { $0.name == "Photos" }))
        _ = await sut.listing(of: root.path)                           // root shown as a column
        let start = sut.revision

        await sut.refresh(changed: [root.appendingPathComponent("Elsewhere").path])
        XCTAssertEqual(sut.revision, start, "nothing on screen changed: no listing")

        try Data().write(to: root.appendingPathComponent("c.txt"))
        await sut.refresh(changed: [root.path])                       // a column, not the current folder
        XCTAssertGreaterThan(sut.revision, start, "columns redraw")
        let listed = await sut.listing(of: root.path)
        XCTAssertEqual(listed.count, 4, "that column is listed again")

        try Data().write(to: photos.appendingPathComponent("new.jpg"))
        let before = sut.revision
        await sut.refresh(changed: [photos.path + "/"])                // same folder, spelled differently
        XCTAssertGreaterThan(sut.revision, before)
        XCTAssertTrue(sut.visibleItems.contains { $0.name == "new.jpg" })
    }

    private func makeSUT() -> BrowserModel {
        BrowserModel(store: LocalFileStore(), rootPath: root.path, rootName: "Stub")
    }
}

