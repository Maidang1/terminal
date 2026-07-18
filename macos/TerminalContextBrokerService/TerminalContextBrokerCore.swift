import Foundation

#if TERMINAL_CONTEXT_BROKER_SERVICE_TESTING
@testable import Ghostty
#endif

protocol TerminalContextBrokerAppProviding: Sendable {
    func contextSnapshot() throws -> TerminalContextXPCContextSnapshot
    func commandSummaries(
        paneID: TerminalContext.PaneID,
        limit: Int
    ) throws -> [TerminalContext.CommandSummary]
    func commandContent(
        paneID: TerminalContext.PaneID,
        commandID: TerminalContext.CommandID,
        maximumBytes: Int
    ) throws -> TerminalContext.CommandContentSnapshot
    func waitForChange(
        waitID: UUID,
        agentSessionID: TerminalContext.AgentSessionID,
        afterRevision: TerminalContext.Revision,
        timeoutMilliseconds: UInt64
    ) throws -> TerminalContext.WaitResult
    func cancelWait(waitID: UUID)
    func requestAuthorization(
        agentSessionID: TerminalContext.AgentSessionID,
        originPaneID: TerminalContext.PaneID
    )
    func requestShare(
        agentSessionID: TerminalContext.AgentSessionID,
        requestID: TerminalContext.ShareRequestID,
        paneID: TerminalContext.PaneID
    )
    func requestRevealSurface(
        agentSessionID: TerminalContext.AgentSessionID,
        requestID: TerminalContext.ActionRequestID,
        paneID: TerminalContext.PaneID,
        expiresAt: Date
    )
    func requestCreateSurface(
        agentSessionID: TerminalContext.AgentSessionID,
        requestID: TerminalContext.ActionRequestID,
        sourcePaneID: TerminalContext.PaneID,
        placement: TerminalContext.SurfacePlacement,
        expiresAt: Date
    )
    func cancelAction(requestID: TerminalContext.ActionRequestID)
    func sessionEnded(agentSessionID: TerminalContext.AgentSessionID)
}

struct TerminalContextBrokerUnavailableAppProvider: TerminalContextBrokerAppProviding {
    func contextSnapshot() throws -> TerminalContextXPCContextSnapshot {
        throw TerminalContextXPCProviderError.unavailable
    }

    func commandSummaries(
        paneID: TerminalContext.PaneID,
        limit: Int
    ) throws -> [TerminalContext.CommandSummary] {
        throw TerminalContextXPCProviderError.unavailable
    }

    func commandContent(
        paneID: TerminalContext.PaneID,
        commandID: TerminalContext.CommandID,
        maximumBytes: Int
    ) throws -> TerminalContext.CommandContentSnapshot {
        throw TerminalContextXPCProviderError.unavailable
    }

    func waitForChange(
        waitID: UUID,
        agentSessionID: TerminalContext.AgentSessionID,
        afterRevision: TerminalContext.Revision,
        timeoutMilliseconds: UInt64
    ) throws -> TerminalContext.WaitResult {
        throw TerminalContextXPCProviderError.unavailable
    }

    func cancelWait(waitID: UUID) {}

    func requestAuthorization(
        agentSessionID: TerminalContext.AgentSessionID,
        originPaneID: TerminalContext.PaneID
    ) {}

    func requestShare(
        agentSessionID: TerminalContext.AgentSessionID,
        requestID: TerminalContext.ShareRequestID,
        paneID: TerminalContext.PaneID
    ) {}

    func requestRevealSurface(
        agentSessionID: TerminalContext.AgentSessionID,
        requestID: TerminalContext.ActionRequestID,
        paneID: TerminalContext.PaneID,
        expiresAt: Date
    ) {}

    func requestCreateSurface(
        agentSessionID: TerminalContext.AgentSessionID,
        requestID: TerminalContext.ActionRequestID,
        sourcePaneID: TerminalContext.PaneID,
        placement: TerminalContext.SurfacePlacement,
        expiresAt: Date
    ) {}

    func cancelAction(requestID: TerminalContext.ActionRequestID) {}

    func sessionEnded(agentSessionID: TerminalContext.AgentSessionID) {}
}

final class TerminalContextBrokerRemoteAppProvider:
    @unchecked Sendable,
    TerminalContextBrokerAppProviding {
    private final class Call: @unchecked Sendable {
        private let lock = NSLock()
        private let semaphore = DispatchSemaphore(value: 0)
        private var result: Result<Data, Error>?

        func complete(_ result: Result<Data, Error>) {
            lock.lock()
            guard self.result == nil else {
                lock.unlock()
                return
            }
            self.result = result
            lock.unlock()
            semaphore.signal()
        }

        func wait(timeoutMilliseconds: Int) throws -> Data {
            guard semaphore.wait(
                timeout: .now() + .milliseconds(timeoutMilliseconds)
            ) == .success else {
                throw TerminalContextXPCProviderError.timedOut
            }
            lock.lock()
            let result = self.result
            lock.unlock()
            return try result?.get() ?? {
                throw TerminalContextXPCProviderError.unavailable
            }()
        }
    }

    private let connection: NSXPCConnection
    private let timeoutMilliseconds: Int

    init(connection: NSXPCConnection, timeoutMilliseconds: Int = 2_000) {
        precondition(timeoutMilliseconds > 0)
        self.connection = connection
        self.timeoutMilliseconds = timeoutMilliseconds
    }

    func contextSnapshot() throws -> TerminalContextXPCContextSnapshot {
        try request(
            TerminalContextXPCContextSnapshot.self,
            maximumBytes: TerminalContextXPCProviderPayload.maximumContextBytes
        ) { provider, reply in
            provider.contextSnapshot(reply: reply)
        }
    }

    func commandSummaries(
        paneID: TerminalContext.PaneID,
        limit: Int
    ) throws -> [TerminalContext.CommandSummary] {
        let result: TerminalContextXPCCommandSummaries = try request(
            TerminalContextXPCCommandSummaries.self,
            maximumBytes: TerminalContextXPCProviderPayload.maximumCommandSummariesBytes
        ) { provider, reply in
            provider.commandSummaries(
                paneID: paneID.rawValue as NSUUID,
                limit: limit,
                reply: reply
            )
        }
        return result.commands
    }

    func commandContent(
        paneID: TerminalContext.PaneID,
        commandID: TerminalContext.CommandID,
        maximumBytes: Int
    ) throws -> TerminalContext.CommandContentSnapshot {
        try request(
            TerminalContext.CommandContentSnapshot.self,
            maximumBytes: TerminalContextXPCProviderPayload.maximumCommandContentBytes
        ) { provider, reply in
            provider.commandContent(
                paneID: paneID.rawValue as NSUUID,
                commandID: commandID.rawValue as NSUUID,
                maximumBytes: maximumBytes,
                reply: reply
            )
        }
    }

    func waitForChange(
        waitID: UUID,
        agentSessionID: TerminalContext.AgentSessionID,
        afterRevision: TerminalContext.Revision,
        timeoutMilliseconds: UInt64
    ) throws -> TerminalContext.WaitResult {
        guard timeoutMilliseconds <= TerminalContext.ChangeCoordinator
            .maximumTimeoutMilliseconds else {
            throw TerminalContextXPCProviderError.invalidRequest
        }
        let roundTripTimeout = Int(timeoutMilliseconds) + self.timeoutMilliseconds
        return try request(
            TerminalContext.WaitResult.self,
            maximumBytes: TerminalContextXPCProviderPayload.maximumWaitResultBytes,
            timeoutMilliseconds: roundTripTimeout
        ) { provider, reply in
            provider.waitForChange(
                waitID: waitID as NSUUID,
                agentSessionID: agentSessionID.rawValue as NSUUID,
                afterRevision: afterRevision.rawValue,
                timeoutMilliseconds: timeoutMilliseconds,
                reply: reply
            )
        }
    }

    func cancelWait(waitID: UUID) {
        remoteProvider()?.cancelWait(waitID: waitID as NSUUID)
    }

    func requestAuthorization(
        agentSessionID: TerminalContext.AgentSessionID,
        originPaneID: TerminalContext.PaneID
    ) {
        remoteProvider()?.requestAuthorization(
            agentSessionID: agentSessionID.rawValue as NSUUID,
            originPaneID: originPaneID.rawValue as NSUUID
        )
    }

    func requestShare(
        agentSessionID: TerminalContext.AgentSessionID,
        requestID: TerminalContext.ShareRequestID,
        paneID: TerminalContext.PaneID
    ) {
        remoteProvider()?.requestShare(
            agentSessionID: agentSessionID.rawValue as NSUUID,
            requestID: requestID.rawValue as NSUUID,
            paneID: paneID.rawValue as NSUUID
        )
    }

    func requestRevealSurface(
        agentSessionID: TerminalContext.AgentSessionID,
        requestID: TerminalContext.ActionRequestID,
        paneID: TerminalContext.PaneID,
        expiresAt: Date
    ) {
        remoteProvider()?.requestRevealSurface(
            agentSessionID: agentSessionID.rawValue as NSUUID,
            requestID: requestID.rawValue as NSUUID,
            paneID: paneID.rawValue as NSUUID,
            expiresAt: expiresAt.timeIntervalSince1970
        )
    }

    func requestCreateSurface(
        agentSessionID: TerminalContext.AgentSessionID,
        requestID: TerminalContext.ActionRequestID,
        sourcePaneID: TerminalContext.PaneID,
        placement: TerminalContext.SurfacePlacement,
        expiresAt: Date
    ) {
        remoteProvider()?.requestCreateSurface(
            agentSessionID: agentSessionID.rawValue as NSUUID,
            requestID: requestID.rawValue as NSUUID,
            sourcePaneID: sourcePaneID.rawValue as NSUUID,
            placement: placement.rawValue as NSString,
            expiresAt: expiresAt.timeIntervalSince1970
        )
    }

    func cancelAction(requestID: TerminalContext.ActionRequestID) {
        remoteProvider()?.cancelAction(requestID: requestID.rawValue as NSUUID)
    }

    func sessionEnded(agentSessionID: TerminalContext.AgentSessionID) {
        remoteProvider()?.sessionEnded(
            agentSessionID: agentSessionID.rawValue as NSUUID
        )
    }

    private func request<Value: Decodable>(
        _ type: Value.Type,
        maximumBytes: Int,
        timeoutMilliseconds: Int? = nil,
        invoke: (
            any TerminalContextXPCAppProviderProtocol,
            @escaping (NSData?, NSError?) -> Void
        ) -> Void
    ) throws -> Value {
        let call = Call()
        guard let provider = remoteProvider(errorHandler: { error in
            call.complete(.failure(error))
        }) else {
            throw TerminalContextXPCProviderError.unavailable
        }
        invoke(provider) { data, error in
            if let error {
                call.complete(.failure(
                    TerminalContextXPCProviderError.from(error) ?? error
                ))
            } else if let data {
                call.complete(.success(data as Data))
            } else {
                call.complete(.failure(TerminalContextXPCProviderError.unavailable))
            }
        }
        return try TerminalContextXPCProviderPayload.decode(
            type,
            from: call.wait(
                timeoutMilliseconds: timeoutMilliseconds ?? self.timeoutMilliseconds
            ),
            maximumBytes: maximumBytes
        )
    }

    private func remoteProvider(
        errorHandler: @escaping (Error) -> Void = { _ in }
    ) -> (any TerminalContextXPCAppProviderProtocol)? {
        connection.remoteObjectProxyWithErrorHandler(errorHandler)
            as? any TerminalContextXPCAppProviderProtocol
    }
}

enum TerminalContextBrokerCoreError: Error, Equatable, CustomNSError {
    case invalidProviderSnapshot
    case appInstanceMismatch
    case invalidRequest
    case unsupported
    case agentSessionNotFound

    static let errorDomain = "com.mitchellh.ghostty.TerminalContextBrokerCore"

    var errorCode: Int {
        switch self {
        case .invalidProviderSnapshot: 1
        case .appInstanceMismatch: 2
        case .invalidRequest: 3
        case .unsupported: 4
        case .agentSessionNotFound: 5
        }
    }

    var errorUserInfo: [String: Any] {
        [NSLocalizedDescriptionKey: "The Terminal Context broker request is unavailable."]
    }
}

final class TerminalContextBrokerCore:
    @unchecked Sendable,
    TerminalContextBrokerServiceRequestHandling {
    private struct ConnectionState {
        let context: TerminalContextBrokerServiceConnectionContext
        let agentSessionID: TerminalContext.AgentSessionID
    }

    private struct SharePrompt {
        let agentSessionID: TerminalContext.AgentSessionID
        let requestID: TerminalContext.ShareRequestID
        let paneID: TerminalContext.PaneID
    }

    private struct SessionEnd {
        let agentSessionID: TerminalContext.AgentSessionID
        let waitID: UUID?
    }

    private enum ActionPrompt {
        case reveal(TerminalContext.ActionRequest)
        case create(TerminalContext.ActionRequest)

        var request: TerminalContext.ActionRequest {
            switch self {
            case .reveal(let request), .create(let request): request
            }
        }
    }

    private final class ActionWaiter: @unchecked Sendable {
        private let condition = NSCondition()
        private var resolution: TerminalContext.ActionRequestResolution?
        private var expiresAt: Date

        init(expiresAt: Date) {
            self.expiresAt = expiresAt
        }

        func complete(_ resolution: TerminalContext.ActionRequestResolution) {
            condition.lock()
            guard self.resolution == nil else {
                condition.unlock()
                return
            }
            self.resolution = resolution
            condition.broadcast()
            condition.unlock()
        }

        var completedResolution: TerminalContext.ActionRequestResolution? {
            condition.lock()
            defer { condition.unlock() }
            return resolution
        }

        func wait() -> TerminalContext.ActionRequestResolution? {
            condition.lock()
            defer { condition.unlock() }
            while resolution == nil, condition.wait(until: expiresAt) {}
            return resolution
        }
    }

    private struct ActionAdmission {
        let status: TerminalContext.ActionRequestStatus
        let waiter: ActionWaiter?
    }

    private enum CommandAccessOutcome {
        case allowed(TerminalContext.CommandAccessScope)
        case denied(Error, SharePrompt?)
    }

    private enum CommandReadOutcome {
        case allowed
        case denied(Error, SharePrompt?)
    }

    private let provider: any TerminalContextBrokerAppProviding
    private let lock = NSLock()
    private let actionExpiryQueue = DispatchQueue(
        label: "com.mitchellh.ghostty.terminal-context-actions"
    )
    private let actionRequestLifetimeMilliseconds: UInt64
    private var broker: TerminalContext.BrokerModel
    private var attachmentStore = TerminalContext.AttachmentStore()
    private var actionRequests = TerminalContext.ActionRequestModel()
    private var actionKindsByRequestID: [
        TerminalContext.ActionRequestID: TerminalContext.ActionRequestKind
    ] = [:]
    private var actionWaitersByRequestID: [
        TerminalContext.ActionRequestID: ActionWaiter
    ] = [:]
    private var actionResolutionsByRequestID: [
        TerminalContext.ActionRequestID: TerminalContext.ActionRequestResolution
    ] = [:]
    private var actionResolutionOrder: [TerminalContext.ActionRequestID] = []
    private var pendingActionCancellationIDs: [TerminalContext.ActionRequestID] = []
    private var connections: [TerminalContext.BrokerConnectionID: ConnectionState] = [:]
    private var connectionIDsByAgentSessionID: [
        TerminalContext.AgentSessionID: TerminalContext.BrokerConnectionID
    ] = [:]
    private var pendingWaitIDs: [TerminalContext.BrokerConnectionID: UUID] = [:]
    private var cancelledPendingRequestConnectionIDs: Set<
        TerminalContext.BrokerConnectionID
    > = []
    private var knownPaneIDs: Set<TerminalContext.PaneID> = []

    init(
        provider: any TerminalContextBrokerAppProviding,
        broker: TerminalContext.BrokerModel = TerminalContext.BrokerModel(),
        actionRequestConfiguration: TerminalContext.ActionRequestConfiguration = .init()
    ) {
        self.provider = provider
        self.broker = broker
        self.actionRequests = .init(configuration: actionRequestConfiguration)
        self.actionRequestLifetimeMilliseconds =
            actionRequestConfiguration.requestLifetimeMilliseconds
    }

    var sessionCount: Int {
        withLock { broker.sessionCount }
    }

    var auditRecords: [TerminalContext.BrokerAuditRecord] {
        withLock { broker.auditRecords }
    }

    var pendingActionCount: Int {
        withLock { actionRequests.pendingCount }
    }

    func actionResolution(
        for requestID: TerminalContext.ActionRequestID
    ) -> TerminalContext.ActionRequestResolution? {
        withLock { actionResolutionsByRequestID[requestID] }
    }

    func response(
        to request: TerminalContext.BrokerProtocolRequest,
        on connection: TerminalContextBrokerServiceConnectionContext
    ) -> TerminalContextBrokerServiceResponse {
        do {
            switch request {
            case .hello(_, let params):
                return try hello(params: params, connection: connection)
            case .listSurfaces:
                return try listSurfaces(connection: connection)
            case .listCommands(_, let params):
                return try listCommands(params: params, connection: connection)
            case .readCommand(_, let params):
                return try readCommand(params: params, connection: connection)
            case .waitForChange(_, let params):
                return try waitForChange(params: params, connection: connection)
            case .listAttachments:
                return try listAttachments(connection: connection)
            case .revealSurface(_, let params):
                return try revealSurface(params: params, connection: connection)
            case .createSurface(_, let params):
                return try createSurface(params: params, connection: connection)
            }
        } catch {
            return Self.failure(for: error)
        }
    }

    func disconnected(_ connection: TerminalContextBrokerServiceConnectionContext) {
        var actionPrompt: ActionPrompt?
        let endedSession: SessionEnd? = withLock {
            cancelledPendingRequestConnectionIDs.remove(connection.id)
            guard let state = connections[connection.id],
                  sameConnection(state.context, connection) else { return nil }
            connections.removeValue(forKey: connection.id)
            let shouldNotify = connectionIDsByAgentSessionID.removeValue(
                forKey: state.agentSessionID
            ) != nil
            let waitID = pendingWaitIDs.removeValue(forKey: connection.id)
            attachmentStore.endSession(state.agentSessionID)
            recordActionResolutions(
                actionRequests.endSession(state.agentSessionID),
                notifyAppCancellation: true
            )
            actionPrompt = nextActionPrompt()
            broker.disconnect(connection.id)
            return shouldNotify
                ? SessionEnd(agentSessionID: state.agentSessionID, waitID: waitID)
                : nil
        }
        notifySessionsEnded(endedSession.map { [$0] } ?? [])
        deliver(actionPrompt)
    }

    func cancelPendingRequest(
        _ connection: TerminalContextBrokerServiceConnectionContext
    ) {
        var actionPrompt: ActionPrompt?
        let waitID: UUID? = withLock {
            guard let state = connections[connection.id],
                  sameConnection(state.context, connection) else { return nil }
            cancelledPendingRequestConnectionIDs.insert(connection.id)
            recordActionResolutions(
                actionRequests.endSession(state.agentSessionID),
                notifyAppCancellation: true
            )
            actionPrompt = nextActionPrompt()
            return pendingWaitIDs[connection.id]
        }
        if let waitID {
            provider.cancelWait(waitID: waitID)
        }
        deliver(actionPrompt)
    }

    func resolveAuthorization(
        agentSessionID: TerminalContext.AgentSessionID,
        allow: Bool
    ) throws {
        var actionPrompt: ActionPrompt?
        let endedSession: SessionEnd? = try withLock {
            guard let connectionID = connectionIDsByAgentSessionID[agentSessionID],
                  connections[connectionID]?.agentSessionID == agentSessionID else {
                throw TerminalContextBrokerCoreError.agentSessionNotFound
            }
            if allow {
                _ = try broker.authorize(connectionID)
                return nil
            } else {
                _ = try broker.reject(connectionID)
                connections.removeValue(forKey: connectionID)
                connectionIDsByAgentSessionID.removeValue(forKey: agentSessionID)
                let waitID = pendingWaitIDs.removeValue(forKey: connectionID)
                attachmentStore.endSession(agentSessionID)
                recordActionResolutions(
                    actionRequests.endSession(agentSessionID),
                    notifyAppCancellation: true
                )
                actionPrompt = nextActionPrompt()
                broker.disconnect(connectionID)
                return SessionEnd(agentSessionID: agentSessionID, waitID: waitID)
            }
        }
        notifySessionsEnded(endedSession.map { [$0] } ?? [])
        deliver(actionPrompt)
    }

    func resolveShare(
        requestID: TerminalContext.ShareRequestID,
        allow: Bool
    ) throws {
        try withLock {
            _ = try broker.resolveShareRequest(requestID, allow: allow)
        }
    }

    func offerAttachment(
        agentSessionID: TerminalContext.AgentSessionID,
        sourcePaneID: TerminalContext.PaneID,
        kind: TerminalContext.AttachmentKind,
        text: String
    ) throws -> TerminalContext.Attachment {
        let connection: TerminalContextBrokerServiceConnectionContext = try withLock {
            guard let connectionID = connectionIDsByAgentSessionID[agentSessionID],
                  let state = connections[connectionID],
                  state.agentSessionID == agentSessionID else {
                throw TerminalContextBrokerCoreError.agentSessionNotFound
            }
            return state.context
        }
        let context = try validatedContext(
            expectedAppInstanceID: connection.appInstanceID
        )
        var endedSessions: [SessionEnd] = []
        defer { notifySessionsEnded(endedSessions) }

        return try withLock {
            try requireConnection(connection)
            endedSessions = refreshContext(context)
            try requireActiveConnection(connection)
            guard knownPaneIDs.contains(sourcePaneID) else {
                throw TerminalContext.BrokerError.surfaceNotFound
            }
            guard !isPrivate(sourcePaneID, in: context) else {
                throw TerminalContext.BrokerError.privateContext
            }
            let attachment = try attachmentStore.offerFromUserAction(
                to: agentSessionID,
                sourcePaneID: sourcePaneID,
                sourceIsPrivate: false,
                kind: kind,
                text: text,
                at: Date()
            )
            try broker.recordAttachmentOffered(
                for: connection.id,
                paneID: sourcePaneID
            )
            return attachment
        }
    }

    private func hello(
        params: TerminalContext.HelloParams,
        connection: TerminalContextBrokerServiceConnectionContext
    ) throws -> TerminalContextBrokerServiceResponse {
        let negotiation = try TerminalContext.BrokerProtocolCodec.negotiateHello(
            params,
            serverFeatures: [
                .terminalContext,
                .attachments,
                .revealSurface,
                .createSurface,
            ]
        )
        let snapshot = try validatedContext(
            expectedAppInstanceID: connection.appInstanceID
        )
        let commands = try validatedCommands(
            provider.commandSummaries(
                paneID: connection.peer.originPaneID,
                limit: TerminalContextXPCProviderPayload.maximumCommands
            ),
            paneID: connection.peer.originPaneID,
            maximumCount: TerminalContextXPCProviderPayload.maximumCommands
        )

        let completedCommandIDs = Set(
            commands.lazy.filter { $0.state == .completed }.map(\.id)
        )
        let runningCommandID = commands.first { $0.state == .running }?.id
        let agentSessionID = TerminalContext.AgentSessionID()
        var endedSessions: [SessionEnd] = []
        defer { notifySessionsEnded(endedSessions) }

        try withLock {
            endedSessions = refreshContext(snapshot)
            guard knownPaneIDs.contains(connection.peer.originPaneID) else {
                throw TerminalContext.BrokerError.surfaceNotFound
            }
            guard !isPrivate(connection.peer.originPaneID, in: snapshot) else {
                throw TerminalContext.BrokerError.privateContext
            }
            _ = try broker.connect(
                connectionID: connection.id,
                sessionID: agentSessionID,
                originPaneID: connection.peer.originPaneID,
                originReadableCommandIDs: completedCommandIDs,
                selfObservationCommandID: runningCommandID
            )
            _ = try broker.requestAuthorization(for: connection.id)
            attachmentStore.beginSession(agentSessionID)
            actionRequests.beginSession(agentSessionID)
            let state = ConnectionState(
                context: connection,
                agentSessionID: agentSessionID
            )
            connections[connection.id] = state
            connectionIDsByAgentSessionID[agentSessionID] = connection.id
        }

        provider.requestAuthorization(
            agentSessionID: agentSessionID,
            originPaneID: connection.peer.originPaneID
        )
        return .success(.hello(negotiation))
    }

    private func listSurfaces(
        connection: TerminalContextBrokerServiceConnectionContext
    ) throws -> TerminalContextBrokerServiceResponse {
        let context = try validatedContext(
            expectedAppInstanceID: connection.appInstanceID
        )
        var endedSessions: [SessionEnd] = []
        defer { notifySessionsEnded(endedSessions) }

        return try withLock {
            try requireConnection(connection)
            endedSessions = refreshContext(context)
            try broker.recordMetadataRead(for: connection.id)
            guard let session = broker.snapshot(for: connection.id) else {
                throw TerminalContext.BrokerError.connectionNotFound
            }

            let panes = context.panes.map { metadata in
                guard metadata.sharing != .private else { return metadata }
                let sharing: TerminalContext.SharingState
                if metadata.id == session.originPaneID {
                    sharing = .origin
                } else if session.grantedPaneIDs.contains(metadata.id) {
                    sharing = .shared
                } else {
                    sharing = .notShared
                }
                return TerminalContext.PaneMetadata(
                    id: metadata.id,
                    title: metadata.title,
                    cwd: metadata.cwd,
                    foregroundExecutable: metadata.foregroundExecutable,
                    commandState: metadata.commandState,
                    lastExitStatus: metadata.lastExitStatus,
                    isFocused: metadata.isFocused,
                    sharing: sharing
                )
            }
            return .success(.listSurfaces(
                TerminalContext.ListSurfacesResult(
                    topology: context.topology,
                    panes: panes,
                    originPaneID: session.originPaneID,
                    revision: context.topology.revision
                )
            ))
        }
    }

    private func listCommands(
        params: TerminalContext.ListCommandsParams,
        connection: TerminalContextBrokerServiceConnectionContext
    ) throws -> TerminalContextBrokerServiceResponse {
        guard params.limit > 0,
              params.limit <= TerminalContextXPCProviderPayload.maximumCommands else {
            throw TerminalContextBrokerCoreError.invalidRequest
        }
        let context = try validatedContext(
            expectedAppInstanceID: connection.appInstanceID
        )
        var endedSessions: [SessionEnd] = []
        defer { notifySessionsEnded(endedSessions) }

        let outcome: CommandAccessOutcome = withLock {
            do {
                try requireConnection(connection)
                endedSessions = refreshContext(context)
                return .allowed(try broker.commandAccessScope(
                    paneID: params.paneID,
                    for: connection.id
                ))
            } catch let error as TerminalContext.BrokerError {
                guard error == .sharingRequired,
                      let session = broker.snapshot(for: connection.id) else {
                    return .denied(error, nil)
                }
                do {
                    let alreadyPending = session.pendingPaneIDs.contains(params.paneID)
                    let result = try broker.requestShare(
                        paneID: params.paneID,
                        for: connection.id
                    )
                    guard !alreadyPending,
                          case .pending(let requestID) = result else {
                        return .denied(error, nil)
                    }
                    return .denied(
                        error,
                        SharePrompt(
                            agentSessionID: session.id,
                            requestID: requestID,
                            paneID: params.paneID
                        )
                    )
                } catch {
                    return .denied(error, nil)
                }
            } catch {
                return .denied(error, nil)
            }
        }

        let scope: TerminalContext.CommandAccessScope
        switch outcome {
        case .allowed(let value):
            scope = value
        case .denied(let error, let prompt):
            if let prompt {
                provider.requestShare(
                    agentSessionID: prompt.agentSessionID,
                    requestID: prompt.requestID,
                    paneID: prompt.paneID
                )
            }
            throw error
        }

        var commands = try validatedCommands(
            provider.commandSummaries(paneID: params.paneID, limit: params.limit),
            paneID: params.paneID,
            maximumCount: params.limit
        )
        if case .only(let commandIDs) = scope {
            commands = commands.filter { commandIDs.contains($0.id) }
        }

        return try withLock {
            try requireActiveConnection(connection)
            return .success(.listCommands(
                TerminalContext.ListCommandsResult(commands: commands)
            ))
        }
    }

    private func readCommand(
        params: TerminalContext.ReadCommandParams,
        connection: TerminalContextBrokerServiceConnectionContext
    ) throws -> TerminalContextBrokerServiceResponse {
        guard params.tailLines == nil,
              params.maxBytes > 0,
              params.maxBytes <= TerminalContext.CommandContentSnapshot.maximumBytes else {
            throw TerminalContextBrokerCoreError.invalidRequest
        }
        let context = try validatedContext(
            expectedAppInstanceID: connection.appInstanceID
        )
        var endedSessions: [SessionEnd] = []
        defer { notifySessionsEnded(endedSessions) }

        let outcome: CommandReadOutcome = withLock {
            do {
                try requireConnection(connection)
                endedSessions = refreshContext(context)
                try broker.authorizeCommandRead(
                    paneID: params.paneID,
                    commandID: params.commandID,
                    for: connection.id
                )
                return .allowed
            } catch let error as TerminalContext.BrokerError {
                guard error == .sharingRequired,
                      params.paneID != connection.peer.originPaneID,
                      let session = broker.snapshot(for: connection.id) else {
                    return .denied(error, nil)
                }
                do {
                    let alreadyPending = session.pendingPaneIDs.contains(params.paneID)
                    let result = try broker.requestShare(
                        paneID: params.paneID,
                        for: connection.id
                    )
                    guard !alreadyPending,
                          case .pending(let requestID) = result else {
                        return .denied(error, nil)
                    }
                    return .denied(
                        error,
                        SharePrompt(
                            agentSessionID: session.id,
                            requestID: requestID,
                            paneID: params.paneID
                        )
                    )
                } catch {
                    return .denied(error, nil)
                }
            } catch {
                return .denied(error, nil)
            }
        }

        if case .denied(let error, let prompt) = outcome {
            if let prompt {
                provider.requestShare(
                    agentSessionID: prompt.agentSessionID,
                    requestID: prompt.requestID,
                    paneID: prompt.paneID
                )
            }
            throw error
        }

        let content = try provider.commandContent(
            paneID: params.paneID,
            commandID: params.commandID,
            maximumBytes: params.maxBytes
        )
        guard content.commandID == params.commandID,
              content.byteCount == content.text.utf8.count,
              content.byteCount <= params.maxBytes else {
            throw TerminalContextBrokerCoreError.invalidProviderSnapshot
        }
        _ = try TerminalContextXPCProviderPayload.encode(
            content,
            maximumBytes: TerminalContextXPCProviderPayload.maximumCommandContentBytes
        )

        return try withLock {
            try requireActiveConnection(connection)
            return .success(.readCommand(content))
        }
    }

    private func waitForChange(
        params: TerminalContext.WaitForChangeParams,
        connection: TerminalContextBrokerServiceConnectionContext
    ) throws -> TerminalContextBrokerServiceResponse {
        guard params.timeoutMilliseconds <= TerminalContext.ChangeCoordinator
            .maximumTimeoutMilliseconds else {
            throw TerminalContext.WaitError.timeoutExceedsLimit(
                requestedMilliseconds: params.timeoutMilliseconds,
                maximumMilliseconds: TerminalContext.ChangeCoordinator
                    .maximumTimeoutMilliseconds
            )
        }
        let context = try validatedContext(
            expectedAppInstanceID: connection.appInstanceID
        )
        let waitID = UUID()
        var agentSessionID: TerminalContext.AgentSessionID?
        var endedSessions: [SessionEnd] = []
        defer { notifySessionsEnded(endedSessions) }

        try withLock {
            try requireConnection(connection)
            endedSessions = refreshContext(context)
            try requireActiveConnection(connection)
            try requirePendingRequestNotCancelled(connection)
            guard pendingWaitIDs[connection.id] == nil else {
                throw TerminalContext.BrokerError.overloaded
            }
            try broker.recordMetadataRead(for: connection.id)
            agentSessionID = broker.snapshot(for: connection.id)?.id
            guard agentSessionID != nil else {
                throw TerminalContext.BrokerError.connectionNotFound
            }
            pendingWaitIDs[connection.id] = waitID
        }
        defer { clearPendingWait(waitID, connectionID: connection.id) }
        guard let agentSessionID else {
            throw TerminalContext.BrokerError.connectionNotFound
        }

        let result: TerminalContext.WaitResult
        do {
            result = try provider.waitForChange(
                waitID: waitID,
                agentSessionID: agentSessionID,
                afterRevision: params.afterRevision,
                timeoutMilliseconds: params.timeoutMilliseconds
            )
        } catch {
            try withLock { try requireActiveConnection(connection) }
            throw error
        }
        clearPendingWait(waitID, connectionID: connection.id)
        try validateWaitResult(result, after: params.afterRevision)

        let currentContext = try validatedContext(
            expectedAppInstanceID: connection.appInstanceID
        )
        return try withLock {
            endedSessions.append(contentsOf: refreshContext(currentContext))
            try requireActiveConnection(connection)
            return .success(.waitForChange(result))
        }
    }

    private func listAttachments(
        connection: TerminalContextBrokerServiceConnectionContext
    ) throws -> TerminalContextBrokerServiceResponse {
        let context = try validatedContext(
            expectedAppInstanceID: connection.appInstanceID
        )
        var endedSessions: [SessionEnd] = []
        defer { notifySessionsEnded(endedSessions) }

        return try withLock {
            try requireConnection(connection)
            endedSessions = refreshContext(context)
            try requireActiveConnection(connection)
            guard let session = broker.snapshot(for: connection.id) else {
                throw TerminalContext.BrokerError.connectionNotFound
            }
            try broker.recordAttachmentConsumed(for: connection.id)
            let attachments = try attachmentStore.consume(for: session.id)
            _ = try TerminalContextXPCProviderPayload.encode(
                TerminalContext.ListAttachmentsResult(attachments: attachments),
                maximumBytes: TerminalContext.AttachmentStore.maximumEncodedResponseBytes
            )
            return .success(.listAttachments(
                TerminalContext.ListAttachmentsResult(attachments: attachments)
            ))
        }
    }

    private func revealSurface(
        params: TerminalContext.RevealSurfaceParams,
        connection: TerminalContextBrokerServiceConnectionContext
    ) throws -> TerminalContextBrokerServiceResponse {
        let admission = try admitAction(
            .reveal(paneID: params.paneID),
            connection: connection
        )
        let resolution = waitForAction(admission)
        return .success(.revealSurface(.init(
            status: resolution?.status ?? admission.status
        )))
    }

    private func createSurface(
        params: TerminalContext.CreateSurfaceParams,
        connection: TerminalContextBrokerServiceConnectionContext
    ) throws -> TerminalContextBrokerServiceResponse {
        let admission = try admitAction(
            .create(
                sourcePaneID: params.sourcePaneID,
                placement: params.placement
            ),
            connection: connection
        )
        let resolution = waitForAction(admission)
        return .success(.createSurface(.init(
            status: resolution?.status ?? admission.status,
            paneID: resolution?.paneID
        )))
    }

    private func admitAction(
        _ kind: TerminalContext.ActionRequestKind,
        connection: TerminalContextBrokerServiceConnectionContext
    ) throws -> ActionAdmission {
        let context = try validatedContext(
            expectedAppInstanceID: connection.appInstanceID
        )
        var endedSessions: [SessionEnd] = []
        var prompt: ActionPrompt?
        defer {
            notifySessionsEnded(endedSessions)
            deliver(prompt)
        }

        return try withLock {
            try requireConnection(connection)
            endedSessions = refreshContext(context)
            try requireActiveConnection(connection)
            try requirePendingRequestNotCancelled(connection)
            let sourcePaneID = kind.sourcePaneID
            guard knownPaneIDs.contains(sourcePaneID) else {
                throw TerminalContext.BrokerError.surfaceNotFound
            }
            guard !isPrivate(sourcePaneID, in: context) else {
                throw TerminalContext.BrokerError.privateContext
            }
            guard let sessionID = broker.snapshot(for: connection.id)?.id else {
                throw TerminalContext.BrokerError.connectionNotFound
            }

            recordActionResolutions(
                actionRequests.expire(),
                notifyAppCancellation: true
            )
            let admission = try actionRequests.request(kind, for: sessionID)
            switch admission {
            case .denied:
                return ActionAdmission(status: .denied, waiter: nil)
            case .pending(let requestID, let isNew):
                if isNew {
                    actionKindsByRequestID[requestID] = kind
                    actionWaitersByRequestID[requestID] = ActionWaiter(
                        expiresAt: Date().addingTimeInterval(
                            TimeInterval(actionRequestLifetimeMilliseconds) / 1_000
                        )
                    )
                }
                prompt = nextActionPrompt()
                guard let waiter = actionWaitersByRequestID[requestID] else {
                    throw TerminalContextBrokerCoreError.invalidRequest
                }
                return ActionAdmission(status: .pending, waiter: waiter)
            }
        }
    }

    private func waitForAction(
        _ admission: ActionAdmission
    ) -> TerminalContext.ActionRequestResolution? {
        guard let waiter = admission.waiter else { return nil }
        if let resolution = waiter.wait() { return resolution }
        expireActions()
        return waiter.completedResolution
    }

    func resolveAction(
        requestID: TerminalContext.ActionRequestID,
        status: TerminalContext.ActionRequestStatus,
        createdPaneID: TerminalContext.PaneID?
    ) throws {
        let prompt: ActionPrompt? = try withLock {
            let resolution = try actionRequests.resolve(
                requestID,
                status: status,
                paneID: createdPaneID
            )
            recordActionResolutions([resolution])
            return nextActionPrompt()
        }
        deliver(prompt)
    }

    func beginActionExecution(
        requestID: TerminalContext.ActionRequestID
    ) throws -> TerminalContext.ActionExecutionLease {
        try withLock {
            recordActionResolutions(
                actionRequests.expire(),
                notifyAppCancellation: true
            )
            let lease = try actionRequests.beginExecution(requestID)
            guard actionWaitersByRequestID[requestID] != nil else {
                throw TerminalContextBrokerCoreError.invalidRequest
            }
            return lease
        }
    }

    private func nextActionPrompt() -> ActionPrompt? {
        guard let request = actionRequests.nextPresentation() else { return nil }
        if actionWaitersByRequestID[request.id] == nil {
            actionWaitersByRequestID[request.id] = ActionWaiter(
                expiresAt: request.expiresAt.rawValue
            )
        }
        switch request.kind {
        case .reveal:
            return .reveal(request)
        case .create:
            return .create(request)
        }
    }

    private func deliver(_ prompt: ActionPrompt?) {
        guard let prompt else { return }
        let request = prompt.request
        switch prompt {
        case .reveal:
            guard case .reveal(let paneID) = request.kind else { return }
            provider.requestRevealSurface(
                agentSessionID: request.sessionID,
                requestID: request.id,
                paneID: paneID,
                expiresAt: request.expiresAt.rawValue
            )
        case .create:
            guard case .create(let sourcePaneID, let placement) = request.kind else {
                return
            }
            provider.requestCreateSurface(
                agentSessionID: request.sessionID,
                requestID: request.id,
                sourcePaneID: sourcePaneID,
                placement: placement,
                expiresAt: request.expiresAt.rawValue
            )
        }

        let delay = max(0, request.expiresAt.rawValue.timeIntervalSinceNow)
        actionExpiryQueue.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.expireActions()
        }
    }

    private func expireActions() {
        let prompt: ActionPrompt? = withLock {
            recordActionResolutions(
                actionRequests.expire(),
                notifyAppCancellation: true
            )
            return nextActionPrompt()
        }
        deliver(prompt)
    }

    private func recordActionResolutions(
        _ resolutions: [TerminalContext.ActionRequestResolution],
        notifyAppCancellation: Bool = false
    ) {
        for resolution in resolutions {
            actionKindsByRequestID.removeValue(forKey: resolution.requestID)
            actionWaitersByRequestID[resolution.requestID]?.complete(resolution)
            if actionResolutionsByRequestID[resolution.requestID] == nil {
                actionResolutionOrder.append(resolution.requestID)
            }
            actionResolutionsByRequestID[resolution.requestID] = resolution
            if notifyAppCancellation {
                pendingActionCancellationIDs.append(resolution.requestID)
            }
        }
        while actionResolutionOrder.count > 64 {
            let evicted = actionResolutionOrder.removeFirst()
            actionResolutionsByRequestID.removeValue(forKey: evicted)
            actionWaitersByRequestID.removeValue(forKey: evicted)
        }
        if notifyAppCancellation, !resolutions.isEmpty {
            actionExpiryQueue.async { [weak self] in
                self?.deliverPendingActionCancellations()
            }
        }
    }

    private func deliverPendingActionCancellations() {
        let requestIDs: [TerminalContext.ActionRequestID] = withLock {
            let requestIDs = pendingActionCancellationIDs
            pendingActionCancellationIDs.removeAll(keepingCapacity: true)
            return requestIDs
        }
        requestIDs.forEach { provider.cancelAction(requestID: $0) }
    }

    private func validateWaitResult(
        _ result: TerminalContext.WaitResult,
        after requestedRevision: TerminalContext.Revision
    ) throws {
        _ = try TerminalContextXPCProviderPayload.encode(
            result,
            maximumBytes: TerminalContextXPCProviderPayload.maximumWaitResultBytes
        )
        let paneIDs = result.changes.commandPaneIDs +
            result.changes.contentPaneIDs +
            result.changes.metadataPaneIDs +
            result.changes.privacyPaneIDs
        let changed = requestedRevision < result.revision
        guard requestedRevision <= result.revision,
              result.changed == changed,
              result.timedOut == !changed,
              Set(result.changes.commandPaneIDs).count ==
                result.changes.commandPaneIDs.count,
              Set(result.changes.contentPaneIDs).count ==
                result.changes.contentPaneIDs.count,
              Set(result.changes.metadataPaneIDs).count ==
                result.changes.metadataPaneIDs.count,
              Set(result.changes.privacyPaneIDs).count ==
                result.changes.privacyPaneIDs.count,
              Set(paneIDs).count <=
                TerminalContextXPCProviderPayload.maximumChangePaneIDs else {
            throw TerminalContextBrokerCoreError.invalidProviderSnapshot
        }
    }

    private func clearPendingWait(
        _ waitID: UUID,
        connectionID: TerminalContext.BrokerConnectionID
    ) {
        withLock {
            guard pendingWaitIDs[connectionID] == waitID else { return }
            pendingWaitIDs.removeValue(forKey: connectionID)
        }
    }

    private func validatedContext(
        expectedAppInstanceID: TerminalContext.AppInstanceID
    ) throws -> TerminalContextXPCContextSnapshot {
        let snapshot = try provider.contextSnapshot()
        _ = try TerminalContextXPCProviderPayload.encode(
            snapshot,
            maximumBytes: TerminalContextXPCProviderPayload.maximumContextBytes
        )
        guard snapshot.isEnabled else {
            throw TerminalContextXPCProviderError.contextDisabled
        }
        guard snapshot.topology.appInstanceID == expectedAppInstanceID else {
            throw TerminalContextBrokerCoreError.appInstanceMismatch
        }
        let paneIDs = snapshot.topology.windows.flatMap { window in
            window.tabs.flatMap { tab in tab.panes.map(\.id) }
        }
        guard paneIDs.count <= TerminalContextXPCProviderPayload.maximumPanes,
              Set(paneIDs).count == paneIDs.count,
              snapshot.panes.count == paneIDs.count,
              Set(snapshot.panes.map(\.id)) == Set(paneIDs) else {
            throw TerminalContextBrokerCoreError.invalidProviderSnapshot
        }
        return snapshot
    }

    private func validatedCommands(
        _ commands: [TerminalContext.CommandSummary],
        paneID: TerminalContext.PaneID,
        maximumCount: Int
    ) throws -> [TerminalContext.CommandSummary] {
        let payload = TerminalContextXPCCommandSummaries(commands: commands)
        _ = try TerminalContextXPCProviderPayload.encode(
            payload,
            maximumBytes: TerminalContextXPCProviderPayload.maximumCommandSummariesBytes
        )
        guard commands.count <= maximumCount,
              commands.allSatisfy({ $0.paneID == paneID }),
              Set(commands.map(\.id)).count == commands.count else {
            throw TerminalContextBrokerCoreError.invalidProviderSnapshot
        }
        return commands
    }

    private func refreshContext(
        _ context: TerminalContextXPCContextSnapshot
    ) -> [SessionEnd] {
        let liveSessions = connections.reduce(
            into: [TerminalContext.BrokerConnectionID: TerminalContext.AgentSessionID]()
        ) { result, entry in
            guard let session = broker.snapshot(for: entry.key),
                  session.state == .connected ||
                    session.state == .authorizationRequired ||
                    session.state == .active else { return }
            result[entry.key] = session.id
        }
        let nextPaneIDs = Set(context.panes.map(\.id))
        let removedPaneIDs = knownPaneIDs.subtracting(nextPaneIDs)
        for removedPaneID in removedPaneIDs {
            broker.removePane(removedPaneID)
            attachmentStore.removeAttachments(from: removedPaneID)
        }
        var inaccessiblePaneIDs = removedPaneIDs
        for metadata in context.panes {
            broker.setPrivate(metadata.sharing == .private, paneID: metadata.id)
            if metadata.sharing == .private {
                attachmentStore.removeAttachments(from: metadata.id)
                inaccessiblePaneIDs.insert(metadata.id)
            }
        }
        failActions(sourcedFrom: inaccessiblePaneIDs)
        knownPaneIDs = nextPaneIDs

        var endedSessions: [SessionEnd] = []
        for (connectionID, agentSessionID) in liveSessions {
            guard broker.snapshot(for: connectionID)?.state == .revoked else {
                continue
            }
            connections.removeValue(forKey: connectionID)
            connectionIDsByAgentSessionID.removeValue(forKey: agentSessionID)
            let waitID = pendingWaitIDs.removeValue(forKey: connectionID)
            attachmentStore.endSession(agentSessionID)
            recordActionResolutions(
                actionRequests.endSession(agentSessionID),
                notifyAppCancellation: true
            )
            broker.disconnect(connectionID)
            endedSessions.append(SessionEnd(
                agentSessionID: agentSessionID,
                waitID: waitID
            ))
        }
        return endedSessions
    }

    private func failActions(sourcedFrom paneIDs: Set<TerminalContext.PaneID>) {
        guard !paneIDs.isEmpty else { return }
        let requestIDs = actionKindsByRequestID.compactMap { requestID, kind in
            paneIDs.contains(kind.sourcePaneID) ? requestID : nil
        }
        let resolutions = requestIDs.compactMap { requestID in
            actionRequests.invalidate(requestID, status: .failed)
        }
        guard !resolutions.isEmpty else { return }
        recordActionResolutions(resolutions, notifyAppCancellation: true)
        actionExpiryQueue.async { [weak self] in self?.expireActions() }
    }

    private func notifySessionsEnded(
        _ endedSessions: [SessionEnd]
    ) {
        for endedSession in endedSessions {
            if let waitID = endedSession.waitID {
                provider.cancelWait(waitID: waitID)
            }
            provider.sessionEnded(agentSessionID: endedSession.agentSessionID)
        }
    }

    private func requireConnection(
        _ connection: TerminalContextBrokerServiceConnectionContext
    ) throws {
        guard let stored = connections[connection.id]?.context,
              sameConnection(stored, connection) else {
            throw TerminalContext.BrokerError.connectionNotFound
        }
    }

    private func requireActiveConnection(
        _ connection: TerminalContextBrokerServiceConnectionContext
    ) throws {
        try requireConnection(connection)
        guard let session = broker.snapshot(for: connection.id) else {
            throw TerminalContext.BrokerError.connectionNotFound
        }
        guard session.state == .active else {
            throw TerminalContext.BrokerError.sessionInactive(session.state)
        }
    }

    private func requirePendingRequestNotCancelled(
        _ connection: TerminalContextBrokerServiceConnectionContext
    ) throws {
        guard !cancelledPendingRequestConnectionIDs.contains(connection.id) else {
            throw TerminalContextXPCProviderError.cancelled
        }
    }

    private func isPrivate(
        _ paneID: TerminalContext.PaneID,
        in context: TerminalContextXPCContextSnapshot
    ) -> Bool {
        context.panes.first { $0.id == paneID }?.sharing == .private
    }

    private func sameConnection(
        _ lhs: TerminalContextBrokerServiceConnectionContext,
        _ rhs: TerminalContextBrokerServiceConnectionContext
    ) -> Bool {
        lhs.id == rhs.id &&
            lhs.appInstanceID == rhs.appInstanceID &&
            lhs.peer == rhs.peer
    }

    private func withLock<Result>(
        _ body: () throws -> Result
    ) rethrows -> Result {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    private static func failure(
        for error: Error
    ) -> TerminalContextBrokerServiceResponse {
        if let error = error as? TerminalContext.BrokerError {
            switch error {
            case .serviceDisabled:
                return .failure(code: .serviceDisabled, retry: .never)
            case .connectionAlreadyExists, .connectionNotFound:
                return .failure(code: .unauthorizedClient, retry: .never)
            case .authorizationRequired:
                return .failure(code: .authorizationRequired, retry: .afterApproval)
            case .sessionInactive(let state):
                if state == .connected || state == .authorizationRequired {
                    return .failure(code: .authorizationRequired, retry: .afterApproval)
                }
                return .failure(code: .unavailable, retry: .later)
            case .shareRequestNotFound:
                return .failure(code: .unavailable, retry: .later)
            case .sharingRequired:
                return .failure(code: .sharingRequired, retry: .afterApproval)
            case .privateContext:
                return .failure(code: .privateContext, retry: .never)
            case .surfaceNotFound:
                return .failure(code: .surfaceNotFound, retry: .afterDiscovery)
            case .selfObservationDenied:
                return .failure(code: .selfObservationDenied, retry: .never)
            case .requestDenied:
                return .failure(code: .requestDenied, retry: .never)
            case .rateLimited(let retryAfterMilliseconds):
                return .failure(
                    code: .rateLimited,
                    retry: .withBackoff,
                    retryAfterMilliseconds: retryAfterMilliseconds
                )
            case .overloaded:
                return .failure(code: .overloaded, retry: .withBackoff)
            }
        }

        if let error = error as? TerminalContextXPCProviderError {
            switch error {
            case .contextDisabled:
                return .failure(code: .serviceDisabled, retry: .never)
            case .privateContext:
                return .failure(code: .privateContext, retry: .never)
            case .invalidRequest:
                return .failure(code: .invalidParams, retry: .never)
            case .futureRevision:
                return .failure(code: .invalidRevision, retry: .afterDiscovery)
            case .payloadTooLarge:
                return .failure(code: .overloaded, retry: .withBackoff)
            case .unavailable, .timedOut, .cancelled:
                return .failure(code: .unavailable, retry: .later)
            }
        }

        if let error = error as? TerminalContext.CommandContentError {
            switch error {
            case .invalidLimit:
                return .failure(code: .invalidParams, retry: .never)
            case .commandNotFound, .commandExpired:
                return .failure(code: .commandExpired, retry: .never)
            case .unavailable:
                return .failure(code: .unavailable, retry: .later)
            }
        }

        if let error = error as? TerminalContext.WaitError {
            switch error {
            case .futureRevision:
                return .failure(code: .invalidRevision, retry: .afterDiscovery)
            case .timeoutExceedsLimit:
                return .failure(code: .invalidTimeout, retry: .never)
            }
        }

        if let error = error as? TerminalContext.AttachmentStoreError {
            switch error {
            case .sessionInactive:
                return .failure(code: .unauthorizedClient, retry: .never)
            case .privateContext:
                return .failure(code: .privateContext, retry: .never)
            case .emptyText:
                return .failure(code: .invalidParams, retry: .never)
            case .textTooLarge, .queueFull, .responseTooLarge:
                return .failure(code: .overloaded, retry: .withBackoff)
            case .encodingFailed:
                return .failure(code: .internalError, retry: .never)
            }
        }

        if let error = error as? TerminalContext.ActionRequestError {
            switch error {
            case .sessionInactive:
                return .failure(code: .unauthorizedClient, retry: .never)
            case .rateLimited(let retryAfterMilliseconds):
                return .failure(
                    code: .rateLimited,
                    retry: .withBackoff,
                    retryAfterMilliseconds: retryAfterMilliseconds
                )
            case .overloaded:
                return .failure(code: .overloaded, retry: .withBackoff)
            case .requestNotFound:
                return .failure(code: .unavailable, retry: .never)
            case .invalidResolution:
                return .failure(code: .invalidParams, retry: .never)
            }
        }

        if let error = error as? TerminalContextBrokerCoreError {
            switch error {
            case .invalidRequest:
                return .failure(code: .invalidParams, retry: .never)
            case .appInstanceMismatch:
                return .failure(code: .unauthorizedClient, retry: .never)
            case .unsupported:
                return .failure(code: .unavailable, retry: .later)
            case .invalidProviderSnapshot, .agentSessionNotFound:
                return .failure(code: .unavailable, retry: .later)
            }
        }

        return .failure(code: .internalError, retry: .never)
    }
}
