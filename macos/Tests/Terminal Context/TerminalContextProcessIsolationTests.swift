#if os(macOS)

import Darwin
import Foundation
import XCTest
@testable import Ghostty

/// Process-level M5 checks are opt-in because killing the shared XPC service
/// would race unrelated tests in a normal parallel run.
final class TerminalContextProcessIsolationTests: XCTestCase {
    private static let enablementMarker =
        "/tmp/ghostty-terminal-context-failure-isolation.enabled"

    override func setUpWithError() throws {
        try super.setUpWithError()
        try XCTSkipUnless(
            FileManager.default.fileExists(atPath: Self.enablementMarker),
            "Create \(Self.enablementMarker) and run this suite alone."
        )
    }

    func testKillingBundledBrokerDoesNotInterruptLiveShell() throws {
        let shell = try ResponsiveShell()
        defer { shell.stop() }
        try shell.expectRoundTrip("before-broker-kill")

        let serviceEnded = DispatchSemaphore(value: 0)
        let connection = TerminalContextXPCConnection()
        var securityError: Error?
        XCTAssertTrue(connection.connect(
            interruptionHandler: { serviceEnded.signal() },
            invalidationHandler: { serviceEnded.signal() },
            securityFailureHandler: { securityError = $0 }
        ), "XPC security setup failed: \(String(describing: securityError))")
        defer { connection.invalidate() }

        let pingCompleted = DispatchSemaphore(value: 0)
        var pingError: Error?
        guard let service = connection.remoteService(errorHandler: { error in
            pingError = error
            pingCompleted.signal()
        }) else {
            XCTFail("Expected a remote XPC proxy")
            return
        }
        service.ping { _, _ in pingCompleted.signal() }
        XCTAssertEqual(pingCompleted.wait(timeout: .now() + 3), .success)
        XCTAssertNil(pingError)

        let servicePID = try XCTUnwrap(connection.serviceProcessIdentifier)
        XCTAssertNotEqual(servicePID, getpid())
        XCTAssertNotEqual(servicePID, shell.processIdentifier)
        XCTAssertEqual(Darwin.kill(servicePID, SIGKILL), 0)
        XCTAssertEqual(serviceEnded.wait(timeout: .now() + 3), .success)

        XCTAssertTrue(shell.isRunning)
        try shell.expectRoundTrip("after-broker-kill")
    }

    func testKillingBundledAdapterDoesNotInterruptLiveShell() throws {
        let shell = try ResponsiveShell()
        defer { shell.stop() }
        try shell.expectRoundTrip("before-adapter-kill")

        let adapterURL = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers", isDirectory: true)
            .appendingPathComponent("terminal-context-mcp-adapter")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: adapterURL.path))

        let adapter = Process()
        let adapterInput = Pipe()
        adapter.executableURL = adapterURL
        adapter.standardInput = adapterInput
        adapter.standardOutput = Pipe()
        adapter.standardError = Pipe()
        var environment = ProcessInfo.processInfo.environment
        environment.removeValue(forKey: "GHOSTTY_TERMINAL_CONTEXT_SOCKET")
        environment.removeValue(forKey: "GHOSTTY_TERMINAL_CONTEXT_ORIGIN_PANE_ID")
        adapter.environment = environment
        try adapter.run()

        XCTAssertTrue(adapter.isRunning)
        XCTAssertNotEqual(adapter.processIdentifier, shell.processIdentifier)
        XCTAssertEqual(Darwin.kill(adapter.processIdentifier, SIGKILL), 0)
        adapter.waitUntilExit()
        XCTAssertEqual(adapter.terminationReason, .uncaughtSignal)
        XCTAssertEqual(adapter.terminationStatus, SIGKILL)

        XCTAssertTrue(shell.isRunning)
        try shell.expectRoundTrip("after-adapter-kill")
        try adapterInput.fileHandleForWriting.close()
    }
}

private final class ResponsiveShell {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()

    var isRunning: Bool { process.isRunning }
    var processIdentifier: pid_t { process.processIdentifier }

    init() throws {
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = [
            "-f",
            "-c",
            "while IFS= read -r line; do print -r -- \"$line\"; done",
        ]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = Pipe()
        try process.run()
        guard process.isRunning else {
            throw POSIXError(.ECHILD)
        }
    }

    func expectRoundTrip(_ marker: String) throws {
        try input.fileHandleForWriting.write(contentsOf: Data("\(marker)\n".utf8))
        let deadline = Date().addingTimeInterval(2)
        var received = Data()
        let fileDescriptor = output.fileHandleForReading.fileDescriptor

        while Date() < deadline, !received.contains(0x0A) {
            var descriptor = pollfd(fd: fileDescriptor, events: Int16(POLLIN), revents: 0)
            let remaining = max(1, Int32(deadline.timeIntervalSinceNow * 1_000))
            let result = Darwin.poll(&descriptor, 1, remaining)
            if result < 0, errno == EINTR { continue }
            guard result > 0, descriptor.revents & Int16(POLLIN) != 0 else {
                throw POSIXError(.ETIMEDOUT)
            }

            var buffer = [UInt8](repeating: 0, count: 256)
            let count = Darwin.read(fileDescriptor, &buffer, buffer.count)
            guard count > 0 else { throw POSIXError(.EIO) }
            received.append(contentsOf: buffer[..<count])
        }

        XCTAssertEqual(String(data: received, encoding: .utf8), "\(marker)\n")
    }

    func stop() {
        try? input.fileHandleForWriting.close()
        if process.isRunning {
            process.terminate()
        }
        process.waitUntilExit()
    }
}

#endif
