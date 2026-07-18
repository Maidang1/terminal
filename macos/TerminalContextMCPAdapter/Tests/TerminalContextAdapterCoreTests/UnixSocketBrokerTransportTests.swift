import Darwin
import Foundation
import XCTest
@testable import TerminalContextAdapterCore

final class UnixSocketBrokerTransportTests: XCTestCase {
    func testCancellationInterruptsPollAndReconnects() async throws {
        let server = try LocalUnixServer()
        defer { server.close() }
        let requestSeen = AsyncSignal()
        let peer = Task.detached {
            let first = try server.accept()
            defer { _ = Darwin.close(first) }
            _ = try readSocketLine(from: first)
            await requestSeen.signal()
            let observedEOF = try waitForSocketEOF(on: first, timeoutMilliseconds: 2_000)

            let second = try server.accept()
            defer { _ = Darwin.close(second) }
            _ = try readSocketLine(from: second)
            try writeSocketLine(Data(#"{"status":"reconnected"}"#.utf8), to: second)
            return observedEOF
        }
        let transport = UnixSocketBrokerTransport(
            socketPath: server.path,
            peerValidation: { _ in }
        )
        let operation = Task {
            try await transport.roundTrip(Data(#"{"method":"create_surface"}"#.utf8), timeoutMilliseconds: 35_000)
        }

        await requestSeen.wait()
        let cancellationStart = Date()
        operation.cancel()
        do {
            _ = try await operation.value
            XCTFail("expected cancellation")
        } catch is CancellationError {
            // Expected.
        } catch {
            XCTFail("expected CancellationError, got \(error)")
        }
        XCTAssertLessThan(Date().timeIntervalSince(cancellationStart), 1.0)

        let response = try await transport.roundTrip(
            Data(#"{"method":"list_surfaces"}"#.utf8),
            timeoutMilliseconds: 2_000
        )
        XCTAssertEqual(String(decoding: response, as: UTF8.self), #"{"status":"reconnected"}"#)
        let peerObservedEOF = try await peer.value
        XCTAssertTrue(peerObservedEOF, "peer did not observe EOF after cancellation")
        await transport.close()
    }

    func testNormalRoundTripKeepsConnectionUsable() async throws {
        let server = try LocalUnixServer()
        defer { server.close() }
        let peer = Task.detached {
            let connection = try server.accept()
            defer { _ = Darwin.close(connection) }
            for response in [#"{"sequence":1}"#, #"{"sequence":2}"#] {
                _ = try readSocketLine(from: connection)
                try writeSocketLine(Data(response.utf8), to: connection)
            }
        }
        let transport = UnixSocketBrokerTransport(
            socketPath: server.path,
            peerValidation: { _ in }
        )

        let first = try await transport.roundTrip(Data("first".utf8), timeoutMilliseconds: 2_000)
        let second = try await transport.roundTrip(Data("second".utf8), timeoutMilliseconds: 2_000)

        XCTAssertEqual(String(decoding: first, as: UTF8.self), #"{"sequence":1}"#)
        XCTAssertEqual(String(decoding: second, as: UTF8.self), #"{"sequence":2}"#)
        try await peer.value
        await transport.close()
    }

    func testCancellationAfterResponseForcesFreshConnection() async throws {
        let server = try LocalUnixServer()
        defer { server.close() }
        let responseReceived = AsyncSignal()
        let allowOperationToFinish = AsyncSignal()
        let peer = Task.detached {
            let first = try server.accept()
            defer { _ = Darwin.close(first) }
            _ = try readSocketLine(from: first)
            try writeSocketLine(Data(#"{"status":"completed"}"#.utf8), to: first)
            let observedEOF = try waitForSocketEOF(on: first, timeoutMilliseconds: 2_000)

            let second = try server.accept()
            defer { _ = Darwin.close(second) }
            _ = try readSocketLine(from: second)
            try writeSocketLine(Data(#"{"status":"fresh"}"#.utf8), to: second)
            return observedEOF
        }
        let transport = UnixSocketBrokerTransport(
            socketPath: server.path,
            peerValidation: { _ in },
            operationDidReceiveResponse: {
                await responseReceived.signal()
                await allowOperationToFinish.wait()
            }
        )
        let operation = Task {
            try await transport.roundTrip(Data("race".utf8), timeoutMilliseconds: 35_000)
        }

        await responseReceived.wait()
        operation.cancel()
        await allowOperationToFinish.signal()
        do {
            _ = try await operation.value
            XCTFail("expected cancellation")
        } catch is CancellationError {
            // Expected.
        } catch {
            XCTFail("expected CancellationError, got \(error)")
        }

        let response = try await transport.roundTrip(
            Data("next".utf8),
            timeoutMilliseconds: 2_000
        )
        XCTAssertEqual(String(decoding: response, as: UTF8.self), #"{"status":"fresh"}"#)
        let peerObservedEOF = try await peer.value
        XCTAssertTrue(peerObservedEOF, "cancelled response connection remained open")
        await transport.close()
    }
}

private func readSocketLine(from descriptor: Int32) throws -> Data {
    var data = Data()
    var byte: UInt8 = 0
    while true {
        let count = Darwin.read(descriptor, &byte, 1)
        if count < 0, errno == EINTR { continue }
        guard count > 0 else { throw TestSocketError.readFailed(errno) }
        if byte == 0x0A { return data }
        data.append(byte)
    }
}

private func writeSocketLine(_ data: Data, to descriptor: Int32) throws {
    let framed = data + Data([0x0A])
    try framed.withUnsafeBytes { bytes in
        var offset = 0
        while offset < bytes.count {
            let count = Darwin.write(
                descriptor,
                bytes.baseAddress?.advanced(by: offset),
                bytes.count - offset
            )
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { throw TestSocketError.writeFailed(errno) }
            offset += count
        }
    }
}

private func waitForSocketEOF(on descriptor: Int32, timeoutMilliseconds: Int32) throws -> Bool {
    var state = pollfd(fd: descriptor, events: Int16(POLLIN | POLLHUP), revents: 0)
    let result = Darwin.poll(&state, 1, timeoutMilliseconds)
    guard result >= 0 else { throw TestSocketError.pollFailed(errno) }
    guard result > 0 else { return false }
    var byte: UInt8 = 0
    return Darwin.read(descriptor, &byte, 1) == 0
}

private actor AsyncSignal {
    private var signaled = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if signaled { return }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func signal() {
        signaled = true
        let waiters = waiters
        self.waiters.removeAll()
        waiters.forEach { $0.resume() }
    }
}

private final class LocalUnixServer: @unchecked Sendable {
    let path: String
    private let directory: URL
    private let lock = NSLock()
    private var descriptor: Int32

    init() throws {
        directory = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("tctx-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        path = directory.appendingPathComponent("broker.sock").path

        descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw TestSocketError.socketFailed(errno) }
        do {
            var address = sockaddr_un()
            address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
            address.sun_family = sa_family_t(AF_UNIX)
            let pathBytes = path.utf8CString
            guard pathBytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
                throw TestSocketError.pathTooLong
            }
            withUnsafeMutableBytes(of: &address.sun_path) { destination in
                pathBytes.withUnsafeBytes { source in destination.copyBytes(from: source) }
            }
            let bindResult = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            guard bindResult == 0 else { throw TestSocketError.bindFailed(errno) }
            guard Darwin.listen(descriptor, 2) == 0 else {
                throw TestSocketError.listenFailed(errno)
            }
        } catch {
            _ = Darwin.close(descriptor)
            descriptor = -1
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    deinit {
        close()
    }

    func accept() throws -> Int32 {
        lock.lock()
        let listeningDescriptor = descriptor
        lock.unlock()
        guard listeningDescriptor >= 0 else { throw TestSocketError.serverClosed }
        while true {
            let connection = Darwin.accept(listeningDescriptor, nil, nil)
            if connection < 0, errno == EINTR { continue }
            guard connection >= 0 else { throw TestSocketError.acceptFailed(errno) }
            return connection
        }
    }

    func close() {
        lock.lock()
        let descriptorToClose = descriptor
        descriptor = -1
        lock.unlock()
        if descriptorToClose >= 0 { _ = Darwin.close(descriptorToClose) }
        try? FileManager.default.removeItem(at: directory)
    }
}

private enum TestSocketError: Error {
    case socketFailed(Int32)
    case bindFailed(Int32)
    case listenFailed(Int32)
    case acceptFailed(Int32)
    case readFailed(Int32)
    case writeFailed(Int32)
    case pollFailed(Int32)
    case pathTooLong
    case serverClosed
}
