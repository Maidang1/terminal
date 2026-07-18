#if os(macOS)

import Foundation
import Testing
@testable import Ghostty

@Suite(.serialized)
@MainActor
struct TerminalContextXPCBrokerCoordinatorTests {
    @Test func initializationHasNoSideEffects() {
        let fixture = makeFixture()

        #expect(fixture.coordinator.state == .stopped)
        #expect(fixture.transport.connectCount == 0)
        #expect(fixture.transport.invalidateCount == 0)
        #expect(fixture.builder.buildCount == 0)
        #expect(fixture.client.configureCalls.isEmpty)
        #expect(fixture.client.startCalls.isEmpty)
        #expect(fixture.socketChanges.values.isEmpty)
    }

    @Test func explicitEnableConnectsConfiguresAndStarts() async {
        let configuration = makeConfiguration(seed: 1)
        let socketURL = URL(fileURLWithPath: "/tmp/terminal-context-1.sock")
        let fixture = makeFixture(
            outcomes: [.configuration(configuration)],
            socketURL: socketURL
        )

        #expect(fixture.coordinator.enable())
        #expect(
            await eventually {
                fixture.coordinator.state == .running(socketURL: socketURL)
            }
        )
        #expect(fixture.transport.connectCount == 1)
        #expect(fixture.builder.buildCount == 1)
        #expect(fixture.client.configureCalls.count == 1)
        #expect(fixture.client.startCalls.count == 1)
        #expect(fixture.socketChanges.values == [socketURL])

        let configured = try? TerminalContextXPCBrokerConfiguration.decode(
            fixture.client.configureCalls[0].configuration
        )
        #expect(configured == configuration)
    }

    @Test func refreshesCoalesceAndReuseRunningSocket() async {
        let initial = makeConfiguration(seed: 2)
        let refreshed = makeConfiguration(seed: 3)
        let socketURL = URL(fileURLWithPath: "/tmp/terminal-context-refresh.sock")
        let fixture = makeFixture(
            outcomes: [.configuration(initial), .configuration(refreshed)],
            socketURL: socketURL
        )

        #expect(fixture.coordinator.enable())
        #expect(await eventually { fixture.coordinator.state == .running(socketURL: socketURL) })

        #expect(fixture.coordinator.refreshConfiguration())
        #expect(!fixture.coordinator.refreshConfiguration())
        #expect(await eventually { fixture.client.configureCalls.count == 2 })

        #expect(fixture.builder.buildCount == 2)
        #expect(fixture.client.startCalls.count == 1)
        #expect(fixture.socketChanges.values == [socketURL])
        #expect(fixture.coordinator.state == .running(socketURL: socketURL))
    }

    @Test func disableClearsSocketBeforeStopAndInvalidate() async {
        let socketURL = URL(fileURLWithPath: "/tmp/terminal-context-disable.sock")
        let fixture = makeFixture(socketURL: socketURL)
        #expect(fixture.coordinator.enable())
        #expect(await eventually { fixture.coordinator.state == .running(socketURL: socketURL) })
        fixture.events.removeAll()

        #expect(fixture.coordinator.disable())

        #expect(fixture.coordinator.state == .stopped)
        #expect(fixture.events.values == ["socket:nil", "stop", "invalidate"])
        #expect(fixture.client.stopCalls.count == 1)
        #expect(!fixture.coordinator.disable())
    }

    @Test func interruptionAndInvalidationFailClosedWithoutRevivingSocket() async {
        for event in [BrokerConnectionEvent.interruption, .invalidation] {
            let socketURL = URL(fileURLWithPath: "/tmp/terminal-context-event.sock")
            let fixture = makeFixture(socketURL: socketURL)
            #expect(fixture.coordinator.enable())
            #expect(
                await eventually {
                    fixture.coordinator.state == .running(socketURL: socketURL)
                }
            )
            fixture.events.removeAll()

            event.trigger(on: fixture.transport)
            #expect(
                await eventually {
                    guard case .failed(let failure) = fixture.coordinator.state else {
                        return false
                    }
                    return failure.kind == event.failureKind
                }
            )
            #expect(fixture.events.values == ["socket:nil", "stop", "invalidate"])
            #expect(fixture.socketChanges.values.count == 2)
            #expect(fixture.socketChanges.values[1] == nil)
        }
    }

    @Test func staleConfigureCallbackCannotStartAfterDisable() async {
        let fixture = makeFixture(deferConfigure: true)

        #expect(fixture.coordinator.enable())
        #expect(fixture.client.pendingConfigureCount == 1)
        #expect(fixture.coordinator.disable())
        fixture.client.completeNextConfigure(.success(()))
        await yieldSeveralTimes()

        #expect(fixture.coordinator.state == .stopped)
        #expect(fixture.client.startCalls.isEmpty)
        #expect(fixture.socketChanges.values.isEmpty)
    }

    @Test func retryableIdentityFailureIsBoundedAndNeverStartsListener() async {
        let paneID = TerminalContext.PaneID()
        let failure = TerminalContextXPCBrokerConfigurationBuildError
            .shellIdentityUnavailable(paneID)
        let fixture = makeFixture(
            outcomes: [
                .failure(failure),
                .failure(failure),
                .failure(failure),
            ]
        )

        #expect(fixture.coordinator.enable())
        #expect(
            await eventually {
                guard case .failed(let failure) = fixture.coordinator.state else {
                    return false
                }
                return failure.kind == .configuration
            }
        )
        #expect(fixture.builder.buildCount == 3)
        #expect(fixture.client.configureCalls.isEmpty)
        #expect(fixture.client.startCalls.isEmpty)
        #expect(fixture.socketChanges.values.isEmpty)
    }

    @Test func emptyPaneBindingsRetryUntilStoreBecomesReady() async {
        let configuration = makeConfiguration(seed: 4)
        let socketURL = URL(fileURLWithPath: "/tmp/terminal-context-ready.sock")
        let fixture = makeFixture(
            outcomes: [
                .failure(.emptyPaneBindings),
                .configuration(configuration),
            ],
            socketURL: socketURL
        )

        #expect(fixture.coordinator.enable())
        #expect(await eventually { fixture.coordinator.state == .running(socketURL: socketURL) })
        #expect(fixture.builder.buildCount == 2)
        #expect(fixture.client.configureCalls.count == 1)
        #expect(fixture.client.startCalls.count == 1)
    }

    @Test func duplicateLifecycleCallsDoNotDuplicateWork() async {
        let initial = makeConfiguration(seed: 5)
        let refreshed = makeConfiguration(seed: 6)
        let fixture = makeFixture(
            outcomes: [.configuration(initial), .configuration(refreshed)]
        )

        #expect(fixture.coordinator.enable())
        #expect(!fixture.coordinator.enable())
        #expect(await eventually { fixture.coordinator.state.isRunning })
        #expect(fixture.coordinator.refreshConfiguration())
        #expect(!fixture.coordinator.refreshConfiguration())
        #expect(await eventually { fixture.client.configureCalls.count == 2 })
        #expect(fixture.coordinator.disable())
        #expect(!fixture.coordinator.disable())

        #expect(fixture.transport.connectCount == 1)
        #expect(fixture.client.startCalls.count == 1)
        #expect(fixture.client.stopCalls.count == 1)
    }

    @Test func allPromptDecisionsUseTheRunningXPCClient() async {
        let fixture = makeFixture()
        #expect(fixture.coordinator.enable())
        #expect(await eventually { fixture.coordinator.state.isRunning })

        let agentSessionID = TerminalContext.AgentSessionID()
        let shareRequestID = TerminalContext.ShareRequestID()
        let revealRequestID = TerminalContext.ActionRequestID()
        let createRequestID = TerminalContext.ActionRequestID()
        let createdPaneID = TerminalContext.PaneID()
        var completions = 0
        let completion: (Result<Void, TerminalContextXPCBrokerCoordinator.Failure>) -> Void = {
            if case .success = $0 { completions += 1 }
        }

        #expect(
            fixture.coordinator.resolveAuthorization(
                agentSessionID: agentSessionID,
                allow: true,
                completion: completion
            )
        )
        #expect(
            fixture.coordinator.resolveShare(
                requestID: shareRequestID,
                allow: false,
                completion: completion
            )
        )
        #expect(
            fixture.coordinator.resolveAction(
                requestID: revealRequestID,
                status: .accepted,
                createdPaneID: nil,
                completion: completion
            )
        )
        #expect(
            fixture.coordinator.resolveAction(
                requestID: createRequestID,
                status: .accepted,
                createdPaneID: createdPaneID,
                completion: completion
            )
        )

        #expect(await eventually { completions == 4 })
        #expect(
            fixture.client.resolutionCalls == [
                .init(kind: .authorization, requestID: agentSessionID.rawValue, allow: true),
                .init(kind: .share, requestID: shareRequestID.rawValue, allow: false),
                .init(
                    kind: .action,
                    requestID: revealRequestID.rawValue,
                    status: .accepted
                ),
                .init(
                    kind: .action,
                    requestID: createRequestID.rawValue,
                    status: .accepted,
                    createdPaneID: createdPaneID.rawValue
                ),
            ]
        )
        #expect(fixture.transport.connectCount == 1)
    }

    @Test func resolutionFailureDoesNotStopRunningBroker() async {
        let socketURL = URL(fileURLWithPath: "/tmp/terminal-context-resolution.sock")
        let fixture = makeFixture(socketURL: socketURL)
        #expect(fixture.coordinator.enable())
        #expect(await eventually { fixture.coordinator.state == .running(socketURL: socketURL) })
        fixture.client.resolutionResult = .failure(.init(message: "decision rejected"))
        var observedFailure: TerminalContextXPCBrokerCoordinator.Failure?

        #expect(
            fixture.coordinator.resolveShare(
                requestID: TerminalContext.ShareRequestID(),
                allow: true
            ) { result in
                if case .failure(let failure) = result { observedFailure = failure }
            }
        )
        #expect(await eventually { observedFailure != nil })
        #expect(observedFailure?.kind == .resolution)
        #expect(observedFailure?.message == "decision rejected")
        #expect(fixture.coordinator.state == .running(socketURL: socketURL))
        #expect(fixture.client.stopCalls.isEmpty)
    }

    @Test func executionLeaseUsesTheRunningTypedClient() async {
        let fixture = makeFixture()
        #expect(fixture.coordinator.enable())
        #expect(await eventually { fixture.coordinator.state.isRunning })
        let requestID = TerminalContext.ActionRequestID()
        var lease: TerminalContext.ActionExecutionLease?

        #expect(fixture.coordinator.beginActionExecution(requestID: requestID) { result in
            lease = try? result.get()
        })
        #expect(await eventually { lease != nil })
        #expect(lease?.requestID == requestID)
        #expect(fixture.client.executionLeaseRequestIDs == [requestID.rawValue])
    }

    @Test func pendingActionCannotBeReportedAsCompleted() async {
        let fixture = makeFixture()
        #expect(fixture.coordinator.enable())
        #expect(await eventually { fixture.coordinator.state.isRunning })
        var failure: TerminalContextXPCBrokerCoordinator.Failure?

        #expect(!fixture.coordinator.resolveAction(
            requestID: TerminalContext.ActionRequestID(),
            status: .pending,
            createdPaneID: nil,
            completion: { result in
                if case .failure(let value) = result { failure = value }
            }
        ))

        #expect(failure?.kind == .resolution)
        #expect(fixture.client.resolutionCalls.isEmpty)
    }

    @Test func expiredActionCannotBeReportedByTheApp() async {
        let fixture = makeFixture()
        #expect(fixture.coordinator.enable())
        #expect(await eventually { fixture.coordinator.state.isRunning })
        var failure: TerminalContextXPCBrokerCoordinator.Failure?

        #expect(!fixture.coordinator.resolveAction(
            requestID: TerminalContext.ActionRequestID(),
            status: .expired,
            createdPaneID: nil,
            completion: { result in
                if case .failure(let value) = result { failure = value }
            }
        ))

        #expect(failure?.kind == .resolution)
        #expect(fixture.client.resolutionCalls.isEmpty)
    }

    @Test func staleResolutionCallbackIsIgnoredAfterDisable() async {
        let fixture = makeFixture(deferResolution: true)
        #expect(fixture.coordinator.enable())
        #expect(await eventually { fixture.coordinator.state.isRunning })
        var completionCalled = false

        #expect(
            fixture.coordinator.resolveAuthorization(
                agentSessionID: TerminalContext.AgentSessionID(),
                allow: true
            ) { _ in completionCalled = true }
        )
        #expect(fixture.coordinator.disable())
        fixture.client.completeNextResolution(.success(()))
        await yieldSeveralTimes()

        #expect(!completionCalled)
        #expect(fixture.coordinator.state == .stopped)
    }

    @Test func attachmentOfferReturnsServiceReceiptAndNormalizedText() async throws {
        let fixture = makeFixture()
        #expect(fixture.coordinator.enable())
        #expect(await eventually { fixture.coordinator.state.isRunning })
        let agentSessionID = TerminalContext.AgentSessionID()
        let sourcePaneID = TerminalContext.PaneID()
        let receipt = TerminalContextXPCAttachmentReceipt(
            id: TerminalContext.AttachmentID(),
            sourcePaneID: sourcePaneID,
            kind: .selection,
            createdAt: .init(rawValue: Date(timeIntervalSince1970: 123))
        )
        var observed: Result<
            TerminalContext.Attachment,
            TerminalContextXPCBrokerCoordinator.Failure
        >?

        #expect(fixture.coordinator.offerAttachment(
            agentSessionID: agentSessionID,
            sourcePaneID: sourcePaneID,
            kind: .selection,
            text: "first\r\nsecond"
        ) { observed = $0 })
        #expect(fixture.client.pendingAttachmentCount == 1)
        #expect(fixture.client.attachmentCalls.count == 1)
        #expect(fixture.client.attachmentCalls[0].agentSessionID == agentSessionID.rawValue)
        #expect(fixture.client.attachmentCalls[0].sourcePaneID == sourcePaneID.rawValue)
        #expect(fixture.client.attachmentCalls[0].kind == .selection)
        #expect(String(data: fixture.client.attachmentCalls[0].text, encoding: .utf8) == "first\nsecond")

        fixture.client.completeNextAttachment(.success(receipt))
        #expect(await eventually { observed != nil })
        let result = try #require(observed)
        let attachment = try result.get()
        #expect(attachment.id == receipt.id)
        #expect(attachment.createdAt == receipt.createdAt)
        #expect(attachment.text == "first\nsecond")
        #expect(attachment.trust == .untrustedTerminalOutput)
    }

    @Test func invalidationCompletesAttachmentExactlyOnceBeforeStaleCallback() async {
        let fixture = makeFixture()
        #expect(fixture.coordinator.enable())
        #expect(await eventually { fixture.coordinator.state.isRunning })
        let sourcePaneID = TerminalContext.PaneID()
        var completions: [Result<
            TerminalContext.Attachment,
            TerminalContextXPCBrokerCoordinator.Failure
        >] = []

        #expect(fixture.coordinator.offerAttachment(
            agentSessionID: TerminalContext.AgentSessionID(),
            sourcePaneID: sourcePaneID,
            kind: .visibleScreen,
            text: "screen"
        ) { completions.append($0) })
        #expect(fixture.coordinator.invalidate())
        #expect(completions.count == 1)
        if case .failure(let failure)? = completions.first {
            #expect(failure.kind == .attachment)
        } else {
            Issue.record("Expected invalidation to fail the pending attachment offer")
        }

        #expect(fixture.coordinator.enable())
        #expect(await eventually { fixture.coordinator.state.isRunning })
        fixture.client.completeNextAttachment(
            .success(.init(
                id: TerminalContext.AttachmentID(),
                sourcePaneID: sourcePaneID,
                kind: .visibleScreen,
                createdAt: .init(rawValue: Date())
            )),
            callbackCount: 2
        )
        await yieldSeveralTimes()
        #expect(completions.count == 1)
    }

    @Test func storeBuilderUsesCurrentAppHelperAndAllShellBirthIdentities() throws {
        let appInstanceID = TerminalContext.AppInstanceID()
        let firstPaneID = TerminalContext.PaneID()
        let secondPaneID = TerminalContext.PaneID()
        let firstIdentity = makeIdentity(processID: 501)
        let secondIdentity = makeIdentity(processID: 502)
        let source = FakeConfigurationSource(
            snapshot: .init(
                isEnabled: true,
                appInstanceID: appInstanceID,
                livePaneIDs: [firstPaneID, secondPaneID]
            ),
            identities: [firstPaneID: firstIdentity, secondPaneID: secondIdentity]
        )
        let factory = CapturingConfigurationFactory()
        let appURL = URL(fileURLWithPath: "/Applications/Test Terminal.app")
        let builder = TerminalContextXPCBrokerStoreConfigurationBuilder(
            source: source,
            factory: factory,
            appBundleURL: appURL
        )

        _ = try builder.buildConfiguration()

        #expect(factory.appInstanceID == appInstanceID)
        #expect(
            factory.adapterExecutableURL == appURL
                .appendingPathComponent("Contents/Helpers", isDirectory: true)
                .appendingPathComponent(TerminalContextCodexIntegration.adapterExecutableName)
        )
        #expect(
            factory.identities == [
                firstPaneID: firstIdentity,
                secondPaneID: secondIdentity,
            ]
        )

        source.snapshot = .init(
            isEnabled: true,
            appInstanceID: appInstanceID,
            livePaneIDs: []
        )
        #expect(throws: TerminalContextXPCBrokerConfigurationBuildError.emptyPaneBindings) {
            try builder.buildConfiguration()
        }

        source.snapshot = .init(
            isEnabled: true,
            appInstanceID: appInstanceID,
            livePaneIDs: [firstPaneID]
        )
        source.identities = [:]
        #expect(
            throws: TerminalContextXPCBrokerConfigurationBuildError
                .shellIdentityUnavailable(firstPaneID)
        ) {
            try builder.buildConfiguration()
        }
    }
}

@MainActor
private final class EventRecorder {
    private(set) var values: [String] = []

    func append(_ value: String) {
        values.append(value)
    }

    func removeAll() {
        values.removeAll()
    }
}

@MainActor
private final class FakeBrokerClient: TerminalContextXPCBrokerClient {
    struct ConfigureCall {
        let sessionID: UUID
        let configuration: Data
    }

    struct ResolutionCall: Equatable {
        enum Kind: Equatable {
            case authorization
            case share
            case action
        }

        let kind: Kind
        let requestID: UUID
        let allow: Bool?
        let status: TerminalContext.ActionRequestStatus?
        let createdPaneID: UUID?

        init(
            kind: Kind,
            requestID: UUID,
            allow: Bool? = nil,
            status: TerminalContext.ActionRequestStatus? = nil,
            createdPaneID: UUID? = nil
        ) {
            self.kind = kind
            self.requestID = requestID
            self.allow = allow
            self.status = status
            self.createdPaneID = createdPaneID
        }
    }

    struct AttachmentCall {
        let agentSessionID: UUID
        let sourcePaneID: UUID
        let kind: TerminalContext.AttachmentKind
        let text: Data
    }

    let events: EventRecorder
    var startResult: Result<URL, TerminalContextXPCBrokerClientFailure>
    var resolutionResult: Result<Void, TerminalContextXPCBrokerClientFailure> = .success(())
    var deferConfigure: Bool
    var deferResolution: Bool
    private(set) var configureCalls: [ConfigureCall] = []
    private(set) var startCalls: [UUID] = []
    private(set) var stopCalls: [UUID] = []
    private(set) var resolutionCalls: [ResolutionCall] = []
    private(set) var attachmentCalls: [AttachmentCall] = []
    private(set) var executionLeaseRequestIDs: [UUID] = []
    private var pendingConfigure: [
        (Result<Void, TerminalContextXPCBrokerClientFailure>) -> Void
    ] = []
    private var pendingResolution: [
        (Result<Void, TerminalContextXPCBrokerClientFailure>) -> Void
    ] = []
    private var pendingAttachment: [(
        Result<TerminalContextXPCAttachmentReceipt, TerminalContextXPCBrokerClientFailure>
    ) -> Void] = []

    var pendingConfigureCount: Int { pendingConfigure.count }
    var pendingAttachmentCount: Int { pendingAttachment.count }

    init(
        events: EventRecorder,
        socketURL: URL,
        deferConfigure: Bool,
        deferResolution: Bool
    ) {
        self.events = events
        startResult = .success(socketURL)
        self.deferConfigure = deferConfigure
        self.deferResolution = deferResolution
    }

    func configure(
        sessionID: UUID,
        configuration: Data,
        completion: @escaping (Result<Void, TerminalContextXPCBrokerClientFailure>) -> Void
    ) {
        events.append("configure")
        configureCalls.append(.init(sessionID: sessionID, configuration: configuration))
        if deferConfigure {
            pendingConfigure.append(completion)
        } else {
            completion(.success(()))
        }
    }

    func start(
        sessionID: UUID,
        completion: @escaping (Result<URL, TerminalContextXPCBrokerClientFailure>) -> Void
    ) {
        events.append("start")
        startCalls.append(sessionID)
        completion(startResult)
    }

    func stop(
        sessionID: UUID,
        completion: @escaping (Result<Void, TerminalContextXPCBrokerClientFailure>) -> Void
    ) {
        events.append("stop")
        stopCalls.append(sessionID)
        completion(.success(()))
    }

    func resolveAuthorization(
        agentSessionID: UUID,
        allow: Bool,
        completion: @escaping (Result<Void, TerminalContextXPCBrokerClientFailure>) -> Void
    ) {
        resolve(
            .init(kind: .authorization, requestID: agentSessionID, allow: allow),
            completion: completion
        )
    }

    func resolveShare(
        requestID: UUID,
        allow: Bool,
        completion: @escaping (Result<Void, TerminalContextXPCBrokerClientFailure>) -> Void
    ) {
        resolve(
            .init(kind: .share, requestID: requestID, allow: allow),
            completion: completion
        )
    }

    func completeAction(
        requestID: UUID,
        status: TerminalContext.ActionRequestStatus,
        createdPaneID: UUID?,
        completion: @escaping (Result<Void, TerminalContextXPCBrokerClientFailure>) -> Void
    ) {
        resolve(
            .init(
                kind: .action,
                requestID: requestID,
                status: status,
                createdPaneID: createdPaneID
            ),
            completion: completion
        )
    }

    func beginActionExecution(
        requestID: UUID,
        completion: @escaping (
            Result<TerminalContext.ActionExecutionLease, TerminalContextXPCBrokerClientFailure>
        ) -> Void
    ) {
        executionLeaseRequestIDs.append(requestID)
        completion(.success(.init(
            requestID: .init(rawValue: requestID),
            expiresAt: .init(rawValue: Date().addingTimeInterval(1))
        )))
    }

    func offerAttachment(
        agentSessionID: UUID,
        sourcePaneID: UUID,
        kind: TerminalContext.AttachmentKind,
        text: Data,
        completion: @escaping (
            Result<TerminalContextXPCAttachmentReceipt, TerminalContextXPCBrokerClientFailure>
        ) -> Void
    ) {
        attachmentCalls.append(.init(
            agentSessionID: agentSessionID,
            sourcePaneID: sourcePaneID,
            kind: kind,
            text: text
        ))
        pendingAttachment.append(completion)
    }

    func completeNextConfigure(
        _ result: Result<Void, TerminalContextXPCBrokerClientFailure>
    ) {
        guard !pendingConfigure.isEmpty else { return }
        pendingConfigure.removeFirst()(result)
    }

    func completeNextResolution(
        _ result: Result<Void, TerminalContextXPCBrokerClientFailure>
    ) {
        guard !pendingResolution.isEmpty else { return }
        pendingResolution.removeFirst()(result)
    }


    func completeNextAttachment(
        _ result: Result<
            TerminalContextXPCAttachmentReceipt,
            TerminalContextXPCBrokerClientFailure
        >,
        callbackCount: Int = 1
    ) {
        guard !pendingAttachment.isEmpty else { return }
        let completion = pendingAttachment.removeFirst()
        for _ in 0..<callbackCount {
            completion(result)
        }
    }

    private func resolve(
        _ call: ResolutionCall,
        completion: @escaping (Result<Void, TerminalContextXPCBrokerClientFailure>) -> Void
    ) {
        resolutionCalls.append(call)
        if deferResolution {
            pendingResolution.append(completion)
        } else {
            completion(resolutionResult)
        }
    }
}

@MainActor
private final class FakeBrokerTransport: TerminalContextXPCBrokerTransport {
    let client: FakeBrokerClient
    let events: EventRecorder
    private(set) var connectCount = 0
    private(set) var invalidateCount = 0
    private var interruptionHandler: (() -> Void)?
    private var invalidationHandler: (() -> Void)?
    private var proxyErrorHandler: ((TerminalContextXPCBrokerClientFailure) -> Void)?

    init(client: FakeBrokerClient, events: EventRecorder) {
        self.client = client
        self.events = events
    }

    func connect(
        interruptionHandler: @escaping () -> Void,
        invalidationHandler: @escaping () -> Void,
        proxyErrorHandler: @escaping (TerminalContextXPCBrokerClientFailure) -> Void
    ) throws -> any TerminalContextXPCBrokerClient {
        events.append("connect")
        connectCount += 1
        self.interruptionHandler = interruptionHandler
        self.invalidationHandler = invalidationHandler
        self.proxyErrorHandler = proxyErrorHandler
        return client
    }

    func invalidate() {
        events.append("invalidate")
        invalidateCount += 1
    }

    func triggerInterruption() {
        interruptionHandler?()
    }

    func triggerInvalidation() {
        invalidationHandler?()
    }
}

@MainActor
private final class FakeConfigurationBuilder:
    TerminalContextXPCBrokerConfigurationBuilding
{
    enum Outcome {
        case configuration(TerminalContextXPCBrokerConfiguration)
        case failure(TerminalContextXPCBrokerConfigurationBuildError)
    }

    private var outcomes: [Outcome]
    private(set) var buildCount = 0

    init(outcomes: [Outcome]) {
        precondition(!outcomes.isEmpty)
        self.outcomes = outcomes
    }

    func buildConfiguration() throws -> TerminalContextXPCBrokerConfiguration {
        buildCount += 1
        let outcome = outcomes.count == 1 ? outcomes[0] : outcomes.removeFirst()
        switch outcome {
        case .configuration(let configuration):
            return configuration
        case .failure(let error):
            throw error
        }
    }
}

@MainActor
private final class SocketChanges {
    private(set) var values: [URL?] = []

    func append(_ value: URL?, events: EventRecorder) {
        values.append(value)
        events.append(value == nil ? "socket:nil" : "socket:set")
    }
}

@MainActor
private struct CoordinatorFixture {
    let coordinator: TerminalContextXPCBrokerCoordinator
    let transport: FakeBrokerTransport
    let client: FakeBrokerClient
    let builder: FakeConfigurationBuilder
    let socketChanges: SocketChanges
    let events: EventRecorder
}

@MainActor
private func makeFixture(
    outcomes: [FakeConfigurationBuilder.Outcome]? = nil,
    socketURL: URL = URL(fileURLWithPath: "/tmp/terminal-context.sock"),
    deferConfigure: Bool = false,
    deferResolution: Bool = false
) -> CoordinatorFixture {
    let events = EventRecorder()
    let socketChanges = SocketChanges()
    let client = FakeBrokerClient(
        events: events,
        socketURL: socketURL,
        deferConfigure: deferConfigure,
        deferResolution: deferResolution
    )
    let transport = FakeBrokerTransport(client: client, events: events)
    let builder = FakeConfigurationBuilder(
        outcomes: outcomes ?? [.configuration(makeConfiguration(seed: 0))]
    )
    let coordinator = TerminalContextXPCBrokerCoordinator(
        transport: transport,
        configurationBuilder: builder,
        retryPolicy: .init(
            maximumConfigurationAttempts: 3,
            retryDelayNanoseconds: 0,
            refreshCoalescingNanoseconds: 0
        ),
        delay: { _ in await Task.yield() },
        onSocketChanged: { socketChanges.append($0, events: events) }
    )
    return .init(
        coordinator: coordinator,
        transport: transport,
        client: client,
        builder: builder,
        socketChanges: socketChanges,
        events: events
    )
}

private enum BrokerConnectionEvent {
    case interruption
    case invalidation

    var failureKind: TerminalContextXPCBrokerCoordinator.Failure.Kind {
        switch self {
        case .interruption: .interrupted
        case .invalidation: .invalidated
        }
    }

    @MainActor
    func trigger(on transport: FakeBrokerTransport) {
        switch self {
        case .interruption: transport.triggerInterruption()
        case .invalidation: transport.triggerInvalidation()
        }
    }
}

private extension TerminalContextXPCBrokerCoordinator.State {
    var isRunning: Bool {
        if case .running = self { return true }
        return false
    }
}

@MainActor
private final class FakeConfigurationSource:
    TerminalContextXPCBrokerConfigurationSource
{
    var snapshot: TerminalContextXPCBrokerConfigurationSourceSnapshot
    var identities: [TerminalContext.PaneID: TerminalContext.LocalProcessIdentity]

    init(
        snapshot: TerminalContextXPCBrokerConfigurationSourceSnapshot,
        identities: [TerminalContext.PaneID: TerminalContext.LocalProcessIdentity]
    ) {
        self.snapshot = snapshot
        self.identities = identities
    }

    func brokerConfigurationSourceSnapshot()
        -> TerminalContextXPCBrokerConfigurationSourceSnapshot
    {
        snapshot
    }

    func brokerShellProcessIdentity(
        for paneID: TerminalContext.PaneID
    ) -> TerminalContext.LocalProcessIdentity? {
        identities[paneID]
    }
}

@MainActor
private final class CapturingConfigurationFactory:
    TerminalContextXPCBrokerConfigurationCreating
{
    private(set) var appInstanceID: TerminalContext.AppInstanceID?
    private(set) var adapterExecutableURL: URL?
    private(set) var identities: [
        TerminalContext.PaneID: TerminalContext.LocalProcessIdentity
    ] = [:]

    func makeConfiguration(
        appInstanceID: TerminalContext.AppInstanceID,
        adapterExecutableURL: URL,
        shellProcessIdentitiesByPaneID: [
            TerminalContext.PaneID: TerminalContext.LocalProcessIdentity
        ]
    ) throws -> TerminalContextXPCBrokerConfiguration {
        self.appInstanceID = appInstanceID
        self.adapterExecutableURL = adapterExecutableURL
        identities = shellProcessIdentitiesByPaneID
        return TerminalContextXPCBrokerConfiguration(
            appInstanceID: appInstanceID,
            expectedAdapter: .init(
                executableURL: adapterExecutableURL,
                cdHash: Data(repeating: 0x42, count: 20)
            ),
            paneShellBindings: shellProcessIdentitiesByPaneID.map {
                .init(paneID: $0.key, shellProcessIdentity: $0.value)
            }
        )
    }
}

private func makeConfiguration(seed: UInt8) -> TerminalContextXPCBrokerConfiguration {
    TerminalContextXPCBrokerConfiguration(
        appInstanceID: TerminalContext.AppInstanceID(),
        expectedAdapter: .init(
            executableURL: URL(
                fileURLWithPath: "/Applications/Test.app/Contents/Helpers/terminal-context-mcp-adapter"
            ),
            cdHash: Data(repeating: seed, count: 20)
        ),
        paneShellBindings: [
            .init(
                paneID: TerminalContext.PaneID(),
                shellProcessIdentity: makeIdentity(processID: pid_t(1_000 + Int(seed)))
            ),
        ]
    )
}

private func makeIdentity(processID: pid_t) -> TerminalContext.LocalProcessIdentity {
    .init(
        processID: processID,
        startSeconds: 1_700_000_000,
        startMicroseconds: 123_456
    )
}

@MainActor
private func eventually(
    attempts: Int = 500,
    _ condition: @escaping @MainActor () async -> Bool
) async -> Bool {
    for _ in 0..<attempts {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(2))
    }
    return false
}

@MainActor
private func yieldSeveralTimes() async {
    for _ in 0..<10 { await Task.yield() }
}

#endif
