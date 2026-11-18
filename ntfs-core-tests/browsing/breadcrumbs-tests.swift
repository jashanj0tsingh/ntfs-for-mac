import XCTest
@testable import NTFSCore

final class BreadcrumbsTests: XCTestCase {
    func test_trailFromRootToCurrent() {
        let root = URL(fileURLWithPath: "/Volumes/Seagate")
        let current = URL(fileURLWithPath: "/Volumes/Seagate/Photos/2024")
        let trail = Breadcrumbs.trail(root: root, rootName: "Seagate", current: current)
        XCTAssertEqual(trail.map(\.name), ["Seagate", "Photos", "2024"])
        XCTAssertEqual(trail.map(\.url.path), ["/Volumes/Seagate", "/Volumes/Seagate/Photos", "/Volumes/Seagate/Photos/2024"])
    }

    func test_atRoot() {
        let root = URL(fileURLWithPath: "/Volumes/A")
        XCTAssertEqual(Breadcrumbs.trail(root: root, rootName: "A", current: root).map(\.name), ["A"])
    }

    func test_outsideRootFallsBackToRoot() {
        let trail = Breadcrumbs.trail(root: URL(fileURLWithPath: "/Volumes/A"), rootName: "A", current: URL(fileURLWithPath: "/Volumes/AB/x"))
        XCTAssertEqual(trail.map(\.name), ["A"])
    }

    func test_isInside() {
        XCTAssertTrue(Breadcrumbs.isInside(URL(fileURLWithPath: "/a/b"), root: URL(fileURLWithPath: "/a")))
        XCTAssertTrue(Breadcrumbs.isInside(URL(fileURLWithPath: "/a"), root: URL(fileURLWithPath: "/a/")))
        XCTAssertFalse(Breadcrumbs.isInside(URL(fileURLWithPath: "/ab"), root: URL(fileURLWithPath: "/a")))
    }
}
