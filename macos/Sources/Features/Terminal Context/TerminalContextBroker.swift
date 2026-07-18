import Foundation

extension TerminalContext {
    enum AgentSessionIdentity {}
    enum BrokerConnectionIdentity {}
    enum ShareRequestIdentity {}

    typealias AgentSessionID = EphemeralID<AgentSessionIdentity>
    typealias BrokerConnectionID = EphemeralID<BrokerConnectionIdentity>
    typealias ShareRequestID = EphemeralID<ShareRequestIdentity>

    enum BrokerSessionState: String, Equatable, Sendable {
        case connected
        case authorizationRequired = "authorization_required"
        case active
        case rejected
        case revoked
    }

    enum BrokerError: Error, Equatable, Sendable {
        enum Code: String, Equatable, Sendable {
            case serviceDisabled = "service_disabled"
            case unauthorizedClient = "unauthorized_client"
            case authorizationRequired = "authorization_required"
            case sharingRequired = "sharing_required"
            case privateContext = "private_context"
            case surfaceNotFound = "surface_not_found"
            case selfObservationDenied = "self_observation_denied"
            case requestDenied = "request_denied"
            case rateLimited = "rate_limited"
            case overloaded
            case unavailable
        }

        case serviceDisabled
        case connectionAlreadyExists
        case connectionNotFound
        case authorizationRequired
        case sessionInactive(BrokerSessionState)
        case shareRequestNotFound
        case sharingRequired
        case privateContext
        case surfaceNotFound
        case selfObservationDenied
        case requestDenied
        case rateLimited(retryAfterMilliseconds: UInt64)
        case overloaded

        var code: Code {
            switch self {
            case .serviceDisabled:
                .serviceDisabled
            case .connectionAlreadyExists, .connectionNotFound:
                .unauthorizedClient
            case .authorizationRequired:
                .authorizationRequired
            case .sessionInactive, .shareRequestNotFound:
                .unavailable
            case .sharingRequired:
                .sharingRequired
            case .privateContext:
                .privateContext
            case .surfaceNotFound:
                .surfaceNotFound
            case .selfObservationDenied:
                .selfObservationDenied
            case .requestDenied:
                .requestDenied
            case .rateLimited:
                .rateLimited
            case .overloaded:
                .overloaded
            }
        }
    }

    struct BrokerConfiguration: Equatable, Sendable {
        let maximumSessions: Int
        let maximumPendingShareRequests: Int
        let maximumRequestsPerWindow: Int
        let requestWindowMilliseconds: UInt64
        let maximumAuditRecords: Int
        let maximumOriginCommandIDs: Int

        init(
            maximumSessions: Int = 16,
            maximumPendingShareRequests: Int = 64,
            maximumRequestsPerWindow: Int = 120,
            requestWindowMilliseconds: UInt64 = 60_000,
            maximumAuditRecords: Int = 256,
            maximumOriginCommandIDs: Int = 100
        ) {
            precondition(maximumSessions > 0)
            precondition(maximumPendingShareRequests > 0)
            precondition(maximumRequestsPerWindow > 0)
            precondition(requestWindowMilliseconds > 0)
            precondition(maximumAuditRecords > 0)
            precondition(maximumOriginCommandIDs > 0)

            self.maximumSessions = maximumSessions
            self.maximumPendingShareRequests = maximumPendingShareRequests
            self.maximumRequestsPerWindow = maximumRequestsPerWindow
            self.requestWindowMilliseconds = requestWindowMilliseconds
            self.maximumAuditRecords = maximumAuditRecords
            self.maximumOriginCommandIDs = maximumOriginCommandIDs
        }
    }

    struct BrokerSessionSnapshot: Equatable, Sendable {
        let id: AgentSessionID
        let connectionID: BrokerConnectionID
        let originPaneID: PaneID
        let state: BrokerSessionState
        let grantedPaneIDs: Set<PaneID>
        let pendingPaneIDs: Set<PaneID>
    }

    enum ShareRequestResult: Equatable, Sendable {
        case pending(ShareRequestID)
        case alreadyGranted
    }

    enum CommandAccessScope: Equatable, Sendable {
        case all
        case only(Set<CommandID>)
    }

    enum BrokerAuditKind: String, Equatable, Sendable {
        case connected
        case authorizationRequested = "authorization_requested"
        case authorized
        case rejected
        case disconnected
        case metadataRead = "metadata_read"
        case contentRead = "content_read"
        case attachmentOffered = "attachment_offered"
        case attachmentConsumed = "attachment_consumed"
        case shareRequested = "share_requested"
        case shareGranted = "share_granted"
        case shareDenied = "share_denied"
        case shareRevoked = "share_revoked"
        case sessionRevoked = "session_revoked"
        case error
    }

    /// Deliberately contains no command text, output, selection, environment,
    /// executable arguments, or reusable capability material.
    struct BrokerAuditRecord: Equatable, Sendable {
        let timestamp: Timestamp
        let kind: BrokerAuditKind
        let sessionID: AgentSessionID?
        let paneID: PaneID?
        let errorCode: BrokerError.Code?
    }

    /// Transport-independent authorization state. The live connection ID is
    /// the capability: it is created by the broker transport, never serialized
    /// to disk, and loses all authority when the connection is removed.
    struct BrokerModel {
        private struct Session {
            let id: AgentSessionID
            let connectionID: BrokerConnectionID
            let originPaneID: PaneID
            var state: BrokerSessionState
            var originReadableCommandIDs: Set<CommandID>
            var selfObservationCommandID: CommandID?
            var grantedPaneIDs: Set<PaneID> = []
            var deniedPaneIDs: Set<PaneID> = []
            var pendingShareRequests: [PaneID: ShareRequestID] = [:]
            var requestTimestamps: [Date] = []

            var snapshot: BrokerSessionSnapshot {
                BrokerSessionSnapshot(
                    id: id,
                    connectionID: connectionID,
                    originPaneID: originPaneID,
                    state: state,
                    grantedPaneIDs: grantedPaneIDs,
                    pendingPaneIDs: Set(pendingShareRequests.keys)
                )
            }
        }

        private struct PendingShareRequest {
            let connectionID: BrokerConnectionID
            let paneID: PaneID
        }

        private let configuration: BrokerConfiguration
        private var sessions: [BrokerConnectionID: Session] = [:]
        private var pendingShareRequests: [ShareRequestID: PendingShareRequest] = [:]
        private var privatePaneIDs: Set<PaneID> = []

        private(set) var auditRecords: [BrokerAuditRecord] = []

        init(configuration: BrokerConfiguration = BrokerConfiguration()) {
            self.configuration = configuration
        }

        var sessionCount: Int { sessions.count }
        var pendingShareRequestCount: Int { pendingShareRequests.count }

        mutating func connect(
            connectionID: BrokerConnectionID = BrokerConnectionID(),
            sessionID: AgentSessionID = AgentSessionID(),
            originPaneID: PaneID,
            originReadableCommandIDs: Set<CommandID> = [],
            selfObservationCommandID: CommandID? = nil,
            at date: Date = Date()
        ) throws -> BrokerSessionSnapshot {
            guard sessions[connectionID] == nil else {
                throw recordAndReturn(
                    .connectionAlreadyExists,
                    sessionID: sessions[connectionID]?.id,
                    paneID: originPaneID,
                    at: date
                )
            }
            guard sessions.count < configuration.maximumSessions else {
                throw recordAndReturn(.overloaded, paneID: originPaneID, at: date)
            }
            guard originReadableCommandIDs.count <= configuration.maximumOriginCommandIDs else {
                throw recordAndReturn(.overloaded, paneID: originPaneID, at: date)
            }

            let session = Session(
                id: sessionID,
                connectionID: connectionID,
                originPaneID: originPaneID,
                state: .connected,
                originReadableCommandIDs: originReadableCommandIDs,
                selfObservationCommandID: selfObservationCommandID
            )
            sessions[connectionID] = session
            record(.connected, sessionID: sessionID, paneID: originPaneID, at: date)
            return session.snapshot
        }

        mutating func requestAuthorization(
            for connectionID: BrokerConnectionID,
            at date: Date = Date()
        ) throws -> BrokerSessionSnapshot {
            var session = try session(for: connectionID, at: date)
            guard session.state == .connected else {
                throw recordAndReturn(
                    .sessionInactive(session.state),
                    sessionID: session.id,
                    paneID: session.originPaneID,
                    at: date
                )
            }

            session.state = .authorizationRequired
            sessions[connectionID] = session
            record(
                .authorizationRequested,
                sessionID: session.id,
                paneID: session.originPaneID,
                at: date
            )
            return session.snapshot
        }

        mutating func authorize(
            _ connectionID: BrokerConnectionID,
            at date: Date = Date()
        ) throws -> BrokerSessionSnapshot {
            var session = try session(for: connectionID, at: date)
            guard session.state == .authorizationRequired else {
                let error: BrokerError = session.state == .connected
                    ? .authorizationRequired
                    : .sessionInactive(session.state)
                throw recordAndReturn(
                    error,
                    sessionID: session.id,
                    paneID: session.originPaneID,
                    at: date
                )
            }

            session.state = .active
            sessions[connectionID] = session
            record(.authorized, sessionID: session.id, paneID: session.originPaneID, at: date)
            return session.snapshot
        }

        mutating func reject(
            _ connectionID: BrokerConnectionID,
            at date: Date = Date()
        ) throws -> BrokerSessionSnapshot {
            var session = try session(for: connectionID, at: date)
            guard session.state == .connected || session.state == .authorizationRequired else {
                throw recordAndReturn(
                    .sessionInactive(session.state),
                    sessionID: session.id,
                    paneID: session.originPaneID,
                    at: date
                )
            }

            clearAuthorization(for: &session)
            session.state = .rejected
            sessions[connectionID] = session
            record(.rejected, sessionID: session.id, paneID: session.originPaneID, at: date)
            return session.snapshot
        }

        mutating func disconnect(
            _ connectionID: BrokerConnectionID,
            at date: Date = Date()
        ) {
            guard var session = sessions.removeValue(forKey: connectionID) else { return }
            clearAuthorization(for: &session)
            record(
                .disconnected,
                sessionID: session.id,
                paneID: session.originPaneID,
                at: date
            )
        }

        mutating func revokeSession(
            _ connectionID: BrokerConnectionID,
            at date: Date = Date()
        ) throws -> BrokerSessionSnapshot {
            var session = try session(for: connectionID, at: date)
            clearAuthorization(for: &session)
            session.state = .revoked
            sessions[connectionID] = session
            record(
                .sessionRevoked,
                sessionID: session.id,
                paneID: session.originPaneID,
                at: date
            )
            return session.snapshot
        }

        func snapshot(for connectionID: BrokerConnectionID) -> BrokerSessionSnapshot? {
            sessions[connectionID]?.snapshot
        }

        func hasPendingShareRequest(_ requestID: ShareRequestID) -> Bool {
            pendingShareRequests[requestID] != nil
        }

        mutating func requestShare(
            paneID: PaneID,
            for connectionID: BrokerConnectionID,
            requestID: ShareRequestID = ShareRequestID(),
            at date: Date = Date()
        ) throws -> ShareRequestResult {
            var session = try activeSession(for: connectionID, at: date)
            guard !privatePaneIDs.contains(paneID) else {
                throw recordAndReturn(
                    .privateContext,
                    sessionID: session.id,
                    paneID: paneID,
                    at: date
                )
            }
            if paneID == session.originPaneID || session.grantedPaneIDs.contains(paneID) {
                return .alreadyGranted
            }
            guard !session.deniedPaneIDs.contains(paneID) else {
                throw recordAndReturn(
                    .requestDenied,
                    sessionID: session.id,
                    paneID: paneID,
                    at: date
                )
            }

            try consumeRequestBudget(for: &session, at: date)
            if let existing = session.pendingShareRequests[paneID] {
                sessions[connectionID] = session
                return .pending(existing)
            }
            guard pendingShareRequests.count < configuration.maximumPendingShareRequests else {
                sessions[connectionID] = session
                throw recordAndReturn(
                    .overloaded,
                    sessionID: session.id,
                    paneID: paneID,
                    at: date
                )
            }

            session.pendingShareRequests[paneID] = requestID
            sessions[connectionID] = session
            pendingShareRequests[requestID] = PendingShareRequest(
                connectionID: connectionID,
                paneID: paneID
            )
            record(.shareRequested, sessionID: session.id, paneID: paneID, at: date)
            return .pending(requestID)
        }

        mutating func resolveShareRequest(
            _ requestID: ShareRequestID,
            allow: Bool,
            at date: Date = Date()
        ) throws -> BrokerSessionSnapshot {
            guard let request = pendingShareRequests[requestID] else {
                throw recordAndReturn(.shareRequestNotFound, at: date)
            }
            var session = try activeSession(for: request.connectionID, at: date)
            pendingShareRequests.removeValue(forKey: requestID)
            session.pendingShareRequests.removeValue(forKey: request.paneID)

            if allow && !privatePaneIDs.contains(request.paneID) {
                session.grantedPaneIDs.insert(request.paneID)
                session.deniedPaneIDs.remove(request.paneID)
                record(
                    .shareGranted,
                    sessionID: session.id,
                    paneID: request.paneID,
                    at: date
                )
            } else {
                session.deniedPaneIDs.insert(request.paneID)
                record(
                    .shareDenied,
                    sessionID: session.id,
                    paneID: request.paneID,
                    errorCode: allow ? .privateContext : .requestDenied,
                    at: date
                )
            }

            sessions[request.connectionID] = session
            return session.snapshot
        }

        @discardableResult
        mutating func revokeShare(
            paneID: PaneID,
            for connectionID: BrokerConnectionID,
            at date: Date = Date()
        ) throws -> Bool {
            var session = try activeSession(for: connectionID, at: date)
            let removed = session.grantedPaneIDs.remove(paneID) != nil
            sessions[connectionID] = session
            if removed {
                record(.shareRevoked, sessionID: session.id, paneID: paneID, at: date)
            }
            return removed
        }

        mutating func setPrivate(
            _ isPrivate: Bool,
            paneID: PaneID,
            at date: Date = Date()
        ) {
            if !isPrivate {
                privatePaneIDs.remove(paneID)
                return
            }
            guard privatePaneIDs.insert(paneID).inserted else { return }

            for connectionID in Array(sessions.keys) {
                guard var session = sessions[connectionID] else { continue }
                if session.originPaneID == paneID {
                    clearAuthorization(for: &session)
                    session.state = .revoked
                    sessions[connectionID] = session
                    record(
                        .sessionRevoked,
                        sessionID: session.id,
                        paneID: paneID,
                        errorCode: .privateContext,
                        at: date
                    )
                    continue
                }

                let grantRemoved = session.grantedPaneIDs.remove(paneID) != nil
                let requestID = session.pendingShareRequests.removeValue(forKey: paneID)
                if let requestID {
                    pendingShareRequests.removeValue(forKey: requestID)
                }
                sessions[connectionID] = session

                if grantRemoved || requestID != nil {
                    record(
                        .shareRevoked,
                        sessionID: session.id,
                        paneID: paneID,
                        errorCode: .privateContext,
                        at: date
                    )
                }
            }
        }

        mutating func removePane(_ paneID: PaneID, at date: Date = Date()) {
            privatePaneIDs.remove(paneID)

            for connectionID in Array(sessions.keys) {
                guard var session = sessions[connectionID] else { continue }
                if session.originPaneID == paneID {
                    clearAuthorization(for: &session)
                    session.state = .revoked
                    sessions[connectionID] = session
                    record(
                        .sessionRevoked,
                        sessionID: session.id,
                        paneID: paneID,
                        at: date
                    )
                    continue
                }

                let grantRemoved = session.grantedPaneIDs.remove(paneID) != nil
                session.deniedPaneIDs.remove(paneID)
                let requestID = session.pendingShareRequests.removeValue(forKey: paneID)
                if let requestID {
                    pendingShareRequests.removeValue(forKey: requestID)
                }
                sessions[connectionID] = session
                if grantRemoved || requestID != nil {
                    record(.shareRevoked, sessionID: session.id, paneID: paneID, at: date)
                }
            }
        }

        mutating func commandAccessScope(
            paneID: PaneID,
            for connectionID: BrokerConnectionID,
            at date: Date = Date()
        ) throws -> CommandAccessScope {
            var session = try activeSession(for: connectionID, at: date)
            guard !privatePaneIDs.contains(paneID) else {
                throw recordAndReturn(
                    .privateContext,
                    sessionID: session.id,
                    paneID: paneID,
                    at: date
                )
            }
            if paneID == session.originPaneID {
                try consumeRequestBudget(for: &session, at: date)
                sessions[connectionID] = session
                record(.contentRead, sessionID: session.id, paneID: paneID, at: date)
                return .only(session.originReadableCommandIDs)
            }
            guard session.grantedPaneIDs.contains(paneID) else {
                throw recordAndReturn(
                    .sharingRequired,
                    sessionID: session.id,
                    paneID: paneID,
                    at: date
                )
            }
            try consumeRequestBudget(for: &session, at: date)
            sessions[connectionID] = session
            record(.contentRead, sessionID: session.id, paneID: paneID, at: date)
            return .all
        }

        mutating func authorizeCommandRead(
            paneID: PaneID,
            commandID: CommandID,
            for connectionID: BrokerConnectionID,
            at date: Date = Date()
        ) throws {
            let session = try activeSession(for: connectionID, at: date)
            guard !privatePaneIDs.contains(paneID) else {
                throw recordAndReturn(
                    .privateContext,
                    sessionID: session.id,
                    paneID: paneID,
                    at: date
                )
            }
            if paneID == session.originPaneID {
                if session.selfObservationCommandID == commandID {
                    throw recordAndReturn(
                        .selfObservationDenied,
                        sessionID: session.id,
                        paneID: paneID,
                        at: date
                    )
                }
                guard session.originReadableCommandIDs.contains(commandID) else {
                    throw recordAndReturn(
                        .sharingRequired,
                        sessionID: session.id,
                        paneID: paneID,
                        at: date
                    )
                }
            } else if !session.grantedPaneIDs.contains(paneID) {
                throw recordAndReturn(
                    .sharingRequired,
                    sessionID: session.id,
                    paneID: paneID,
                    at: date
                )
            }

            try recordContentRead(for: connectionID, paneID: paneID, at: date)
        }

        mutating func recordMetadataRead(
            for connectionID: BrokerConnectionID,
            at date: Date = Date()
        ) throws {
            var session = try activeSession(for: connectionID, at: date)
            try consumeRequestBudget(for: &session, at: date)
            sessions[connectionID] = session
            record(
                .metadataRead,
                sessionID: session.id,
                paneID: session.originPaneID,
                at: date
            )
        }

        mutating func recordAttachmentOffered(
            for connectionID: BrokerConnectionID,
            paneID: PaneID,
            at date: Date = Date()
        ) throws {
            let session = try activeSession(for: connectionID, at: date)
            record(
                .attachmentOffered,
                sessionID: session.id,
                paneID: paneID,
                at: date
            )
        }

        mutating func recordAttachmentConsumed(
            for connectionID: BrokerConnectionID,
            at date: Date = Date()
        ) throws {
            var session = try activeSession(for: connectionID, at: date)
            try consumeRequestBudget(for: &session, at: date)
            sessions[connectionID] = session
            record(
                .attachmentConsumed,
                sessionID: session.id,
                paneID: session.originPaneID,
                at: date
            )
        }

        private mutating func recordContentRead(
            for connectionID: BrokerConnectionID,
            paneID: PaneID,
            at date: Date
        ) throws {
            var session = try activeSession(for: connectionID, at: date)
            try consumeRequestBudget(for: &session, at: date)
            sessions[connectionID] = session
            record(.contentRead, sessionID: session.id, paneID: paneID, at: date)
        }

        private mutating func session(
            for connectionID: BrokerConnectionID,
            at date: Date
        ) throws -> Session {
            guard let session = sessions[connectionID] else {
                throw recordAndReturn(.connectionNotFound, at: date)
            }
            return session
        }

        private mutating func activeSession(
            for connectionID: BrokerConnectionID,
            at date: Date
        ) throws -> Session {
            let session = try session(for: connectionID, at: date)
            guard session.state == .active else {
                let error: BrokerError = session.state == .authorizationRequired ||
                    session.state == .connected
                    ? .authorizationRequired
                    : .sessionInactive(session.state)
                throw recordAndReturn(
                    error,
                    sessionID: session.id,
                    paneID: session.originPaneID,
                    at: date
                )
            }
            return session
        }

        private mutating func consumeRequestBudget(
            for session: inout Session,
            at date: Date
        ) throws {
            let window = TimeInterval(configuration.requestWindowMilliseconds) / 1_000
            let cutoff = date.addingTimeInterval(-window)
            session.requestTimestamps.removeAll { $0 <= cutoff }

            guard session.requestTimestamps.count < configuration.maximumRequestsPerWindow else {
                let first = session.requestTimestamps.min() ?? date
                let retrySeconds = max(0, first.addingTimeInterval(window).timeIntervalSince(date))
                let retryMilliseconds = UInt64((retrySeconds * 1_000).rounded(.up))
                let error = BrokerError.rateLimited(
                    retryAfterMilliseconds: max(1, retryMilliseconds)
                )
                record(
                    .error,
                    sessionID: session.id,
                    paneID: session.originPaneID,
                    errorCode: error.code,
                    at: date
                )
                throw error
            }
            session.requestTimestamps.append(date)
        }

        private mutating func clearAuthorization(for session: inout Session) {
            for requestID in session.pendingShareRequests.values {
                pendingShareRequests.removeValue(forKey: requestID)
            }
            session.pendingShareRequests.removeAll(keepingCapacity: false)
            session.grantedPaneIDs.removeAll(keepingCapacity: false)
            session.deniedPaneIDs.removeAll(keepingCapacity: false)
            session.requestTimestamps.removeAll(keepingCapacity: false)
            session.originReadableCommandIDs.removeAll(keepingCapacity: false)
            session.selfObservationCommandID = nil
        }

        private mutating func recordAndReturn(
            _ error: BrokerError,
            sessionID: AgentSessionID? = nil,
            paneID: PaneID? = nil,
            at date: Date
        ) -> BrokerError {
            record(
                .error,
                sessionID: sessionID,
                paneID: paneID,
                errorCode: error.code,
                at: date
            )
            return error
        }

        private mutating func record(
            _ kind: BrokerAuditKind,
            sessionID: AgentSessionID? = nil,
            paneID: PaneID? = nil,
            errorCode: BrokerError.Code? = nil,
            at date: Date
        ) {
            auditRecords.append(
                BrokerAuditRecord(
                    timestamp: Timestamp(rawValue: date),
                    kind: kind,
                    sessionID: sessionID,
                    paneID: paneID,
                    errorCode: errorCode
                )
            )
            if auditRecords.count > configuration.maximumAuditRecords {
                auditRecords.removeFirst(
                    auditRecords.count - configuration.maximumAuditRecords
                )
            }
        }
    }
}
