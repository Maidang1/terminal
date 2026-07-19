import Darwin
import Foundation

extension TerminalContext {
    enum BrokerSocket {
        static let filename = "context.sock"

        static func url(
            appInstanceID: AppInstanceID,
            baseDirectoryURL: URL = URL(fileURLWithPath: "/tmp", isDirectory: true)
        ) -> URL {
            baseDirectoryURL
                .appendingPathComponent(
                    "gty.ctx.\(appInstanceID.description)",
                    isDirectory: true
                )
                .appendingPathComponent(filename)
        }
    }

    struct UnixSocketServerConfiguration: Equatable, Sendable {
        let baseDirectoryURL: URL
        let directoryURL: URL?
        let backlog: Int32
        let maximumActiveConnections: Int

        init(
            baseDirectoryURL: URL = URL(fileURLWithPath: "/tmp", isDirectory: true),
            directoryURL: URL? = nil,
            backlog: Int32 = 8,
            maximumActiveConnections: Int = 8
        ) {
            precondition(baseDirectoryURL.isFileURL)
            precondition(directoryURL?.isFileURL != false)
            precondition(
                directoryURL?.standardizedFileURL.deletingLastPathComponent() ==
                    baseDirectoryURL.standardizedFileURL || directoryURL == nil
            )
            precondition(backlog > 0)
            precondition(maximumActiveConnections > 0)

            self.baseDirectoryURL = baseDirectoryURL
            self.directoryURL = directoryURL?.standardizedFileURL
            self.backlog = backlog
            self.maximumActiveConnections = maximumActiveConnections
        }
    }

    enum UnixSocketServerError: Error, Equatable, Sendable {
        case pathTooLong(maximumBytes: Int, actualBytes: Int)
        case systemCall(operation: String, code: Int32)
    }

    enum UnixSocketConnectionError: Error, Equatable, Sendable {
        case closed
        case duplicateFailed(code: Int32)
    }

    /// A connection accepted by `UnixSocketServer`. Callers receive only a
    /// scoped duplicate so concurrent shutdown cannot turn a borrowed integer
    /// into an unrelated, reused descriptor.
    final class UnixSocketConnection: @unchecked Sendable {
        private let lock = NSLock()
        private var storedFileDescriptor: Int32?

        fileprivate init(fileDescriptor: Int32) {
            self.storedFileDescriptor = fileDescriptor
        }

        var isOpen: Bool {
            lock.lock()
            defer { lock.unlock() }
            return storedFileDescriptor != nil
        }

        func withFileDescriptor<Result>(
            _ body: (Int32) throws -> Result
        ) throws -> Result {
            let duplicatedFileDescriptor: Int32
            lock.lock()
            guard let fileDescriptor = storedFileDescriptor else {
                lock.unlock()
                throw UnixSocketConnectionError.closed
            }
            duplicatedFileDescriptor = fcntl(fileDescriptor, F_DUPFD_CLOEXEC, 0)
            let duplicateError = errno
            lock.unlock()

            guard duplicatedFileDescriptor >= 0 else {
                throw UnixSocketConnectionError.duplicateFailed(code: duplicateError)
            }
            defer { _ = Darwin.close(duplicatedFileDescriptor) }
            return try body(duplicatedFileDescriptor)
        }

        func close() {
            let fileDescriptor: Int32?
            lock.lock()
            fileDescriptor = storedFileDescriptor
            storedFileDescriptor = nil
            lock.unlock()

            guard let fileDescriptor else { return }
            _ = Darwin.shutdown(fileDescriptor, SHUT_RDWR)
            _ = Darwin.close(fileDescriptor)
        }

        deinit {
            close()
        }
    }

    /// A process-local AF_UNIX stream listener. All accept and connection
    /// callbacks run away from the main actor. The callback owns no descriptor;
    /// returning from it closes the corresponding connection.
    final class UnixSocketServer: @unchecked Sendable {
        typealias AcceptHandler = @Sendable (UnixSocketConnection) -> Void

        private struct State {
            var listenerFileDescriptor: Int32?
            var source: DispatchSourceRead?
            var directoryURL: URL?
            var socketURL: URL?
            var generation: UInt64 = 0
            var activeConnections: [UUID: UnixSocketConnection] = [:]
        }

        private let configuration: UnixSocketServerConfiguration
        private let acceptHandler: AcceptHandler
        private let lock = NSLock()
        private let acceptQueue: DispatchQueue
        private let connectionQueue: DispatchQueue
        private let acceptQueueKey = DispatchSpecificKey<Void>()
        private var state = State()

        init(
            configuration: UnixSocketServerConfiguration = UnixSocketServerConfiguration(),
            acceptHandler: @escaping AcceptHandler
        ) {
            self.configuration = configuration
            self.acceptHandler = acceptHandler

            let identity = UUID().uuidString
            self.acceptQueue = DispatchQueue(
                label: "com.mitchellh.ghostty.terminal-context.accept.\(identity)",
                qos: .userInitiated
            )
            self.connectionQueue = DispatchQueue(
                label: "com.mitchellh.ghostty.terminal-context.connection.\(identity)",
                qos: .userInitiated,
                attributes: .concurrent
            )
            self.acceptQueue.setSpecific(key: acceptQueueKey, value: ())
        }

        var socketURL: URL? {
            lock.lock()
            defer { lock.unlock() }
            return state.socketURL
        }

        var activeConnectionCount: Int {
            lock.lock()
            defer { lock.unlock() }
            return state.activeConnections.count
        }

        /// Starts the listener, returning the same URL when already running.
        @discardableResult
        func start() throws -> URL {
            lock.lock()
            defer { lock.unlock() }

            if let socketURL = state.socketURL {
                return socketURL
            }

            let directoryURL = try Self.createPrivateDirectory(
                in: configuration.baseDirectoryURL,
                at: configuration.directoryURL
            )
            let socketURL = directoryURL.appendingPathComponent(BrokerSocket.filename)
            let pathBytes = Array(socketURL.path.utf8CString)
            let maximumPathBytes = MemoryLayout.size(ofValue: sockaddr_un().sun_path)

            guard pathBytes.count <= maximumPathBytes else {
                Self.removeDirectory(directoryURL)
                throw UnixSocketServerError.pathTooLong(
                    maximumBytes: maximumPathBytes - 1,
                    actualBytes: pathBytes.count - 1
                )
            }

            let listenerFileDescriptor: Int32
            do {
                listenerFileDescriptor = try Self.createListener(
                    pathBytes: pathBytes,
                    socketPath: socketURL.path,
                    backlog: configuration.backlog
                )
            } catch {
                _ = Darwin.unlink(socketURL.path)
                Self.removeDirectory(directoryURL)
                throw error
            }

            state.generation &+= 1
            let generation = state.generation
            let source = DispatchSource.makeReadSource(
                fileDescriptor: listenerFileDescriptor,
                queue: acceptQueue
            )
            source.setEventHandler { [weak self] in
                self?.drainAcceptQueue(
                    listenerFileDescriptor: listenerFileDescriptor,
                    generation: generation
                )
            }

            state.listenerFileDescriptor = listenerFileDescriptor
            state.source = source
            state.directoryURL = directoryURL
            state.socketURL = socketURL
            source.activate()
            return socketURL
        }

        /// Stops accepting, closes active connections, and removes all paths.
        /// Repeated calls are no-ops.
        func stop() {
            let listenerFileDescriptor: Int32
            let source: DispatchSourceRead
            let directoryURL: URL
            let socketURL: URL
            let activeConnections: [UnixSocketConnection]

            lock.lock()
            guard
                let storedListenerFileDescriptor = state.listenerFileDescriptor,
                let storedSource = state.source,
                let storedDirectoryURL = state.directoryURL,
                let storedSocketURL = state.socketURL
            else {
                lock.unlock()
                return
            }

            listenerFileDescriptor = storedListenerFileDescriptor
            source = storedSource
            directoryURL = storedDirectoryURL
            socketURL = storedSocketURL
            activeConnections = Array(state.activeConnections.values)

            state.listenerFileDescriptor = nil
            state.source = nil
            state.directoryURL = nil
            state.socketURL = nil
            state.activeConnections.removeAll(keepingCapacity: false)
            state.generation &+= 1
            lock.unlock()

            source.cancel()
            activeConnections.forEach { $0.close() }
            performOnAcceptQueueAndWait {
                _ = Darwin.shutdown(listenerFileDescriptor, SHUT_RDWR)
                _ = Darwin.close(listenerFileDescriptor)
            }
            _ = Darwin.unlink(socketURL.path)
            Self.removeDirectory(directoryURL)
        }

        deinit {
            stop()
        }

        private func drainAcceptQueue(
            listenerFileDescriptor: Int32,
            generation: UInt64
        ) {
            while isCurrentListener(
                fileDescriptor: listenerFileDescriptor,
                generation: generation
            ) {
                let clientFileDescriptor = Darwin.accept(listenerFileDescriptor, nil, nil)
                guard clientFileDescriptor >= 0 else {
                    if errno == EINTR { continue }
                    if errno == EAGAIN || errno == EWOULDBLOCK { return }
                    return
                }

                guard Self.configureAcceptedConnection(clientFileDescriptor) else {
                    _ = Darwin.close(clientFileDescriptor)
                    continue
                }

                accept(
                    fileDescriptor: clientFileDescriptor,
                    listenerFileDescriptor: listenerFileDescriptor,
                    generation: generation
                )
            }
        }

        private func accept(
            fileDescriptor: Int32,
            listenerFileDescriptor: Int32,
            generation: UInt64
        ) {
            let connection = UnixSocketConnection(fileDescriptor: fileDescriptor)
            let connectionID = UUID()

            lock.lock()
            guard
                state.listenerFileDescriptor == listenerFileDescriptor,
                state.generation == generation,
                state.activeConnections.count < configuration.maximumActiveConnections
            else {
                lock.unlock()
                connection.close()
                return
            }
            state.activeConnections[connectionID] = connection
            lock.unlock()

            let acceptHandler = self.acceptHandler
            connectionQueue.async { [weak self] in
                guard self?.containsConnection(connectionID) == true else {
                    connection.close()
                    return
                }

                acceptHandler(connection)
                connection.close()
                self?.connectionFinished(connectionID)
            }
        }

        private func containsConnection(_ connectionID: UUID) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return state.activeConnections[connectionID] != nil
        }

        private func connectionFinished(_ connectionID: UUID) {
            lock.lock()
            state.activeConnections.removeValue(forKey: connectionID)
            lock.unlock()
        }

        private func isCurrentListener(fileDescriptor: Int32, generation: UInt64) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return state.listenerFileDescriptor == fileDescriptor && state.generation == generation
        }

        private func performOnAcceptQueueAndWait(_ body: () -> Void) {
            if DispatchQueue.getSpecific(key: acceptQueueKey) != nil {
                body()
            } else {
                acceptQueue.sync(execute: body)
            }
        }

        private static func createPrivateDirectory(
            in baseDirectoryURL: URL,
            at requestedDirectoryURL: URL?
        ) throws -> URL {
            if let requestedDirectoryURL {
                let path = requestedDirectoryURL.path
                guard Darwin.mkdir(path, S_IRWXU) == 0 else {
                    throw UnixSocketServerError.systemCall(operation: "mkdir", code: errno)
                }
                guard Darwin.chmod(path, S_IRWXU) == 0 else {
                    let code = errno
                    _ = Darwin.rmdir(path)
                    throw UnixSocketServerError.systemCall(
                        operation: "chmod directory",
                        code: code
                    )
                }
                return requestedDirectoryURL
            }

            let templateURL = baseDirectoryURL.appendingPathComponent(
                "gty.ctx.\(getpid()).XXXXXX",
                isDirectory: true
            )
            var template = templateURL.path.utf8CString
            let path: String? = template.withUnsafeMutableBufferPointer { buffer in
                guard let result = mkdtemp(buffer.baseAddress) else { return nil }
                return String(cString: result)
            }
            guard let path else {
                throw UnixSocketServerError.systemCall(operation: "mkdtemp", code: errno)
            }
            guard Darwin.chmod(path, S_IRWXU) == 0 else {
                let code = errno
                _ = Darwin.rmdir(path)
                throw UnixSocketServerError.systemCall(operation: "chmod directory", code: code)
            }
            return URL(fileURLWithPath: path, isDirectory: true)
        }

        private static func createListener(
            pathBytes: [CChar],
            socketPath: String,
            backlog: Int32
        ) throws -> Int32 {
            let fileDescriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
            guard fileDescriptor >= 0 else {
                throw UnixSocketServerError.systemCall(operation: "socket", code: errno)
            }

            do {
                try configureListener(fileDescriptor)

                var address = sockaddr_un()
                address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
                address.sun_family = sa_family_t(AF_UNIX)
                withUnsafeMutableBytes(of: &address.sun_path) { destination in
                    pathBytes.withUnsafeBytes { source in
                        destination.copyBytes(from: source)
                    }
                }

                let bindResult = withUnsafePointer(to: &address) { pointer in
                    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        Darwin.bind(
                            fileDescriptor,
                            $0,
                            socklen_t(MemoryLayout<sockaddr_un>.size)
                        )
                    }
                }
                guard bindResult == 0 else {
                    throw UnixSocketServerError.systemCall(operation: "bind", code: errno)
                }
                guard Darwin.chmod(socketPath, S_IRUSR | S_IWUSR) == 0 else {
                    throw UnixSocketServerError.systemCall(operation: "chmod socket", code: errno)
                }
                guard Darwin.listen(fileDescriptor, backlog) == 0 else {
                    throw UnixSocketServerError.systemCall(operation: "listen", code: errno)
                }
                return fileDescriptor
            } catch {
                _ = Darwin.close(fileDescriptor)
                throw error
            }
        }

        private static func configureListener(_ fileDescriptor: Int32) throws {
            guard fcntl(fileDescriptor, F_SETFD, FD_CLOEXEC) != -1 else {
                throw UnixSocketServerError.systemCall(operation: "fcntl FD_CLOEXEC", code: errno)
            }
            let flags = fcntl(fileDescriptor, F_GETFL)
            guard flags != -1, fcntl(fileDescriptor, F_SETFL, flags | O_NONBLOCK) != -1 else {
                throw UnixSocketServerError.systemCall(operation: "fcntl O_NONBLOCK", code: errno)
            }

            var noSignal: Int32 = 1
            guard setsockopt(
                fileDescriptor,
                SOL_SOCKET,
                SO_NOSIGPIPE,
                &noSignal,
                socklen_t(MemoryLayout.size(ofValue: noSignal))
            ) == 0 else {
                throw UnixSocketServerError.systemCall(operation: "setsockopt", code: errno)
            }
        }

        private static func configureAcceptedConnection(_ fileDescriptor: Int32) -> Bool {
            guard fcntl(fileDescriptor, F_SETFD, FD_CLOEXEC) != -1 else { return false }
            var noSignal: Int32 = 1
            return setsockopt(
                fileDescriptor,
                SOL_SOCKET,
                SO_NOSIGPIPE,
                &noSignal,
                socklen_t(MemoryLayout.size(ofValue: noSignal))
            ) == 0
        }

        private static func removeDirectory(_ directoryURL: URL) {
            _ = Darwin.rmdir(directoryURL.path)
        }
    }
}
