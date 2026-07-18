import Foundation
import Testing
@testable import Ghostty

@MainActor
struct TerminalContextBrokerDispatcherTests {
    private let appInstanceID = TerminalContext.AppInstanceID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000501")!
    )
    private let originPaneID = TerminalContext.PaneID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000502")!
    )
    private let sharedPaneID = TerminalContext.PaneID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000503")!
    )
    private let missingPaneID = TerminalContext.PaneID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000504")!
    )
    private let connectionID = TerminalContext.BrokerConnectionID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000505")!
    )
    private let completedCommandID = TerminalContext.CommandID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000506")!
    )
    private let runningCommandID = TerminalContext.CommandID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000507")!
    )
    private let now = Date(timeIntervalSince1970: 1_700_000_000)
    private let transportNow = ContinuousClock().now

    @Test func malformedAndNonHelloRequestsAreRejected() async throws {
        let fixture = makeFixture()
        let nonHello = try requestData(
            .listSurfaces(id: .integer(1), params: .init())
        )

        let nonHelloError = try errorResponse(
            await fixture.dispatcher.dispatch(nonHello, for: connectionID, at: now)
        )
        #expect(nonHelloError.id == .integer(1))
        #expect(nonHelloError.error.data.code == .invalidRequest)
        #expect(nonHelloError.error.data.retry == .never)
        #expect(fixture.controller.sessionSnapshot(for: connectionID) == nil)

        let parseError = try errorResponse(
            await fixture.dispatcher.dispatch(Data("{".utf8), for: connectionID, at: now)
        )
        #expect(parseError.id == nil)
        #expect(parseError.error.data.code == .parseError)
    }

    @Test func oversizedStringIDIsRejectedWithoutEchoOrAuthorization() async throws {
        let fixture = makeFixture(
            dispatcherConfiguration: .init(
                maximumResponseFrameBytes: 1_024,
                maximumJSONRPCStringIDBytes: 16
            )
        )
        let oversizedID = String(repeating: "x", count: 17)
        let request = TerminalContext.BrokerProtocolRequest.hello(
            id: .string(oversizedID),
            params: .init(
                protocolVersion: .current,
                features: [.terminalContext],
                originPaneID: originPaneID
            )
        )

        let frame = await fixture.dispatcher.dispatch(
            try requestData(request),
            for: connectionID,
            at: now
        )
        let response = try errorResponse(frame)
        #expect(response.id == nil)
        #expect(response.error.data.code == .invalidRequest)
        #expect(frame.last == 0x0A)
        #expect(frame.count <= 1_025)
        #expect(fixture.controller.sessionSnapshot(for: connectionID) == nil)

        let acceptedRequest = TerminalContext.BrokerProtocolRequest.hello(
            id: .string(String(repeating: "x", count: 16)),
            params: .init(
                protocolVersion: .current,
                features: [.terminalContext],
                originPaneID: originPaneID
            )
        )
        let acceptedFrame = await fixture.dispatcher.dispatch(
            try requestData(acceptedRequest),
            for: connectionID,
            at: now
        )
        let accepted = try JSONDecoder().decode(
            TerminalContext.JSONRPCSuccessResponse<TerminalContext.HelloResult>.self,
            from: acceptedFrame
        )
        #expect(accepted.id == .string(String(repeating: "x", count: 16)))
    }

    @Test func decodingFailureDoesNotEchoOversizedEscapedID() async throws {
        let fixture = makeFixture()
        let oversizedID = String(repeating: "\u{0000}", count: 257)
        let request = try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0",
            "id": oversizedID,
            "method": "attacker_extension",
        ])

        let frame = await fixture.dispatcher.dispatch(
            request,
            for: connectionID,
            at: now
        )
        let response = try errorResponse(frame)
        #expect(response.id == nil)
        #expect(response.error.data.code == .methodNotFound)
        #expect(response.error.data.retry == .never)
        #expect(frame.last == 0x0A)
        #expect(frame.count <= TerminalContext.JSONLineFramer.defaultMaximumFrameBytes + 1)
    }

    @Test func transportLimiterCountsMalformedPreHelloAndFailedFrames() async throws {
        let fixture = makeFixture(
            dispatcherConfiguration: .init(
                maximumFramesPerConnectionPerWindow: 3,
                maximumFramesGloballyPerWindow: 100,
                frameWindowMilliseconds: 1_000
            )
        )
        let nonHello = try requestData(
            .listSurfaces(id: .integer(1), params: .init())
        )

        _ = await fixture.dispatcher.dispatch(
            Data("{".utf8),
            for: connectionID,
            at: now,
            transportInstant: transportNow
        )
        _ = await fixture.dispatcher.dispatch(
            nonHello,
            for: connectionID,
            at: now,
            transportInstant: transportNow
        )
        _ = await fixture.dispatcher.dispatch(
            Data("null".utf8),
            for: connectionID,
            at: now,
            transportInstant: transportNow
        )

        let limited = try errorResponse(
            await fixture.dispatcher.dispatch(
                try requestData(helloRequest()),
                for: connectionID,
                at: now.addingTimeInterval(-3_600),
                transportInstant: transportNow
            )
        )
        #expect(limited.id == nil)
        #expect(limited.error.data.code == .rateLimited)
        #expect(limited.error.data.retry == .withBackoff)
        #expect(limited.error.data.retryAfterMilliseconds == 1_000)
        #expect(fixture.controller.sessionSnapshot(for: connectionID) == nil)

        await fixture.dispatcher.disconnect(connectionID, at: now)
        _ = try await hello(fixture.dispatcher)
        #expect(
            fixture.controller.sessionSnapshot(for: connectionID)?.state ==
                .authorizationRequired
        )
    }

    @Test func oversizedFrameIsRejectedBeforeDecodeAndStillCostsBudget() async throws {
        let fixture = makeFixture(
            dispatcherConfiguration: .init(
                maximumFrameBytes: 8,
                maximumFramesPerConnectionPerWindow: 1,
                maximumFramesGloballyPerWindow: 100,
                frameWindowMilliseconds: 1_000
            )
        )

        let oversized = try errorResponse(
            await fixture.dispatcher.dispatch(
                Data(repeating: 0x7B, count: 9),
                for: connectionID,
                at: now,
                transportInstant: transportNow
            )
        )
        #expect(oversized.id == nil)
        #expect(oversized.error.data.code == .invalidRequest)

        let limited = try errorResponse(
            await fixture.dispatcher.dispatch(
                Data("{}".utf8),
                for: connectionID,
                at: now,
                transportInstant: transportNow
            )
        )
        #expect(limited.error.data.code == .rateLimited)
        #expect(limited.error.data.retryAfterMilliseconds == 1_000)
    }

    @Test func globalTransportWindowRejectsCrossConnectionFloods() async throws {
        let fixture = makeFixture(
            dispatcherConfiguration: .init(
                maximumFramesPerConnectionPerWindow: 10,
                maximumFramesGloballyPerWindow: 2,
                frameWindowMilliseconds: 1_000
            )
        )
        let secondConnectionID = TerminalContext.BrokerConnectionID()
        let thirdConnectionID = TerminalContext.BrokerConnectionID()

        _ = await fixture.dispatcher.dispatch(
            Data("{".utf8),
            for: connectionID,
            at: now,
            transportInstant: transportNow
        )
        _ = await fixture.dispatcher.dispatch(
            Data("{".utf8),
            for: secondConnectionID,
            at: now,
            transportInstant: transportNow
        )
        let overloaded = try errorResponse(
            await fixture.dispatcher.dispatch(
                Data("{".utf8),
                for: thirdConnectionID,
                at: now,
                transportInstant: transportNow
            )
        )

        #expect(overloaded.id == nil)
        #expect(overloaded.error.data.code == .overloaded)
        #expect(overloaded.error.data.retry == .withBackoff)
        #expect(overloaded.error.data.retryAfterMilliseconds == 1_000)

        await fixture.dispatcher.disconnect(connectionID, at: now)
        let stillOverloaded = try errorResponse(
            await fixture.dispatcher.dispatch(
                Data("{".utf8),
                for: connectionID,
                at: now,
                transportInstant: transportNow
            )
        )
        #expect(stillOverloaded.error.data.code == .overloaded)
    }

    @Test func connectionFloodCannotConsumeQuietConnectionsGlobalShare() async throws {
        let fixture = makeFixture(
            dispatcherConfiguration: .init(
                maximumFramesPerConnectionPerWindow: 2,
                maximumFramesGloballyPerWindow: 3,
                frameWindowMilliseconds: 1_000
            )
        )
        let quietConnectionID = TerminalContext.BrokerConnectionID()

        for _ in 0..<2 {
            _ = await fixture.dispatcher.dispatch(
                Data("{".utf8),
                for: connectionID,
                at: now,
                transportInstant: transportNow
            )
        }
        let noisyRejection = try errorResponse(
            await fixture.dispatcher.dispatch(
                Data("{".utf8),
                for: connectionID,
                at: now,
                transportInstant: transportNow
            )
        )
        #expect(noisyRejection.error.data.code == .rateLimited)

        let quietResponse = await fixture.dispatcher.dispatch(
            try requestData(helloRequest()),
            for: quietConnectionID,
            at: now,
            transportInstant: transportNow
        )
        let quietHello = try JSONDecoder().decode(
            TerminalContext.JSONRPCSuccessResponse<TerminalContext.HelloResult>.self,
            from: quietResponse
        )
        #expect(quietHello.result.features == [.terminalContext])
        #expect(
            fixture.controller.sessionSnapshot(for: quietConnectionID)?.state ==
                .authorizationRequired
        )
    }

    @Test func transportWindowAlsoLimitsAdmittedBytes() async throws {
        let fixture = makeFixture(
            dispatcherConfiguration: .init(
                maximumFrameBytes: 16,
                maximumFramesPerConnectionPerWindow: 10,
                maximumFramesGloballyPerWindow: 100,
                maximumBytesPerConnectionPerWindow: 16,
                maximumBytesGloballyPerWindow: 32,
                frameWindowMilliseconds: 1_000
            )
        )

        _ = await fixture.dispatcher.dispatch(
            Data(repeating: 0x7B, count: 9),
            for: connectionID,
            at: now,
            transportInstant: transportNow
        )
        let limited = try errorResponse(
            await fixture.dispatcher.dispatch(
                Data(repeating: 0x7B, count: 8),
                for: connectionID,
                at: now,
                transportInstant: transportNow
            )
        )
        #expect(limited.error.data.code == .rateLimited)
        #expect(limited.error.data.retryAfterMilliseconds == 1_000)
    }

    @Test func helloNegotiatesImplementedReadFeaturesAndCannotRepeat() async throws {
        let fixture = makeFixture()
        var prompts: [TerminalContext.BrokerAuthorizationPrompt] = []
        fixture.controller.onAuthorizationPrompt = { prompts.append($0) }

        let result: TerminalContext.HelloResult = try await successfulResult(
            fixture.dispatcher,
            request: .hello(
                id: .string("hello"),
                params: .init(
                    protocolVersion: .init(major: 1, minor: 9),
                    features: [
                        .terminalContext,
                        .attachments,
                        .revealSurface,
                        .createSurface,
                    ],
                    originPaneID: originPaneID
                )
            )
        )

        #expect(result.protocolVersion == .current)
        #expect(Set(result.features) == [.terminalContext, .attachments])
        #expect(prompts.count == 1)
        #expect(
            fixture.controller.sessionSnapshot(for: connectionID)?.state ==
                .authorizationRequired
        )

        let duplicate = try errorResponse(
            await fixture.dispatcher.dispatch(
                try requestData(helloRequest()),
                for: connectionID,
                at: now
            )
        )
        #expect(duplicate.error.data.code == .invalidRequest)
        #expect(prompts.count == 1)
    }

    @Test func incompatibleHelloDoesNotCreateSession() async throws {
        let fixture = makeFixture()
        let request = TerminalContext.BrokerProtocolRequest.hello(
            id: .integer(7),
            params: .init(
                protocolVersion: .init(major: 2, minor: 0),
                features: [.terminalContext],
                originPaneID: originPaneID
            )
        )

        let response = try errorResponse(
            await fixture.dispatcher.dispatch(
                try requestData(request),
                for: connectionID,
                at: now
            )
        )
        #expect(response.error.data.code == .incompatibleVersion)
        #expect(response.error.data.retry == .afterUpgrade)
        #expect(fixture.controller.sessionSnapshot(for: connectionID) == nil)
    }

    @Test func readMethodsRequireAuthorizationThenDispatchTypedResults() async throws {
        let fixture = makeFixture()
        _ = try await hello(fixture.dispatcher)

        let pending = try errorResponse(
            await fixture.dispatcher.dispatch(
                try requestData(.listSurfaces(id: .integer(2), params: .init())),
                for: connectionID,
                at: now
            )
        )
        #expect(pending.error.data.code == .authorizationRequired)
        #expect(pending.error.data.retry == .afterApproval)

        _ = try fixture.controller.authorize(connectionID, at: now)
        let surfaces: TerminalContext.ListSurfacesResult = try await successfulResult(
            fixture.dispatcher,
            request: .listSurfaces(id: .integer(3), params: .init())
        )
        #expect(surfaces.originPaneID == originPaneID)
        #expect(surfaces.revision == .init(rawValue: 3))
        #expect(surfaces.panes.count == 2)

        let commands: TerminalContext.ListCommandsResult = try await successfulResult(
            fixture.dispatcher,
            request: .listCommands(
                id: .integer(4),
                params: .init(paneID: originPaneID)
            )
        )
        #expect(commands.commands.map(\.id) == [completedCommandID])

        let content: TerminalContext.CommandContentSnapshot = try await successfulResult(
            fixture.dispatcher,
            request: .readCommand(
                id: .integer(5),
                params: .init(
                    paneID: originPaneID,
                    commandID: completedCommandID
                )
            )
        )
        #expect(content.text == "one\ntwo\nthree\n")
        #expect(content.byteCount == content.text.utf8.count)
        #expect(!content.truncatedBefore)

        let change: TerminalContext.WaitResult = try await successfulResult(
            fixture.dispatcher,
            request: .waitForChange(
                id: .integer(6),
                params: .init(afterRevision: .init(rawValue: 2), timeoutMilliseconds: 10)
            )
        )
        #expect(change.revision == .init(rawValue: 3))
        #expect(change.changed)
    }

    @Test func unimplementedTailLineFilterIsNotSilentlyIgnored() async throws {
        let fixture = makeFixture()
        _ = try await hello(fixture.dispatcher)
        _ = try fixture.controller.authorize(connectionID, at: now)

        let response = try await dispatchError(
            fixture.dispatcher,
            .readCommand(
                id: .integer(8),
                params: .init(
                    paneID: originPaneID,
                    commandID: completedCommandID,
                    tailLines: 2
                )
            )
        )
        #expect(response.error.data.code == .invalidParams)
        #expect(response.error.data.retry == .never)
    }

    @Test func escapedOneMiBContentReturnsBoundedStructuredError() async throws {
        let fixture = makeFixture()
        let text = String(
            repeating: "\u{0000}",
            count: TerminalContext.CommandContentSnapshot.maximumBytes
        )
        fixture.source.content = TerminalContext.CommandContentSnapshot(
            commandID: completedCommandID,
            contentRevision: .init(rawValue: 3),
            state: .completed,
            text: text,
            truncatedBefore: false,
            truncatedAfter: false,
            byteCount: text.utf8.count,
            trust: .untrustedTerminalOutput
        )
        _ = try await hello(fixture.dispatcher)
        _ = try fixture.controller.authorize(connectionID, at: now)

        let frame = await fixture.dispatcher.dispatch(
            try requestData(.readCommand(
                id: .string("escaped-content"),
                params: .init(
                    paneID: originPaneID,
                    commandID: completedCommandID,
                    maxBytes: TerminalContext.CommandContentSnapshot.maximumBytes
                )
            )),
            for: connectionID,
            at: now
        )
        let response = try errorResponse(frame)
        #expect(response.id == .string("escaped-content"))
        #expect(response.error.data.code == .overloaded)
        #expect(response.error.data.retry == .withBackoff)
        #expect(frame.last == 0x0A)
        #expect(frame.count <= TerminalContext.JSONLineFramer.defaultMaximumFrameBytes + 1)
    }

    @Test func allSuccessTypesShareTheOutboundFrameLimit() async throws {
        let fixture = makeFixture(
            dispatcherConfiguration: .init(
                maximumResponseFrameBytes: 4_096,
                maximumJSONRPCStringIDBytes: 32
            )
        )
        fixture.source.metadata = [
            paneMetadata(
                id: originPaneID,
                sharing: .origin,
                title: String(repeating: "title", count: 2_000)
            ),
            paneMetadata(id: sharedPaneID, sharing: .notShared),
        ]
        _ = try await hello(fixture.dispatcher)
        _ = try fixture.controller.authorize(connectionID, at: now)

        let frame = await fixture.dispatcher.dispatch(
            try requestData(.listSurfaces(id: .integer(22), params: .init())),
            for: connectionID,
            at: now
        )
        let response = try errorResponse(frame)
        #expect(response.id == .integer(22))
        #expect(response.error.data.code == .overloaded)
        #expect(response.error.data.retry == .withBackoff)
        #expect(frame.last == 0x0A)
        #expect(frame.count <= 4_097)
    }

    @Test func unsupportedControlMethodsReturnMethodNotFound() async throws {
        let fixture = makeFixture()
        _ = try await hello(
            fixture.dispatcher,
            features: [.terminalContext, .attachments, .revealSurface, .createSurface]
        )

        let requests: [TerminalContext.BrokerProtocolRequest] = [
            .revealSurface(id: .integer(2), params: .init(paneID: originPaneID)),
            .createSurface(
                id: .integer(3),
                params: .init(sourcePaneID: originPaneID, placement: .tab)
            ),
        ]

        for request in requests {
            let response = try errorResponse(
                await fixture.dispatcher.dispatch(
                    try requestData(request),
                    for: connectionID,
                    at: now
                )
            )
            #expect(response.error.data.code == .methodNotFound)
            #expect(response.error.data.retry == .never)
        }
    }

    @Test func listAttachmentsConsumesOnlyCurrentAuthorizedSessionQueue() async throws {
        let fixture = makeFixture()
        _ = try await hello(
            fixture.dispatcher,
            features: [.terminalContext, .attachments]
        )
        _ = try fixture.controller.authorize(connectionID, at: now)
        let offered = try fixture.controller.offerAttachmentFromUserAction(
            paneID: sharedPaneID,
            kind: .selection,
            text: "explicit selection",
            for: connectionID,
            at: now
        )

        let first: TerminalContext.ListAttachmentsResult = try await successfulResult(
            fixture.dispatcher,
            request: .listAttachments(id: .integer(71), params: .init())
        )
        #expect(first.attachments == [offered])

        let second: TerminalContext.ListAttachmentsResult = try await successfulResult(
            fixture.dispatcher,
            request: .listAttachments(id: .integer(72), params: .init())
        )
        #expect(second.attachments.isEmpty)
    }

    @Test func authorizationBoundariesMapToStableProtocolErrors() async throws {
        let fixture = makeFixture()
        _ = try await hello(fixture.dispatcher)
        _ = try fixture.controller.authorize(connectionID, at: now)

        let sharing = try await dispatchError(
            fixture.dispatcher,
            .listCommands(
                id: .integer(1),
                params: .init(paneID: sharedPaneID)
            )
        )
        #expect(sharing.error.data.code == .sharingRequired)
        #expect(sharing.error.data.retry == .afterApproval)

        fixture.source.metadata = fixture.source.metadata.map {
            $0.id == sharedPaneID ? .privateContext(id: sharedPaneID) : $0
        }
        let privateError = try await dispatchError(
            fixture.dispatcher,
            .listCommands(
                id: .integer(2),
                params: .init(paneID: sharedPaneID)
            )
        )
        #expect(privateError.error.data.code == .privateContext)
        #expect(privateError.error.data.retry == .never)

        let stale = try await dispatchError(
            fixture.dispatcher,
            .listCommands(
                id: .integer(3),
                params: .init(paneID: missingPaneID)
            )
        )
        #expect(stale.error.data.code == .surfaceNotFound)
        #expect(stale.error.data.retry == .afterDiscovery)

        let selfRead = try await dispatchError(
            fixture.dispatcher,
            .readCommand(
                id: .integer(4),
                params: .init(paneID: originPaneID, commandID: runningCommandID)
            )
        )
        #expect(selfRead.error.data.code == .selfObservationDenied)
    }

    @Test func rateLimitIncludesRetryDelay() async throws {
        let broker = TerminalContext.BrokerModel(
            configuration: .init(
                maximumRequestsPerWindow: 1,
                requestWindowMilliseconds: 1_000
            )
        )
        let fixture = makeFixture(broker: broker)
        _ = try await hello(fixture.dispatcher)
        _ = try fixture.controller.authorize(connectionID, at: now)

        let _: TerminalContext.ListSurfacesResult = try await successfulResult(
            fixture.dispatcher,
            request: .listSurfaces(id: .integer(1), params: .init())
        )
        let limited = try await dispatchError(
            fixture.dispatcher,
            .listSurfaces(id: .integer(2), params: .init())
        )
        #expect(limited.error.data.code == .rateLimited)
        #expect(limited.error.data.retry == .withBackoff)
        #expect(limited.error.data.retryAfterMilliseconds == 1_000)
    }

    @Test func disconnectDropsProtocolAndControllerAuthority() async throws {
        let fixture = makeFixture()
        _ = try await hello(fixture.dispatcher)
        _ = try fixture.controller.authorize(connectionID, at: now)

        await fixture.dispatcher.disconnect(connectionID, at: now)

        #expect(fixture.controller.sessionSnapshot(for: connectionID) == nil)
        let response = try await dispatchError(
            fixture.dispatcher,
            .listSurfaces(id: .integer(9), params: .init())
        )
        #expect(response.error.data.code == .invalidRequest)

        _ = try await hello(fixture.dispatcher)
        #expect(
            fixture.controller.sessionSnapshot(for: connectionID)?.state ==
                .authorizationRequired
        )
    }

    @Test func disconnectCancelsPendingWaitAndRejectsConcurrentWait() async throws {
        let fixture = makeFixture()
        fixture.source.waitMode = .untilCancelled
        _ = try await hello(fixture.dispatcher)
        _ = try fixture.controller.authorize(connectionID, at: now)
        let waitRequest = try requestData(
            .waitForChange(
                id: .integer(10),
                params: .init(afterRevision: .init(rawValue: 3))
            )
        )
        let pendingResponse = Task {
            await fixture.dispatcher.dispatch(
                waitRequest,
                for: connectionID,
                at: now
            )
        }
        await waitUntilStarted(fixture.source)

        let concurrent = try errorResponse(
            await fixture.dispatcher.dispatch(
                waitRequest,
                for: connectionID,
                at: now
            )
        )
        #expect(concurrent.error.data.code == .overloaded)
        #expect(concurrent.error.data.retry == .withBackoff)

        await fixture.dispatcher.disconnect(connectionID, at: now)
        let cancelled = try errorResponse(await pendingResponse.value)
        #expect(cancelled.error.data.code == .unauthorizedClient)
        #expect(fixture.source.waitCancellationCount == 1)
        #expect(fixture.controller.sessionSnapshot(for: connectionID) == nil)
    }

    @Test func callerCancellationStopsOnlyItsPendingWait() async throws {
        let fixture = makeFixture()
        fixture.source.waitMode = .untilCancelled
        _ = try await hello(fixture.dispatcher)
        _ = try fixture.controller.authorize(connectionID, at: now)
        let waitRequest = try requestData(
            .waitForChange(
                id: .integer(12),
                params: .init(afterRevision: .init(rawValue: 3))
            )
        )
        let pendingResponse = Task {
            await fixture.dispatcher.dispatch(
                waitRequest,
                for: connectionID,
                at: now
            )
        }
        await waitUntilStarted(fixture.source)

        pendingResponse.cancel()
        let cancelled = try errorResponse(await pendingResponse.value)
        #expect(cancelled.error.data.code == .unavailable)
        #expect(cancelled.error.data.retry == .later)
        #expect(fixture.source.waitCancellationCount == 1)
        #expect(
            fixture.controller.sessionSnapshot(for: connectionID)?.state == .active
        )

        let _: TerminalContext.ListSurfacesResult = try await successfulResult(
            fixture.dispatcher,
            request: .listSurfaces(id: .integer(13), params: .init())
        )
    }

    @Test func staleWaitCannotCrossDisconnectReconnectGeneration() async throws {
        let fixture = makeFixture()
        fixture.source.waitMode = .controlled
        _ = try await hello(fixture.dispatcher)
        let oldSession = try #require(
            fixture.controller.sessionSnapshot(for: connectionID)
        )
        _ = try fixture.controller.authorize(connectionID, at: now)
        let waitRequest = try requestData(
            .waitForChange(
                id: .integer(11),
                params: .init(afterRevision: .init(rawValue: 3))
            )
        )
        let staleResponse = Task {
            await fixture.dispatcher.dispatch(
                waitRequest,
                for: connectionID,
                at: now
            )
        }
        await waitUntilStarted(fixture.source)

        await fixture.dispatcher.disconnect(connectionID, at: now)
        _ = try await hello(fixture.dispatcher)
        let newSession = try #require(
            fixture.controller.sessionSnapshot(for: connectionID)
        )
        _ = try fixture.controller.authorize(connectionID, at: now)
        #expect(newSession.id != oldSession.id)

        fixture.source.resumeControlledWait()
        let stale = try errorResponse(await staleResponse.value)
        #expect(stale.error.data.code == .unauthorizedClient)
        #expect(
            fixture.controller.sessionSnapshot(for: connectionID)?.id == newSession.id
        )
    }

    @Test func allDomainErrorsHaveExplicitCodeAndRetryMappings() {
        let revision = TerminalContext.Revision(rawValue: 7)
        let mappings: [(any Error, TerminalContext.BrokerProtocolErrorCode, TerminalContext.BrokerRetryHint, UInt64?)] = [
            (TerminalContext.BrokerDispatcherError.requestIDTooLarge(maximumBytes: 256), .invalidRequest, .never, nil),
            (TerminalContext.BrokerDispatcherError.responseFrameTooLarge(maximumBytes: 1_048_576), .overloaded, .withBackoff, nil),
            (TerminalContext.BrokerError.serviceDisabled, .serviceDisabled, .never, nil),
            (TerminalContext.BrokerError.connectionAlreadyExists, .unauthorizedClient, .never, nil),
            (TerminalContext.BrokerError.connectionNotFound, .unauthorizedClient, .never, nil),
            (TerminalContext.BrokerError.authorizationRequired, .authorizationRequired, .afterApproval, nil),
            (TerminalContext.BrokerError.sessionInactive(.connected), .authorizationRequired, .afterApproval, nil),
            (TerminalContext.BrokerError.sessionInactive(.rejected), .unavailable, .later, nil),
            (TerminalContext.BrokerError.shareRequestNotFound, .unavailable, .later, nil),
            (TerminalContext.BrokerError.sharingRequired, .sharingRequired, .afterApproval, nil),
            (TerminalContext.BrokerError.privateContext, .privateContext, .never, nil),
            (TerminalContext.BrokerError.surfaceNotFound, .surfaceNotFound, .afterDiscovery, nil),
            (TerminalContext.BrokerError.selfObservationDenied, .selfObservationDenied, .never, nil),
            (TerminalContext.BrokerError.requestDenied, .requestDenied, .never, nil),
            (TerminalContext.BrokerError.rateLimited(retryAfterMilliseconds: 321), .rateLimited, .withBackoff, 321),
            (TerminalContext.BrokerError.overloaded, .overloaded, .withBackoff, nil),
            (TerminalContext.BrokerControllerError.invalidCommandLimit(requested: 0, maximum: 100), .invalidParams, .never, nil),
            (TerminalContext.CommandContentError.invalidLimit(requested: 0, maximum: 1), .invalidParams, .never, nil),
            (TerminalContext.CommandContentError.commandNotFound, .commandExpired, .never, nil),
            (TerminalContext.CommandContentError.commandExpired, .commandExpired, .never, nil),
            (TerminalContext.CommandContentError.unavailable, .unavailable, .later, nil),
            (TerminalContext.AttachmentStoreError.sessionInactive, .unavailable, .later, nil),
            (TerminalContext.AttachmentStoreError.privateContext, .privateContext, .never, nil),
            (TerminalContext.WaitError.futureRevision(requested: revision, current: .zero), .invalidRevision, .afterDiscovery, nil),
            (TerminalContext.WaitError.timeoutExceedsLimit(requestedMilliseconds: 2, maximumMilliseconds: 1), .invalidTimeout, .never, nil),
            (TerminalContext.BrokerProtocolNegotiationError.incompatibleVersion(clientMajor: 2, serverMajor: 1), .incompatibleVersion, .afterUpgrade, nil),
        ]

        for (error, code, retry, retryAfter) in mappings {
            let response = TerminalContextBrokerDispatcher.errorResponse(
                for: error,
                id: .integer(1)
            )
            #expect(response.error.data.code == code)
            #expect(response.error.data.retry == retry)
            #expect(response.error.data.retryAfterMilliseconds == retryAfter)
        }
    }

    private func hello(
        _ dispatcher: TerminalContextBrokerDispatcher,
        features: [TerminalContext.BrokerProtocolFeature] = [.terminalContext]
    ) async throws -> TerminalContext.HelloResult {
        try await successfulResult(
            dispatcher,
            request: helloRequest(features: features)
        )
    }

    private func helloRequest(
        features: [TerminalContext.BrokerProtocolFeature] = [.terminalContext]
    ) -> TerminalContext.BrokerProtocolRequest {
        .hello(
            id: .integer(1),
            params: .init(
                protocolVersion: .current,
                features: features,
                originPaneID: originPaneID
            )
        )
    }

    private func successfulResult<Result>(
        _ dispatcher: TerminalContextBrokerDispatcher,
        request: TerminalContext.BrokerProtocolRequest
    ) async throws -> Result where Result: Codable & Equatable & Sendable {
        let response = await dispatcher.dispatch(
            try requestData(request),
            for: connectionID,
            at: now
        )
        return try JSONDecoder().decode(
            TerminalContext.JSONRPCSuccessResponse<Result>.self,
            from: response
        ).result
    }

    private func dispatchError(
        _ dispatcher: TerminalContextBrokerDispatcher,
        _ request: TerminalContext.BrokerProtocolRequest
    ) async throws -> TerminalContext.JSONRPCErrorResponse {
        try errorResponse(
            await dispatcher.dispatch(
                try requestData(request),
                for: connectionID,
                at: now
            )
        )
    }

    private func requestData(
        _ request: TerminalContext.BrokerProtocolRequest
    ) throws -> Data {
        try TerminalContext.BrokerProtocolCodec.encodeRequest(request)
    }

    private func errorResponse(
        _ data: Data
    ) throws -> TerminalContext.JSONRPCErrorResponse {
        try JSONDecoder().decode(TerminalContext.JSONRPCErrorResponse.self, from: data)
    }

    private func waitUntilStarted(_ source: DispatcherStubSource) async {
        for _ in 0..<1_000 {
            if source.waitStartCount > 0 { return }
            await Task.yield()
        }
        Issue.record("Timed out waiting for broker source wait to start")
    }

    private func makeFixture(
        broker: TerminalContext.BrokerModel = .init(),
        dispatcherConfiguration: TerminalContext.BrokerDispatcherConfiguration = .init()
    ) -> DispatcherFixture {
        let source = DispatcherStubSource(
            topology: TerminalContext.TopologySnapshot(
                appInstanceID: appInstanceID,
                revision: .init(rawValue: 3),
                windows: [
                    .init(
                        id: .init(),
                        tabs: [
                            .init(
                                id: .init(),
                                panes: [
                                    .init(id: originPaneID),
                                    .init(id: sharedPaneID),
                                ]
                            ),
                        ]
                    ),
                ]
            ),
            metadata: [
                paneMetadata(id: originPaneID, sharing: .origin),
                paneMetadata(id: sharedPaneID, sharing: .notShared),
            ],
            commandsByPane: [
                originPaneID: [
                    command(id: runningCommandID, state: .running),
                    command(id: completedCommandID, state: .completed),
                ],
            ],
            content: TerminalContext.CommandContentSnapshot(
                commandID: completedCommandID,
                contentRevision: .init(rawValue: 3),
                state: .completed,
                text: "one\ntwo\nthree\n",
                truncatedBefore: false,
                truncatedAfter: false,
                byteCount: 14,
                trust: .untrustedTerminalOutput
            )
        )
        let controller = TerminalContextBrokerController(source: source, broker: broker)
        return DispatcherFixture(
            source: source,
            controller: controller,
            dispatcher: TerminalContextBrokerDispatcher(
                controller: controller,
                configuration: dispatcherConfiguration
            )
        )
    }

    private func paneMetadata(
        id: TerminalContext.PaneID,
        sharing: TerminalContext.SharingState,
        title: String = "pane"
    ) -> TerminalContext.PaneMetadata {
        TerminalContext.PaneMetadata(
            id: id,
            title: title,
            cwd: "/tmp/project",
            foregroundExecutable: "zsh",
            commandState: .idle,
            lastExitStatus: 0,
            isFocused: id == originPaneID,
            sharing: sharing
        )
    }

    private func command(
        id: TerminalContext.CommandID,
        state: TerminalContext.CommandState
    ) -> TerminalContext.CommandSummary {
        TerminalContext.CommandSummary(
            id: id,
            paneID: originPaneID,
            state: state,
            command: "true",
            cwd: "/tmp/project",
            startedAt: .init(rawValue: now),
            finishedAt: state == .completed ? .init(rawValue: now) : nil,
            exitStatus: state == .completed ? 0 : nil,
            contentRevision: .init(rawValue: 3),
            outputAvailable: true
        )
    }
}

@MainActor
private struct DispatcherFixture {
    let source: DispatcherStubSource
    let controller: TerminalContextBrokerController
    let dispatcher: TerminalContextBrokerDispatcher
}

private enum DispatcherWaitMode {
    case immediate
    case untilCancelled
    case controlled
}

@MainActor
private final class DispatcherStubSource: TerminalContextBrokerSource {
    var isEnabled = true
    var topology: TerminalContext.TopologySnapshot
    var metadata: [TerminalContext.PaneMetadata]
    var commandsByPane: [TerminalContext.PaneID: [TerminalContext.CommandSummary]]
    var content: TerminalContext.CommandContentSnapshot
    var contentError: TerminalContext.CommandContentError?
    var waitError: TerminalContext.WaitError?
    var waitMode: DispatcherWaitMode = .immediate
    private(set) var waitStartCount = 0
    private(set) var waitCancellationCount = 0
    private var waitContinuation: CheckedContinuation<
        TerminalContext.WaitResult,
        Error
    >?

    init(
        topology: TerminalContext.TopologySnapshot,
        metadata: [TerminalContext.PaneMetadata],
        commandsByPane: [TerminalContext.PaneID: [TerminalContext.CommandSummary]],
        content: TerminalContext.CommandContentSnapshot
    ) {
        self.topology = topology
        self.metadata = metadata
        self.commandsByPane = commandsByPane
        self.content = content
    }

    func topologySnapshot() -> TerminalContext.TopologySnapshot {
        topology
    }

    func paneMetadataSnapshot() -> [TerminalContext.PaneMetadata] {
        metadata
    }

    func commandSummaries(
        for paneID: TerminalContext.PaneID,
        limit: Int
    ) -> [TerminalContext.CommandSummary] {
        Array((commandsByPane[paneID] ?? []).prefix(limit))
    }

    func commandContent(
        for paneID: TerminalContext.PaneID,
        commandID: TerminalContext.CommandID,
        maxBytes: Int
    ) throws -> TerminalContext.CommandContentSnapshot {
        if let contentError { throw contentError }
        return content
    }

    func waitForChange(
        after revision: TerminalContext.Revision,
        timeoutMilliseconds: UInt64
    ) async throws -> TerminalContext.WaitResult {
        waitStartCount += 1
        if let waitError { throw waitError }
        switch waitMode {
        case .immediate:
            return waitResult(after: revision)
        case .untilCancelled:
            do {
                try await Task.sleep(nanoseconds: 60_000_000_000)
                return waitResult(after: revision)
            } catch is CancellationError {
                waitCancellationCount += 1
                throw CancellationError()
            }
        case .controlled:
            return try await withCheckedThrowingContinuation { continuation in
                waitContinuation = continuation
            }
        }
    }

    func resumeControlledWait() {
        let continuation = waitContinuation
        waitContinuation = nil
        continuation?.resume(returning: waitResult(after: topology.revision))
    }

    private func waitResult(
        after revision: TerminalContext.Revision
    ) -> TerminalContext.WaitResult {
        TerminalContext.WaitResult(
            revision: topology.revision,
            changed: revision < topology.revision,
            timedOut: revision == topology.revision,
            changes: TerminalContext.ChangeSummary(
                topologyChanged: true,
                commandPaneIDs: [],
                contentPaneIDs: [],
                metadataPaneIDs: [],
                privacyPaneIDs: [],
                truncatedBefore: false,
                truncatedPaneIDs: false
            )
        )
    }
}
