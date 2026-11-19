import XCTest
@testable import NTFSCore

final class TransferPlannerTests: XCTestCase {
    private var source: URL!
    private var destination: URL!
    private let store = LocalFileStore()

    override func setUpWithError() throws {
        source = try makeTemporaryDirectory()
        destination = try makeTemporaryDirectory()
        try write("a.txt", 10)
        try mkdir("Photos")
        try write("Photos/one.jpg", 100)
        try mkdir("Photos/Nested")
        try write("Photos/Nested/two.jpg", 200)
        try write("Photos/.DS_Store", 6)
        try write("Photos/._one.jpg", 4)
        try FileManager.default.createSymbolicLink(atPath: source.appendingPathComponent("Photos/link").path, withDestinationPath: "/etc")
    }

    func test_flattensTreesDirectoriesFirstAndSkipsJunk() throws {
        let plan = try plan(["a.txt", "Photos"])

        XCTAssertEqual(plan.steps.map(\.destinationPath).map(relative), [
            "a.txt", "Photos", "Photos/one.jpg", "Photos/Nested", "Photos/Nested/two.jpg",
        ])
        XCTAssertEqual(plan.steps.map(\.isDirectory), [false, true, false, true, false])
        XCTAssertEqual(plan.totalBytes, 310)
        XCTAssertEqual(plan.fileCount, 3)
        XCTAssertEqual(Set(plan.skipped.map { ($0 as NSString).lastPathComponent }).subtracting(["._one.jpg"]), [".DS_Store", "link"])
        XCTAssertFalse(plan.steps.contains { $0.sourcePath.hasSuffix("._one.jpg") })
        XCTAssertEqual(plan.steps[0].size, 10)
        XCTAssertNotNil(plan.steps[0].modified)
    }

    func test_keepBothRenamesTopLevelConflicts() throws {
        try Data().write(to: destination.appendingPathComponent("a.txt"))
        try FileManager.default.createDirectory(at: destination.appendingPathComponent("Photos"), withIntermediateDirectories: false)
        let plan = try plan(["a.txt", "Photos"], policy: .keepBoth)
        XCTAssertEqual(plan.steps.first.map { relative($0.destinationPath) }, "a 2.txt")
        XCTAssertTrue(plan.steps.contains { relative($0.destinationPath) == "Photos 2/Nested/two.jpg" })
    }

    func test_replaceKeepsNamesAndMergesFolders() throws {
        try Data().write(to: destination.appendingPathComponent("a.txt"))
        let plan = try plan(["a.txt"], policy: .replace)
        XCTAssertEqual(plan.steps.map { relative($0.destinationPath) }, ["a.txt"])
    }

    func test_skipDropsConflictingTopLevelItems() throws {
        try Data().write(to: destination.appendingPathComponent("a.txt"))
        let plan = try plan(["a.txt", "Photos"], policy: .skip)
        XCTAssertFalse(plan.steps.contains { relative($0.destinationPath) == "a.txt" })
        XCTAssertTrue(plan.skipped.contains(source.appendingPathComponent("a.txt").path))
        XCTAssertEqual(plan.fileCount, 2)
    }

    func test_twoSourcesWithTheSameNameDontCollide() throws {
        let other = try makeTemporaryDirectory()
        try Data().write(to: other.appendingPathComponent("a.txt"))
        let plan = try TransferPlanner.plan(
            sources: [source.appendingPathComponent("a.txt").path, other.appendingPathComponent("a.txt").path],
            from: store, into: destination.path, on: store, policy: .keepBoth)
        XCTAssertEqual(plan.steps.map { relative($0.destinationPath) }, ["a.txt", "a 2.txt"])
    }

    func test_refusesToCopyAFolderIntoItself() {
        XCTAssertThrowsError(try TransferPlanner.plan(
            sources: [source.appendingPathComponent("Photos").path], from: store,
            into: source.appendingPathComponent("Photos/Nested").path, on: store, policy: .keepBoth)) {
            XCTAssertEqual($0 as? TransferError, .destinationInsideSource)
        }
    }

    func test_refusesToCopyAFolderIntoItselfAcrossSeparateStoreObjects() {
        // A Finder drop or paste brings its own LocalFileStore, but it's the same file system.
        XCTAssertThrowsError(try TransferPlanner.plan(
            sources: [source.appendingPathComponent("Photos").path], from: LocalFileStore(),
            into: source.appendingPathComponent("Photos/Nested").path, on: LocalFileStore(), policy: .keepBoth)) {
            XCTAssertEqual($0 as? TransferError, .destinationInsideSource)
        }
    }

    func test_stopsWalkingAsSoonAsCancelled() {
        var checks = 0
        XCTAssertThrowsError(try TransferPlanner.plan(
            sources: [source.appendingPathComponent("Photos").path], from: store, into: destination.path, on: store,
            policy: .keepBoth, isCancelled: { checks += 1; return checks > 1 })) {
            XCTAssertEqual($0 as? TransferError, .cancelled)
        }
        XCTAssertEqual(checks, 2, "checked before each folder; stopped before Photos/Nested")
    }

    func test_missingSourceThrows() {
        XCTAssertThrowsError(try plan(["ghost"]))
    }

    func test_errorDescriptions() {
        XCTAssertNotNil(TransferError.destinationInsideSource.errorDescription)
        XCTAssertNotNil(TransferError.cancelled.errorDescription)
        XCTAssertTrue(TransferError.destinationReadOnly.errorDescription!.contains("read-only"))
    }

    // MARK: helpers

    private func plan(_ names: [String], policy: ConflictPolicy = .keepBoth) throws -> TransferPlan {
        try TransferPlanner.plan(sources: names.map { source.appendingPathComponent($0).path }, from: store,
                                 into: destination.path, on: store, policy: policy)
    }

    private func relative(_ path: String) -> String { String(path.dropFirst(destination.path.count + 1)) }
    private func write(_ name: String, _ bytes: Int) throws { try Data(count: bytes).write(to: source.appendingPathComponent(name)) }
    private func mkdir(_ name: String) throws { try FileManager.default.createDirectory(at: source.appendingPathComponent(name), withIntermediateDirectories: false) }
}
