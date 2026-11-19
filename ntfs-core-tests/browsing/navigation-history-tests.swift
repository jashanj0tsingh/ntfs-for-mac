import XCTest
@testable import NTFSCore

final class NavigationHistoryTests: XCTestCase {
    private let a = URL(fileURLWithPath: "/a"), b = URL(fileURLWithPath: "/b"), c = URL(fileURLWithPath: "/c")

    func test_backAndForward() {
        var history = NavigationHistory(start: a)
        XCTAssertFalse(history.canGoBack)
        history.visit(b); history.visit(c)
        XCTAssertEqual(history.current, c)
        XCTAssertEqual(history.goBack(), b)
        XCTAssertEqual(history.goBack(), a)
        XCTAssertNil(history.goBack())
        XCTAssertTrue(history.canGoForward)
        XCTAssertEqual(history.goForward(), b)
        XCTAssertEqual(history.current, b)
    }

    func test_visitClearsForwardStack() {
        var history = NavigationHistory(start: a)
        history.visit(b)
        _ = history.goBack()
        history.visit(c)
        XCTAssertFalse(history.canGoForward)
        XCTAssertNil(history.goForward())
        XCTAssertEqual(history.goBack(), a)
    }

    func test_revisitingCurrentIsANoop() {
        var history = NavigationHistory(start: a)
        history.visit(a)
        XCTAssertFalse(history.canGoBack)
    }
}
