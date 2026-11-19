import XCTest
@testable import NTFSCore

final class ProcessCommandRunnerTests: XCTestCase {
    func test_capturesStdoutAndStatus() async throws {
        let result = try await ProcessCommandRunner().run("/bin/echo", ["hello", "world"])
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(String(decoding: result.stdout, as: UTF8.self), "hello world\n")
    }

    func test_capturesStderrAndNonZeroStatus() async throws {
        let result = try await ProcessCommandRunner().run("/bin/sh", ["-c", "echo oops >&2; exit 3"])
        XCTAssertEqual(result.status, 3)
        XCTAssertEqual(String(decoding: result.stderr, as: UTF8.self), "oops\n")
    }

    func test_largeOutputDoesNotDeadlock() async throws {
        // > 64 KiB pipe buffer: would deadlock if we waited for exit before draining.
        let result = try await ProcessCommandRunner().run("/bin/sh", ["-c", "head -c 1000000 /dev/zero"])
        XCTAssertEqual(result.stdout.count, 1_000_000)
    }

    func test_childrenDoNotInheritMallocDebuggingVariables() async throws {
        setenv("MallocStackLogging", "1", 1)
        defer { unsetenv("MallocStackLogging") }
        let out = try await ProcessCommandRunner().output("/usr/bin/env", [])
        let env = String(decoding: out, as: UTF8.self)
        XCTAssertFalse(env.contains("MallocStackLogging"))
        XCTAssertTrue(env.contains("PATH="), "everything else is inherited")
    }

    func test_launchStartsTheCommandWithoutWaitingForIt() throws {
        let marker = try makeTemporaryDirectory().appendingPathComponent("launched")
        ProcessCommandRunner().launch("/bin/sh", ["-c", "sleep 0.2; touch '\(marker.path)'"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path), "returned before the command finished")
        let deadline = Date().addingTimeInterval(5)
        while !FileManager.default.fileExists(atPath: marker.path) && Date() < deadline { usleep(20_000) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
    }

    func test_missingExecutableThrows() async {
        do {
            _ = try await ProcessCommandRunner().run("/nope/\(UUID())", [])
            XCTFail("expected throw")
        } catch {}
    }

    func test_checkedOutputThrowsOnFailure() async throws {
        do {
            _ = try await ProcessCommandRunner().output("/bin/sh", ["-c", "echo bad >&2; exit 1"])
            XCTFail("expected throw")
        } catch let error as CommandError {
            XCTAssertEqual(error, .failed(status: 1, message: "bad"))
        }
        let out = try await ProcessCommandRunner().output("/bin/echo", ["ok"])
        XCTAssertEqual(String(decoding: out, as: UTF8.self), "ok\n")
    }
}
