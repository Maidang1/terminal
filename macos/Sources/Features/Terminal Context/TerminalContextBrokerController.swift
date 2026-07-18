import Foundation

@MainActor
protocol TerminalContextBrokerSource: AnyObject {
    var isEnabled: Bool { get }

    func topologySnapshot() -> TerminalContext.TopologySnapshot
    func paneMetadataSnapshot() -> [TerminalContext.PaneMetadata]
    func commandSummaries(
        for paneID: TerminalContext.PaneID,
        limit: Int
    ) -> [TerminalContext.CommandSummary]
    func commandContent(
        for paneID: TerminalContext.PaneID,
        commandID: TerminalContext.CommandID,
        maxBytes: Int
    ) throws -> TerminalContext.CommandContentSnapshot
    func waitForChange(
        after revision: TerminalContext.Revision,
        timeoutMilliseconds: UInt64
    ) async throws -> TerminalContext.WaitResult
}

extension TerminalContextStore: TerminalContextBrokerSource {}

extension TerminalContext {
    enum BrokerControllerError: Error, Equatable {
        case invalidCommandLimit(requested: Int, maximum: Int)
    }

    struct BrokerSurfaceSnapshot: Codable, Equatable, Sendable {
        let topology: TopologySnapshot
        let panes: [PaneMetadata]
        let originPaneID: PaneID

        enum CodingKeys: String, CodingKey {
            case topology
            case panes
            case originPaneID = "origin_pane_id"
        }
    }

    struct BrokerAuthorizationPrompt: Equatable, Sendable {
        let connectionID: BrokerConnectionID
        let sessionID: AgentSessionID
        let originPaneID: PaneID
    }

    struct BrokerSharePrompt: Equatable, Sendable {
        let requestID: ShareRequestID
        let connectionID: BrokerConnectionID
        let sessionID: AgentSessionID
        let paneID: PaneID
    }
}

/// Main-actor boundary between the authorization model and App-owned context.
/// Every content path checks current topology and privacy before touching the
/// live scrollback-backed store.
@MainActor
final class TerminalContextBrokerController {
    typealias AuthorizationPromptHandler = (TerminalContext.BrokerAuthorizationPrompt) -> Void
    typealias SharePromptHandler = (TerminalContext.BrokerSharePrompt) -> Void
    typealias SessionEndedHandler = (TerminalContext.BrokerConnectionID) -> Void

    struct EventObservation: Hashable, Sendable {
        fileprivate let id = UUID()
    }

    private struct EventHandlers {
        let authorization: AuthorizationPromptHandler
        let share: SharePromptHandler
        let sessionEnded: SessionEndedHandler
    }

    private let source: any TerminalContextBrokerSource
    private var broker: TerminalContext.BrokerModel
    private var attachmentStore = TerminalContext.AttachmentStore()
    private var connectionIDs: Set<TerminalContext.BrokerConnectionID> = []
    private var knownPaneIDs: Set<TerminalContext.PaneID> = []
    private var presentedShareRequests: [
        TerminalContext.ShareRequestID: TerminalContext.BrokerConnectionID
    ] = [:]
    private var eventHandlers: [EventObservation: EventHandlers] = [:]

    var onAuthorizationPrompt: AuthorizationPromptHandler?
    var onSharePrompt: SharePromptHandler?
    var onSessionEnded: SessionEndedHandler?

    @discardableResult
    func observeEvents(
        authorization: @escaping AuthorizationPromptHandler = { _ in },
        share: @escaping SharePromptHandler = { _ in },
        sessionEnded: @escaping SessionEndedHandler = { _ in }
    ) -> EventObservation {
        let observation = EventObservation()
        eventHandlers[observation] = EventHandlers(
            authorization: authorization,
            share: share,
            sessionEnded: sessionEnded
        )
        return observation
    }

    func removeEventObservation(_ observation: EventObservation) {
        eventHandlers.removeValue(forKey: observation)
    }

    init(
        source: any TerminalContextBrokerSource,
        broker: TerminalContext.BrokerModel = TerminalContext.BrokerModel()
    ) {
        self.source = source
        self.broker = broker
    }

    var auditRecords: [TerminalContext.BrokerAuditRecord] {
        broker.auditRecords
    }

    func sessionSnapshot(
        for connectionID: TerminalContext.BrokerConnectionID
    ) -> TerminalContext.BrokerSessionSnapshot? {
        broker.snapshot(for: connectionID)
    }

    @discardableResult
    func connect(
        connectionID: TerminalContext.BrokerConnectionID = .init(),
        sessionID: TerminalContext.AgentSessionID = .init(),
        originPaneID: TerminalContext.PaneID,
        at date: Date = Date()
    ) throws -> TerminalContext.BrokerSessionSnapshot {
        let context = try currentContext(at: date)
        guard context.paneIDs.contains(originPaneID) else {
            throw TerminalContext.BrokerError.surfaceNotFound
        }
        guard !context.privatePaneIDs.contains(originPaneID) else {
            throw TerminalContext.BrokerError.privateContext
        }

        let commands = source.commandSummaries(for: originPaneID, limit: 100)
        let readableCommandIDs = Set(
            commands.lazy.filter { $0.state == .completed }.map(\.id)
        )
        let selfObservationCommandID = commands.first { $0.state == .running }?.id

        let connected = try broker.connect(
            connectionID: connectionID,
            sessionID: sessionID,
            originPaneID: originPaneID,
            originReadableCommandIDs: readableCommandIDs,
            selfObservationCommandID: selfObservationCommandID,
            at: date
        )
        attachmentStore.beginSession(connected.id)
        connectionIDs.insert(connectionID)
        let waiting = try broker.requestAuthorization(for: connectionID, at: date)
        emitAuthorizationPrompt(
            TerminalContext.BrokerAuthorizationPrompt(
                connectionID: connectionID,
                sessionID: waiting.id,
                originPaneID: originPaneID
            )
        )
        return waiting
    }

    @discardableResult
    func authorize(
        _ connectionID: TerminalContext.BrokerConnectionID,
        at date: Date = Date()
    ) throws -> TerminalContext.BrokerSessionSnapshot {
        _ = try currentContext(at: date)
        return try broker.authorize(connectionID, at: date)
    }

    @discardableResult
    func reject(
        _ connectionID: TerminalContext.BrokerConnectionID,
        at date: Date = Date()
    ) throws -> TerminalContext.BrokerSessionSnapshot {
        let rejected = try broker.reject(connectionID, at: date)
        attachmentStore.endSession(rejected.id)
        return rejected
    }

    func disconnect(
        _ connectionID: TerminalContext.BrokerConnectionID,
        at date: Date = Date()
    ) {
        let sessionID = broker.snapshot(for: connectionID)?.id
        broker.disconnect(connectionID, at: date)
        if let sessionID {
            attachmentStore.endSession(sessionID)
        }
        connectionIDs.remove(connectionID)
        presentedShareRequests = presentedShareRequests.filter {
            $0.value != connectionID
        }
        emitSessionEnded(connectionID)
    }

    func sourceEnabledStateDidChange(
        _ enabled: Bool,
        at date: Date = Date()
    ) {
        guard !enabled else { return }
        revokeAllSessions(at: date)
    }

    func privacyStateDidChange(
        _ isPrivate: Bool,
        for paneID: TerminalContext.PaneID,
        at date: Date = Date()
    ) {
        broker.setPrivate(isPrivate, paneID: paneID, at: date)
        if isPrivate {
            attachmentStore.removeAttachments(from: paneID)
        }
        presentedShareRequests = presentedShareRequests.filter {
            broker.hasPendingShareRequest($0.key)
        }
        for connectionID in connectionIDs where
            broker.snapshot(for: connectionID)?.state == .revoked {
            if let sessionID = broker.snapshot(for: connectionID)?.id {
                attachmentStore.endSession(sessionID)
            }
            emitSessionEnded(connectionID)
        }
    }

    @discardableResult
    func revokeSession(
        _ connectionID: TerminalContext.BrokerConnectionID,
        at date: Date = Date()
    ) throws -> TerminalContext.BrokerSessionSnapshot {
        defer {
            presentedShareRequests = presentedShareRequests.filter {
                $0.value != connectionID
            }
            emitSessionEnded(connectionID)
        }
        let revoked = try broker.revokeSession(connectionID, at: date)
        attachmentStore.endSession(revoked.id)
        return revoked
    }

    func surfaces(
        for connectionID: TerminalContext.BrokerConnectionID,
        at date: Date = Date()
    ) throws -> TerminalContext.BrokerSurfaceSnapshot {
        let context = try currentContext(at: date)
        try broker.recordMetadataRead(for: connectionID, at: date)
        let session = try activeSnapshot(for: connectionID)

        let panes = context.metadata.map { metadata in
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

        return TerminalContext.BrokerSurfaceSnapshot(
            topology: context.topology,
            panes: panes,
            originPaneID: session.originPaneID
        )
    }

    func commands(
        paneID: TerminalContext.PaneID,
        limit: Int = 20,
        for connectionID: TerminalContext.BrokerConnectionID,
        at date: Date = Date()
    ) throws -> [TerminalContext.CommandSummary] {
        guard limit > 0, limit <= 100 else {
            throw TerminalContext.BrokerControllerError.invalidCommandLimit(
                requested: limit,
                maximum: 100
            )
        }
        let context = try currentContext(at: date)
        guard context.paneIDs.contains(paneID) else {
            throw TerminalContext.BrokerError.surfaceNotFound
        }

        let scope: TerminalContext.CommandAccessScope
        do {
            scope = try broker.commandAccessScope(
                paneID: paneID,
                for: connectionID,
                at: date
            )
        } catch let error as TerminalContext.BrokerError {
            try requestShareIfNeeded(
                after: error,
                paneID: paneID,
                connectionID: connectionID,
                at: date
            )
            throw error
        }

        let commands = source.commandSummaries(for: paneID, limit: limit)
        switch scope {
        case .all:
            return commands
        case .only(let allowedCommandIDs):
            return commands.filter { allowedCommandIDs.contains($0.id) }
        }
    }

    func commandContent(
        paneID: TerminalContext.PaneID,
        commandID: TerminalContext.CommandID,
        maxBytes: Int = TerminalContext.CommandContentSnapshot.defaultMaxBytes,
        for connectionID: TerminalContext.BrokerConnectionID,
        at date: Date = Date()
    ) throws -> TerminalContext.CommandContentSnapshot {
        let context = try currentContext(at: date)
        guard context.paneIDs.contains(paneID) else {
            throw TerminalContext.BrokerError.surfaceNotFound
        }

        do {
            try broker.authorizeCommandRead(
                paneID: paneID,
                commandID: commandID,
                for: connectionID,
                at: date
            )
        } catch let error as TerminalContext.BrokerError {
            try requestShareIfNeeded(
                after: error,
                paneID: paneID,
                connectionID: connectionID,
                at: date
            )
            throw error
        }
        return try source.commandContent(
            for: paneID,
            commandID: commandID,
            maxBytes: maxBytes
        )
    }

    func waitForChange(
        after revision: TerminalContext.Revision,
        timeoutMilliseconds: UInt64 = TerminalContext.ChangeCoordinator
            .defaultTimeoutMilliseconds,
        for connectionID: TerminalContext.BrokerConnectionID,
        at date: Date = Date()
    ) async throws -> TerminalContext.WaitResult {
        _ = try currentContext(at: date)
        try broker.recordMetadataRead(for: connectionID, at: date)
        let expectedSessionID = try activeSnapshot(for: connectionID).id
        let result = try await source.waitForChange(
            after: revision,
            timeoutMilliseconds: timeoutMilliseconds
        )
        _ = try currentContext(at: Date())
        let currentSession = try activeSnapshot(for: connectionID)
        guard currentSession.id == expectedSessionID else {
            throw TerminalContext.BrokerError.connectionNotFound
        }
        return result
    }

    /// Called only from a direct App UI action. There is deliberately no
    /// corresponding external protocol method that can create an attachment.
    @discardableResult
    func offerAttachmentFromUserAction(
        paneID: TerminalContext.PaneID,
        kind: TerminalContext.AttachmentKind,
        text: String,
        for connectionID: TerminalContext.BrokerConnectionID,
        at date: Date = Date()
    ) throws -> TerminalContext.Attachment {
        let context = try currentContext(at: date)
        guard context.paneIDs.contains(paneID) else {
            throw TerminalContext.BrokerError.surfaceNotFound
        }
        guard !context.privatePaneIDs.contains(paneID) else {
            throw TerminalContext.BrokerError.privateContext
        }
        let session = try activeSnapshot(for: connectionID)
        let attachment = try attachmentStore.offerFromUserAction(
            to: session.id,
            sourcePaneID: paneID,
            sourceIsPrivate: false,
            kind: kind,
            text: text,
            at: date
        )
        try broker.recordAttachmentOffered(
            for: connectionID,
            paneID: paneID,
            at: date
        )
        return attachment
    }

    func consumeAttachments(
        for connectionID: TerminalContext.BrokerConnectionID,
        at date: Date = Date()
    ) throws -> [TerminalContext.Attachment] {
        _ = try currentContext(at: date)
        let session = try activeSnapshot(for: connectionID)
        try broker.recordAttachmentConsumed(for: connectionID, at: date)
        return try attachmentStore.consume(for: session.id)
    }

    @discardableResult
    func resolveShareRequest(
        _ requestID: TerminalContext.ShareRequestID,
        allow: Bool,
        at date: Date = Date()
    ) throws -> TerminalContext.BrokerSessionSnapshot {
        _ = try currentContext(at: date)
        presentedShareRequests.removeValue(forKey: requestID)
        return try broker.resolveShareRequest(requestID, allow: allow, at: date)
    }

    @discardableResult
    func revokeShare(
        paneID: TerminalContext.PaneID,
        for connectionID: TerminalContext.BrokerConnectionID,
        at date: Date = Date()
    ) throws -> Bool {
        try broker.revokeShare(paneID: paneID, for: connectionID, at: date)
    }

    private struct CurrentContext {
        let topology: TerminalContext.TopologySnapshot
        let metadata: [TerminalContext.PaneMetadata]
        let paneIDs: Set<TerminalContext.PaneID>
        let privatePaneIDs: Set<TerminalContext.PaneID>
    }

    private func currentContext(at date: Date) throws -> CurrentContext {
        guard source.isEnabled else {
            revokeAllSessions(at: date)
            throw TerminalContext.BrokerError.serviceDisabled
        }

        let topology = source.topologySnapshot()
        let metadata = source.paneMetadataSnapshot()
        let paneIDs = Set(topology.windows.flatMap { window in
            window.tabs.flatMap { tab in tab.panes.map(\.id) }
        })

        for removedPaneID in knownPaneIDs.subtracting(paneIDs) {
            broker.removePane(removedPaneID, at: date)
            attachmentStore.removeAttachments(from: removedPaneID)
        }
        let privatePaneIDs = Set(
            metadata.lazy.filter { $0.sharing == .private }.map(\.id)
        )
        for paneID in paneIDs {
            broker.setPrivate(privatePaneIDs.contains(paneID), paneID: paneID, at: date)
        }
        knownPaneIDs = paneIDs
        for connectionID in connectionIDs where
            broker.snapshot(for: connectionID)?.state == .revoked {
            if let sessionID = broker.snapshot(for: connectionID)?.id {
                attachmentStore.endSession(sessionID)
            }
            presentedShareRequests = presentedShareRequests.filter {
                $0.value != connectionID
            }
            emitSessionEnded(connectionID)
        }
        presentedShareRequests = presentedShareRequests.filter {
            broker.hasPendingShareRequest($0.key)
        }

        return CurrentContext(
            topology: topology,
            metadata: metadata,
            paneIDs: paneIDs,
            privatePaneIDs: privatePaneIDs
        )
    }

    private func activeSnapshot(
        for connectionID: TerminalContext.BrokerConnectionID
    ) throws -> TerminalContext.BrokerSessionSnapshot {
        guard let snapshot = broker.snapshot(for: connectionID) else {
            throw TerminalContext.BrokerError.connectionNotFound
        }
        guard snapshot.state == .active else {
            throw snapshot.state == .connected || snapshot.state == .authorizationRequired
                ? TerminalContext.BrokerError.authorizationRequired
                : TerminalContext.BrokerError.sessionInactive(snapshot.state)
        }
        return snapshot
    }

    private func requestShareIfNeeded(
        after error: TerminalContext.BrokerError,
        paneID: TerminalContext.PaneID,
        connectionID: TerminalContext.BrokerConnectionID,
        at date: Date
    ) throws {
        guard error == .sharingRequired,
              broker.snapshot(for: connectionID)?.originPaneID != paneID else {
            return
        }

        let result = try broker.requestShare(
            paneID: paneID,
            for: connectionID,
            at: date
        )
        guard case .pending(let requestID) = result,
              presentedShareRequests[requestID] == nil,
              let session = broker.snapshot(for: connectionID) else {
            return
        }

        presentedShareRequests[requestID] = connectionID
        emitSharePrompt(
            TerminalContext.BrokerSharePrompt(
                requestID: requestID,
                connectionID: connectionID,
                sessionID: session.id,
                paneID: paneID
            )
        )
    }

    private func revokeAllSessions(at date: Date) {
        for connectionID in connectionIDs {
            guard let snapshot = broker.snapshot(for: connectionID),
                  snapshot.state != .revoked,
                  snapshot.state != .rejected else { continue }
            _ = try? broker.revokeSession(connectionID, at: date)
            emitSessionEnded(connectionID)
        }
        knownPaneIDs.removeAll(keepingCapacity: false)
        presentedShareRequests.removeAll(keepingCapacity: false)
        attachmentStore.removeAll()
    }

    private func emitAuthorizationPrompt(
        _ prompt: TerminalContext.BrokerAuthorizationPrompt
    ) {
        onAuthorizationPrompt?(prompt)
        for handlers in Array(eventHandlers.values) {
            handlers.authorization(prompt)
        }
    }

    private func emitSharePrompt(_ prompt: TerminalContext.BrokerSharePrompt) {
        onSharePrompt?(prompt)
        for handlers in Array(eventHandlers.values) {
            handlers.share(prompt)
        }
    }

    private func emitSessionEnded(_ connectionID: TerminalContext.BrokerConnectionID) {
        onSessionEnded?(connectionID)
        for handlers in Array(eventHandlers.values) {
            handlers.sessionEnded(connectionID)
        }
    }
}
