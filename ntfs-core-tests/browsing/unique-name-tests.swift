import XCTest
@testable import NTFSCore

final class UniqueNameTests: XCTestCase {
    func test_uniqueNameAppendsCounterBeforeExtension() {
        XCTAssertEqual(UniqueName.make("file.txt", taken: []), "file.txt")
        XCTAssertEqual(UniqueName.make("file.txt", taken: ["file.txt"]), "file 2.txt")
        XCTAssertEqual(UniqueName.make("file.txt", taken: ["file.txt", "file 2.txt"]), "file 3.txt")
        XCTAssertEqual(UniqueName.make("folder", taken: ["folder"]), "folder 2")
        XCTAssertEqual(UniqueName.make(".env", taken: [".env"]), ".env 2")
        XCTAssertEqual(UniqueName.make("photo 2.jpg", taken: ["photo.jpg", "photo 2.jpg"]), "photo 3.jpg")
    }

    func test_numbersThatArePartOfTheNameAreNotTreatedAsCounters() {
        XCTAssertEqual(UniqueName.make("Taxes 2023", taken: ["Taxes 2023"]), "Taxes 2023 2")
        XCTAssertEqual(UniqueName.make("Report 2019.pdf", taken: ["Report 2019.pdf"]), "Report 2019 2.pdf")
        XCTAssertEqual(UniqueName.make("photo 2.jpg", taken: ["photo 2.jpg"]), "photo 2 2.jpg")
    }

    func test_uniqueNameIsCaseInsensitiveLikeNTFS() {
        XCTAssertEqual(UniqueName.make("File.TXT", taken: ["file.txt"]), "File 2.TXT")
    }
}
