import Darwin
import Foundation

#if TERMINAL_CONTEXT_BROKER_SERVICE_TESTING
@testable import Ghostty
#endif

enum TerminalContextBrokerServiceResult: Sendable {
    case hello(TerminalContext.HelloResult)
    case listSurfaces(TerminalContext.ListSurfacesResult)
    case listCommands(TerminalContext.ListCommandsResult)
    case readCommand(TerminalContext.CommandContentSnapshot)
    case waitForChange(TerminalContext.WaitResult)
    case listAttachments(TerminalContext.ListAttachmentsResult)
    case revealSurface(TerminalContext.RevealSurfaceResult)
    case createSurface(TerminalContext.CreateSurfaceResult)

    var method: TerminalContext.BrokerProtocolMethod {
        switch self {
        case .hello: .hello
        case .listSurfaces: .listSurfaces
        case .listCommands: .listCommands
        case .readCommand: .readCommand
        case .waitForChange: .waitForChange
        case .listAttachments: .listAttachments
        case .revealSurface: .revealSurface
        case .createSurface: .createSurface
        }
    }

    fileprivate func encoded(id: TerminalContext.JSONRPCID) throws -> Data {
        let encoder = JSONEncoder()
        switch self {
        case .hello(let result):
            return try encoder.encode(
                TerminalContext.JSONRPCSuccessResponse(id: id, result: result)
            )
        case .listSurfaces(let result):
            return try encoder.encode(
                TerminalContext.JSONRPCSuccessResponse(id: id, result: result)
            )
        case .listCommands(let result):
            return try encoder.encode(
                TerminalContext.JSONRPCSuccessResponse(id: id, result: result)
            )
        case .readCommand(let result):
            return try encoder.encode(
                TerminalContext.JSONRPCSuccessResponse(id: id, result: result)
            )
        case .waitForChange(let result):
            return try encoder.encode(
                TerminalContext.JSONRPCSuccessResponse(id: id, result: result)
            )
        case .listAttachments(let result):
            return try encoder.encode(
                TerminalContext.JSONRPCSuccessResponse(id: id, result: result)
            )
        case .revealSurface(let result):
            return try encoder.encode(
                TerminalContext.JSONRPCSuccessResponse(id: id, result: result)
            )
        case .createSurface(let result):
            return try encoder.encode(
                TerminalContext.JSONRPCSuccessResponse(id: id, result: result)
            )
        }
    }
}

enum TerminalContextBrokerServiceResponse: Sendable {
    case success(TerminalContextBrokerServiceResult)
    case failure(
        code: TerminalContext.BrokerProtocolErrorCode,
        retry: TerminalContext.BrokerRetryHint,
        retryAfterMilliseconds: UInt64? = nil
    )

    fileprivate var isSuccessfulHello: Bool {
        guard case .success(.hello) = self else { return false }
        return true
    }

    fileprivate var closesConnectionAfterWrite: Bool {
        guard case .failure(
            code: .rateLimited,
            retry: _,
            retryAfterMilliseconds: _
        ) = self else {
            return false
        }
        return true
    }

    fileprivate func encoded(
        for request: TerminalContext.BrokerProtocolRequest
    ) throws -> Data {
        switch self {
        case .success(let result):
            guard result.method == request.method else {
                throw TerminalContextBrokerTransportError.responseMethodMismatch
            }
            return try result.encoded(id: request.id)
        case .failure(let code, let retry, let retryAfterMilliseconds):
            return try JSONEncoder().encode(
                TerminalContext.BrokerProtocolCodec.makeErrorResponse(
                    id: request.id,
                    code: code,
                    retry: retry,
                    retryAfterMilliseconds: retryAfterMilliseconds
                )
            )
        }
    }
}

struct TerminalContextBrokerServiceConnectionContext: Sendable {
    let id: TerminalContext.BrokerConnectionID
    let appInstanceID: TerminalContext.AppInstanceID
    let peer: TerminalContext.ValidatedLocalPeer
}

protocol TerminalContextBrokerServiceRequestHandling: Sendable {
    func response(
        to request: TerminalContext.BrokerProtocolRequest,
        on connection: TerminalContextBrokerServiceConnectionContext
    ) -> TerminalContextBrokerServiceResponse

    func disconnected(_ connection: TerminalContextBrokerServiceConnectionContext)
    func cancelPendingRequest(
        _ connection: TerminalContextBrokerServiceConnectionContext
    )
}

extension TerminalContextBrokerServiceRequestHandling {
    func disconnected(_ connection: TerminalContextBrokerServiceConnectionContext) {}
    func cancelPendingRequest(
        _ connection: TerminalContextBrokerServiceConnectionContext
    ) {}
}

struct TerminalContextBrokerUnavailableHandler: TerminalContextBrokerServiceRequestHandling {
    func response(
        to request: TerminalContext.BrokerProtocolRequest,
        on connection: TerminalContextBrokerServiceConnectionContext
    ) -> TerminalContextBrokerServiceResponse {
        .failure(code: .unavailable, retry: .later)
    }
}

struct TerminalContextBrokerTransportConfiguration: Equatable, Sendable {
    static let readBufferBytes = 16 * 1024

    let maximumFrameBytes: Int
    let maximumResponseBytes: Int
    let maximumActiveConnections: Int
    let backlog: Int32
    let helloDeadlineMilliseconds: Int32
    let idleDeadlineMilliseconds: Int32
    let writeDeadlineMilliseconds: Int32

    init(
        maximumFrameBytes: Int = TerminalContext.JSONLineFramer.defaultMaximumFrameBytes,
        maximumResponseBytes: Int = 1024 * 1024,
        maximumActiveConnections: Int = 8,
        backlog: Int32 = 8,
        helloDeadlineMilliseconds: Int32 = 5_000,
        idleDeadlineMilliseconds: Int32 = 30_000,
        writeDeadlineMilliseconds: Int32 = 5_000
    ) {
        precondition(maximumFrameBytes > 0)
        precondition(maximumResponseBytes > 0)
        precondition(maximumActiveConnections > 0)
        precondition(backlog > 0)
        precondition(helloDeadlineMilliseconds > 0)
        precondition(idleDeadlineMilliseconds > 0)
        precondition(writeDeadlineMilliseconds > 0)
        self.maximumFrameBytes = maximumFrameBytes
        self.maximumResponseBytes = maximumResponseBytes
        self.maximumActiveConnections = maximumActiveConnections
        self.backlog = backlog
        self.helloDeadlineMilliseconds = helloDeadlineMilliseconds
        self.idleDeadlineMilliseconds = idleDeadlineMilliseconds
        self.writeDeadlineMilliseconds = writeDeadlineMilliseconds
    }
}

enum TerminalContextBrokerTransportError: Error, Equatable {
    case deadlineExceeded
    case connectionClosed
    case systemCall(operation: String, code: Int32)
    case helloRequired
    case duplicateHello
    case responseMethodMismatch
    case responseTooLarge(actualBytes: Int, maximumBytes: Int)
}

struct TerminalContextBrokerDeadline {
    let uptimeNanoseconds: UInt64

    init(millisecondsFromNow milliseconds: Int32) {
        let duration = UInt64(milliseconds) * 1_000_000
        uptimeNanoseconds = DispatchTime.now().uptimeNanoseconds.addingReportingOverflow(
            duration
        ).partialValue
    }

    var remainingMilliseconds: Int32 {
        let now = DispatchTime.now().uptimeNanoseconds
        guard now < uptimeNanoseconds else { return 0 }
        let remaining = uptimeNanoseconds - now
        let roundedUp = (remaining + 999_999) / 1_000_000
        return Int32(min(UInt64(Int32.max), max(1, roundedUp)))
    }
}

enum TerminalContextBrokerSocketIO {
    static func configureNonBlocking(_ fileDescriptor: Int32) throws {
        let flags = fcntl(fileDescriptor, F_GETFL)
        guard flags != -1,
              fcntl(fileDescriptor, F_SETFL, flags | O_NONBLOCK) != -1 else {
            throw TerminalContextBrokerTransportError.systemCall(
                operation: "fcntl O_NONBLOCK",
                code: errno
            )
        }
    }

    static func read(
        from fileDescriptor: Int32,
        into buffer: UnsafeMutableRawBufferPointer,
        deadline: TerminalContextBrokerDeadline
    ) throws -> Int {
        while true {
            try wait(
                for: Int16(POLLIN),
                fileDescriptor: fileDescriptor,
                deadline: deadline
            )
            let result = Darwin.recv(fileDescriptor, buffer.baseAddress, buffer.count, 0)
            if result > 0 { return result }
            if result == 0 { return 0 }
            if errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK { continue }
            throw TerminalContextBrokerTransportError.systemCall(
                operation: "recv",
                code: errno
            )
        }
    }

    static func write(
        _ data: Data,
        to fileDescriptor: Int32,
        deadlineMilliseconds: Int32
    ) throws {
        let deadline = TerminalContextBrokerDeadline(
            millisecondsFromNow: deadlineMilliseconds
        )
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                try wait(
                    for: Int16(POLLOUT),
                    fileDescriptor: fileDescriptor,
                    deadline: deadline
                )
                let result = Darwin.send(
                    fileDescriptor,
                    bytes.baseAddress?.advanced(by: offset),
                    bytes.count - offset,
                    0
                )
                if result > 0 {
                    offset += result
                    continue
                }
                if result < 0,
                   errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK {
                    continue
                }
                if result == 0 {
                    throw TerminalContextBrokerTransportError.connectionClosed
                }
                throw TerminalContextBrokerTransportError.systemCall(
                    operation: "send",
                    code: errno
                )
            }
        }
    }

    private static func wait(
        for events: Int16,
        fileDescriptor: Int32,
        deadline: TerminalContextBrokerDeadline
    ) throws {
        while true {
            let timeout = deadline.remainingMilliseconds
            guard timeout > 0 else {
                throw TerminalContextBrokerTransportError.deadlineExceeded
            }

            var descriptor = pollfd(fd: fileDescriptor, events: events, revents: 0)
            let result = Darwin.poll(&descriptor, 1, timeout)
            if result > 0 {
                if descriptor.revents & events != 0 { return }
                throw TerminalContextBrokerTransportError.connectionClosed
            }
            if result == 0 {
                throw TerminalContextBrokerTransportError.deadlineExceeded
            }
            if errno == EINTR { continue }
            throw TerminalContextBrokerTransportError.systemCall(
                operation: "poll",
                code: errno
            )
        }
    }
}

final class TerminalContextBrokerDisconnectMonitor: @unchecked Sendable {
    private let fileDescriptor: Int32
    private let onDisconnect: @Sendable () -> Void
    private let queue = DispatchQueue(
        label: "com.mitchellh.ghostty.terminal-context.disconnect-monitor",
        qos: .userInitiated
    )
    private let lock = NSLock()
    private var isFinished = false

    init(
        fileDescriptor: Int32,
        onDisconnect: @escaping @Sendable () -> Void
    ) {
        self.fileDescriptor = fileDescriptor
        self.onDisconnect = onDisconnect
    }

    func start() {
        queue.async { [weak self] in self?.run() }
    }

    func cancel() {
        lock.lock()
        isFinished = true
        lock.unlock()
    }

    private func run() {
        while !finished {
            var descriptor = pollfd(fd: fileDescriptor, events: 0, revents: 0)
            let result = Darwin.poll(&descriptor, 1, 100)
            if result > 0 {
                let disconnectEvents = Int16(POLLHUP | POLLERR | POLLNVAL)
                guard descriptor.revents & disconnectEvents != 0 else { continue }
                guard finishIfActive() else { return }
                onDisconnect()
                return
            }
            if result == 0 || errno == EINTR { continue }
            guard finishIfActive() else { return }
            onDisconnect()
            return
        }
    }

    private var finished: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isFinished
    }

    private func finishIfActive() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !isFinished else { return false }
        isFinished = true
        return true
    }
}

final class TerminalContextBrokerPeerPolicyStore: @unchecked Sendable {
    private let lock = NSLock()
    private var policy: TerminalContext.LocalPeerPolicy

    init(policy: TerminalContext.LocalPeerPolicy) {
        self.policy = policy
    }

    func update(_ policy: TerminalContext.LocalPeerPolicy) {
        lock.lock()
        self.policy = policy
        lock.unlock()
    }

    func snapshot() -> TerminalContext.LocalPeerPolicy {
        lock.lock()
        defer { lock.unlock() }
        return policy
    }
}

final class TerminalContextBrokerTransport: @unchecked Sendable {
    private let policyStore: TerminalContextBrokerPeerPolicyStore
    private let handler: any TerminalContextBrokerServiceRequestHandling
    private let configuration: TerminalContextBrokerTransportConfiguration
    private let factCollector: TerminalContext.LocalPeerFactCollector
    private let appInstanceID: TerminalContext.AppInstanceID
    private let pendingRequestLock = NSLock()
    private var pendingRequests: [
        TerminalContext.BrokerConnectionID: TerminalContextBrokerServiceConnectionContext
    ] = [:]
    private var isStopping = false

    init(
        policy: TerminalContext.LocalPeerPolicy,
        handler: any TerminalContextBrokerServiceRequestHandling,
        appInstanceID: TerminalContext.AppInstanceID? = nil,
        configuration: TerminalContextBrokerTransportConfiguration = .init(),
        factCollector: TerminalContext.LocalPeerFactCollector = .init()
    ) {
        self.policyStore = TerminalContextBrokerPeerPolicyStore(policy: policy)
        self.handler = handler
        self.appInstanceID = appInstanceID ?? policy.expectedBuild.appInstanceID
        self.configuration = configuration
        self.factCollector = factCollector
    }

    init(
        policyStore: TerminalContextBrokerPeerPolicyStore,
        handler: any TerminalContextBrokerServiceRequestHandling,
        appInstanceID: TerminalContext.AppInstanceID,
        configuration: TerminalContextBrokerTransportConfiguration = .init(),
        factCollector: TerminalContext.LocalPeerFactCollector = .init()
    ) {
        self.policyStore = policyStore
        self.handler = handler
        self.appInstanceID = appInstanceID
        self.configuration = configuration
        self.factCollector = factCollector
    }

    func accept(_ connection: TerminalContext.UnixSocketConnection) {
        _ = try? connection.withFileDescriptor { fileDescriptor in
            try TerminalContextBrokerSocketIO.configureNonBlocking(fileDescriptor)
            try serve(fileDescriptor: fileDescriptor, connection: connection)
        }
    }

    private func serve(
        fileDescriptor: Int32,
        connection: TerminalContext.UnixSocketConnection
    ) throws {
        let facts = try factCollector.collect(fromUnixSocketFileDescriptor: fileDescriptor)
        let policy = policyStore.snapshot()
        var framer = TerminalContext.JSONLineFramer(
            maximumFrameBytes: configuration.maximumFrameBytes,
            maximumFramesPerAppend: 1
        )
        let helloDeadline = TerminalContextBrokerDeadline(
            millisecondsFromNow: configuration.helloDeadlineMilliseconds
        )
        guard let helloFrame = try readFrame(
            fileDescriptor: fileDescriptor,
            framer: &framer,
            deadline: helloDeadline
        ) else {
            return
        }

        let helloRequest = try decodeOrReject(
            helloFrame,
            fileDescriptor: fileDescriptor
        )
        guard case .hello(_, let helloParams) = helloRequest else {
            try reject(
                requestID: helloRequest.id,
                code: .invalidRequest,
                fileDescriptor: fileDescriptor
            )
            throw TerminalContextBrokerTransportError.helloRequired
        }

        let peer = try policy.validate(
            facts: facts,
            claim: TerminalContext.LocalPeerClaim(
                appInstanceID: policy.expectedBuild.appInstanceID,
                originPaneID: helloParams.originPaneID
            )
        )
        let exitMonitor = try TerminalContext.LocalPeerExitMonitor(
            processIdentity: peer.processIdentity
        ) {
            connection.close()
        }
        let connectionContext = TerminalContextBrokerServiceConnectionContext(
            id: TerminalContext.BrokerConnectionID(),
            appInstanceID: appInstanceID,
            peer: peer
        )
        defer {
            exitMonitor.cancel()
            handler.disconnected(connectionContext)
        }

        let helloResponse = handler.response(to: helloRequest, on: connectionContext)
        try write(
            helloResponse,
            for: helloRequest,
            fileDescriptor: fileDescriptor
        )
        guard helloResponse.isSuccessfulHello else { return }

        while true {
            let idleDeadline = TerminalContextBrokerDeadline(
                millisecondsFromNow: configuration.idleDeadlineMilliseconds
            )
            guard let frame = try readFrame(
                fileDescriptor: fileDescriptor,
                framer: &framer,
                deadline: idleDeadline
            ) else {
                return
            }

            let request = try decodeOrReject(frame, fileDescriptor: fileDescriptor)
            guard request.method != .hello else {
                try reject(
                    requestID: request.id,
                    code: .invalidRequest,
                    fileDescriptor: fileDescriptor
                )
                throw TerminalContextBrokerTransportError.duplicateHello
            }
            if request.method == .waitForChange ||
                request.method == .revealSurface ||
                request.method == .createSurface {
                guard beginPendingRequest(connectionContext) else {
                    throw TerminalContextBrokerTransportError.connectionClosed
                }
                let disconnectMonitor = TerminalContextBrokerDisconnectMonitor(
                    fileDescriptor: fileDescriptor
                ) { [weak self] in
                    self?.cancelPendingRequest(connectionContext)
                }
                disconnectMonitor.start()
                let response = handler.response(to: request, on: connectionContext)
                disconnectMonitor.cancel()
                finishPendingRequest(connectionContext)
                try write(response, for: request, fileDescriptor: fileDescriptor)
                if response.closesConnectionAfterWrite { return }
            } else {
                let response = handler.response(to: request, on: connectionContext)
                try write(response, for: request, fileDescriptor: fileDescriptor)
                if response.closesConnectionAfterWrite { return }
            }
        }
    }

    /// Stops admission of blocking requests and synchronously cancels every
    /// request already executing before the runtime closes its sockets.
    func stop() {
        let requests: [TerminalContextBrokerServiceConnectionContext]
        pendingRequestLock.lock()
        isStopping = true
        requests = Array(pendingRequests.values)
        pendingRequests.removeAll(keepingCapacity: false)
        pendingRequestLock.unlock()

        requests.forEach { handler.cancelPendingRequest($0) }
    }

    private func beginPendingRequest(
        _ connection: TerminalContextBrokerServiceConnectionContext
    ) -> Bool {
        pendingRequestLock.lock()
        defer { pendingRequestLock.unlock() }
        guard !isStopping else { return false }
        pendingRequests[connection.id] = connection
        return true
    }

    private func finishPendingRequest(
        _ connection: TerminalContextBrokerServiceConnectionContext
    ) {
        pendingRequestLock.lock()
        pendingRequests.removeValue(forKey: connection.id)
        pendingRequestLock.unlock()
    }

    private func cancelPendingRequest(
        _ connection: TerminalContextBrokerServiceConnectionContext
    ) {
        pendingRequestLock.lock()
        let request = pendingRequests.removeValue(forKey: connection.id)
        pendingRequestLock.unlock()
        if let request {
            handler.cancelPendingRequest(request)
        }
    }

    private func readFrame(
        fileDescriptor: Int32,
        framer: inout TerminalContext.JSONLineFramer,
        deadline: TerminalContextBrokerDeadline
    ) throws -> Data? {
        var buffer = [UInt8](
            repeating: 0,
            count: TerminalContextBrokerTransportConfiguration.readBufferBytes
        )
        while true {
            let byteCount = try buffer.withUnsafeMutableBytes {
                try TerminalContextBrokerSocketIO.read(
                    from: fileDescriptor,
                    into: $0,
                    deadline: deadline
                )
            }
            guard byteCount > 0 else {
                try framer.finish()
                return nil
            }
            let frames = try framer.append(Data(buffer[..<byteCount]))
            if let frame = frames.first { return frame }
        }
    }

    private func decodeOrReject(
        _ frame: Data,
        fileDescriptor: Int32
    ) throws -> TerminalContext.BrokerProtocolRequest {
        do {
            return try TerminalContext.BrokerProtocolCodec.decodeRequest(frame)
        } catch let failure as TerminalContext.BrokerRequestDecodingFailure {
            let response = TerminalContext.BrokerProtocolCodec.errorResponse(for: failure)
            try writeEncoded(
                try JSONEncoder().encode(response),
                fileDescriptor: fileDescriptor
            )
            throw failure
        }
    }

    private func reject(
        requestID: TerminalContext.JSONRPCID?,
        code: TerminalContext.BrokerProtocolErrorCode,
        fileDescriptor: Int32
    ) throws {
        let response = TerminalContext.BrokerProtocolCodec.makeErrorResponse(
            id: requestID,
            code: code
        )
        try writeEncoded(
            try JSONEncoder().encode(response),
            fileDescriptor: fileDescriptor
        )
    }

    private func write(
        _ response: TerminalContextBrokerServiceResponse,
        for request: TerminalContext.BrokerProtocolRequest,
        fileDescriptor: Int32
    ) throws {
        try writeEncoded(
            response.encoded(for: request),
            fileDescriptor: fileDescriptor
        )
    }

    private func writeEncoded(_ response: Data, fileDescriptor: Int32) throws {
        guard response.count <= configuration.maximumResponseBytes else {
            throw TerminalContextBrokerTransportError.responseTooLarge(
                actualBytes: response.count,
                maximumBytes: configuration.maximumResponseBytes
            )
        }
        var framedResponse = response
        framedResponse.append(0x0A)
        try TerminalContextBrokerSocketIO.write(
            framedResponse,
            to: fileDescriptor,
            deadlineMilliseconds: configuration.writeDeadlineMilliseconds
        )
    }
}

struct TerminalContextBrokerRuntimeLimits: Equatable, Sendable {
    static let `default` = TerminalContextBrokerRuntimeLimits(
        maximumSessions: 8,
        maximumConfigurationBytes: TerminalContextXPCBrokerConfiguration.maximumEncodedBytes,
        maximumTotalConfigurationBytes: 256 * 1024
    )

    let maximumSessions: Int
    let maximumConfigurationBytes: Int
    let maximumTotalConfigurationBytes: Int

    init(
        maximumSessions: Int,
        maximumConfigurationBytes: Int,
        maximumTotalConfigurationBytes: Int
    ) {
        precondition(maximumSessions > 0)
        precondition(maximumConfigurationBytes > 0)
        precondition(maximumTotalConfigurationBytes >= maximumConfigurationBytes)
        self.maximumSessions = maximumSessions
        self.maximumConfigurationBytes = maximumConfigurationBytes
        self.maximumTotalConfigurationBytes = maximumTotalConfigurationBytes
    }
}

enum TerminalContextBrokerRuntimeError: Error, Equatable, CustomNSError {
    case ownerMismatch
    case sessionNotConfigured
    case sessionLimitReached
    case totalConfigurationLimitReached
    case duplicateAppInstance
    case appInstanceChangeRequiresStop
    case adapterOutsideApplicationBundle
    case adapterIdentityMismatch
    case shellProcessIdentityChanged(TerminalContext.PaneID)

    static let errorDomain = "com.mitchellh.ghostty.TerminalContextBrokerRuntime"

    var errorCode: Int {
        switch self {
        case .ownerMismatch: 1
        case .sessionNotConfigured: 2
        case .sessionLimitReached: 3
        case .totalConfigurationLimitReached: 4
        case .duplicateAppInstance: 5
        case .appInstanceChangeRequiresStop: 6
        case .adapterOutsideApplicationBundle: 7
        case .adapterIdentityMismatch: 8
        case .shellProcessIdentityChanged: 9
        }
    }

    var errorUserInfo: [String: Any] {
        let description = switch self {
        case .ownerMismatch:
            "The runtime owner does not match this XPC connection."
        case .sessionNotConfigured:
            "The transport session has not been configured."
        case .sessionLimitReached:
            "The XPC connection reached its transport session limit."
        case .totalConfigurationLimitReached:
            "The XPC connection reached its total configuration size limit."
        case .duplicateAppInstance:
            "The App Instance already owns a transport session."
        case .appInstanceChangeRequiresStop:
            "Changing the App Instance requires stopping the existing transport session."
        case .adapterOutsideApplicationBundle:
            "The adapter is outside the current application bundle."
        case .adapterIdentityMismatch:
            "The adapter does not match the configured ad-hoc CDHash."
        case .shellProcessIdentityChanged:
            "A configured shell process birth identity is no longer current."
        }
        return [NSLocalizedDescriptionKey: description]
    }
}

final class TerminalContextBrokerServiceRuntime: @unchecked Sendable {
    private struct Session {
        var configuration: TerminalContextXPCBrokerConfiguration
        var configurationByteCount: Int
        let policyStore: TerminalContextBrokerPeerPolicyStore
        var transport: TerminalContextBrokerTransport?
        var server: TerminalContext.UnixSocketServer?
    }

    let ownerID: UUID
    let limits: TerminalContextBrokerRuntimeLimits

    private let appBundleURL: URL
    private let baseDirectoryURL: URL
    private let handler: any TerminalContextBrokerServiceRequestHandling
    private let transportConfiguration: TerminalContextBrokerTransportConfiguration
    private let lock = NSLock()
    private var sessions: [UUID: Session] = [:]

    init(
        ownerID: UUID = UUID(),
        appBundleURL: URL,
        baseDirectoryURL: URL = URL(fileURLWithPath: "/tmp", isDirectory: true),
        handler: any TerminalContextBrokerServiceRequestHandling =
            TerminalContextBrokerUnavailableHandler(),
        limits: TerminalContextBrokerRuntimeLimits = .default,
        transportConfiguration: TerminalContextBrokerTransportConfiguration = .init()
    ) {
        self.ownerID = ownerID
        self.appBundleURL = TerminalContextXPCCodeSigning.canonicalURL(appBundleURL)
        self.baseDirectoryURL = baseDirectoryURL
        self.handler = handler
        self.limits = limits
        self.transportConfiguration = transportConfiguration
    }

    var sessionCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return sessions.count
    }

    var activeSessionCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return sessions.values.filter { $0.server != nil }.count
    }

    var activeConnectionCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return sessions.values.reduce(0) {
            $0 + ($1.server?.activeConnectionCount ?? 0)
        }
    }

    var totalConfigurationBytes: Int {
        lock.lock()
        defer { lock.unlock() }
        return sessions.values.reduce(0) { $0 + $1.configurationByteCount }
    }

    func configure(ownerID: UUID, sessionID: UUID, encodedConfiguration: Data) throws {
        try validateOwner(ownerID)
        guard encodedConfiguration.count <= limits.maximumConfigurationBytes else {
            throw TerminalContextXPCConfigurationError.encodedPayloadTooLarge(
                actualBytes: encodedConfiguration.count,
                maximumBytes: limits.maximumConfigurationBytes
            )
        }
        let configuration = try TerminalContextXPCBrokerConfiguration.decode(
            encodedConfiguration
        )
        let policy = try validatedPolicy(for: configuration)

        lock.lock()
        do {
            guard sessions[sessionID] != nil || sessions.count < limits.maximumSessions else {
                throw TerminalContextBrokerRuntimeError.sessionLimitReached
            }
            guard !sessions.contains(where: {
                $0.key != sessionID &&
                    $0.value.configuration.appInstanceID == configuration.appInstanceID
            }) else {
                throw TerminalContextBrokerRuntimeError.duplicateAppInstance
            }
            let replacedBytes = sessions[sessionID]?.configurationByteCount ?? 0
            let nextTotal = sessions.values.reduce(0) {
                $0 + $1.configurationByteCount
            } - replacedBytes + encodedConfiguration.count
            guard nextTotal <= limits.maximumTotalConfigurationBytes else {
                throw TerminalContextBrokerRuntimeError.totalConfigurationLimitReached
            }

            if var existing = sessions[sessionID] {
                guard existing.configuration.appInstanceID == configuration.appInstanceID else {
                    throw TerminalContextBrokerRuntimeError.appInstanceChangeRequiresStop
                }
                existing.policyStore.update(policy)
                existing.configuration = configuration
                existing.configurationByteCount = encodedConfiguration.count
                sessions[sessionID] = existing
            } else {
                sessions[sessionID] = Session(
                    configuration: configuration,
                    configurationByteCount: encodedConfiguration.count,
                    policyStore: TerminalContextBrokerPeerPolicyStore(policy: policy),
                    transport: nil,
                    server: nil
                )
            }
            lock.unlock()
        } catch {
            lock.unlock()
            throw error
        }
    }

    func start(ownerID: UUID, sessionID: UUID) throws -> URL {
        try validateOwner(ownerID)

        lock.lock()
        do {
            guard var session = sessions[sessionID] else {
                throw TerminalContextBrokerRuntimeError.sessionNotConfigured
            }
            if let socketURL = session.server?.socketURL {
                lock.unlock()
                return socketURL
            }

            let transport = TerminalContextBrokerTransport(
                policyStore: session.policyStore,
                handler: handler,
                appInstanceID: session.configuration.appInstanceID,
                configuration: transportConfiguration
            )
            let server = TerminalContext.UnixSocketServer(
                configuration: TerminalContext.UnixSocketServerConfiguration(
                    baseDirectoryURL: baseDirectoryURL,
                    directoryURL: TerminalContext.BrokerSocket.url(
                        appInstanceID: session.configuration.appInstanceID,
                        baseDirectoryURL: baseDirectoryURL
                    ).deletingLastPathComponent(),
                    backlog: transportConfiguration.backlog,
                    maximumActiveConnections: transportConfiguration.maximumActiveConnections
                )
            ) { connection in
                transport.accept(connection)
            }
            let socketURL = try server.start()
            session.transport = transport
            session.server = server
            sessions[sessionID] = session
            lock.unlock()
            return socketURL
        } catch {
            lock.unlock()
            throw error
        }
    }

    func stop(ownerID: UUID, sessionID: UUID) throws {
        try validateOwner(ownerID)
        lock.lock()
        let session = sessions.removeValue(forKey: sessionID)
        lock.unlock()
        session?.transport?.stop()
        session?.server?.stop()
    }

    func stopAll(ownerID: UUID) throws {
        try validateOwner(ownerID)
        lock.lock()
        let activeSessions = Array(sessions.values)
        sessions.removeAll(keepingCapacity: false)
        lock.unlock()
        activeSessions.forEach {
            $0.transport?.stop()
            $0.server?.stop()
        }
    }

    private func validateOwner(_ ownerID: UUID) throws {
        guard ownerID == self.ownerID else {
            throw TerminalContextBrokerRuntimeError.ownerMismatch
        }
    }

    private func validatedPolicy(
        for configuration: TerminalContextXPCBrokerConfiguration
    ) throws -> TerminalContext.LocalPeerPolicy {
        let adapterURL = configuration.expectedAdapter.executableURL
        guard TerminalContextXPCCodeSigning.contains(adapterURL, in: appBundleURL) else {
            throw TerminalContextBrokerRuntimeError.adapterOutsideApplicationBundle
        }
        let currentIdentity = try TerminalContextXPCCodeSigning.validatedStaticIdentity(
            forExecutableAt: adapterURL
        )
        guard currentIdentity.executableURL == adapterURL,
              currentIdentity.cdHash == configuration.expectedAdapter.cdHash else {
            throw TerminalContextBrokerRuntimeError.adapterIdentityMismatch
        }

        for binding in configuration.paneShellBindings {
            guard (try? TerminalContext.LocalProcessIdentity.current(
                processID: binding.shellProcessIdentity.processID
            )) == binding.shellProcessIdentity else {
                throw TerminalContextBrokerRuntimeError.shellProcessIdentityChanged(
                    binding.paneID
                )
            }
        }

        return TerminalContext.LocalPeerPolicy(
            expectedBuild: TerminalContext.LocalPeerExpectedBuild(
                effectiveUID: geteuid(),
                appBundleURL: appBundleURL,
                adapterExecutableURL: adapterURL,
                adapterExecutableCodeHash: configuration.expectedAdapter.cdHash,
                appInstanceID: configuration.appInstanceID
            ),
            shellProcessIdentitiesByPaneID: configuration.shellProcessIdentitiesByPaneID
        )
    }
}
