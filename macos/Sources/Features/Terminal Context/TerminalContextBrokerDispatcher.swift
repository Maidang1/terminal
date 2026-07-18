import Foundation

extension TerminalContext {
    struct BrokerDispatcherConfiguration: Equatable, Sendable {
        static let minimumResponseFrameBytes = 1_024

        let maximumFrameBytes: Int
        let maximumResponseFrameBytes: Int
        let maximumJSONRPCStringIDBytes: Int
        let maximumFramesPerConnectionPerWindow: Int
        let maximumFramesGloballyPerWindow: Int
        let maximumBytesPerConnectionPerWindow: Int
        let maximumBytesGloballyPerWindow: Int
        let frameWindowMilliseconds: UInt64

        init(
            maximumFrameBytes: Int = JSONLineFramer.defaultMaximumFrameBytes,
            maximumResponseFrameBytes: Int = JSONLineFramer.defaultMaximumFrameBytes,
            maximumJSONRPCStringIDBytes: Int = 256,
            maximumFramesPerConnectionPerWindow: Int = 180,
            maximumFramesGloballyPerWindow: Int = 2_048,
            maximumBytesPerConnectionPerWindow: Int = 16 * 1024 * 1024,
            maximumBytesGloballyPerWindow: Int = 128 * 1024 * 1024,
            frameWindowMilliseconds: UInt64 = 60_000
        ) {
            precondition(maximumFrameBytes > 0)
            precondition(
                maximumResponseFrameBytes >= Self.minimumResponseFrameBytes
            )
            precondition(maximumJSONRPCStringIDBytes > 0)
            precondition(
                maximumJSONRPCStringIDBytes <= maximumResponseFrameBytes / 8
            )
            precondition(maximumFramesPerConnectionPerWindow > 0)
            precondition(maximumFramesGloballyPerWindow > 0)
            precondition(maximumBytesPerConnectionPerWindow >= maximumFrameBytes)
            precondition(maximumBytesGloballyPerWindow >= maximumFrameBytes)
            precondition(frameWindowMilliseconds > 0)
            precondition(frameWindowMilliseconds <= UInt64(Int64.max))

            self.maximumFrameBytes = maximumFrameBytes
            self.maximumResponseFrameBytes = maximumResponseFrameBytes
            self.maximumJSONRPCStringIDBytes = maximumJSONRPCStringIDBytes
            self.maximumFramesPerConnectionPerWindow =
                maximumFramesPerConnectionPerWindow
            self.maximumFramesGloballyPerWindow = maximumFramesGloballyPerWindow
            self.maximumBytesPerConnectionPerWindow =
                maximumBytesPerConnectionPerWindow
            self.maximumBytesGloballyPerWindow = maximumBytesGloballyPerWindow
            self.frameWindowMilliseconds = frameWindowMilliseconds
        }
    }

    enum BrokerDispatcherError: Error, Equatable, Sendable {
        case helloRequired
        case helloAlreadyCompleted
        case featureUnavailable(BrokerProtocolFeature)
        case unsupportedReadCommandTailLines
        case frameTooLarge(maximumBytes: Int)
        case requestIDTooLarge(maximumBytes: Int)
        case responseFrameTooLarge(maximumBytes: Int)
        case transportRateLimited(retryAfterMilliseconds: UInt64)
        case transportOverloaded(retryAfterMilliseconds: UInt64)
        case waitAlreadyPending
        case waitCancelled
    }
}

/// Transport-independent JSON-RPC boundary for one App Instance. The socket
/// transport supplies connection identity; this type owns protocol state and
/// never accepts a generic method or result passthrough.
actor TerminalContextBrokerDispatcher {
    private static let overloadFallbackPayload = Data(
        #"{"jsonrpc":"2.0","id":null,"error":{"code":-32000,"message":"Broker is overloaded","data":{"code":"overloaded","retry":"with_backoff"}}}"#.utf8
    )

    private struct ConnectionState {
        let sessionID: TerminalContext.AgentSessionID
        let features: Set<TerminalContext.BrokerProtocolFeature>
    }

    private struct FrameWindow {
        let startedAt: ContinuousClock.Instant
        var frameCount = 0
        var byteCount = 0

        func isExpired(
            at instant: ContinuousClock.Instant,
            duration: Duration
        ) -> Bool {
            effectiveInstant(instant) >= startedAt.advanced(by: duration)
        }

        func canRecord(
            byteCount requestedBytes: Int,
            frameLimit: Int,
            byteLimit: Int
        ) -> Bool {
            guard frameCount < frameLimit,
                  requestedBytes <= byteLimit,
                  byteCount <= byteLimit - requestedBytes else {
                return false
            }
            return true
        }

        mutating func record(byteCount requestedBytes: Int) {
            frameCount += 1
            byteCount += requestedBytes
        }

        func retryAfterMilliseconds(
            at instant: ContinuousClock.Instant,
            duration: Duration
        ) -> UInt64 {
            let end = startedAt.advanced(by: duration)
            let remaining = effectiveInstant(instant).duration(to: end)
            let components = remaining.components
            guard components.seconds >= 0 else { return 1 }

            let wholeMilliseconds = UInt64(components.seconds) * 1_000
            let attoseconds = UInt64(max(0, components.attoseconds))
            let partialMilliseconds = (
                attoseconds + 999_999_999_999_999
            ) / 1_000_000_000_000_000
            return max(1, wholeMilliseconds + partialMilliseconds)
        }

        private func effectiveInstant(
            _ instant: ContinuousClock.Instant
        ) -> ContinuousClock.Instant {
            // Test injection cannot move a window backwards to bypass limits.
            instant < startedAt ? startedAt : instant
        }
    }

    private struct PendingWait {
        let token: UUID
        let sessionID: TerminalContext.AgentSessionID
        let task: Task<TerminalContext.WaitResult, Error>
    }

    private static let serverFeatures: Set<TerminalContext.BrokerProtocolFeature> = [
        .terminalContext,
        .attachments,
    ]

    private let controller: TerminalContextBrokerController
    private let configuration: TerminalContext.BrokerDispatcherConfiguration
    private let clock = ContinuousClock()
    private let encoder = JSONEncoder()
    private var connections: [
        TerminalContext.BrokerConnectionID: ConnectionState
    ] = [:]
    private var handshakes: [TerminalContext.BrokerConnectionID: UUID] = [:]
    private var connectionFrameWindows: [
        TerminalContext.BrokerConnectionID: FrameWindow
    ] = [:]
    private var globalFrameWindow: FrameWindow?
    private var pendingWaits: [
        TerminalContext.BrokerConnectionID: PendingWait
    ] = [:]

    init(
        controller: TerminalContextBrokerController,
        configuration: TerminalContext.BrokerDispatcherConfiguration = .init()
    ) {
        self.controller = controller
        self.configuration = configuration
    }

    /// Dispatches exactly one JSONL payload and returns exactly one JSONL
    /// response. The input must not include its newline delimiter.
    func dispatch(
        _ frame: Data,
        for connectionID: TerminalContext.BrokerConnectionID,
        at date: Date = Date(),
        transportInstant: ContinuousClock.Instant? = nil
    ) async -> Data {
        do {
            let instant = transportInstant ?? clock.now
            try admitFrame(
                byteCount: min(frame.count, configuration.maximumFrameBytes),
                for: connectionID,
                at: instant
            )
            guard frame.count <= configuration.maximumFrameBytes else {
                throw TerminalContext.BrokerDispatcherError.frameTooLarge(
                    maximumBytes: configuration.maximumFrameBytes
                )
            }
        } catch {
            return framed(encode(Self.errorResponse(for: error, id: nil)))
        }

        let request: TerminalContext.BrokerProtocolRequest
        do {
            request = try TerminalContext.BrokerProtocolCodec.decodeRequest(frame)
        } catch let failure as TerminalContext.BrokerRequestDecodingFailure {
            let response = TerminalContext.BrokerProtocolCodec.errorResponse(
                for: failure
            )
            return framed(encode(
                TerminalContext.JSONRPCErrorResponse(
                    id: boundedResponseID(response.id),
                    error: response.error
                )
            ))
        } catch {
            return framed(encode(Self.errorResponse(for: error, id: nil)))
        }

        guard isPermittedResponseID(request.id) else {
            return framed(encode(Self.errorResponse(
                for: TerminalContext.BrokerDispatcherError.requestIDTooLarge(
                    maximumBytes: configuration.maximumJSONRPCStringIDBytes
                ),
                id: nil
            )))
        }

        do {
            let response = try await response(
                to: request,
                connectionID: connectionID,
                at: date
            )
            return framed(response)
        } catch {
            return framed(encode(Self.errorResponse(for: error, id: request.id)))
        }
    }

    func disconnect(
        _ connectionID: TerminalContext.BrokerConnectionID,
        at date: Date = Date()
    ) async {
        connections.removeValue(forKey: connectionID)
        handshakes.removeValue(forKey: connectionID)
        connectionFrameWindows.removeValue(forKey: connectionID)
        pendingWaits.removeValue(forKey: connectionID)?.task.cancel()
        await controller.disconnect(connectionID, at: date)
    }

    nonisolated static func errorResponse(
        for error: any Error,
        id: TerminalContext.JSONRPCID?
    ) -> TerminalContext.JSONRPCErrorResponse {
        if let failure = error as? TerminalContext.BrokerRequestDecodingFailure {
            return TerminalContext.BrokerProtocolCodec.errorResponse(for: failure)
        }

        if let error = error as? TerminalContext.BrokerDispatcherError {
            switch error {
            case .helloRequired, .helloAlreadyCompleted:
                return makeError(id: id, code: .invalidRequest)
            case .featureUnavailable:
                return makeError(id: id, code: .methodNotFound)
            case .unsupportedReadCommandTailLines:
                return makeError(id: id, code: .invalidParams)
            case .frameTooLarge:
                return makeError(id: id, code: .invalidRequest)
            case .requestIDTooLarge:
                return makeError(id: id, code: .invalidRequest)
            case .responseFrameTooLarge:
                return makeError(id: id, code: .overloaded, retry: .withBackoff)
            case .transportRateLimited(let retryAfterMilliseconds):
                return makeError(
                    id: id,
                    code: .rateLimited,
                    retry: .withBackoff,
                    retryAfterMilliseconds: retryAfterMilliseconds
                )
            case .transportOverloaded(let retryAfterMilliseconds):
                return makeError(
                    id: id,
                    code: .overloaded,
                    retry: .withBackoff,
                    retryAfterMilliseconds: retryAfterMilliseconds
                )
            case .waitAlreadyPending:
                return makeError(id: id, code: .overloaded, retry: .withBackoff)
            case .waitCancelled:
                return makeError(id: id, code: .unavailable, retry: .later)
            }
        }

        if let error = error as? TerminalContext.BrokerProtocolNegotiationError {
            switch error {
            case .incompatibleVersion:
                return makeError(
                    id: id,
                    code: .incompatibleVersion,
                    retry: .afterUpgrade
                )
            }
        }

        if let error = error as? TerminalContext.BrokerError {
            switch error {
            case .serviceDisabled:
                return makeError(id: id, code: .serviceDisabled)
            case .connectionAlreadyExists, .connectionNotFound:
                return makeError(id: id, code: .unauthorizedClient)
            case .authorizationRequired:
                return makeError(
                    id: id,
                    code: .authorizationRequired,
                    retry: .afterApproval
                )
            case .sessionInactive(let state):
                switch state {
                case .connected, .authorizationRequired:
                    return makeError(
                        id: id,
                        code: .authorizationRequired,
                        retry: .afterApproval
                    )
                case .active, .rejected, .revoked:
                    return makeError(id: id, code: .unavailable, retry: .later)
                }
            case .shareRequestNotFound:
                return makeError(id: id, code: .unavailable, retry: .later)
            case .sharingRequired:
                return makeError(
                    id: id,
                    code: .sharingRequired,
                    retry: .afterApproval
                )
            case .privateContext:
                return makeError(id: id, code: .privateContext)
            case .surfaceNotFound:
                return makeError(
                    id: id,
                    code: .surfaceNotFound,
                    retry: .afterDiscovery
                )
            case .selfObservationDenied:
                return makeError(id: id, code: .selfObservationDenied)
            case .requestDenied:
                return makeError(id: id, code: .requestDenied)
            case .rateLimited(let retryAfterMilliseconds):
                return makeError(
                    id: id,
                    code: .rateLimited,
                    retry: .withBackoff,
                    retryAfterMilliseconds: retryAfterMilliseconds
                )
            case .overloaded:
                return makeError(id: id, code: .overloaded, retry: .withBackoff)
            }
        }

        if let error = error as? TerminalContext.BrokerControllerError {
            switch error {
            case .invalidCommandLimit:
                return makeError(id: id, code: .invalidParams)
            }
        }

        if let error = error as? TerminalContext.CommandContentError {
            switch error {
            case .invalidLimit:
                return makeError(id: id, code: .invalidParams)
            case .commandNotFound, .commandExpired:
                return makeError(id: id, code: .commandExpired)
            case .unavailable:
                return makeError(id: id, code: .unavailable, retry: .later)
            }
        }

        if let error = error as? TerminalContext.AttachmentStoreError {
            switch error {
            case .sessionInactive:
                return makeError(id: id, code: .unavailable, retry: .later)
            case .privateContext:
                return makeError(id: id, code: .privateContext)
            case .emptyText, .textTooLarge, .queueFull,
                 .responseTooLarge, .encodingFailed:
                return makeError(id: id, code: .overloaded, retry: .withBackoff)
            }
        }

        if let error = error as? TerminalContext.WaitError {
            switch error {
            case .futureRevision:
                return makeError(
                    id: id,
                    code: .invalidRevision,
                    retry: .afterDiscovery
                )
            case .timeoutExceedsLimit:
                return makeError(id: id, code: .invalidTimeout)
            }
        }

        if error is CancellationError {
            return makeError(id: id, code: .unavailable, retry: .later)
        }

        return makeError(id: id, code: .internalError)
    }

    private func response(
        to request: TerminalContext.BrokerProtocolRequest,
        connectionID: TerminalContext.BrokerConnectionID,
        at date: Date
    ) async throws -> Data {
        if case .hello(let id, let params) = request {
            return try await hello(
                id: id,
                params: params,
                connectionID: connectionID,
                at: date
            )
        }

        guard let connection = connections[connectionID] else {
            throw TerminalContext.BrokerDispatcherError.helloRequired
        }
        try requireFeature(for: request.method, connection: connection)

        switch request {
        case .hello:
            preconditionFailure("hello is handled before method dispatch")
        case .listSurfaces(let id, _):
            let snapshot = try await controller.surfaces(for: connectionID, at: date)
            try await requireActiveConnection(
                connectionID,
                expectedSessionID: connection.sessionID
            )
            return try success(
                id: id,
                result: TerminalContext.ListSurfacesResult(
                    topology: snapshot.topology,
                    panes: snapshot.panes,
                    originPaneID: snapshot.originPaneID,
                    revision: snapshot.topology.revision
                )
            )
        case .listCommands(let id, let params):
            let commands = try await controller.commands(
                paneID: params.paneID,
                limit: params.limit,
                for: connectionID,
                at: date
            )
            try await requireActiveConnection(
                connectionID,
                expectedSessionID: connection.sessionID
            )
            return try success(
                id: id,
                result: TerminalContext.ListCommandsResult(commands: commands)
            )
        case .readCommand(let id, let params):
            guard params.tailLines == nil else {
                throw TerminalContext.BrokerDispatcherError
                    .unsupportedReadCommandTailLines
            }
            let content = try await controller.commandContent(
                paneID: params.paneID,
                commandID: params.commandID,
                maxBytes: params.maxBytes,
                for: connectionID,
                at: date
            )
            try await requireActiveConnection(
                connectionID,
                expectedSessionID: connection.sessionID
            )
            try preflightCommandContentResponse(content)
            return try success(id: id, result: content)
        case .waitForChange(let id, let params):
            let result = try await waitForChange(
                params,
                connectionID: connectionID,
                sessionID: connection.sessionID,
                at: date
            )
            try await requireActiveConnection(
                connectionID,
                expectedSessionID: connection.sessionID
            )
            return try success(id: id, result: result)
        case .listAttachments(let id, _):
            let attachments = try await controller.consumeAttachments(
                for: connectionID,
                at: date
            )
            try await requireActiveConnection(
                connectionID,
                expectedSessionID: connection.sessionID
            )
            return try success(
                id: id,
                result: TerminalContext.ListAttachmentsResult(
                    attachments: attachments
                )
            )
        case .revealSurface, .createSurface:
            throw TerminalContext.BrokerDispatcherError.featureUnavailable(
                feature(for: request.method)
            )
        }
    }

    private func hello(
        id: TerminalContext.JSONRPCID,
        params: TerminalContext.HelloParams,
        connectionID: TerminalContext.BrokerConnectionID,
        at date: Date
    ) async throws -> Data {
        guard connections[connectionID] == nil,
              handshakes[connectionID] == nil else {
            throw TerminalContext.BrokerDispatcherError.helloAlreadyCompleted
        }
        let handshakeToken = UUID()
        handshakes[connectionID] = handshakeToken
        defer {
            if handshakes[connectionID] == handshakeToken {
                handshakes.removeValue(forKey: connectionID)
            }
        }

        let result = try TerminalContext.BrokerProtocolCodec.negotiateHello(
            params,
            serverFeatures: Self.serverFeatures
        )
        let response = try success(id: id, result: result)
        let hadSession = await controller.sessionSnapshot(for: connectionID) != nil
        let session: TerminalContext.BrokerSessionSnapshot
        do {
            session = try await controller.connect(
                connectionID: connectionID,
                originPaneID: params.originPaneID,
                at: date
            )
        } catch {
            if !hadSession {
                await controller.disconnect(connectionID, at: date)
            }
            throw error
        }
        guard handshakes[connectionID] == handshakeToken else {
            await controller.disconnect(connectionID, at: date)
            throw TerminalContext.BrokerError.connectionNotFound
        }

        connections[connectionID] = ConnectionState(
            sessionID: session.id,
            features: Set(result.features)
        )
        return response
    }

    private func requireFeature(
        for method: TerminalContext.BrokerProtocolMethod,
        connection: ConnectionState
    ) throws {
        let required = feature(for: method)
        guard Self.serverFeatures.contains(required),
              connection.features.contains(required) else {
            throw TerminalContext.BrokerDispatcherError.featureUnavailable(required)
        }
    }

    private func feature(
        for method: TerminalContext.BrokerProtocolMethod
    ) -> TerminalContext.BrokerProtocolFeature {
        switch method {
        case .hello, .listSurfaces, .listCommands, .readCommand, .waitForChange:
            .terminalContext
        case .listAttachments:
            .attachments
        case .revealSurface:
            .revealSurface
        case .createSurface:
            .createSurface
        }
    }

    private func requireActiveConnection(
        _ connectionID: TerminalContext.BrokerConnectionID,
        expectedSessionID: TerminalContext.AgentSessionID
    ) async throws {
        guard connections[connectionID]?.sessionID == expectedSessionID,
              let session = await controller.sessionSnapshot(for: connectionID),
              session.id == expectedSessionID else {
            throw TerminalContext.BrokerError.connectionNotFound
        }
        guard session.state == .active else {
            throw TerminalContext.BrokerError.sessionInactive(session.state)
        }
    }

    private func admitFrame(
        byteCount: Int,
        for connectionID: TerminalContext.BrokerConnectionID,
        at instant: ContinuousClock.Instant
    ) throws {
        let duration = Duration.milliseconds(
            Int64(configuration.frameWindowMilliseconds)
        )
        if globalFrameWindow?.isExpired(
            at: instant,
            duration: duration
        ) != false {
            globalFrameWindow = nil
            connectionFrameWindows = connectionFrameWindows.filter {
                !$0.value.isExpired(at: instant, duration: duration)
            }
        }

        var connectionWindow = connectionFrameWindows[connectionID]
            ?? FrameWindow(startedAt: instant)
        if connectionWindow.isExpired(at: instant, duration: duration) {
            connectionWindow = FrameWindow(startedAt: instant)
        }
        guard connectionWindow.canRecord(
            byteCount: byteCount,
            frameLimit: configuration.maximumFramesPerConnectionPerWindow,
            byteLimit: configuration.maximumBytesPerConnectionPerWindow
        ) else {
            throw TerminalContext.BrokerDispatcherError.transportRateLimited(
                retryAfterMilliseconds: connectionWindow.retryAfterMilliseconds(
                    at: instant,
                    duration: duration
                )
            )
        }

        var globalWindow = globalFrameWindow ?? FrameWindow(startedAt: instant)
        guard globalWindow.canRecord(
            byteCount: byteCount,
            frameLimit: configuration.maximumFramesGloballyPerWindow,
            byteLimit: configuration.maximumBytesGloballyPerWindow
        ) else {
            throw TerminalContext.BrokerDispatcherError.transportOverloaded(
                retryAfterMilliseconds: globalWindow.retryAfterMilliseconds(
                    at: instant,
                    duration: duration
                )
            )
        }

        connectionWindow.record(byteCount: byteCount)
        globalWindow.record(byteCount: byteCount)
        connectionFrameWindows[connectionID] = connectionWindow
        globalFrameWindow = globalWindow
    }

    private func waitForChange(
        _ params: TerminalContext.WaitForChangeParams,
        connectionID: TerminalContext.BrokerConnectionID,
        sessionID: TerminalContext.AgentSessionID,
        at date: Date
    ) async throws -> TerminalContext.WaitResult {
        guard pendingWaits[connectionID] == nil else {
            throw TerminalContext.BrokerDispatcherError.waitAlreadyPending
        }
        guard connections[connectionID]?.sessionID == sessionID else {
            throw TerminalContext.BrokerError.connectionNotFound
        }

        let token = UUID()
        let task = Task { @MainActor [controller] in
            try await controller.waitForChange(
                after: params.afterRevision,
                timeoutMilliseconds: params.timeoutMilliseconds,
                for: connectionID,
                at: date
            )
        }
        pendingWaits[connectionID] = PendingWait(
            token: token,
            sessionID: sessionID,
            task: task
        )
        defer {
            if pendingWaits[connectionID]?.token == token {
                pendingWaits.removeValue(forKey: connectionID)
            }
        }

        do {
            return try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
        } catch is CancellationError {
            guard connections[connectionID]?.sessionID == sessionID else {
                throw TerminalContext.BrokerError.connectionNotFound
            }
            throw TerminalContext.BrokerDispatcherError.waitCancelled
        }
    }

    private func isPermittedResponseID(
        _ id: TerminalContext.JSONRPCID
    ) -> Bool {
        switch id {
        case .integer:
            return true
        case .string(let value):
            return value.utf8.count <= configuration.maximumJSONRPCStringIDBytes
        }
    }

    private func boundedResponseID(
        _ id: TerminalContext.JSONRPCID?
    ) -> TerminalContext.JSONRPCID? {
        guard let id, isPermittedResponseID(id) else { return nil }
        return id
    }

    private func preflightCommandContentResponse(
        _ content: TerminalContext.CommandContentSnapshot
    ) throws {
        let maximumIDExpansion = configuration.maximumJSONRPCStringIDBytes * 6
        let envelopeAllowance = maximumIDExpansion + 512
        let textBudget = max(
            0,
            configuration.maximumResponseFrameBytes - envelopeAllowance
        )
        guard !escapedJSONStringExceedsLimit(content.text, limit: textBudget) else {
            throw TerminalContext.BrokerDispatcherError.responseFrameTooLarge(
                maximumBytes: configuration.maximumResponseFrameBytes
            )
        }
    }

    private func escapedJSONStringExceedsLimit(
        _ value: String,
        limit: Int
    ) -> Bool {
        var count = 2
        guard count <= limit else { return true }

        for scalar in value.unicodeScalars {
            let scalarValue = scalar.value
            let encodedBytes: Int
            switch scalarValue {
            case 0...0x1F, 0x2028, 0x2029:
                encodedBytes = 6
            case 0x22, 0x5C:
                encodedBytes = 2
            case 0...0x7F:
                encodedBytes = 1
            case 0...0x7FF:
                encodedBytes = 2
            case 0...0xFFFF:
                encodedBytes = 3
            default:
                encodedBytes = 4
            }
            guard count <= limit - encodedBytes else { return true }
            count += encodedBytes
        }
        return false
    }

    private func success<Result>(
        id: TerminalContext.JSONRPCID,
        result: Result
    ) throws -> Data where Result: Codable & Equatable & Sendable {
        let payload = try encoder.encode(
            TerminalContext.JSONRPCSuccessResponse(id: id, result: result)
        )
        guard payload.count <= configuration.maximumResponseFrameBytes else {
            throw TerminalContext.BrokerDispatcherError.responseFrameTooLarge(
                maximumBytes: configuration.maximumResponseFrameBytes
            )
        }
        return payload
    }

    private func encode(_ response: TerminalContext.JSONRPCErrorResponse) -> Data {
        let boundedResponse = TerminalContext.JSONRPCErrorResponse(
            id: boundedResponseID(response.id),
            error: response.error
        )
        guard let payload = try? encoder.encode(boundedResponse),
              payload.count <= configuration.maximumResponseFrameBytes else {
            return Self.overloadFallbackPayload
        }
        return payload
    }

    private func framed(_ payload: Data) -> Data {
        var result = payload.count <= configuration.maximumResponseFrameBytes
            ? payload
            : Self.overloadFallbackPayload
        result.append(0x0A)
        return result
    }

    private nonisolated static func makeError(
        id: TerminalContext.JSONRPCID?,
        code: TerminalContext.BrokerProtocolErrorCode,
        retry: TerminalContext.BrokerRetryHint = .never,
        retryAfterMilliseconds: UInt64? = nil
    ) -> TerminalContext.JSONRPCErrorResponse {
        TerminalContext.BrokerProtocolCodec.makeErrorResponse(
            id: id,
            code: code,
            retry: retry,
            retryAfterMilliseconds: retryAfterMilliseconds
        )
    }
}
