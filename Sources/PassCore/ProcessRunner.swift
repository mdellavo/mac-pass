import Foundation

/// The captured result of a finished child process.
public struct ProcessResult: Sendable {
    public let status: Int32
    public let stdout: Data
    public let stderr: Data

    public var stdoutText: String { String(decoding: stdout, as: UTF8.self) }
    public var stderrText: String { String(decoding: stderr, as: UTF8.self) }
}

/// Runs external tools (gpg, pass, gpgconf) without blocking the caller.
///
/// Secrets are only ever passed through stdin/stdout pipes, never through arguments,
/// so they do not show up in `ps` output.
public enum ProcessRunner {
    /// Writing to a pipe whose reader has exited raises SIGPIPE, which would kill the app.
    private static let ignoreSigpipe: Void = { signal(SIGPIPE, SIG_IGN) }()

    public static func run(
        _ executable: URL,
        arguments: [String] = [],
        environment: [String: String]? = nil,
        input: Data? = nil
    ) async throws -> ProcessResult {
        _ = ignoreSigpipe
        let job = Job(executable: executable, arguments: arguments, environment: environment, input: input)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result { try job.runBlocking() })
                }
            }
        } onCancel: {
            job.cancel()
        }
    }
}

/// Owns one `Process`. All mutable state is guarded by `lock`, hence `@unchecked Sendable`.
private final class Job: @unchecked Sendable {
    private let process = Process()
    private let input: Data?
    private let lock = NSLock()
    private var cancelled = false

    init(executable: URL, arguments: [String], environment: [String: String]?, input: Data?) {
        process.executableURL = executable
        process.arguments = arguments
        if let environment { process.environment = environment }
        self.input = input
    }

    func runBlocking() throws -> ProcessResult {
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        let stdinPipe = input == nil ? nil : Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        process.standardInput = stdinPipe ?? FileHandle.nullDevice

        try lock.withLock {
            if cancelled { throw CancellationError() }
            try process.run()
        }

        // Drain stderr concurrently with stdout so neither pipe can fill up and deadlock.
        let stderrBuffer = DataBox()
        let group = DispatchGroup()
        let stderrHandle = stderrPipe.fileHandleForReading
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            stderrBuffer.data = stderrHandle.readDataToEndOfFile()
            group.leave()
        }

        if let stdinPipe, let input {
            let writer = stdinPipe.fileHandleForWriting
            DispatchQueue.global(qos: .userInitiated).async {
                try? writer.write(contentsOf: input)
                try? writer.close()
            }
        }

        let stdout = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        group.wait()
        process.waitUntilExit()

        if lock.withLock({ cancelled }) { throw CancellationError() }
        return ProcessResult(status: process.terminationStatus, stdout: stdout, stderr: stderrBuffer.data)
    }

    func cancel() {
        lock.withLock {
            cancelled = true
            if process.isRunning { process.terminate() }
        }
    }
}

private final class DataBox: @unchecked Sendable {
    var data = Data()
}
