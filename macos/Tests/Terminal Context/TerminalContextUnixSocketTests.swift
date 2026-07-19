import Darwin
import Foundation
import Testing
@testable import Ghostty

struct TerminalContextUnixSocketTests {
    @Test func acceptsUnixStreamConnectionWithPrivatePermissions() throws {
        let accepted = DispatchSemaphore(value: 0)
        let server = TerminalContext.UnixSocketServer { connection in
            _ = try? connection.withFileDescriptor { fileDescriptor in
                var response: UInt8 = 0x5A
                _ = Darwin.write(fileDescriptor, &response, 1)
            }
            accepted.signal()
        }
        defer { server.stop() }

        let socketURL = try server.start()
        #expect(try server.start() == socketURL)
        #expect(socketURL.path.utf8.count < MemoryLayout.size(ofValue: sockaddr_un().sun_path))
        #expect(fileType(at: socketURL.path) == S_IFSOCK)
        #expect(permissions(at: socketURL.deletingLastPathComponent().path) == 0o700)
        #expect(permissions(at: socketURL.path) == 0o600)

        let otherServer = TerminalContext.UnixSocketServer { _ in }
        let otherSocketURL = try otherServer.start()
        #expect(otherSocketURL != socketURL)
        otherServer.stop()

        let client = try connect(to: socketURL)
        defer { _ = Darwin.close(client) }
        var response: UInt8 = 0
        #expect(Darwin.read(client, &response, 1) == 1)
        #expect(response == 0x5A)
        #expect(accepted.wait(timeout: .now() + 1) == .success)
    }

    @Test func overloadClosesConnectionWithoutCallingHandler() throws {
        let firstAccepted = DispatchSemaphore(value: 0)
        let releaseFirst = DispatchSemaphore(value: 0)
        let handlerCalls = LockedCounter()
        let configuration = TerminalContext.UnixSocketServerConfiguration(
            backlog: 1,
            maximumActiveConnections: 1
        )
        let server = TerminalContext.UnixSocketServer(configuration: configuration) { _ in
            handlerCalls.increment()
            firstAccepted.signal()
            _ = releaseFirst.wait(timeout: .now() + 2)
        }
        defer {
            releaseFirst.signal()
            server.stop()
        }

        let socketURL = try server.start()
        let firstClient = try connect(to: socketURL)
        defer { _ = Darwin.close(firstClient) }
        #expect(firstAccepted.wait(timeout: .now() + 1) == .success)
        #expect(server.activeConnectionCount == 1)

        let overloadedClient = try connect(to: socketURL)
        defer { _ = Darwin.close(overloadedClient) }
        setReceiveTimeout(overloadedClient, milliseconds: 1_000)
        var byte: UInt8 = 0
        #expect(Darwin.read(overloadedClient, &byte, 1) == 0)
        #expect(handlerCalls.value == 1)
    }

    @Test func startsAtRequestedPrivateDirectory() throws {
        let baseDirectoryURL = URL(fileURLWithPath: "/tmp", isDirectory: true)
        let directoryURL = baseDirectoryURL.appendingPathComponent(
            "gty.ctx.test.\(UUID().uuidString)",
            isDirectory: true
        )
        let configuration = TerminalContext.UnixSocketServerConfiguration(
            baseDirectoryURL: baseDirectoryURL,
            directoryURL: directoryURL
        )
        let server = TerminalContext.UnixSocketServer(configuration: configuration) { _ in }
        defer { server.stop() }

        let socketURL = try server.start()

        #expect(socketURL == directoryURL.appendingPathComponent("context.sock"))
        #expect(permissions(at: directoryURL.path) == 0o700)
    }

    @Test func stopClosesConnectionsAndRemovesPrivateDirectory() throws {
        let accepted = DispatchSemaphore(value: 0)
        let handlerExited = DispatchSemaphore(value: 0)
        let server = TerminalContext.UnixSocketServer { connection in
            _ = try? connection.withFileDescriptor { fileDescriptor in
                accepted.signal()
                var byte: UInt8 = 0
                _ = Darwin.read(fileDescriptor, &byte, 1)
            }
            handlerExited.signal()
        }

        let socketURL = try server.start()
        let directoryURL = socketURL.deletingLastPathComponent()
        let client = try connect(to: socketURL)
        defer { _ = Darwin.close(client) }
        #expect(accepted.wait(timeout: .now() + 1) == .success)

        server.stop()
        server.stop()

        #expect(server.socketURL == nil)
        #expect(server.activeConnectionCount == 0)
        #expect(access(socketURL.path, F_OK) == -1)
        #expect(access(directoryURL.path, F_OK) == -1)
        #expect(handlerExited.wait(timeout: .now() + 1) == .success)

        setReceiveTimeout(client, milliseconds: 1_000)
        var byte: UInt8 = 0
        #expect(Darwin.read(client, &byte, 1) == 0)
    }

    private func connect(to socketURL: URL) throws -> Int32 {
        let pathBytes = socketURL.path.utf8CString
        let fileDescriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fileDescriptor >= 0 else {
            throw SocketTestError.systemCall(operation: "socket", code: errno)
        }

        var address = sockaddr_un()
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { destination in
            pathBytes.withUnsafeBytes { source in
                destination.copyBytes(from: source)
            }
        }
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(
                    fileDescriptor,
                    $0,
                    socklen_t(MemoryLayout<sockaddr_un>.size)
                )
            }
        }
        guard result == 0 else {
            let code = errno
            _ = Darwin.close(fileDescriptor)
            throw SocketTestError.systemCall(operation: "connect", code: code)
        }
        return fileDescriptor
    }

    private func permissions(at path: String) -> mode_t? {
        var metadata = stat()
        guard path.withCString({ lstat($0, &metadata) }) == 0 else { return nil }
        return metadata.st_mode & mode_t(0o777)
    }

    private func fileType(at path: String) -> mode_t? {
        var metadata = stat()
        guard path.withCString({ lstat($0, &metadata) }) == 0 else { return nil }
        return metadata.st_mode & mode_t(S_IFMT)
    }

    private func setReceiveTimeout(_ fileDescriptor: Int32, milliseconds: Int) {
        var timeout = timeval(
            tv_sec: milliseconds / 1_000,
            tv_usec: Int32(milliseconds % 1_000) * 1_000
        )
        _ = setsockopt(
            fileDescriptor,
            SOL_SOCKET,
            SO_RCVTIMEO,
            &timeout,
            socklen_t(MemoryLayout.size(ofValue: timeout))
        )
    }
}

private enum SocketTestError: Error {
    case systemCall(operation: String, code: Int32)
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }
}
