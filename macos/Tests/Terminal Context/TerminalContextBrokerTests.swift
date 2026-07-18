import Foundation
import Testing
@testable import Ghostty

struct TerminalContextBrokerTests {
    private let originPaneID = TerminalContext.PaneID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000301")!
    )
    private let sharedPaneID = TerminalContext.PaneID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000302")!
    )
    private let otherPaneID = TerminalContext.PaneID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000303")!
    )
    private let connectionID = TerminalContext.BrokerConnectionID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000304")!
    )
    private let sessionID = TerminalContext.AgentSessionID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000305")!
    )
    private let readableCommandID = TerminalContext.CommandID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000306")!
    )
    private let selfObservationCommandID = TerminalContext.CommandID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000307")!
    )
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    @Test func connectionAuthorizationIsBoundToOneLiveConnection() throws {
        var broker = TerminalContext.BrokerModel()

        let connected = try broker.connect(
            connectionID: connectionID,
            sessionID: sessionID,
            originPaneID: originPaneID,
            at: now
        )
        #expect(connected.state == .connected)
        #expect(throws: TerminalContext.BrokerError.authorizationRequired) {
            try broker.recordMetadataRead(for: connectionID, at: now)
        }

        let waiting = try broker.requestAuthorization(for: connectionID, at: now)
        #expect(waiting.state == .authorizationRequired)
        let active = try broker.authorize(connectionID, at: now)
        #expect(active.state == .active)
        try broker.recordMetadataRead(for: connectionID, at: now)

        let unrelatedConnection = TerminalContext.BrokerConnectionID()
        #expect(throws: TerminalContext.BrokerError.connectionNotFound) {
            try broker.recordMetadataRead(for: unrelatedConnection, at: now)
        }

        broker.disconnect(connectionID, at: now)
        #expect(broker.snapshot(for: connectionID) == nil)
        #expect(throws: TerminalContext.BrokerError.connectionNotFound) {
            try broker.recordMetadataRead(for: connectionID, at: now)
        }
    }

    @Test func shareRequestsCoalesceAndGrantOnlyOneSession() throws {
        var broker = try activeBroker()
        let requestID = TerminalContext.ShareRequestID()

        let first = try broker.requestShare(
            paneID: sharedPaneID,
            for: connectionID,
            requestID: requestID,
            at: now
        )
        let repeated = try broker.requestShare(
            paneID: sharedPaneID,
            for: connectionID,
            at: now
        )
        #expect(first == .pending(requestID))
        #expect(repeated == .pending(requestID))
        #expect(broker.pendingShareRequestCount == 1)

        let granted = try broker.resolveShareRequest(requestID, allow: true, at: now)
        #expect(granted.grantedPaneIDs == [sharedPaneID])
        #expect(broker.pendingShareRequestCount == 0)
        #expect(
            try broker.commandAccessScope(
                paneID: sharedPaneID,
                for: connectionID,
                at: now
            ) == .all
        )

        let secondBrokerConnection = TerminalContext.BrokerConnectionID()
        _ = try broker.connect(
            connectionID: secondBrokerConnection,
            originPaneID: otherPaneID,
            at: now
        )
        _ = try broker.requestAuthorization(for: secondBrokerConnection, at: now)
        _ = try broker.authorize(secondBrokerConnection, at: now)
        #expect(throws: TerminalContext.BrokerError.sharingRequired) {
            try broker.commandAccessScope(
                paneID: sharedPaneID,
                for: secondBrokerConnection,
                at: now
            )
        }
    }

    @Test func deniedShareCannotPromptAgainInSameSession() throws {
        var broker = try activeBroker()
        let result = try broker.requestShare(
            paneID: sharedPaneID,
            for: connectionID,
            at: now
        )
        let requestID = try #require(pendingRequestID(from: result))
        _ = try broker.resolveShareRequest(requestID, allow: false, at: now)

        #expect(throws: TerminalContext.BrokerError.requestDenied) {
            try broker.requestShare(
                paneID: sharedPaneID,
                for: connectionID,
                at: now
            )
        }
        #expect(broker.pendingShareRequestCount == 0)
    }

    @Test func inactiveSessionCannotPartiallyResolveShareRequest() throws {
        var broker = try activeBroker()
        let result = try broker.requestShare(
            paneID: sharedPaneID,
            for: connectionID,
            at: now
        )
        let requestID = try #require(pendingRequestID(from: result))

        _ = try broker.revokeSession(connectionID, at: now)
        #expect(throws: TerminalContext.BrokerError.shareRequestNotFound) {
            try broker.resolveShareRequest(requestID, allow: true, at: now)
        }
        #expect(broker.pendingShareRequestCount == 0)
        #expect(broker.snapshot(for: connectionID)?.pendingPaneIDs.isEmpty == true)
    }

    @Test func privateContextRevokesGrantAndPendingRequest() throws {
        var broker = try activeBroker()
        let grantedResult = try broker.requestShare(
            paneID: sharedPaneID,
            for: connectionID,
            at: now
        )
        let grantedRequestID = try #require(pendingRequestID(from: grantedResult))
        _ = try broker.resolveShareRequest(grantedRequestID, allow: true, at: now)

        let pendingResult = try broker.requestShare(
            paneID: otherPaneID,
            for: connectionID,
            at: now
        )
        _ = try #require(pendingRequestID(from: pendingResult))
        broker.setPrivate(true, paneID: sharedPaneID, at: now)
        broker.setPrivate(true, paneID: otherPaneID, at: now)

        let snapshot = try #require(broker.snapshot(for: connectionID))
        #expect(snapshot.grantedPaneIDs.isEmpty)
        #expect(snapshot.pendingPaneIDs.isEmpty)
        #expect(broker.pendingShareRequestCount == 0)
        #expect(throws: TerminalContext.BrokerError.privateContext) {
            try broker.commandAccessScope(
                paneID: sharedPaneID,
                for: connectionID,
                at: now
            )
        }
        #expect(throws: TerminalContext.BrokerError.privateContext) {
            try broker.requestShare(
                paneID: otherPaneID,
                for: connectionID,
                at: now
            )
        }
    }

    @Test func privateOriginRevokesEntireSession() throws {
        var broker = try activeBroker(readableCommandIDs: [readableCommandID])
        let pending = try broker.requestShare(
            paneID: sharedPaneID,
            for: connectionID,
            at: now
        )
        _ = try #require(pendingRequestID(from: pending))

        broker.setPrivate(true, paneID: originPaneID, at: now)

        let snapshot = try #require(broker.snapshot(for: connectionID))
        #expect(snapshot.state == .revoked)
        #expect(snapshot.grantedPaneIDs.isEmpty)
        #expect(snapshot.pendingPaneIDs.isEmpty)
        #expect(broker.pendingShareRequestCount == 0)
        #expect(throws: TerminalContext.BrokerError.sessionInactive(.revoked)) {
            try broker.recordMetadataRead(for: connectionID, at: now)
        }
    }

    @Test func originScopeExcludesActiveAgentCommand() throws {
        var broker = try activeBroker(
            readableCommandIDs: [readableCommandID],
            selfObservationCommandID: selfObservationCommandID
        )

        #expect(
            try broker.commandAccessScope(
                paneID: originPaneID,
                for: connectionID,
                at: now
            ) == .only([readableCommandID])
        )
        try broker.authorizeCommandRead(
            paneID: originPaneID,
            commandID: readableCommandID,
            for: connectionID,
            at: now
        )
        #expect(throws: TerminalContext.BrokerError.selfObservationDenied) {
            try broker.authorizeCommandRead(
                paneID: originPaneID,
                commandID: selfObservationCommandID,
                for: connectionID,
                at: now
            )
        }
        #expect(throws: TerminalContext.BrokerError.sharingRequired) {
            try broker.authorizeCommandRead(
                paneID: originPaneID,
                commandID: TerminalContext.CommandID(),
                for: connectionID,
                at: now
            )
        }
    }

    @Test func requestRateLimitReturnsRetryWithoutCreatingMoreState() throws {
        let configuration = TerminalContext.BrokerConfiguration(
            maximumSessions: 2,
            maximumPendingShareRequests: 4,
            maximumRequestsPerWindow: 2,
            requestWindowMilliseconds: 1_000,
            maximumAuditRecords: 32,
            maximumOriginCommandIDs: 10
        )
        var broker = try activeBroker(configuration: configuration)

        try broker.recordMetadataRead(for: connectionID, at: now)
        try broker.recordMetadataRead(
            for: connectionID,
            at: now.addingTimeInterval(0.1)
        )
        #expect(
            throws: TerminalContext.BrokerError.rateLimited(
                retryAfterMilliseconds: 800
            )
        ) {
            try broker.recordMetadataRead(
                for: connectionID,
                at: now.addingTimeInterval(0.2)
            )
        }

        try broker.recordMetadataRead(
            for: connectionID,
            at: now.addingTimeInterval(1.1)
        )
    }

    @Test func sessionAndPendingRequestOverloadAreBounded() throws {
        let configuration = TerminalContext.BrokerConfiguration(
            maximumSessions: 1,
            maximumPendingShareRequests: 1,
            maximumRequestsPerWindow: 10,
            requestWindowMilliseconds: 1_000,
            maximumAuditRecords: 32,
            maximumOriginCommandIDs: 10
        )
        var broker = try activeBroker(configuration: configuration)

        #expect(throws: TerminalContext.BrokerError.overloaded) {
            try broker.connect(originPaneID: otherPaneID, at: now)
        }
        _ = try broker.requestShare(
            paneID: sharedPaneID,
            for: connectionID,
            at: now
        )
        #expect(throws: TerminalContext.BrokerError.overloaded) {
            try broker.requestShare(
                paneID: otherPaneID,
                for: connectionID,
                at: now
            )
        }
        #expect(broker.pendingShareRequestCount == 1)
    }

    @Test func closingOriginRevokesSessionAndClosingSharedPaneDropsGrant() throws {
        var broker = try activeBroker()
        let result = try broker.requestShare(
            paneID: sharedPaneID,
            for: connectionID,
            at: now
        )
        let requestID = try #require(pendingRequestID(from: result))
        _ = try broker.resolveShareRequest(requestID, allow: true, at: now)

        broker.removePane(sharedPaneID, at: now)
        #expect(broker.snapshot(for: connectionID)?.grantedPaneIDs.isEmpty == true)

        broker.removePane(originPaneID, at: now)
        #expect(broker.snapshot(for: connectionID)?.state == .revoked)
        #expect(throws: TerminalContext.BrokerError.sessionInactive(.revoked)) {
            try broker.recordMetadataRead(for: connectionID, at: now)
        }
    }

    @Test func auditIsBoundedAndContainsOnlyMetadataFields() throws {
        let configuration = TerminalContext.BrokerConfiguration(
            maximumSessions: 2,
            maximumPendingShareRequests: 2,
            maximumRequestsPerWindow: 10,
            requestWindowMilliseconds: 1_000,
            maximumAuditRecords: 3,
            maximumOriginCommandIDs: 10
        )
        var broker = try activeBroker(configuration: configuration)
        try broker.recordMetadataRead(for: connectionID, at: now)
        try broker.recordMetadataRead(for: connectionID, at: now)
        try broker.recordMetadataRead(for: connectionID, at: now)

        #expect(broker.auditRecords.count == 3)
        #expect(broker.auditRecords.allSatisfy { $0.sessionID == sessionID })
        #expect(broker.auditRecords.allSatisfy { $0.kind == .metadataRead })
    }

    private func activeBroker(
        configuration: TerminalContext.BrokerConfiguration = .init(),
        readableCommandIDs: Set<TerminalContext.CommandID> = [],
        selfObservationCommandID: TerminalContext.CommandID? = nil
    ) throws -> TerminalContext.BrokerModel {
        var broker = TerminalContext.BrokerModel(configuration: configuration)
        _ = try broker.connect(
            connectionID: connectionID,
            sessionID: sessionID,
            originPaneID: originPaneID,
            originReadableCommandIDs: readableCommandIDs,
            selfObservationCommandID: selfObservationCommandID,
            at: now
        )
        _ = try broker.requestAuthorization(for: connectionID, at: now)
        _ = try broker.authorize(connectionID, at: now)
        return broker
    }

    private func pendingRequestID(
        from result: TerminalContext.ShareRequestResult
    ) -> TerminalContext.ShareRequestID? {
        guard case .pending(let requestID) = result else { return nil }
        return requestID
    }
}
