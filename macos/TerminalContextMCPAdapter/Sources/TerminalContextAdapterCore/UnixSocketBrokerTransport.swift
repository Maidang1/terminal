import Darwin
import Foundation

public actor UnixSocketBrokerTransport: BrokerTransport {
    public static let maximumResponseBytes = 1024 * 1024
    public static let readBufferBytes = 16 * 1024

    private let socketPath: String
    private let validatePeer: @Sendable (Int32) throws -> Void
    private let operationDidReceiveResponse: @Sendable () async -> Void
    private let descriptors = DescriptorRegistry()

    public init(socketPath: String, peerValidator: BundledBrokerPeerValidator) {
        self.socketPath = socketPath
        validatePeer = { descriptor in
            try peerValidator.validate(fileDescriptor: descriptor)
        }
        operationDidReceiveResponse = {}
    }

    init(
        socketPath: String,
        peerValidation: @escaping @Sendable (Int32) throws -> Void,
        operationDidReceiveResponse: @escaping @Sendable () async -> Void = {}
    ) {
        self.socketPath = socketPath
        validatePeer = peerValidation
        self.operationDidReceiveResponse = operationDidReceiveResponse
    }

    deinit {
        descriptors.close()
    }

    public func roundTrip(
        _ request: Data,
        timeoutMilliseconds: Int
    ) async throws -> Data {
        let lease = try connectionLease()
        let deadline = Self.deadline(afterMilliseconds: timeoutMilliseconds)
        let descriptors = descriptors
        let operationDidReceiveResponse = operationDidReceiveResponse
        let operation = Task.detached {
            var connectionIsReusable = false
            defer {
                descriptors.finish(lease, connectionIsReusable: connectionIsReusable)
            }

            try Self.write(request + Data([0x0A]), to: lease.descriptor, deadline: deadline)
            let response = try Self.read(from: lease.descriptor, deadline: deadline)
            connectionIsReusable = true
            await operationDidReceiveResponse()
            return response
        }

        return try await withTaskCancellationHandler {
            do {
                let response = try await operation.value
                try Task.checkCancellation()
                return response
            } catch {
                if Task.isCancelled { throw CancellationError() }
                throw error
            }
        } onCancel: {
            // This cannot hop through the actor: it must interrupt a blocking poll now.
            descriptors.cancel(lease)
        }
    }

    public func close() async {
        descriptors.close()
    }

    private func connectionLease() throws -> DescriptorRegistry.Lease {
        switch descriptors.beginOperation() {
        case .connected(let lease):
            return lease
        case .busy:
            throw AdapterError.unavailable("another broker request is already in progress")
        case .disconnected:
            break
        }

        let descriptor = try connect()
        guard let lease = descriptors.installAndBegin(descriptor) else {
            _ = Darwin.close(descriptor)
            throw AdapterError.unavailable("broker transport connection state changed")
        }
        return lease
    }

    private func connect() throws -> Int32 {
        let pathBytes = socketPath.utf8CString
        guard pathBytes.count <= MemoryLayout.size(ofValue: sockaddr_un().sun_path) else {
            throw AdapterError.invalidConfiguration("Unix socket path is too long")
        }

        let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else {
            throw AdapterError.systemCall(operation: "socket", code: errno)
        }
        do {
            guard fcntl(descriptor, F_SETFD, FD_CLOEXEC) != -1 else {
                throw AdapterError.systemCall(operation: "fcntl(FD_CLOEXEC)", code: errno)
            }
            var noSignal: Int32 = 1
            guard setsockopt(
                descriptor,
                SOL_SOCKET,
                SO_NOSIGPIPE,
                &noSignal,
                socklen_t(MemoryLayout.size(ofValue: noSignal))
            ) == 0 else {
                throw AdapterError.systemCall(operation: "setsockopt(SO_NOSIGPIPE)", code: errno)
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
                        descriptor,
                        $0,
                        socklen_t(MemoryLayout<sockaddr_un>.size)
                    )
                }
            }
            guard result == 0 else {
                throw AdapterError.systemCall(operation: "connect", code: errno)
            }
            try validatePeer(descriptor)
        } catch {
            _ = Darwin.close(descriptor)
            throw error
        }
        return descriptor
    }

    private static func write(_ data: Data, to descriptor: Int32, deadline: UInt64) throws {
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                try wait(for: Int16(POLLOUT), descriptor: descriptor, deadline: deadline)
                let count = Darwin.write(
                    descriptor,
                    bytes.baseAddress?.advanced(by: offset),
                    bytes.count - offset
                )
                if count < 0, errno == EINTR { continue }
                guard count > 0 else {
                    throw AdapterError.systemCall(operation: "write", code: errno)
                }
                offset += count
            }
        }
    }

    private static func read(from descriptor: Int32, deadline: UInt64) throws -> Data {
        var response = Data()
        var buffer = [UInt8](repeating: 0, count: readBufferBytes)

        while true {
            try wait(for: Int16(POLLIN), descriptor: descriptor, deadline: deadline)
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else {
                if count == 0 { throw AdapterError.connectionClosed }
                throw AdapterError.systemCall(operation: "read", code: errno)
            }

            let bytes = buffer.prefix(count)
            if let newline = bytes.firstIndex(of: 0x0A) {
                guard newline == bytes.index(before: bytes.endIndex) else {
                    throw AdapterError.invalidBrokerResponse
                }
                response.append(contentsOf: bytes[..<newline])
                if response.last == 0x0D { response.removeLast() }
                guard !response.isEmpty else { throw AdapterError.invalidBrokerResponse }
                guard response.count <= maximumResponseBytes else {
                    throw AdapterError.responseTooLarge(maximumBytes: maximumResponseBytes)
                }
                return response
            }

            response.append(contentsOf: bytes)
            guard response.count <= maximumResponseBytes else {
                throw AdapterError.responseTooLarge(maximumBytes: maximumResponseBytes)
            }
        }
    }

    private static func wait(
        for events: Int16,
        descriptor: Int32,
        deadline: UInt64
    ) throws {
        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline else { throw AdapterError.deadlineExceeded }
            let remainingNanoseconds = deadline - now
            let remainingMilliseconds = min(
                UInt64(Int32.max),
                (remainingNanoseconds + 999_999) / 1_000_000
            )
            var descriptorState = pollfd(fd: descriptor, events: events, revents: 0)
            let result = Darwin.poll(&descriptorState, 1, Int32(remainingMilliseconds))
            if result < 0, errno == EINTR { continue }
            guard result >= 0 else {
                throw AdapterError.systemCall(operation: "poll", code: errno)
            }
            guard result > 0 else { throw AdapterError.deadlineExceeded }
            if descriptorState.revents & Int16(POLLERR | POLLNVAL) != 0 {
                throw AdapterError.connectionClosed
            }
            if descriptorState.revents & events != 0 ||
                descriptorState.revents & Int16(POLLHUP) != 0 {
                return
            }
        }
    }

    private static func deadline(afterMilliseconds milliseconds: Int) -> UInt64 {
        let boundedMilliseconds = max(1, milliseconds)
        let delta = UInt64(boundedMilliseconds) * 1_000_000
        return DispatchTime.now().uptimeNanoseconds.addingReportingOverflow(delta).partialValue
    }
}

private final class DescriptorRegistry: @unchecked Sendable {
    struct Lease: Sendable, Equatable {
        let descriptor: Int32
        let generation: UInt64
        let operation: UInt64
    }

    enum BeginResult {
        case connected(Lease)
        case disconnected
        case busy
    }

    private let lock = NSLock()
    private var descriptor: Int32 = -1
    private var generation: UInt64 = 0
    private var nextOperation: UInt64 = 0
    private var activeLease: Lease?
    private var closeRequested = false

    func beginOperation() -> BeginResult {
        lock.lock()
        defer { lock.unlock() }
        guard descriptor >= 0 else { return .disconnected }
        guard activeLease == nil, !closeRequested else { return .busy }
        return .connected(makeLease())
    }

    func installAndBegin(_ newDescriptor: Int32) -> Lease? {
        lock.lock()
        defer { lock.unlock() }
        guard descriptor < 0, activeLease == nil, !closeRequested else { return nil }
        descriptor = newDescriptor
        generation &+= 1
        return makeLease()
    }

    func cancel(_ lease: Lease) {
        lock.lock()
        defer { lock.unlock() }
        guard activeLease == lease,
              descriptor == lease.descriptor,
              generation == lease.generation else { return }
        closeRequested = true
        _ = Darwin.shutdown(descriptor, SHUT_RDWR)
    }

    func finish(_ lease: Lease, connectionIsReusable: Bool) {
        var descriptorToClose: Int32 = -1
        lock.lock()
        if activeLease == lease,
           descriptor == lease.descriptor,
           generation == lease.generation {
            activeLease = nil
            if !connectionIsReusable || closeRequested {
                descriptorToClose = descriptor
                descriptor = -1
                generation &+= 1
            }
            closeRequested = false
        }
        lock.unlock()

        if descriptorToClose >= 0 { _ = Darwin.close(descriptorToClose) }
    }

    func close() {
        var descriptorToClose: Int32 = -1
        lock.lock()
        if descriptor >= 0 {
            if activeLease != nil {
                closeRequested = true
                _ = Darwin.shutdown(descriptor, SHUT_RDWR)
            } else {
                descriptorToClose = descriptor
                descriptor = -1
                generation &+= 1
            }
        }
        lock.unlock()

        if descriptorToClose >= 0 { _ = Darwin.close(descriptorToClose) }
    }

    private func makeLease() -> Lease {
        nextOperation &+= 1
        let lease = Lease(
            descriptor: descriptor,
            generation: generation,
            operation: nextOperation
        )
        activeLease = lease
        return lease
    }
}
