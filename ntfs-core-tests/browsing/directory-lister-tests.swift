import XCTest
@testable import NTFSCore

final class DirectoryListerTests: XCTestCase {
    func test_listsFoldersFirstThenNaturalNameOrder() throws {
        let dir = try makeTemporaryDirectory()
        try makeFile(dir, "file10.txt", bytes: 3)
        try makeFile(dir, "file2.txt", bytes: 5)
        try makeFile(dir, "Apple.txt", bytes: 1)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("zeta"), withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("Alpha"), withIntermediateDirectories: false)

        let items = try DirectoryLister().list(dir)

        XCTAssertEqual(items.map(\.name), ["Alpha", "zeta", "Apple.txt", "file2.txt", "file10.txt"])
        XCTAssertEqual(items.map(\.isDirectory), [true, true, false, false, false])
        XCTAssertEqual(items[3].size, 5)
        XCTAssertNil(items[0].size, "folder sizes aren't computed eagerly")
        XCTAssertNotNil(items[3].modified)
        XCTAssertEqual(items[3].url.lastPathComponent, "file2.txt")
        XCTAssertEqual(items[3].id, items[3].path)
    }

    func test_hidesDotFilesUnlessAsked() throws {
        let dir = try makeTemporaryDirectory()
        try makeFile(dir, ".secret")
        try makeFile(dir, "visible")

        XCTAssertEqual(try DirectoryLister().list(dir).map(\.name), ["visible"])
        let all = try DirectoryLister().list(dir, showHidden: true)
        XCTAssertEqual(all.map(\.name), [".secret", "visible"])
        XCTAssertTrue(all[0].isHidden)
    }

    func test_symlinkToFolderIsReportedAsSymlink() throws {
        let dir = try makeTemporaryDirectory()
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("real"), withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("link"), withDestinationURL: dir.appendingPathComponent("real"))
        let link = try XCTUnwrap(DirectoryLister().list(dir).first { $0.name == "link" })
        XCTAssertTrue(link.isSymlink)
    }

    func test_missingDirectoryThrows() {
        XCTAssertThrowsError(try DirectoryLister().list(URL(fileURLWithPath: "/nope/\(UUID())")))
    }

    func test_sortBySizeAndDate() throws {
        let a = FileItem(path: "/a", name: "a", isDirectory: false, isSymlink: false, isHidden: false, size: 30, modified: Date(timeIntervalSince1970: 1))
        let b = FileItem(path: "/b", name: "b", isDirectory: false, isSymlink: false, isHidden: false, size: 10, modified: Date(timeIntervalSince1970: 3))
        let d = FileItem(path: "/d", name: "d", isDirectory: true, isSymlink: false, isHidden: false, size: nil, modified: Date(timeIntervalSince1970: 2))

        XCTAssertEqual([a, b, d].sorted(by: FileSort(key: .size, ascending: true)).map(\.name), ["d", "b", "a"])
        XCTAssertEqual([a, b, d].sorted(by: FileSort(key: .size, ascending: false)).map(\.name), ["d", "a", "b"])
        XCTAssertEqual([a, b, d].sorted(by: FileSort(key: .modified, ascending: false)).map(\.name), ["d", "b", "a"])
        XCTAssertEqual([b, a, d].sorted(by: FileSort(key: .name, ascending: false)).map(\.name), ["d", "b", "a"])
        XCTAssertEqual([b, a, d].sorted(by: FileSort()).map(\.name), ["d", "a", "b"])
    }

    func test_kindDescription() {
        let folder = FileItem(path: "/x", name: "x", isDirectory: true, isSymlink: false, isHidden: false, size: nil, modified: nil)
        let pdf = FileItem(path: "/y.pdf", name: "y.pdf", isDirectory: false, isSymlink: false, isHidden: false, size: 1, modified: nil)
        let bare = FileItem(path: "/README", name: "README", isDirectory: false, isSymlink: false, isHidden: false, size: 1, modified: nil)
        XCTAssertEqual(folder.kind, "Folder")
        XCTAssertEqual(pdf.kind, "PDF document")
        XCTAssertEqual(bare.kind, "Document")
    }

    private func makeFile(_ dir: URL, _ name: String, bytes: Int = 0) throws {
        try Data(repeating: 1, count: bytes).write(to: dir.appendingPathComponent(name))
    }
}

final class DirectoryListerPathTests: XCTestCase {
    func test_childPathsKeepTheCallersPrefix() throws {
        // /var is a symlink to /private/var; listings must not silently switch prefixes.
        let dir = try makeTemporaryDirectory()
        let short = dir.path.hasPrefix("/private") ? String(dir.path.dropFirst("/private".count)) : dir.path
        try Data().write(to: dir.appendingPathComponent("f"))
        for prefix in [short, "/private" + short] {
            XCTAssertEqual(try DirectoryLister().list(URL(fileURLWithPath: prefix)).map(\.path), [prefix + "/f"])
        }
    }
}
