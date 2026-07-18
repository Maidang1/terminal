import Foundation

extension TerminalContext {
    enum ActionRequestIdentity {}
    typealias ActionRequestID = EphemeralID<ActionRequestIdentity>

    enum ActionRequestKind: Hashable, Sendable {
        case reveal(paneID: PaneID)
        case create(sourcePaneID: PaneID, placement: SurfacePlacement)

        var sourcePaneID: PaneID {
            switch self {
            case .reveal(let paneID): paneID
            case .create(let sourcePaneID, _): sourcePaneID
            }
        }
    }

    struct ActionRequest: Equatable, Sendable {
        let id: ActionRequestID
        let sessionID: AgentSessionID
        let kind: ActionRequestKind
        let createdAt: Timestamp
        let expiresAt: Timestamp
    }

    struct ActionRequestResolution: Equatable, Sendable {
        let requestID: ActionRequestID
        let status: ActionRequestStatus
        let paneID: PaneID?
    }

    struct ActionExecutionLease: Equatable, Sendable {
        let requestID: ActionRequestID
        let expiresAt: Timestamp
    }

    enum ActionRequestAdmission: Equatable, Sendable {
        case pending(requestID: ActionRequestID, isNew: Bool)
        case denied
    }

    enum ActionRequestError: Error, Equatable, Sendable {
        case sessionInactive
        case rateLimited(retryAfterMilliseconds: UInt64)
        case overloaded
        case requestNotFound
        case invalidResolution
    }

    struct ActionRequestConfiguration: Equatable, Sendable {
        let maximumPendingRequests: Int
        let maximumRequestsPerSessionWindow: Int
        let requestWindowMilliseconds: UInt64
        let requestLifetimeMilliseconds: UInt64
        let executionLeaseMilliseconds: UInt64

        init(
            maximumPendingRequests: Int = 8,
            maximumRequestsPerSessionWindow: Int = 6,
            requestWindowMilliseconds: UInt64 = 60_000,
            requestLifetimeMilliseconds: UInt64 = 30_000,
            executionLeaseMilliseconds: UInt64 = 2_000
        ) {
            precondition(maximumPendingRequests > 0)
            precondition(maximumRequestsPerSessionWindow > 0)
            precondition(requestWindowMilliseconds > 0)
            precondition(requestLifetimeMilliseconds > 0)
            precondition(executionLeaseMilliseconds > 0)

            self.maximumPendingRequests = maximumPendingRequests
            self.maximumRequestsPerSessionWindow = maximumRequestsPerSessionWindow
            self.requestWindowMilliseconds = requestWindowMilliseconds
            self.requestLifetimeMilliseconds = requestLifetimeMilliseconds
            self.executionLeaseMilliseconds = executionLeaseMilliseconds
        }
    }

    /// Broker-owned state for safe UI requests. It coalesces identical pending
    /// requests and presents at most one globally, so agents cannot create a
    /// modal or focus-stealing request storm.
    struct ActionRequestModel: Sendable {
        private struct RequestKey: Hashable, Sendable {
            let sessionID: AgentSessionID
            let kind: ActionRequestKind
        }

        private struct SessionState: Sendable {
            var requestDates: [Date] = []
            var deniedKinds: Set<ActionRequestKind> = []
        }

        private let configuration: ActionRequestConfiguration
        private var sessions: [AgentSessionID: SessionState] = [:]
        private var pendingByID: [ActionRequestID: ActionRequest] = [:]
        private var pendingIDByKey: [RequestKey: ActionRequestID] = [:]
        private var presentationQueue: [ActionRequestID] = []
        private var presentedID: ActionRequestID?
        private var executionLeaseByID: [ActionRequestID: ActionExecutionLease] = [:]

        init(configuration: ActionRequestConfiguration = .init()) {
            self.configuration = configuration
        }

        var pendingCount: Int { pendingByID.count }
        var presentedRequestID: ActionRequestID? { presentedID }

        func contains(_ requestID: ActionRequestID) -> Bool {
            pendingByID[requestID] != nil
        }

        mutating func beginSession(_ sessionID: AgentSessionID) {
            _ = endSession(sessionID)
            sessions[sessionID] = SessionState()
        }

        @discardableResult
        mutating func endSession(
            _ sessionID: AgentSessionID
        ) -> [ActionRequestResolution] {
            sessions.removeValue(forKey: sessionID)
            let requestIDs = pendingByID.values.compactMap {
                $0.sessionID == sessionID ? $0.id : nil
            }
            return requestIDs.compactMap {
                invalidate($0, status: .expired)
            }
        }

        @discardableResult
        mutating func request(
            _ kind: ActionRequestKind,
            for sessionID: AgentSessionID,
            at date: Date = Date(),
            id: ActionRequestID = ActionRequestID()
        ) throws -> ActionRequestAdmission {
            _ = expire(at: date)
            guard var session = sessions[sessionID] else {
                throw ActionRequestError.sessionInactive
            }

            let key = RequestKey(sessionID: sessionID, kind: kind)
            if let requestID = pendingIDByKey[key] {
                return .pending(requestID: requestID, isNew: false)
            }
            guard !session.deniedKinds.contains(kind) else {
                return .denied
            }

            let window = TimeInterval(configuration.requestWindowMilliseconds) / 1_000
            let cutoff = date.addingTimeInterval(-window)
            session.requestDates.removeAll { $0 <= cutoff }
            guard session.requestDates.count < configuration.maximumRequestsPerSessionWindow else {
                let first = session.requestDates.min() ?? date
                let retrySeconds = max(
                    0,
                    first.addingTimeInterval(window).timeIntervalSince(date)
                )
                throw ActionRequestError.rateLimited(
                    retryAfterMilliseconds: max(
                        1,
                        UInt64((retrySeconds * 1_000).rounded(.up))
                    )
                )
            }
            guard pendingByID.count < configuration.maximumPendingRequests else {
                throw ActionRequestError.overloaded
            }

            session.requestDates.append(date)
            sessions[sessionID] = session
            let expiresAt = date.addingTimeInterval(
                TimeInterval(configuration.requestLifetimeMilliseconds) / 1_000
            )
            return try insertRequest(
                kind,
                for: sessionID,
                createdAt: date,
                expiresAt: expiresAt,
                id: id
            )
        }

        /// Mirrors a broker-owned request while preserving its absolute deadline.
        /// The App process must never invent or extend this deadline.
        @discardableResult
        mutating func request(
            _ kind: ActionRequestKind,
            for sessionID: AgentSessionID,
            createdAt date: Date,
            expiresAt: Date,
            id: ActionRequestID
        ) throws -> ActionRequestAdmission {
            guard expiresAt > date else {
                throw ActionRequestError.invalidResolution
            }
            _ = expire(at: date)
            guard sessions[sessionID] != nil else {
                throw ActionRequestError.sessionInactive
            }
            let key = RequestKey(sessionID: sessionID, kind: kind)
            if let requestID = pendingIDByKey[key] {
                return .pending(requestID: requestID, isNew: false)
            }
            return try insertRequest(
                kind,
                for: sessionID,
                createdAt: date,
                expiresAt: expiresAt,
                id: id
            )
        }

        private mutating func insertRequest(
            _ kind: ActionRequestKind,
            for sessionID: AgentSessionID,
            createdAt date: Date,
            expiresAt: Date,
            id: ActionRequestID
        ) throws -> ActionRequestAdmission {
            let key = RequestKey(sessionID: sessionID, kind: kind)
            guard pendingByID[id] == nil else {
                if pendingByID[id]?.sessionID == sessionID,
                   pendingByID[id]?.kind == kind {
                    return .pending(requestID: id, isNew: false)
                }
                throw ActionRequestError.invalidResolution
            }
            let request = ActionRequest(
                id: id,
                sessionID: sessionID,
                kind: kind,
                createdAt: Timestamp(rawValue: date),
                expiresAt: Timestamp(rawValue: expiresAt)
            )
            pendingByID[id] = request
            pendingIDByKey[key] = id
            presentationQueue.append(id)
            return .pending(requestID: id, isNew: true)
        }

        /// Returns a request only when no other request is being presented.
        mutating func nextPresentation(at date: Date = Date()) -> ActionRequest? {
            _ = expire(at: date)
            guard presentedID == nil else { return nil }

            while let requestID = presentationQueue.first {
                presentationQueue.removeFirst()
                guard let request = pendingByID[requestID] else { continue }
                guard executionLeaseByID[requestID] == nil else { continue }
                presentedID = requestID
                return request
            }
            return nil
        }

        @discardableResult
        mutating func resolve(
            _ requestID: ActionRequestID,
            status: ActionRequestStatus,
            paneID: PaneID? = nil
        ) throws -> ActionRequestResolution {
            guard let request = pendingByID[requestID] else {
                throw ActionRequestError.requestNotFound
            }
            guard status == .accepted || status == .denied || status == .failed else {
                throw ActionRequestError.invalidResolution
            }
            let hasExecutionLease = executionLeaseByID[requestID] != nil
            guard status != .accepted || hasExecutionLease else {
                throw ActionRequestError.invalidResolution
            }
            guard status != .denied || !hasExecutionLease else {
                throw ActionRequestError.invalidResolution
            }
            switch request.kind {
            case .reveal:
                guard paneID == nil else {
                    throw ActionRequestError.invalidResolution
                }
            case .create:
                guard (status == .accepted) == (paneID != nil) else {
                    throw ActionRequestError.invalidResolution
                }
            }

            if status == .denied {
                sessions[request.sessionID]?.deniedKinds.insert(request.kind)
            }
            return removePending(requestID, status: status, paneID: paneID)!
        }

        mutating func beginExecution(
            _ requestID: ActionRequestID,
            at date: Date = Date()
        ) throws -> ActionExecutionLease {
            guard let request = pendingByID[requestID],
                  presentedID == requestID,
                  executionLeaseByID[requestID] == nil,
                  request.expiresAt.rawValue > date else {
                throw ActionRequestError.requestNotFound
            }
            let lease = ActionExecutionLease(
                requestID: requestID,
                expiresAt: Timestamp(rawValue: date.addingTimeInterval(
                    TimeInterval(configuration.executionLeaseMilliseconds) / 1_000
                ))
            )
            executionLeaseByID[requestID] = lease
            return lease
        }

        mutating func acceptExecutionLease(
            _ lease: ActionExecutionLease,
            at date: Date = Date()
        ) throws {
            guard pendingByID[lease.requestID] != nil,
                  presentedID == lease.requestID,
                  executionLeaseByID[lease.requestID] == nil,
                  lease.expiresAt.rawValue > date else {
                throw ActionRequestError.requestNotFound
            }
            executionLeaseByID[lease.requestID] = lease
        }

        @discardableResult
        mutating func cancel(
            _ requestID: ActionRequestID
        ) -> ActionRequestResolution? {
            removePending(requestID, status: .expired, paneID: nil)
        }

        /// Once execution has been granted, invalidation cannot claim a final
        /// outcome. Only an App completion can resolve an executing request.
        @discardableResult
        mutating func invalidate(
            _ requestID: ActionRequestID,
            status: ActionRequestStatus
        ) -> ActionRequestResolution? {
            guard status == .expired || status == .failed else { return nil }
            guard pendingByID[requestID] != nil else { return nil }
            if executionLeaseByID[requestID] != nil {
                return nil
            }
            return removePending(requestID, status: status, paneID: nil)
        }

        @discardableResult
        mutating func expire(
            at date: Date = Date()
        ) -> [ActionRequestResolution] {
            let expiredIDs: [ActionRequestID] = pendingByID.values.compactMap {
                guard executionLeaseByID[$0.id] == nil else { return nil }
                return $0.expiresAt.rawValue <= date ? $0.id : nil
            }
            return expiredIDs.compactMap {
                removePending($0, status: .expired, paneID: nil)
            }
        }

        private mutating func removePending(
            _ requestID: ActionRequestID,
            status: ActionRequestStatus,
            paneID: PaneID?
        ) -> ActionRequestResolution? {
            guard let request = pendingByID.removeValue(forKey: requestID) else {
                return nil
            }
            executionLeaseByID.removeValue(forKey: requestID)
            pendingIDByKey.removeValue(
                forKey: RequestKey(sessionID: request.sessionID, kind: request.kind)
            )
            presentationQueue.removeAll { $0 == requestID }
            if presentedID == requestID {
                presentedID = nil
            }
            return ActionRequestResolution(
                requestID: requestID,
                status: status,
                paneID: paneID
            )
        }
    }
}
