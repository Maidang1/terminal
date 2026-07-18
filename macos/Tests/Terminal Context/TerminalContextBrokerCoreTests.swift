#if os(macOS)

import Foundation
import Testing
@testable import Ghostty

struct TerminalContextBrokerCoreTests {
    @Test func authorizationGatesTypedListAndReadOperations() throws {
        let fixture = try Fixture()

        #expect(isSuccessfulHello(fixture.hello()))
        let prompt = try #require(fixture.provider.authorizationPrompts.first)
        #expect(prompt.originPaneID == fixture.originPaneID)

        #expect(failureCode(fixture.listSurfaces()) == .authorizationRequired)
        #expect(
            fixture.provider.commandSummaryCallCount(for: fixture.originPaneID) == 1
        )

        try fixture.core.resolveAuthorization(
            agentSessionID: prompt.agentSessionID,
            allow: true
        )

        let surfaces = try #require(listSurfacesResult(fixture.listSurfaces()))
        #expect(surfaces.originPaneID == fixture.originPaneID)
        #expect(
            surfaces.panes.first { $0.id == fixture.originPaneID }?.sharing == .origin
        )
        #expect(
            surfaces.panes.first { $0.id == fixture.otherPaneID }?.sharing == .notShared
        )

        let commands = try #require(listCommandsResult(
            fixture.listCommands(paneID: fixture.originPaneID)
        ))
        #expect(commands.commands.map(\.id) == [fixture.originCommandID])

        let content = try #require(readCommandResult(
            fixture.readCommand(
                paneID: fixture.originPaneID,
                commandID: fixture.originCommandID
            )
        ))
        #expect(content.text == "origin output\n")
        #expect(
            fixture.provider.commandContentCallCount(for: fixture.originCommandID) == 1
        )
    }

    @Test func sharePromptIsCoalescedAndGrantUnlocksProviderReads() throws {
        let fixture = try Fixture()
        #expect(isSuccessfulHello(fixture.hello()))
        try fixture.authorize()

        for _ in 0..<2 {
            #expect(
                failureCode(fixture.listCommands(paneID: fixture.otherPaneID)) ==
                    .sharingRequired
            )
        }
        #expect(fixture.provider.sharePrompts.count == 1)
        #expect(
            fixture.provider.commandSummaryCallCount(for: fixture.otherPaneID) == 0
        )

        let prompt = try #require(fixture.provider.sharePrompts.first)
        #expect(prompt.paneID == fixture.otherPaneID)
        try fixture.core.resolveShare(requestID: prompt.requestID, allow: true)

        let commands = try #require(listCommandsResult(
            fixture.listCommands(paneID: fixture.otherPaneID)
        ))
        #expect(commands.commands.map(\.id) == [fixture.otherCommandID])

        let content = try #require(readCommandResult(
            fixture.readCommand(
                paneID: fixture.otherPaneID,
                commandID: fixture.otherCommandID
            )
        ))
        #expect(content.text == "shared output\n")
    }

    @Test func privatePaneFailsBeforeAnyProviderContentRead() throws {
        let fixture = try Fixture()
        #expect(isSuccessfulHello(fixture.hello()))
        try fixture.authorize()
        fixture.provider.setPrivate(fixture.otherPaneID)

        #expect(
            failureCode(fixture.listCommands(paneID: fixture.otherPaneID)) ==
                .privateContext
        )
        #expect(
            failureCode(fixture.readCommand(
                paneID: fixture.otherPaneID,
                commandID: fixture.otherCommandID
            )) == .privateContext
        )
        #expect(
            fixture.provider.commandSummaryCallCount(for: fixture.otherPaneID) == 0
        )
        #expect(
            fixture.provider.commandContentCallCount(for: fixture.otherCommandID) == 0
        )
        #expect(fixture.provider.sharePrompts.isEmpty)
    }

    @Test func disconnectImmediatelyRevokesConnectionOwnedAuthority() throws {
        let fixture = try Fixture()
        #expect(isSuccessfulHello(fixture.hello()))
        let prompt = try #require(fixture.provider.authorizationPrompts.first)
        try fixture.core.resolveAuthorization(
            agentSessionID: prompt.agentSessionID,
            allow: true
        )
        #expect(fixture.core.sessionCount == 1)
        fixture.provider.setSessionEndedAuthorityProbe { [weak core = fixture.core] in
            core?.sessionCount
        }

        fixture.core.disconnected(fixture.connection)

        #expect(fixture.core.sessionCount == 0)
        let ended = try #require(fixture.provider.endedSessions.first)
        #expect(ended.agentSessionID == prompt.agentSessionID)
        #expect(ended.authorityCount == 0)
        #expect(failureCode(fixture.listSurfaces()) == .unauthorizedClient)
        #expect(throws: TerminalContextBrokerCoreError.agentSessionNotFound) {
            try fixture.core.resolveAuthorization(
                agentSessionID: prompt.agentSessionID,
                allow: true
            )
        }
        #expect(fixture.core.auditRecords.last?.kind == .disconnected)
    }

    @Test func rejectionAndOriginRevocationEndSessionExactlyOnce() throws {
        let rejected = try Fixture()
        #expect(isSuccessfulHello(rejected.hello()))
        let rejectedPrompt = try #require(
            rejected.provider.authorizationPrompts.first
        )
        rejected.provider.setSessionEndedAuthorityProbe {
            [weak core = rejected.core] in core?.sessionCount
        }
        try rejected.core.resolveAuthorization(
            agentSessionID: rejectedPrompt.agentSessionID,
            allow: false
        )
        let rejectedEnd = try #require(rejected.provider.endedSessions.first)
        #expect(rejectedEnd.agentSessionID == rejectedPrompt.agentSessionID)
        #expect(rejectedEnd.authorityCount == 0)
        #expect(rejected.core.sessionCount == 0)
        #expect(failureCode(rejected.listSurfaces()) == .unauthorizedClient)
        rejected.core.disconnected(rejected.connection)
        #expect(rejected.provider.endedSessions.count == 1)

        let revoked = try Fixture()
        #expect(isSuccessfulHello(revoked.hello()))
        let revokedPrompt = try #require(revoked.provider.authorizationPrompts.first)
        try revoked.authorize()
        revoked.provider.setSessionEndedAuthorityProbe {
            [weak core = revoked.core] in core?.sessionCount
        }
        revoked.provider.setPrivate(revoked.originPaneID)
        #expect(failureCode(revoked.listSurfaces()) == .unauthorizedClient)
        let revokedEnd = try #require(revoked.provider.endedSessions.first)
        #expect(revokedEnd.agentSessionID == revokedPrompt.agentSessionID)
        #expect(revokedEnd.authorityCount == 0)
        #expect(revoked.core.sessionCount == 0)
        revoked.core.disconnected(revoked.connection)
        #expect(revoked.provider.endedSessions.count == 1)
    }

    @Test func providerPayloadLimitsFailClosed() throws {
        let oversizedContext = try Fixture()
        #expect(isSuccessfulHello(oversizedContext.hello()))
        try oversizedContext.authorize()
        oversizedContext.provider.setOriginTitle(
            String(
                repeating: "x",
                count: TerminalContextXPCProviderPayload.maximumContextBytes
            )
        )
        #expect(failureCode(oversizedContext.listSurfaces()) == .overloaded)

        let oversizedCommands = try Fixture()
        #expect(isSuccessfulHello(oversizedCommands.hello()))
        try oversizedCommands.authorize()
        oversizedCommands.provider.setCommands(
            oversizedCommands.makeCommands(
                paneID: oversizedCommands.originPaneID,
                count: TerminalContextXPCProviderPayload.maximumCommands,
                commandTextBytes: 8 * 1024
            ),
            for: oversizedCommands.originPaneID
        )
        #expect(
            failureCode(oversizedCommands.listCommands(
                paneID: oversizedCommands.originPaneID
            )) == .overloaded
        )

        let encodedBytes = TerminalContextXPCProviderPayload.maximumContextBytes + 1
        #expect(
            throws: TerminalContextXPCProviderError.payloadTooLarge(
                actualBytes: encodedBytes,
                maximumBytes: TerminalContextXPCProviderPayload.maximumContextBytes
            )
        ) {
            try TerminalContextXPCProviderPayload.decode(
                TerminalContextXPCContextSnapshot.self,
                from: Data(repeating: 0, count: encodedBytes),
                maximumBytes: TerminalContextXPCProviderPayload.maximumContextBytes
            )
        }
    }

    @Test func waitReturnsTypedChangeAndSuccessfulTimeout() throws {
        let fixture = try Fixture()
        #expect(isSuccessfulHello(fixture.hello()))
        try fixture.authorize()

        let timeout = try #require(waitResult(fixture.waitForChange(
            after: .init(rawValue: 1),
            timeoutMilliseconds: 0
        )))
        #expect(timeout.revision == .init(rawValue: 1))
        #expect(!timeout.changed)
        #expect(timeout.timedOut)

        fixture.provider.setWaitResult(TerminalContext.WaitResult(
            revision: .init(rawValue: 2),
            changed: true,
            timedOut: false,
            changes: TerminalContext.ChangeSummary(
                topologyChanged: false,
                commandPaneIDs: [fixture.originPaneID],
                contentPaneIDs: [],
                metadataPaneIDs: [],
                privacyPaneIDs: [],
                truncatedBefore: false,
                truncatedPaneIDs: false
            )
        ))
        let changed = try #require(waitResult(fixture.waitForChange(
            after: .init(rawValue: 1),
            timeoutMilliseconds: 60_000
        )))
        #expect(changed.revision == .init(rawValue: 2))
        #expect(changed.changed)
        #expect(!changed.timedOut)
        #expect(changed.changes.commandPaneIDs == [fixture.originPaneID])
        #expect(fixture.provider.waitTimeouts == [0, 60_000])
    }

    @Test func waitValidationFailsClosedBeforeOrAfterProvider() throws {
        let fixture = try Fixture()
        #expect(isSuccessfulHello(fixture.hello()))
        try fixture.authorize()

        #expect(
            failureCode(fixture.waitForChange(
                after: .init(rawValue: 1),
                timeoutMilliseconds: 60_001
            )) == .invalidTimeout
        )
        #expect(fixture.provider.waitCallCount == 0)

        fixture.provider.setWaitError(.futureRevision)
        #expect(
            failureCode(fixture.waitForChange(
                after: .init(rawValue: 9),
                timeoutMilliseconds: 0
            )) == .invalidRevision
        )

        fixture.provider.setWaitResult(TerminalContext.WaitResult(
            revision: .init(rawValue: 2),
            changed: true,
            timedOut: false,
            changes: TerminalContext.ChangeSummary(
                topologyChanged: false,
                commandPaneIDs: (0...TerminalContextXPCProviderPayload
                    .maximumChangePaneIDs).map { _ in TerminalContext.PaneID() },
                contentPaneIDs: [],
                metadataPaneIDs: [],
                privacyPaneIDs: [],
                truncatedBefore: false,
                truncatedPaneIDs: true
            )
        ))
        #expect(
            failureCode(fixture.waitForChange(
                after: .init(rawValue: 1),
                timeoutMilliseconds: 0
            )) == .unavailable
        )
    }

    @Test func disconnectCancelsPendingProviderWait() throws {
        let fixture = try Fixture()
        #expect(isSuccessfulHello(fixture.hello()))
        try fixture.authorize()
        fixture.provider.blockWaitsUntilCancelled()
        let response = LockedResponse()

        DispatchQueue.global().async {
            response.complete(fixture.waitForChange(
                after: .init(rawValue: 1),
                timeoutMilliseconds: 60_000
            ))
        }
        #expect(fixture.provider.waitStarted.wait(timeout: .now() + 1) == .success)

        fixture.core.disconnected(fixture.connection)

        let cancelled = try #require(response.wait(timeout: 1))
        #expect(failureCode(cancelled) == .unauthorizedClient)
        #expect(fixture.provider.waitCancellationCount == 1)
        #expect(fixture.core.sessionCount == 0)
    }

    @Test func cancellationBeforePendingRequestAdmissionIsSticky() throws {
        let waitFixture = try Fixture()
        #expect(isSuccessfulHello(waitFixture.hello()))
        try waitFixture.authorize()

        waitFixture.core.cancelPendingRequest(waitFixture.connection)

        #expect(failureCode(waitFixture.waitForChange(
            after: .init(rawValue: 1),
            timeoutMilliseconds: 60_000
        )) == .unavailable)
        #expect(waitFixture.provider.waitCallCount == 0)

        let actionFixture = try Fixture()
        #expect(isSuccessfulHello(actionFixture.hello()))
        try actionFixture.authorize()

        actionFixture.core.cancelPendingRequest(actionFixture.connection)

        #expect(
            failureCode(actionFixture.revealSurface(
                paneID: actionFixture.originPaneID
            )) == .unavailable
        )
        #expect(actionFixture.core.pendingActionCount == 0)
        #expect(actionFixture.provider.revealPrompts.isEmpty)
    }

    @Test func appOfferedAttachmentsArePrivateBoundedAndConsumedOnce() throws {
        let fixture = try Fixture()
        #expect(isSuccessfulHello(fixture.hello()))
        let agentSessionID = try #require(
            fixture.provider.authorizationPrompts.first?.agentSessionID
        )
        #expect(throws: TerminalContext.BrokerError.self) {
            try fixture.core.offerAttachment(
                agentSessionID: agentSessionID,
                sourcePaneID: fixture.originPaneID,
                kind: .selection,
                text: "before authorization"
            )
        }
        try fixture.authorize()

        let offered = try fixture.core.offerAttachment(
            agentSessionID: agentSessionID,
            sourcePaneID: fixture.originPaneID,
            kind: .selection,
            text: "line one\r\nline two"
        )
        #expect(offered.text == "line one\nline two")
        #expect(offered.trust == .untrustedTerminalOutput)

        let first = try #require(listAttachmentsResult(fixture.listAttachments()))
        #expect(first.attachments == [offered])
        let second = try #require(listAttachmentsResult(fixture.listAttachments()))
        #expect(second.attachments.isEmpty)

        fixture.provider.setPrivate(fixture.otherPaneID)
        #expect(throws: TerminalContext.BrokerError.privateContext) {
            try fixture.core.offerAttachment(
                agentSessionID: agentSessionID,
                sourcePaneID: fixture.otherPaneID,
                kind: .visibleScreen,
                text: "private"
            )
        }
        #expect(throws: TerminalContext.AttachmentStoreError.textTooLarge(
            actualBytes: TerminalContext.AttachmentStore.maximumAttachmentBytes + 1,
            maximumBytes: TerminalContext.AttachmentStore.maximumAttachmentBytes
        )) {
            try fixture.core.offerAttachment(
                agentSessionID: agentSessionID,
                sourcePaneID: fixture.originPaneID,
                kind: .selection,
                text: String(
                    repeating: "x",
                    count: TerminalContext.AttachmentStore.maximumAttachmentBytes + 1
                )
            )
        }

        fixture.core.disconnected(fixture.connection)
        #expect(throws: TerminalContextBrokerCoreError.agentSessionNotFound) {
            try fixture.core.offerAttachment(
                agentSessionID: agentSessionID,
                sourcePaneID: fixture.originPaneID,
                kind: .selection,
                text: "stale"
            )
        }
    }

    @Test func actionsRequireAuthorizationAndVisibleNonPrivateSource() throws {
        let fixture = try Fixture()
        #expect(isSuccessfulHello(fixture.hello()))
        #expect(
            failureCode(fixture.revealSurface(paneID: fixture.originPaneID)) ==
                .authorizationRequired
        )
        try fixture.authorize()

        let missingPaneID = TerminalContext.PaneID()
        #expect(
            failureCode(fixture.revealSurface(paneID: missingPaneID)) ==
                .surfaceNotFound
        )

        fixture.provider.setPrivate(fixture.otherPaneID)
        #expect(
            failureCode(fixture.createSurface(
                sourcePaneID: fixture.otherPaneID,
                placement: .tab
            )) == .privateContext
        )
        #expect(fixture.provider.revealPrompts.isEmpty)
        #expect(fixture.provider.createPrompts.isEmpty)
    }

    @Test func actionsCoalesceSerializeAndValidateTypedCompletion() throws {
        let fixture = try Fixture()
        #expect(isSuccessfulHello(fixture.hello()))
        try fixture.authorize()

        let firstRevealResponse = LockedResponse()
        let secondRevealResponse = LockedResponse()
        DispatchQueue.global().async {
            firstRevealResponse.complete(
                fixture.revealSurface(paneID: fixture.otherPaneID)
            )
        }
        waitUntil { fixture.provider.revealPrompts.count == 1 }
        DispatchQueue.global().async {
            secondRevealResponse.complete(
                fixture.revealSurface(paneID: fixture.otherPaneID)
            )
        }
        let reveal = try #require(fixture.provider.revealPrompts.first)
        #expect(fixture.provider.revealPrompts.count == 1)

        let createResponse = LockedResponse()
        DispatchQueue.global().async {
            createResponse.complete(fixture.createSurface(
                sourcePaneID: fixture.originPaneID,
                placement: .splitVertical
            ))
        }
        waitUntil { fixture.core.pendingActionCount == 2 }
        #expect(fixture.provider.createPrompts.isEmpty)
        #expect(fixture.core.pendingActionCount == 2)

        #expect(throws: TerminalContext.ActionRequestError.invalidResolution) {
            try fixture.core.resolveAction(
                requestID: reveal.requestID,
                status: .accepted,
                createdPaneID: TerminalContext.PaneID()
            )
        }
        _ = try fixture.core.beginActionExecution(requestID: reveal.requestID)
        try fixture.core.resolveAction(
            requestID: reveal.requestID,
            status: .accepted,
            createdPaneID: nil
        )
        #expect(revealStatus(try #require(firstRevealResponse.wait(timeout: 1))) == .accepted)
        #expect(revealStatus(try #require(secondRevealResponse.wait(timeout: 1))) == .accepted)
        #expect(
            fixture.core.actionResolution(for: reveal.requestID) == .init(
                requestID: reveal.requestID,
                status: .accepted,
                paneID: nil
            )
        )

        let create = try #require(fixture.provider.createPrompts.first)
        #expect(create.sourcePaneID == fixture.originPaneID)
        #expect(create.placement == .splitVertical)
        _ = try fixture.core.beginActionExecution(requestID: create.requestID)
        #expect(throws: TerminalContext.ActionRequestError.invalidResolution) {
            try fixture.core.resolveAction(
                requestID: create.requestID,
                status: .accepted,
                createdPaneID: nil
            )
        }
        let createdPaneID = TerminalContext.PaneID()
        try fixture.core.resolveAction(
            requestID: create.requestID,
            status: .accepted,
            createdPaneID: createdPaneID
        )
        #expect(
            createResult(try #require(createResponse.wait(timeout: 1))) == .init(
                status: .accepted,
                paneID: createdPaneID
            )
        )
        #expect(
            fixture.core.actionResolution(for: create.requestID)?.paneID ==
                createdPaneID
        )
        #expect(fixture.core.pendingActionCount == 0)
    }

    @Test func deniedActionsAreSuppressedForTheSession() throws {
        let fixture = try Fixture()
        #expect(isSuccessfulHello(fixture.hello()))
        try fixture.authorize()

        let response = LockedResponse()
        DispatchQueue.global().async {
            response.complete(fixture.revealSurface(paneID: fixture.otherPaneID))
        }
        waitUntil { fixture.provider.revealPrompts.count == 1 }
        let request = try #require(fixture.provider.revealPrompts.first)
        try fixture.core.resolveAction(
            requestID: request.requestID,
            status: .denied,
            createdPaneID: nil
        )
        #expect(revealStatus(try #require(response.wait(timeout: 1))) == .denied)
        #expect(
            revealStatus(fixture.revealSurface(paneID: fixture.otherPaneID)) ==
                .denied
        )
        #expect(fixture.provider.revealPrompts.count == 1)
    }

    @Test func actionsAreGloballySerializedAcrossAgentSessions() throws {
        let fixture = try Fixture()
        #expect(isSuccessfulHello(fixture.hello()))
        try fixture.authorize()

        let secondConnection = TerminalContextBrokerServiceConnectionContext(
            id: TerminalContext.BrokerConnectionID(),
            appInstanceID: fixture.appInstanceID,
            peer: .init(
                processID: 9_002,
                processIDVersion: 1,
                processIdentity: .init(
                    processID: 9_002,
                    startSeconds: 1_700_000_001,
                    startMicroseconds: 123_457
                ),
                originPaneID: fixture.otherPaneID
            )
        )
        #expect(isSuccessfulHello(fixture.core.response(
            to: .hello(
                id: .integer(20),
                params: .init(
                    protocolVersion: .current,
                    features: [.terminalContext, .revealSurface, .createSurface],
                    originPaneID: fixture.otherPaneID
                )
            ),
            on: secondConnection
        )))
        let secondSessionID = try #require(
            fixture.provider.authorizationPrompts.last?.agentSessionID
        )
        try fixture.core.resolveAuthorization(
            agentSessionID: secondSessionID,
            allow: true
        )

        let firstResponse = LockedResponse()
        DispatchQueue.global().async {
            firstResponse.complete(
                fixture.revealSurface(paneID: fixture.originPaneID)
            )
        }
        waitUntil { fixture.provider.revealPrompts.count == 1 }
        let reveal = try #require(fixture.provider.revealPrompts.first)

        let secondResponse = LockedResponse()
        DispatchQueue.global().async {
            secondResponse.complete(fixture.core.response(
                to: .createSurface(
                    id: .integer(21),
                    params: .init(
                        sourcePaneID: fixture.otherPaneID,
                        placement: .splitHorizontal
                    )
                ),
                on: secondConnection
            ))
        }
        waitUntil { fixture.core.pendingActionCount == 2 }
        #expect(fixture.provider.createPrompts.isEmpty)

        _ = try fixture.core.beginActionExecution(requestID: reveal.requestID)
        try fixture.core.resolveAction(
            requestID: reveal.requestID,
            status: .accepted,
            createdPaneID: nil
        )
        #expect(revealStatus(try #require(firstResponse.wait(timeout: 1))) == .accepted)
        waitUntil { fixture.provider.createPrompts.count == 1 }
        let create = try #require(fixture.provider.createPrompts.first)
        #expect(create.agentSessionID == secondSessionID)
        try fixture.core.resolveAction(
            requestID: create.requestID,
            status: .denied,
            createdPaneID: nil
        )
        #expect(createResult(try #require(secondResponse.wait(timeout: 1)))?.status == .denied)
        fixture.core.disconnected(secondConnection)
    }

    @Test func brokerExpiresActionsWithoutFurtherTransportActivity() throws {
        let fixture = try Fixture(actionConfiguration: .init(
            maximumPendingRequests: 2,
            maximumRequestsPerSessionWindow: 2,
            requestWindowMilliseconds: 1_000,
            requestLifetimeMilliseconds: 20
        ))
        #expect(isSuccessfulHello(fixture.hello()))
        try fixture.authorize()

        #expect(
            revealStatus(fixture.revealSurface(paneID: fixture.originPaneID)) ==
                .expired
        )
        let requestID = try #require(fixture.provider.revealPrompts.first?.requestID)
        waitUntil { fixture.provider.cancelledActionRequestIDs.contains(requestID) }
        #expect(
            fixture.core.actionResolution(for: requestID)?.status == .expired
        )
        #expect(fixture.core.pendingActionCount == 0)
    }

    @Test func acceptedCompletionWinsAfterExecutionLeaseDeadline() throws {
        let fixture = try Fixture(actionConfiguration: .init(
            requestLifetimeMilliseconds: 500,
            executionLeaseMilliseconds: 30
        ))
        #expect(isSuccessfulHello(fixture.hello()))
        try fixture.authorize()

        let response = LockedResponse()
        DispatchQueue.global().async {
            response.complete(fixture.revealSurface(paneID: fixture.originPaneID))
        }
        waitUntil { fixture.provider.revealPrompts.count == 1 }
        let prompt = try #require(fixture.provider.revealPrompts.first)
        let lease = try fixture.core.beginActionExecution(requestID: prompt.requestID)
        Thread.sleep(forTimeInterval: 0.06)
        #expect(lease.expiresAt.rawValue < Date())
        if case .some = response.wait(timeout: 0) {
            Issue.record("the action completed without an App completion")
        }
        try fixture.core.resolveAction(
            requestID: prompt.requestID,
            status: .accepted,
            createdPaneID: nil
        )
        #expect(revealStatus(try #require(response.wait(timeout: 1))) == .accepted)
        #expect(!fixture.provider.cancelledActionRequestIDs.contains(prompt.requestID))
    }

    @Test func executingRequestReturnsPendingWithoutInventingFinalOutcome() throws {
        let fixture = try Fixture(actionConfiguration: .init(
            requestLifetimeMilliseconds: 60,
            executionLeaseMilliseconds: 20
        ))
        #expect(isSuccessfulHello(fixture.hello()))
        try fixture.authorize()

        let response = LockedResponse()
        DispatchQueue.global().async {
            response.complete(fixture.revealSurface(paneID: fixture.originPaneID))
        }
        waitUntil { fixture.provider.revealPrompts.count == 1 }
        let prompt = try #require(fixture.provider.revealPrompts.first)
        _ = try fixture.core.beginActionExecution(requestID: prompt.requestID)

        #expect(revealStatus(try #require(response.wait(timeout: 1))) == .pending)
        #expect(fixture.core.actionResolution(for: prompt.requestID) == nil)
        #expect(fixture.core.pendingActionCount == 1)
        #expect(!fixture.provider.cancelledActionRequestIDs.contains(prompt.requestID))
    }

    @Test func disconnectAfterLeaseGrantDoesNotPublishCancelBeforeMutation() throws {
        let fixture = try Fixture(actionConfiguration: .init(
            requestLifetimeMilliseconds: 500,
            executionLeaseMilliseconds: 500
        ))
        #expect(isSuccessfulHello(fixture.hello()))
        try fixture.authorize()
        let response = LockedResponse()
        DispatchQueue.global().async {
            response.complete(fixture.revealSurface(paneID: fixture.originPaneID))
        }
        waitUntil { fixture.provider.revealPrompts.count == 1 }
        let prompt = try #require(fixture.provider.revealPrompts.first)
        _ = try fixture.core.beginActionExecution(requestID: prompt.requestID)

        fixture.core.disconnected(fixture.connection)
        Thread.sleep(forTimeInterval: 0.02)
        #expect(!fixture.provider.cancelledActionRequestIDs.contains(prompt.requestID))
        try fixture.core.resolveAction(
            requestID: prompt.requestID,
            status: .accepted,
            createdPaneID: nil
        )
        #expect(revealStatus(try #require(response.wait(timeout: 1))) == .accepted)
    }

    @Test func privateTransitionFailsPendingActionAndAdvancesQueue() throws {
        let fixture = try Fixture()
        #expect(isSuccessfulHello(fixture.hello()))
        try fixture.authorize()

        let revealResponse = LockedResponse()
        DispatchQueue.global().async {
            revealResponse.complete(fixture.revealSurface(paneID: fixture.otherPaneID))
        }
        waitUntil { fixture.provider.revealPrompts.count == 1 }
        let revealID = try #require(fixture.provider.revealPrompts.first?.requestID)
        let createResponse = LockedResponse()
        DispatchQueue.global().async {
            createResponse.complete(fixture.createSurface(
                sourcePaneID: fixture.originPaneID,
                placement: .tab
            ))
        }
        waitUntil { fixture.core.pendingActionCount == 2 }

        fixture.provider.setPrivate(fixture.otherPaneID)
        #expect(listSurfacesResult(fixture.listSurfaces()) != nil)
        #expect(revealStatus(try #require(revealResponse.wait(timeout: 1))) == .failed)
        waitUntil { fixture.provider.createPrompts.count == 1 }
        #expect(fixture.core.actionResolution(for: revealID)?.status == .failed)
        waitUntil { fixture.provider.cancelledActionRequestIDs.contains(revealID) }
        #expect(fixture.provider.createPrompts.count == 1)
        let createID = try #require(fixture.provider.createPrompts.first?.requestID)
        try fixture.core.resolveAction(
            requestID: createID,
            status: .denied,
            createdPaneID: nil
        )
        #expect(createResult(try #require(createResponse.wait(timeout: 1)))?.status == .denied)
    }

    private func waitUntil(
        timeout: TimeInterval = 1,
        _ predicate: () -> Bool
    ) {
        let deadline = Date().addingTimeInterval(timeout)
        while !predicate(), Date() < deadline {
            Thread.sleep(forTimeInterval: 0.005)
        }
    }

    private func isSuccessfulHello(
        _ response: TerminalContextBrokerServiceResponse
    ) -> Bool {
        guard case .success(.hello) = response else { return false }
        return true
    }

    private func failureCode(
        _ response: TerminalContextBrokerServiceResponse
    ) -> TerminalContext.BrokerProtocolErrorCode? {
        guard case .failure(let code, _, _) = response else { return nil }
        return code
    }

    private func listSurfacesResult(
        _ response: TerminalContextBrokerServiceResponse
    ) -> TerminalContext.ListSurfacesResult? {
        guard case .success(.listSurfaces(let result)) = response else { return nil }
        return result
    }

    private func listCommandsResult(
        _ response: TerminalContextBrokerServiceResponse
    ) -> TerminalContext.ListCommandsResult? {
        guard case .success(.listCommands(let result)) = response else { return nil }
        return result
    }

    private func readCommandResult(
        _ response: TerminalContextBrokerServiceResponse
    ) -> TerminalContext.CommandContentSnapshot? {
        guard case .success(.readCommand(let result)) = response else { return nil }
        return result
    }

    private func waitResult(
        _ response: TerminalContextBrokerServiceResponse
    ) -> TerminalContext.WaitResult? {
        guard case .success(.waitForChange(let result)) = response else { return nil }
        return result
    }

    private func listAttachmentsResult(
        _ response: TerminalContextBrokerServiceResponse
    ) -> TerminalContext.ListAttachmentsResult? {
        guard case .success(.listAttachments(let result)) = response else { return nil }
        return result
    }

    private func revealStatus(
        _ response: TerminalContextBrokerServiceResponse
    ) -> TerminalContext.ActionRequestStatus? {
        guard case .success(.revealSurface(let result)) = response else { return nil }
        return result.status
    }

    private func createResult(
        _ response: TerminalContextBrokerServiceResponse
    ) -> TerminalContext.CreateSurfaceResult? {
        guard case .success(.createSurface(let result)) = response else { return nil }
        return result
    }
}

private final class LockedResponse: @unchecked Sendable {
    private let lock = NSLock()
    private let completed = DispatchSemaphore(value: 0)
    private var response: TerminalContextBrokerServiceResponse?

    func complete(_ response: TerminalContextBrokerServiceResponse) {
        lock.lock()
        self.response = response
        lock.unlock()
        completed.signal()
    }

    func wait(timeout: Int) -> TerminalContextBrokerServiceResponse? {
        guard completed.wait(timeout: .now() + .seconds(timeout)) == .success else {
            return nil
        }
        lock.lock()
        defer { lock.unlock() }
        return response
    }
}

private final class Fixture {
    let appInstanceID: TerminalContext.AppInstanceID
    let originPaneID: TerminalContext.PaneID
    let otherPaneID: TerminalContext.PaneID
    let originCommandID: TerminalContext.CommandID
    let otherCommandID: TerminalContext.CommandID
    let provider: FakeTerminalContextBrokerAppProvider
    let core: TerminalContextBrokerCore
    let connection: TerminalContextBrokerServiceConnectionContext

    private let timestamp = TerminalContext.Timestamp(
        rawValue: Date(timeIntervalSince1970: 1_700_000_000)
    )

    init(
        actionConfiguration: TerminalContext.ActionRequestConfiguration = .init()
    ) throws {
        let appInstanceID = TerminalContext.AppInstanceID()
        let originPaneID = TerminalContext.PaneID()
        let otherPaneID = TerminalContext.PaneID()
        let originCommandID = TerminalContext.CommandID()
        let otherCommandID = TerminalContext.CommandID()
        let timestamp = TerminalContext.Timestamp(
            rawValue: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let topology = TerminalContext.TopologySnapshot(
            appInstanceID: appInstanceID,
            revision: .init(rawValue: 1),
            windows: [
                .init(
                    id: TerminalContext.WindowID(),
                    tabs: [
                        .init(
                            id: TerminalContext.TabID(),
                            panes: [
                                .init(id: originPaneID),
                                .init(id: otherPaneID),
                            ]
                        ),
                    ]
                ),
            ]
        )
        let snapshot = TerminalContextXPCContextSnapshot(
            isEnabled: true,
            topology: topology,
            panes: [
                Self.metadata(id: originPaneID, title: "Origin"),
                Self.metadata(id: otherPaneID, title: "Other"),
            ]
        )
        let originCommand = Self.command(
            id: originCommandID,
            paneID: originPaneID,
            timestamp: timestamp,
            command: "printf origin"
        )
        let otherCommand = Self.command(
            id: otherCommandID,
            paneID: otherPaneID,
            timestamp: timestamp,
            command: "printf shared"
        )
        let provider = FakeTerminalContextBrokerAppProvider(
            snapshot: snapshot,
            commandsByPaneID: [
                originPaneID: [originCommand],
                otherPaneID: [otherCommand],
            ],
            contentByCommandID: [
                originCommandID: try .boundedTail(
                    commandID: originCommandID,
                    contentRevision: .init(rawValue: 1),
                    state: .completed,
                    text: "origin output\n"
                ),
                otherCommandID: try .boundedTail(
                    commandID: otherCommandID,
                    contentRevision: .init(rawValue: 1),
                    state: .completed,
                    text: "shared output\n"
                ),
            ]
        )

        self.appInstanceID = appInstanceID
        self.originPaneID = originPaneID
        self.otherPaneID = otherPaneID
        self.originCommandID = originCommandID
        self.otherCommandID = otherCommandID
        self.provider = provider
        self.core = TerminalContextBrokerCore(
            provider: provider,
            actionRequestConfiguration: actionConfiguration
        )
        self.connection = TerminalContextBrokerServiceConnectionContext(
            id: TerminalContext.BrokerConnectionID(),
            appInstanceID: appInstanceID,
            peer: .init(
                processID: 9_001,
                processIDVersion: 1,
                processIdentity: .init(
                    processID: 9_001,
                    startSeconds: 1_700_000_000,
                    startMicroseconds: 123_456
                ),
                originPaneID: originPaneID
            )
        )
    }

    func hello() -> TerminalContextBrokerServiceResponse {
        core.response(
            to: .hello(
                id: .integer(1),
                params: .init(
                    protocolVersion: .current,
                    features: [.terminalContext],
                    originPaneID: originPaneID
                )
            ),
            on: connection
        )
    }

    func authorize() throws {
        guard let agentSessionID = provider.authorizationPrompts.first?.agentSessionID else {
            throw TerminalContextBrokerCoreError.agentSessionNotFound
        }
        try core.resolveAuthorization(agentSessionID: agentSessionID, allow: true)
    }

    func listSurfaces() -> TerminalContextBrokerServiceResponse {
        core.response(
            to: .listSurfaces(id: .integer(2), params: .init()),
            on: connection
        )
    }

    func listCommands(
        paneID: TerminalContext.PaneID
    ) -> TerminalContextBrokerServiceResponse {
        core.response(
            to: .listCommands(
                id: .integer(3),
                params: .init(
                    paneID: paneID,
                    limit: TerminalContextXPCProviderPayload.maximumCommands
                )
            ),
            on: connection
        )
    }

    func readCommand(
        paneID: TerminalContext.PaneID,
        commandID: TerminalContext.CommandID
    ) -> TerminalContextBrokerServiceResponse {
        core.response(
            to: .readCommand(
                id: .integer(4),
                params: .init(
                    paneID: paneID,
                    commandID: commandID,
                    maxBytes: 4 * 1024
                )
            ),
            on: connection
        )
    }

    func waitForChange(
        after revision: TerminalContext.Revision,
        timeoutMilliseconds: UInt64
    ) -> TerminalContextBrokerServiceResponse {
        core.response(
            to: .waitForChange(
                id: .integer(5),
                params: .init(
                    afterRevision: revision,
                    timeoutMilliseconds: timeoutMilliseconds
                )
            ),
            on: connection
        )
    }

    func listAttachments() -> TerminalContextBrokerServiceResponse {
        core.response(
            to: .listAttachments(id: .integer(6), params: .init()),
            on: connection
        )
    }

    func revealSurface(
        paneID: TerminalContext.PaneID
    ) -> TerminalContextBrokerServiceResponse {
        core.response(
            to: .revealSurface(
                id: .integer(7),
                params: .init(paneID: paneID)
            ),
            on: connection
        )
    }

    func createSurface(
        sourcePaneID: TerminalContext.PaneID,
        placement: TerminalContext.SurfacePlacement
    ) -> TerminalContextBrokerServiceResponse {
        core.response(
            to: .createSurface(
                id: .integer(8),
                params: .init(
                    sourcePaneID: sourcePaneID,
                    placement: placement
                )
            ),
            on: connection
        )
    }

    func makeCommands(
        paneID: TerminalContext.PaneID,
        count: Int,
        commandTextBytes: Int
    ) -> [TerminalContext.CommandSummary] {
        (0..<count).map { index in
            Self.command(
                id: TerminalContext.CommandID(),
                paneID: paneID,
                timestamp: timestamp,
                command: String(repeating: "c", count: commandTextBytes) + String(index)
            )
        }
    }

    private static func metadata(
        id: TerminalContext.PaneID,
        title: String
    ) -> TerminalContext.PaneMetadata {
        TerminalContext.PaneMetadata(
            id: id,
            title: title,
            cwd: "/tmp",
            foregroundExecutable: "zsh",
            commandState: .idle,
            lastExitStatus: 0,
            isFocused: false
        )
    }

    private static func command(
        id: TerminalContext.CommandID,
        paneID: TerminalContext.PaneID,
        timestamp: TerminalContext.Timestamp,
        command: String
    ) -> TerminalContext.CommandSummary {
        TerminalContext.CommandSummary(
            id: id,
            paneID: paneID,
            state: .completed,
            command: command,
            cwd: "/tmp",
            startedAt: timestamp,
            finishedAt: timestamp,
            exitStatus: 0,
            contentRevision: .init(rawValue: 1),
            outputAvailable: true
        )
    }
}

private final class FakeTerminalContextBrokerAppProvider:
    @unchecked Sendable,
    TerminalContextBrokerAppProviding {
    struct AuthorizationPrompt: Equatable {
        let agentSessionID: TerminalContext.AgentSessionID
        let originPaneID: TerminalContext.PaneID
    }

    struct SharePrompt: Equatable {
        let agentSessionID: TerminalContext.AgentSessionID
        let requestID: TerminalContext.ShareRequestID
        let paneID: TerminalContext.PaneID
    }

    struct EndedSession: Equatable {
        let agentSessionID: TerminalContext.AgentSessionID
        let authorityCount: Int?
    }

    struct RevealPrompt: Equatable {
        let agentSessionID: TerminalContext.AgentSessionID
        let requestID: TerminalContext.ActionRequestID
        let paneID: TerminalContext.PaneID
        let expiresAt: Date
    }

    struct CreatePrompt: Equatable {
        let agentSessionID: TerminalContext.AgentSessionID
        let requestID: TerminalContext.ActionRequestID
        let sourcePaneID: TerminalContext.PaneID
        let placement: TerminalContext.SurfacePlacement
        let expiresAt: Date
    }

    private enum WaitBehavior {
        case timeout
        case result(TerminalContext.WaitResult)
        case failure(TerminalContextXPCProviderError)
        case untilCancelled
    }

    private let lock = NSLock()
    private var snapshot: TerminalContextXPCContextSnapshot
    private var commandsByPaneID: [
        TerminalContext.PaneID: [TerminalContext.CommandSummary]
    ]
    private var contentByCommandID: [
        TerminalContext.CommandID: TerminalContext.CommandContentSnapshot
    ]
    private var commandSummaryCalls: [TerminalContext.PaneID: Int] = [:]
    private var commandContentCalls: [TerminalContext.CommandID: Int] = [:]
    private var authorizationPromptStorage: [AuthorizationPrompt] = []
    private var sharePromptStorage: [SharePrompt] = []
    private var endedSessionStorage: [EndedSession] = []
    private var revealPromptStorage: [RevealPrompt] = []
    private var createPromptStorage: [CreatePrompt] = []
    private var cancelledActionRequestStorage: [TerminalContext.ActionRequestID] = []
    private var sessionEndedAuthorityProbe: (() -> Int?)?
    private var waitBehavior: WaitBehavior = .timeout
    private var waitTimeoutStorage: [UInt64] = []
    private var activeWaitIDs: Set<UUID> = []
    private var waitCancellationStorage = 0
    private let waitCancellation = DispatchSemaphore(value: 0)
    let waitStarted = DispatchSemaphore(value: 0)

    init(
        snapshot: TerminalContextXPCContextSnapshot,
        commandsByPaneID: [
            TerminalContext.PaneID: [TerminalContext.CommandSummary]
        ],
        contentByCommandID: [
            TerminalContext.CommandID: TerminalContext.CommandContentSnapshot
        ]
    ) {
        self.snapshot = snapshot
        self.commandsByPaneID = commandsByPaneID
        self.contentByCommandID = contentByCommandID
    }

    var authorizationPrompts: [AuthorizationPrompt] {
        withLock { authorizationPromptStorage }
    }

    var sharePrompts: [SharePrompt] {
        withLock { sharePromptStorage }
    }

    var endedSessions: [EndedSession] {
        withLock { endedSessionStorage }
    }

    var revealPrompts: [RevealPrompt] {
        withLock { revealPromptStorage }
    }

    var createPrompts: [CreatePrompt] {
        withLock { createPromptStorage }
    }

    var cancelledActionRequestIDs: [TerminalContext.ActionRequestID] {
        withLock { cancelledActionRequestStorage }
    }

    var waitTimeouts: [UInt64] {
        withLock { waitTimeoutStorage }
    }

    var waitCallCount: Int {
        withLock { waitTimeoutStorage.count }
    }

    var waitCancellationCount: Int {
        withLock { waitCancellationStorage }
    }

    func contextSnapshot() throws -> TerminalContextXPCContextSnapshot {
        withLock { snapshot }
    }

    func commandSummaries(
        paneID: TerminalContext.PaneID,
        limit: Int
    ) throws -> [TerminalContext.CommandSummary] {
        withLock {
            commandSummaryCalls[paneID, default: 0] += 1
            return commandsByPaneID[paneID] ?? []
        }
    }

    func commandContent(
        paneID: TerminalContext.PaneID,
        commandID: TerminalContext.CommandID,
        maximumBytes: Int
    ) throws -> TerminalContext.CommandContentSnapshot {
        try withLock {
            commandContentCalls[commandID, default: 0] += 1
            guard let content = contentByCommandID[commandID] else {
                throw TerminalContext.CommandContentError.commandNotFound
            }
            return content
        }
    }

    func waitForChange(
        waitID: UUID,
        agentSessionID: TerminalContext.AgentSessionID,
        afterRevision: TerminalContext.Revision,
        timeoutMilliseconds: UInt64
    ) throws -> TerminalContext.WaitResult {
        let behavior = withLock {
            waitTimeoutStorage.append(timeoutMilliseconds)
            activeWaitIDs.insert(waitID)
            return waitBehavior
        }
        waitStarted.signal()

        switch behavior {
        case .timeout:
            _ = withLock { activeWaitIDs.remove(waitID) }
            return Self.timeoutResult(after: afterRevision)
        case .result(let result):
            _ = withLock { activeWaitIDs.remove(waitID) }
            return result
        case .failure(let error):
            _ = withLock { activeWaitIDs.remove(waitID) }
            throw error
        case .untilCancelled:
            guard waitCancellation.wait(timeout: .now() + 2) == .success else {
                throw TerminalContextXPCProviderError.timedOut
            }
            throw TerminalContextXPCProviderError.cancelled
        }
    }

    func cancelWait(waitID: UUID) {
        let cancelled = withLock {
            guard activeWaitIDs.remove(waitID) != nil else { return false }
            waitCancellationStorage += 1
            return true
        }
        if cancelled { waitCancellation.signal() }
    }

    func requestAuthorization(
        agentSessionID: TerminalContext.AgentSessionID,
        originPaneID: TerminalContext.PaneID
    ) {
        withLock {
            authorizationPromptStorage.append(.init(
                agentSessionID: agentSessionID,
                originPaneID: originPaneID
            ))
        }
    }

    func requestShare(
        agentSessionID: TerminalContext.AgentSessionID,
        requestID: TerminalContext.ShareRequestID,
        paneID: TerminalContext.PaneID
    ) {
        withLock {
            sharePromptStorage.append(.init(
                agentSessionID: agentSessionID,
                requestID: requestID,
                paneID: paneID
            ))
        }
    }

    func requestRevealSurface(
        agentSessionID: TerminalContext.AgentSessionID,
        requestID: TerminalContext.ActionRequestID,
        paneID: TerminalContext.PaneID,
        expiresAt: Date
    ) {
        withLock {
            revealPromptStorage.append(.init(
                agentSessionID: agentSessionID,
                requestID: requestID,
                paneID: paneID,
                expiresAt: expiresAt
            ))
        }
    }

    func requestCreateSurface(
        agentSessionID: TerminalContext.AgentSessionID,
        requestID: TerminalContext.ActionRequestID,
        sourcePaneID: TerminalContext.PaneID,
        placement: TerminalContext.SurfacePlacement,
        expiresAt: Date
    ) {
        withLock {
            createPromptStorage.append(.init(
                agentSessionID: agentSessionID,
                requestID: requestID,
                sourcePaneID: sourcePaneID,
                placement: placement,
                expiresAt: expiresAt
            ))
        }
    }

    func cancelAction(requestID: TerminalContext.ActionRequestID) {
        withLock { cancelledActionRequestStorage.append(requestID) }
    }

    func sessionEnded(agentSessionID: TerminalContext.AgentSessionID) {
        let authorityCount = withLock { sessionEndedAuthorityProbe?() }
        withLock {
            endedSessionStorage.append(.init(
                agentSessionID: agentSessionID,
                authorityCount: authorityCount
            ))
        }
    }

    func commandSummaryCallCount(for paneID: TerminalContext.PaneID) -> Int {
        withLock { commandSummaryCalls[paneID, default: 0] }
    }

    func commandContentCallCount(for commandID: TerminalContext.CommandID) -> Int {
        withLock { commandContentCalls[commandID, default: 0] }
    }

    func setPrivate(_ paneID: TerminalContext.PaneID) {
        withLock {
            snapshot = TerminalContextXPCContextSnapshot(
                isEnabled: snapshot.isEnabled,
                topology: snapshot.topology,
                panes: snapshot.panes.map {
                    $0.id == paneID ? .privateContext(id: paneID) : $0
                }
            )
        }
    }

    func setOriginTitle(_ title: String) {
        withLock {
            guard let origin = snapshot.panes.first else { return }
            let oversized = TerminalContext.PaneMetadata(
                id: origin.id,
                title: title,
                cwd: origin.cwd,
                foregroundExecutable: origin.foregroundExecutable,
                commandState: origin.commandState,
                lastExitStatus: origin.lastExitStatus,
                isFocused: origin.isFocused,
                sharing: origin.sharing
            )
            snapshot = TerminalContextXPCContextSnapshot(
                isEnabled: snapshot.isEnabled,
                topology: snapshot.topology,
                panes: [oversized] + snapshot.panes.dropFirst()
            )
        }
    }

    func setCommands(
        _ commands: [TerminalContext.CommandSummary],
        for paneID: TerminalContext.PaneID
    ) {
        withLock { commandsByPaneID[paneID] = commands }
    }

    func setSessionEndedAuthorityProbe(_ probe: @escaping () -> Int?) {
        withLock { sessionEndedAuthorityProbe = probe }
    }

    func setWaitResult(_ result: TerminalContext.WaitResult) {
        withLock { waitBehavior = .result(result) }
    }

    func setWaitError(_ error: TerminalContextXPCProviderError) {
        withLock { waitBehavior = .failure(error) }
    }

    func blockWaitsUntilCancelled() {
        withLock { waitBehavior = .untilCancelled }
    }

    private static func timeoutResult(
        after revision: TerminalContext.Revision
    ) -> TerminalContext.WaitResult {
        TerminalContext.WaitResult(
            revision: revision,
            changed: false,
            timedOut: true,
            changes: TerminalContext.ChangeSummary(
                topologyChanged: false,
                commandPaneIDs: [],
                contentPaneIDs: [],
                metadataPaneIDs: [],
                privacyPaneIDs: [],
                truncatedBefore: false,
                truncatedPaneIDs: false
            )
        )
    }

    private func withLock<Result>(_ body: () throws -> Result) rethrows -> Result {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }
}

#endif
