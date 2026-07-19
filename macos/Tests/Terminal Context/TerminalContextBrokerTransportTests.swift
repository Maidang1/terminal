#if os(macOS)

import Darwin
import Foundation
import Testing
@testable import Ghostty

@Suite(.serialized)
struct TerminalContextBrokerTransportTests {
    @Test func validatedPeerReachesTypedServiceHandler() throws {
        let handler = RecordingBrokerServiceHandler()
        let fixture = try makeFixture(handler: handler)
        defer { try? fixture.runtime.stopAll(ownerID: fixture.ownerID) }

        let client = try connect(to: fixture.socketURL)
        try sendHello(
            to: client,
            paneID: fixture.paneID,
            appInstanceID: fixture.appInstanceID
        )
        let responseData = try readFrame(from: client)
        let response = try JSONDecoder().decode(
            TerminalContext.JSONRPCSuccessResponse<TerminalContext.HelloResult>.self,
            from: responseData
        )

        #expect(response.id == .integer(1))
        #expect(response.result.protocolVersion == .current)
        #expect(handler.requestCount == 1)

        _ = Darwin.close(client)
        #expect(handler.disconnected.wait(timeout: .now() + 1) == .success)
    }

    @Test func unavailableGateIsStableAndClosesAfterHello() throws {
        let fixture = try makeFixture(handler: TerminalContextBrokerUnavailableHandler())
        defer { try? fixture.runtime.stopAll(ownerID: fixture.ownerID) }

        let client = try connect(to: fixture.socketURL)
        defer { _ = Darwin.close(client) }
        try sendHello(
            to: client,
            paneID: fixture.paneID,
            appInstanceID: fixture.appInstanceID
        )
        let responseData = try readFrame(from: client)
        let response = try JSONDecoder().decode(
            TerminalContext.JSONRPCErrorResponse.self,
            from: responseData
        )

        #expect(response.error.data.code == .unavailable)
        #expect(response.error.data.retry == .later)
        #expect(waitForEOF(client, timeoutMilliseconds: 1_000))
    }

    @Test func peerOutsideConfiguredShellAncestryIsRejected() throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["10"]
        try child.run()
        defer {
            if child.isRunning { child.terminate() }
            child.waitUntilExit()
        }

        let unrelatedIdentity = try TerminalContext.LocalProcessIdentity.current(
            processID: child.processIdentifier
        )
        let handler = RecordingBrokerServiceHandler()
        let fixture = try makeFixture(
            handler: handler,
            shellProcessIdentity: unrelatedIdentity
        )
        defer { try? fixture.runtime.stopAll(ownerID: fixture.ownerID) }

        let client = try connect(to: fixture.socketURL)
        defer { _ = Darwin.close(client) }
        try sendHello(
            to: client,
            paneID: fixture.paneID,
            appInstanceID: fixture.appInstanceID
        )

        #expect(waitForEOF(client, timeoutMilliseconds: 1_000))
        #expect(handler.requestCount == 0)
    }

    @Test func activeConnectionLimitClosesOverload() throws {
        let handler = RecordingBrokerServiceHandler()
        let fixture = try makeFixture(
            handler: handler,
            transportConfiguration: .init(
                maximumActiveConnections: 1,
                helloDeadlineMilliseconds: 2_000
            )
        )
        defer { try? fixture.runtime.stopAll(ownerID: fixture.ownerID) }

        let firstClient = try connect(to: fixture.socketURL)
        defer { _ = Darwin.close(firstClient) }
        #expect(waitUntil { fixture.runtime.activeConnectionCount == 1 })

        let overloadedClient = try connect(to: fixture.socketURL)
        defer { _ = Darwin.close(overloadedClient) }
        #expect(waitForEOF(overloadedClient, timeoutMilliseconds: 1_000))
        #expect(handler.requestCount == 0)
    }

    @Test func pipelinedFramesAreClosedBeforeDispatch() throws {
        let handler = RecordingBrokerServiceHandler()
        let fixture = try makeFixture(handler: handler)
        defer { try? fixture.runtime.stopAll(ownerID: fixture.ownerID) }

        let client = try connect(to: fixture.socketURL)
        defer { _ = Darwin.close(client) }
        var payload = try helloRequest(
            paneID: fixture.paneID,
            appInstanceID: fixture.appInstanceID
        )
        payload.append(0x0A)
        payload.append(try TerminalContext.BrokerProtocolCodec.encodeRequest(
            .listSurfaces(id: .integer(2), params: .init())
        ))
        payload.append(0x0A)
        try writeAll(payload, to: client)

        #expect(waitForEOF(client, timeoutMilliseconds: 1_000))
        #expect(handler.requestCount == 0)
    }

    @Test func firstRateLimitResponseClosesConnection() throws {
        let fixture = try makeFixture(handler: RateLimitedBrokerServiceHandler())
        defer { try? fixture.runtime.stopAll(ownerID: fixture.ownerID) }

        let client = try connect(to: fixture.socketURL)
        defer { _ = Darwin.close(client) }
        try sendHello(
            to: client,
            paneID: fixture.paneID,
            appInstanceID: fixture.appInstanceID
        )
        _ = try readFrame(from: client)

        var request = try TerminalContext.BrokerProtocolCodec.encodeRequest(
            .listSurfaces(id: .integer(2), params: .init())
        )
        request.append(0x0A)
        try writeAll(request, to: client)

        let response = try JSONDecoder().decode(
            TerminalContext.JSONRPCErrorResponse.self,
            from: readFrame(from: client)
        )
        #expect(response.error.data.code == .rateLimited)
        #expect(response.error.data.retry == .withBackoff)
        #expect(response.error.data.retryAfterMilliseconds == 250)
        #expect(waitForEOF(client, timeoutMilliseconds: 1_000))
    }

    @Test func helloAndIdleDeadlinesCloseConnections() throws {
        let helloFixture = try makeFixture(
            handler: RecordingBrokerServiceHandler(),
            transportConfiguration: .init(helloDeadlineMilliseconds: 100)
        )
        defer { try? helloFixture.runtime.stopAll(ownerID: helloFixture.ownerID) }
        let silentClient = try connect(to: helloFixture.socketURL)
        #expect(waitForEOF(silentClient, timeoutMilliseconds: 1_000))
        _ = Darwin.close(silentClient)

        let idleFixture = try makeFixture(
            handler: RecordingBrokerServiceHandler(),
            transportConfiguration: .init(idleDeadlineMilliseconds: 100)
        )
        defer { try? idleFixture.runtime.stopAll(ownerID: idleFixture.ownerID) }
        let idleClient = try connect(to: idleFixture.socketURL)
        try sendHello(
            to: idleClient,
            paneID: idleFixture.paneID,
            appInstanceID: idleFixture.appInstanceID
        )
        _ = try readFrame(from: idleClient)
        #expect(waitForEOF(idleClient, timeoutMilliseconds: 1_000))
        _ = Darwin.close(idleClient)
    }

    @Test func runtimeStopCancelsPendingWaitBeforeItsDeadline() throws {
        let handler = CancellableWaitBrokerServiceHandler()
        let fixture = try makeFixture(handler: handler)
        let client = try connect(to: fixture.socketURL)
        defer {
            _ = Darwin.close(client)
            try? fixture.runtime.stopAll(ownerID: fixture.ownerID)
        }
        try sendHello(
            to: client,
            paneID: fixture.paneID,
            appInstanceID: fixture.appInstanceID
        )
        _ = try readFrame(from: client)

        var request = try TerminalContext.BrokerProtocolCodec.encodeRequest(
            .waitForChange(
                id: .integer(2),
                params: .init(
                    afterRevision: .zero,
                    timeoutMilliseconds: 60_000
                )
            )
        )
        request.append(0x0A)
        try writeAll(request, to: client)
        #expect(handler.waitStarted.wait(timeout: .now() + 1) == .success)

        try fixture.runtime.stopAll(ownerID: fixture.ownerID)

        #expect(handler.cancellationCount == 1)
        #expect(handler.waitCancelled.wait(timeout: .now()) == .success)
        #expect(handler.disconnected.wait(timeout: .now() + 1) == .success)
        #expect(fixture.runtime.activeConnectionCount == 0)
    }

    @Test func runtimeStopCancelsPendingActionBeforeItsDeadline() throws {
        let handler = CancellableActionBrokerServiceHandler()
        let fixture = try makeFixture(handler: handler)
        let client = try connect(to: fixture.socketURL)
        defer {
            _ = Darwin.close(client)
            try? fixture.runtime.stopAll(ownerID: fixture.ownerID)
        }
        try sendHello(
            to: client,
            paneID: fixture.paneID,
            appInstanceID: fixture.appInstanceID
        )
        _ = try readFrame(from: client)

        var request = try TerminalContext.BrokerProtocolCodec.encodeRequest(
            .revealSurface(
                id: .integer(2),
                params: .init(paneID: fixture.paneID)
            )
        )
        request.append(0x0A)
        try writeAll(request, to: client)
        #expect(handler.actionStarted.wait(timeout: .now() + 1) == .success)

        try fixture.runtime.stopAll(ownerID: fixture.ownerID)

        #expect(handler.cancellationCount == 1)
        #expect(handler.actionCancelled.wait(timeout: .now()) == .success)
        #expect(handler.disconnected.wait(timeout: .now() + 1) == .success)
        #expect(fixture.runtime.activeConnectionCount == 0)
    }

    @Test func writeDeadlineFailsWhenPeerAppliesBackpressure() throws {
        var sockets: [Int32] = [-1, -1]
        #expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets) == 0)
        guard sockets[0] >= 0, sockets[1] >= 0 else { return }
        defer {
            _ = Darwin.close(sockets[0])
            _ = Darwin.close(sockets[1])
        }

        var bufferBytes: Int32 = 4 * 1024
        _ = setsockopt(
            sockets[0],
            SOL_SOCKET,
            SO_SNDBUF,
            &bufferBytes,
            socklen_t(MemoryLayout.size(ofValue: bufferBytes))
        )
        _ = setsockopt(
            sockets[1],
            SOL_SOCKET,
            SO_RCVBUF,
            &bufferBytes,
            socklen_t(MemoryLayout.size(ofValue: bufferBytes))
        )
        try TerminalContextBrokerSocketIO.configureNonBlocking(sockets[0])

        let fill = Data(repeating: 0x41, count: 16 * 1024)
        fill.withUnsafeBytes { bytes in
            while true {
                let result = Darwin.send(sockets[0], bytes.baseAddress, bytes.count, 0)
                if result > 0 { continue }
                if result < 0, errno == EINTR { continue }
                #expect(result < 0 && (errno == EAGAIN || errno == EWOULDBLOCK))
                break
            }
        }

        #expect(throws: TerminalContextBrokerTransportError.deadlineExceeded) {
            try TerminalContextBrokerSocketIO.write(
                Data([0x42]),
                to: sockets[0],
                deadlineMilliseconds: 50
            )
        }
    }

    @Test func paneRefreshKeepsSocketPathAndPublishesPolicyAtomically() throws {
        let handler = RecordingBrokerServiceHandler()
        let fixture = try makeFixture(handler: handler)
        defer { try? fixture.runtime.stopAll(ownerID: fixture.ownerID) }
        let secondPaneID = TerminalContext.PaneID()
        let processIdentity = try TerminalContext.LocalProcessIdentity.current(
            processID: getpid()
        )
        let expandedConfiguration = try currentConfiguration(
            appInstanceID: fixture.appInstanceID,
            shellProcessIdentitiesByPaneID: [
                fixture.paneID: processIdentity,
                secondPaneID: processIdentity,
            ]
        )

        try fixture.runtime.configure(
            ownerID: fixture.ownerID,
            sessionID: fixture.sessionID,
            encodedConfiguration: expandedConfiguration.encoded()
        )
        let refreshedSocketURL = try fixture.runtime.start(
            ownerID: fixture.ownerID,
            sessionID: fixture.sessionID
        )
        #expect(refreshedSocketURL == fixture.socketURL)

        let addedPaneClient = try connect(to: refreshedSocketURL)
        try sendHello(
            to: addedPaneClient,
            paneID: secondPaneID,
            appInstanceID: fixture.appInstanceID
        )
        _ = try readFrame(from: addedPaneClient)
        _ = Darwin.close(addedPaneClient)
        #expect(handler.requestCount == 1)

        let reducedConfiguration = try currentConfiguration(
            appInstanceID: fixture.appInstanceID,
            shellProcessIdentitiesByPaneID: [secondPaneID: processIdentity]
        )
        try fixture.runtime.configure(
            ownerID: fixture.ownerID,
            sessionID: fixture.sessionID,
            encodedConfiguration: reducedConfiguration.encoded()
        )
        #expect(
            try fixture.runtime.start(
                ownerID: fixture.ownerID,
                sessionID: fixture.sessionID
            ) == fixture.socketURL
        )

        let removedPaneClient = try connect(to: fixture.socketURL)
        defer { _ = Darwin.close(removedPaneClient) }
        try sendHello(
            to: removedPaneClient,
            paneID: fixture.paneID,
            appInstanceID: fixture.appInstanceID
        )
        #expect(waitForEOF(removedPaneClient, timeoutMilliseconds: 1_000))
        #expect(handler.requestCount == 1)
    }

    @Test func runtimeOwnerAndSessionLimitsFailClosed() throws {
        let ownerID = UUID()
        let paneID = TerminalContext.PaneID()
        let appInstanceID = TerminalContext.AppInstanceID()
        let processIdentity = try TerminalContext.LocalProcessIdentity.current(
            processID: getpid()
        )
        let configuration = try currentConfiguration(
            paneID: paneID,
            appInstanceID: appInstanceID,
            shellProcessIdentity: processIdentity
        )
        let encoded = try configuration.encoded()
        let runtime = TerminalContextBrokerServiceRuntime(
            ownerID: ownerID,
            appBundleURL: Bundle.main.bundleURL,
            handler: RecordingBrokerServiceHandler(),
            limits: .init(
                maximumSessions: 1,
                maximumConfigurationBytes:
                    TerminalContextXPCBrokerConfiguration.maximumEncodedBytes,
                maximumTotalConfigurationBytes:
                    TerminalContextXPCBrokerConfiguration.maximumEncodedBytes
            )
        )
        defer { try? runtime.stopAll(ownerID: ownerID) }

        #expect(throws: TerminalContextBrokerRuntimeError.ownerMismatch) {
            try runtime.configure(
                ownerID: UUID(),
                sessionID: UUID(),
                encodedConfiguration: encoded
            )
        }
        try runtime.configure(
            ownerID: ownerID,
            sessionID: UUID(),
            encodedConfiguration: encoded
        )
        #expect(throws: TerminalContextBrokerRuntimeError.sessionLimitReached) {
            try runtime.configure(
                ownerID: ownerID,
                sessionID: UUID(),
                encodedConfiguration: encoded
            )
        }
    }

    @Test func runtimeUsesAppInstanceDiscoverySocket() throws {
        let fixture = try makeFixture(handler: RecordingBrokerServiceHandler())
        defer { try? fixture.runtime.stopAll(ownerID: fixture.ownerID) }

        #expect(
            fixture.socketURL == TerminalContext.Discovery.socketURL(
                appInstanceID: fixture.appInstanceID
            )
        )
    }

    private func makeFixture(
        handler: any TerminalContextBrokerServiceRequestHandling,
        shellProcessIdentity: TerminalContext.LocalProcessIdentity? = nil,
        transportConfiguration: TerminalContextBrokerTransportConfiguration = .init()
    ) throws -> TransportFixture {
        let ownerID = UUID()
        let sessionID = UUID()
        let paneID = TerminalContext.PaneID()
        let appInstanceID = TerminalContext.AppInstanceID()
        let identity = try shellProcessIdentity ?? TerminalContext.LocalProcessIdentity.current(
            processID: getpid()
        )
        let configuration = try currentConfiguration(
            paneID: paneID,
            appInstanceID: appInstanceID,
            shellProcessIdentity: identity
        )
        let runtime = TerminalContextBrokerServiceRuntime(
            ownerID: ownerID,
            appBundleURL: Bundle.main.bundleURL,
            handler: handler,
            transportConfiguration: transportConfiguration
        )
        try runtime.configure(
            ownerID: ownerID,
            sessionID: sessionID,
            encodedConfiguration: configuration.encoded()
        )
        let socketURL = try runtime.start(ownerID: ownerID, sessionID: sessionID)
        return TransportFixture(
            runtime: runtime,
            ownerID: ownerID,
            sessionID: sessionID,
            paneID: paneID,
            appInstanceID: appInstanceID,
            socketURL: socketURL
        )
    }

    private func currentConfiguration(
        paneID: TerminalContext.PaneID,
        appInstanceID: TerminalContext.AppInstanceID,
        shellProcessIdentity: TerminalContext.LocalProcessIdentity
    ) throws -> TerminalContextXPCBrokerConfiguration {
        try currentConfiguration(
            appInstanceID: appInstanceID,
            shellProcessIdentitiesByPaneID: [paneID: shellProcessIdentity]
        )
    }

    private func currentConfiguration(
        appInstanceID: TerminalContext.AppInstanceID,
        shellProcessIdentitiesByPaneID: [
            TerminalContext.PaneID: TerminalContext.LocalProcessIdentity
        ]
    ) throws -> TerminalContextXPCBrokerConfiguration {
        guard let executableURL = Bundle.main.executableURL else {
            throw TransportTestError.mainExecutableUnavailable
        }
        return try TerminalContextXPCBrokerConfiguration.current(
            appInstanceID: appInstanceID,
            adapterExecutableURL: executableURL,
            shellProcessIdentitiesByPaneID: shellProcessIdentitiesByPaneID
        )
    }

    private func connect(to socketURL: URL) throws -> Int32 {
        let fileDescriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fileDescriptor >= 0 else {
            throw TransportTestError.systemCall(operation: "socket", code: errno)
        }
        do {
            var address = sockaddr_un()
            address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
            address.sun_family = sa_family_t(AF_UNIX)
            let pathBytes = socketURL.path.utf8CString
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
                throw TransportTestError.systemCall(operation: "connect", code: errno)
            }
            return fileDescriptor
        } catch {
            _ = Darwin.close(fileDescriptor)
            throw error
        }
    }

    private func sendHello(
        to fileDescriptor: Int32,
        paneID: TerminalContext.PaneID,
        appInstanceID: TerminalContext.AppInstanceID
    ) throws {
        var request = try helloRequest(paneID: paneID, appInstanceID: appInstanceID)
        request.append(0x0A)
        try writeAll(request, to: fileDescriptor)
    }

    private func helloRequest(
        paneID: TerminalContext.PaneID,
        appInstanceID: TerminalContext.AppInstanceID
    ) throws -> Data {
        _ = appInstanceID
        return try TerminalContext.BrokerProtocolCodec.encodeRequest(
            .hello(
                id: .integer(1),
                params: .init(
                    protocolVersion: .current,
                    features: [.terminalContext],
                    originPaneID: paneID
                )
            )
        )
    }

    private func writeAll(_ data: Data, to fileDescriptor: Int32) throws {
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let result = Darwin.write(
                    fileDescriptor,
                    bytes.baseAddress?.advanced(by: offset),
                    bytes.count - offset
                )
                if result > 0 {
                    offset += result
                    continue
                }
                if result < 0, errno == EINTR { continue }
                throw TransportTestError.systemCall(operation: "write", code: errno)
            }
        }
    }

    private func readFrame(from fileDescriptor: Int32) throws -> Data {
        setReceiveTimeout(fileDescriptor, milliseconds: 2_000)
        var response = Data()
        var byte: UInt8 = 0
        while true {
            let result = Darwin.read(fileDescriptor, &byte, 1)
            if result > 0 {
                if byte == 0x0A { return response }
                response.append(byte)
                continue
            }
            if result < 0, errno == EINTR { continue }
            if result == 0 { throw TransportTestError.connectionClosed }
            throw TransportTestError.systemCall(operation: "read", code: errno)
        }
    }

    private func waitForEOF(_ fileDescriptor: Int32, timeoutMilliseconds: Int) -> Bool {
        setReceiveTimeout(fileDescriptor, milliseconds: timeoutMilliseconds)
        var byte: UInt8 = 0
        while true {
            let result = Darwin.read(fileDescriptor, &byte, 1)
            if result == 0 { return true }
            if result > 0 { continue }
            if errno == EINTR { continue }
            return false
        }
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

    private func waitUntil(
        timeoutMilliseconds: Int = 1_000,
        condition: () -> Bool
    ) -> Bool {
        let deadline = DispatchTime.now().uptimeNanoseconds +
            UInt64(timeoutMilliseconds) * 1_000_000
        while DispatchTime.now().uptimeNanoseconds < deadline {
            if condition() { return true }
            usleep(10_000)
        }
        return condition()
    }
}

private struct TransportFixture {
    let runtime: TerminalContextBrokerServiceRuntime
    let ownerID: UUID
    let sessionID: UUID
    let paneID: TerminalContext.PaneID
    let appInstanceID: TerminalContext.AppInstanceID
    let socketURL: URL
}

private enum TransportTestError: Error {
    case mainExecutableUnavailable
    case connectionClosed
    case systemCall(operation: String, code: Int32)
}

private final class RecordingBrokerServiceHandler:
    @unchecked Sendable,
    TerminalContextBrokerServiceRequestHandling {
    let disconnected = DispatchSemaphore(value: 0)

    private let lock = NSLock()
    private var requests: [TerminalContext.BrokerProtocolRequest] = []

    var requestCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return requests.count
    }

    func response(
        to request: TerminalContext.BrokerProtocolRequest,
        on connection: TerminalContextBrokerServiceConnectionContext
    ) -> TerminalContextBrokerServiceResponse {
        lock.lock()
        requests.append(request)
        lock.unlock()

        guard case .hello(_, let params) = request,
              let result = try? TerminalContext.BrokerProtocolCodec.negotiateHello(params) else {
            return .failure(code: .unavailable, retry: .later)
        }
        return .success(.hello(result))
    }

    func disconnected(_ connection: TerminalContextBrokerServiceConnectionContext) {
        disconnected.signal()
    }
}

private struct RateLimitedBrokerServiceHandler:
    TerminalContextBrokerServiceRequestHandling {
    func response(
        to request: TerminalContext.BrokerProtocolRequest,
        on connection: TerminalContextBrokerServiceConnectionContext
    ) -> TerminalContextBrokerServiceResponse {
        if case .hello(_, let params) = request,
           let result = try? TerminalContext.BrokerProtocolCodec.negotiateHello(params) {
            return .success(.hello(result))
        }
        return .failure(
            code: .rateLimited,
            retry: .withBackoff,
            retryAfterMilliseconds: 250
        )
    }
}

private final class CancellableWaitBrokerServiceHandler:
    @unchecked Sendable,
    TerminalContextBrokerServiceRequestHandling {
    let waitStarted = DispatchSemaphore(value: 0)
    let waitCancelled = DispatchSemaphore(value: 0)
    let disconnected = DispatchSemaphore(value: 0)

    private let lock = NSLock()
    private let cancellation = DispatchSemaphore(value: 0)
    private var waitIsPending = false
    private var cancellationStorage = 0

    var cancellationCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return cancellationStorage
    }

    func response(
        to request: TerminalContext.BrokerProtocolRequest,
        on connection: TerminalContextBrokerServiceConnectionContext
    ) -> TerminalContextBrokerServiceResponse {
        if case .hello(_, let params) = request,
           let result = try? TerminalContext.BrokerProtocolCodec.negotiateHello(params) {
            return .success(.hello(result))
        }
        guard case .waitForChange = request else {
            return .failure(code: .unavailable, retry: .later)
        }

        lock.lock()
        waitIsPending = true
        lock.unlock()
        waitStarted.signal()
        _ = cancellation.wait(timeout: .now() + 2)
        lock.lock()
        waitIsPending = false
        lock.unlock()
        return .failure(code: .unavailable, retry: .later)
    }

    func cancelPendingRequest(
        _ connection: TerminalContextBrokerServiceConnectionContext
    ) {
        lock.lock()
        guard waitIsPending else {
            lock.unlock()
            return
        }
        waitIsPending = false
        cancellationStorage += 1
        lock.unlock()
        cancellation.signal()
        waitCancelled.signal()
    }

    func disconnected(_ connection: TerminalContextBrokerServiceConnectionContext) {
        disconnected.signal()
    }
}

private final class CancellableActionBrokerServiceHandler:
    @unchecked Sendable,
    TerminalContextBrokerServiceRequestHandling {
    let actionStarted = DispatchSemaphore(value: 0)
    let actionCancelled = DispatchSemaphore(value: 0)
    let disconnected = DispatchSemaphore(value: 0)

    private let lock = NSLock()
    private let cancellation = DispatchSemaphore(value: 0)
    private var actionIsPending = false
    private var cancellationStorage = 0

    var cancellationCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return cancellationStorage
    }

    func response(
        to request: TerminalContext.BrokerProtocolRequest,
        on connection: TerminalContextBrokerServiceConnectionContext
    ) -> TerminalContextBrokerServiceResponse {
        if case .hello(_, let params) = request,
           let result = try? TerminalContext.BrokerProtocolCodec.negotiateHello(params) {
            return .success(.hello(result))
        }
        guard case .revealSurface = request else {
            return .failure(code: .unavailable, retry: .later)
        }

        lock.lock()
        actionIsPending = true
        lock.unlock()
        actionStarted.signal()
        _ = cancellation.wait(timeout: .now() + 2)
        lock.lock()
        actionIsPending = false
        lock.unlock()
        return .success(.revealSurface(.init(status: .expired)))
    }

    func cancelPendingRequest(
        _ connection: TerminalContextBrokerServiceConnectionContext
    ) {
        lock.lock()
        guard actionIsPending else {
            lock.unlock()
            return
        }
        actionIsPending = false
        cancellationStorage += 1
        lock.unlock()
        cancellation.signal()
        actionCancelled.signal()
    }

    func disconnected(_ connection: TerminalContextBrokerServiceConnectionContext) {
        disconnected.signal()
    }
}

#endif
