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

    private func makeSUT() -> BrowserModel {
        BrowserModel(store: LocalFileStore(), rootPath: root.path, rootName: "Stub")
    }
}

/// Local store whose listing of one folder blocks until the test opens the gate.
private final class GatedStore: FileStore, @unchecked Sendable {
    private let local = LocalFileStore()
    private let gated: String
    private let hit = DispatchSemaphore(value: 0)
    private let gate = DispatchSemaphore(value: 0)
    init(gating path: String) { gated = path }

    func waitUntilGateIsHit() async {
        await withCheckedContinuation { done in DispatchQueue.global().async { [hit] in hit.wait(); done.resume() } }
    }
    func openGate() { gate.signal() }

    var id: String { local.id }
    var isWritable: Bool { local.isWritable }
    func list(_ path: String, showHidden: Bool) throws -> [FileItem] {
        if path == gated { hit.signal(); gate.wait() }
        return try local.list(path, showHidden: showHidden)
    }
    func item(at path: String) throws -> FileItem { try local.item(at: path) }
    func exists(_ path: String) -> Bool { local.exists(path) }
    func createDirectory(_ path: String) throws { try local.createDirectory(path) }
    func remove(_ path: String) throws { try local.remove(path) }
    func openForReading(_ path: String) throws -> ByteReader { try local.openForReading(path) }
    func createForWriting(_ path: String, size: Int64) throws -> ByteWriter { try local.createForWriting(path, size: size) }
}
