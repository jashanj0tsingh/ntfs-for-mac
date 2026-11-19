import Foundation

public struct CommandResult: Equatable, Sendable {
    public var status: Int32
    public var stdout: Data
    public var stderr: Data

    public init(status: Int32, stdout: Data, stderr: Data) {
        self.status = status; self.stdout = stdout; self.stderr = stderr
    }
}

public enum CommandError: Error, Equatable, LocalizedError {
    case failed(status: Int32, message: String)

    public var errorDescription: String? {
        switch self {
        case .failed(let status, let message): message.isEmpty ? "Command failed (\(status))." : message
        }
    }
}

public protocol CommandRunning: Sendable {
    func run(_ executable: String, _ arguments: [String]) async throws -> CommandResult
    /// Starts a command and returns at once without waiting for it, or reporting its result. For work that must
    /// outlive the caller, e.g. handing drives back to macOS while the app quits.
    func launch(_ executable: String, _ arguments: [String])
}

extension CommandRunning {
    /// Runs and returns stdout, throwing `CommandError.failed` on a non-zero exit.
    public func output(_ executable: String, _ arguments: [String]) async throws -> Data {
        let result = try await run(executable, arguments)
        guard result.status == 0 else {
            let message = String(decoding: result.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw CommandError.failed(status: result.status, message: message)
        }
        return result.stdout
    }
}

/// Runs a child process without a shell; drains both pipes concurrently so large output can't deadlock.
public struct ProcessCommandRunner: CommandRunning {
    public init() {}

    public func launch(_ executable: String, _ arguments: [String]) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = Self.childEnvironment
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }

    // Malloc debugging variables (set by leaks(1), Instruments…) make children print banners on stderr,
    // which would pollute the diskutil messages we surface. Everything else is inherited.
    private static var childEnvironment: [String: String] {
        ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("Malloc") }
    }

    public func run(_ executable: String, _ arguments: [String]) async throws -> CommandResult {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments
                process.environment = Self.childEnvironment
                let out = Pipe(), err = Pipe()
                process.standardOutput = out
                process.standardError = err
                do { try process.run() } catch { continuation.resume(throwing: error); return }

                let group = DispatchGroup()
                nonisolated(unsafe) var stderrData = Data()
                group.enter()
                DispatchQueue.global().async {
                    stderrData = err.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }
                let stdoutData = out.fileHandleForReading.readDataToEndOfFile()
                group.wait()
                process.waitUntilExit()
                continuation.resume(returning: CommandResult(status: process.terminationStatus, stdout: stdoutData, stderr: stderrData))
            }
        }
    }
}
