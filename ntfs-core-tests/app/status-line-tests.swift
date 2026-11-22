import XCTest
@testable import NTFSCore

/// The line under a folder, worded like Finder's.
final class StatusLineTests: XCTestCase {
    func test_countsItemsAndSaysWhatsAvailable() {
        XCTAssertEqual(StatusLine.text(itemCount: 2, selectedCount: 0, available: "1.2 TB"), "2 items, 1.2 TB available")
        XCTAssertEqual(StatusLine.text(itemCount: 1, selectedCount: 0, available: "5 GB"), "1 item, 5 GB available")
        XCTAssertEqual(StatusLine.text(itemCount: 0, selectedCount: 0, available: nil), "0 items")
    }

    func test_aSelectionSaysHowManyOfHowMany() {
        XCTAssertEqual(StatusLine.text(itemCount: 2, selectedCount: 1, available: "695.67 GB"), "1 of 2 selected, 695.67 GB available")
        XCTAssertEqual(StatusLine.text(itemCount: 40, selectedCount: 40, available: nil), "40 of 40 selected")
    }
}
