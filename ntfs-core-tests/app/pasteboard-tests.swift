import XCTest
import AppKit
@testable import NTFSCore

@MainActor
final class PasteboardTests: XCTestCase {
    func test_writesAndReadsFileURLsLikeFinder() throws {
        let board = NSPasteboard(name: .init("ntfs-tests-\(UUID())"))
        defer { board.releaseGlobally() }
        let client = SystemPasteboard(board)
        let start = client.changeCount
        let urls = [URL(fileURLWithPath: "/tmp/a.txt"), URL(fileURLWithPath: "/tmp/b folder", isDirectory: true)]

        client.writeFileURLs(urls)

        XCTAssertGreaterThan(client.changeCount, start)
        XCTAssertEqual(client.readFileURLs().map(\.path), urls.map(\.path))
        XCTAssertEqual((board.readObjects(forClasses: [NSURL.self]) as? [URL])?.count, 2, "Finder can read it")
    }

    func test_nonFileContentReadsAsEmpty() {
        let board = NSPasteboard(name: .init("ntfs-tests-\(UUID())"))
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("hello", forType: .string)
        XCTAssertEqual(SystemPasteboard(board).readFileURLs(), [])
    }

    func test_clearOwnsTheBoard() {
        let board = NSPasteboard(name: .init("ntfs-tests-\(UUID())"))
        defer { board.releaseGlobally() }
        let client = SystemPasteboard(board)
        client.writeFileURLs([URL(fileURLWithPath: "/tmp/x")])
        let count = client.changeCount
        client.clear()
        XCTAssertGreaterThan(client.changeCount, count)
        XCTAssertEqual(client.readFileURLs(), [])
    }
}
