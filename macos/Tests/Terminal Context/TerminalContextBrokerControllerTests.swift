import Foundation
import Testing
@testable import Ghostty

@MainActor
struct TerminalContextBrokerControllerTests {
    private let appInstanceID = TerminalContext.AppInstanceID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000401")!
    )
    private let originPaneID = TerminalContext.PaneID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000402")!
    )
    private let sharedPaneID = TerminalContext.PaneID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000403")!
    )
    private let connectionID = TerminalContext.BrokerConnectionID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000404")!
    )
    private let completedCommandID = TerminalContext.CommandID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000405")!
    )
    private let runningCommandID = TerminalContext.CommandID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000406")!
    )
    private let laterCommandID = TerminalContext.CommandID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000407")!
    )
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    @Test func connectFreezesOriginFenceAndCoalescesAuthorizationPrompt() throws {
        let source = makeSource()
        source.commandsByPane[originPaneID] = [
            command(id: runningCommandID, paneID: originPaneID, state: .running),
            command(id: completedCommandID, paneID: originPaneID, state: .completed),
        ]
        let controller = TerminalContextBrokerController(source: source)
        var prompts: [TerminalContext.BrokerAuthorizationPrompt] = []
        controller.onAuthorizationPrompt = { prompts.append($0) }

        let waiting = try controller.connect(
            connectionID: connectionID,
            originPaneID: originPaneID,
            at: now
        )
        #expect(waiting.state == .authorizationRequired)
        #expect(prompts.count == 1)
        _ = try controller.authorize(connectionID, at: now)

        source.commandsByPane[originPaneID]?.insert(
            command(id: laterCommandID, paneID: originPaneID, state: .completed),
            at: 0
        )
        let commands = try controller.commands(
            paneID: originPaneID,
            for: connectionID,
            at: now
        )
        #expect(commands.map(\.id) == [completedCommandID])
        #expect(throws: TerminalContext.BrokerError.selfObservationDenied) {
            try controller.commandContent(
                paneID: originPaneID,
                commandID: runningCommandID,
                for: connectionID,
                at: now
            )
        }
    }

    @Test func sharePromptCoalescesAndGrantChangesOnlySessionView() throws {
        let source = makeSource()
        source.commandsByPane[sharedPaneID] = [
            command(id: completedCommandID, paneID: sharedPaneID, state: .completed),
        ]
        let controller = try activeController(source: source)
        var prompts: [TerminalContext.BrokerSharePrompt] = []
        controller.onSharePrompt = { prompts.append($0) }

        for _ in 0..<2 {
            #expect(throws: TerminalContext.BrokerError.sharingRequired) {
                try controller.commands(
                    paneID: sharedPaneID,
                    for: connectionID,
                    at: now
                )
            }
        }
        #expect(prompts.count == 1)

        let prompt = try #require(prompts.first)
        _ = try controller.resolveShareRequest(prompt.requestID, allow: true, at: now)
        #expect(
            try controller.commands(
                paneID: sharedPaneID,
                for: connectionID,
                at: now
            ).map(\.id) == [completedCommandID]
        )

        let surfaces = try controller.surfaces(for: connectionID, at: now)
        #expect(surfaces.panes.first { $0.id == originPaneID }?.sharing == .origin)
        #expect(surfaces.panes.first { $0.id == sharedPaneID }?.sharing == .shared)
        #expect(source.metadata.first { $0.id == sharedPaneID }?.sharing == .notShared)
    }

    @Test func currentPrivateStateRevokesGrantBeforeAnyContentRead() throws {
        let source = makeSource()
        source.commandsByPane[sharedPaneID] = [
            command(id: completedCommandID, paneID: sharedPaneID, state: .completed),
        ]
        let controller = try activeController(source: source)
        var prompt: TerminalContext.BrokerSharePrompt?
        controller.onSharePrompt = { prompt = $0 }

        #expect(throws: TerminalContext.BrokerError.sharingRequired) {
            try controller.commands(
                paneID: sharedPaneID,
                for: connectionID,
                at: now
            )
        }
        let requestID = try #require(prompt?.requestID)
        _ = try controller.resolveShareRequest(requestID, allow: true, at: now)

        source.metadata = source.metadata.map {
            $0.id == sharedPaneID ? .privateContext(id: sharedPaneID) : $0
        }
        #expect(throws: TerminalContext.BrokerError.privateContext) {
            try controller.commands(
                paneID: sharedPaneID,
                for: connectionID,
                at: now
            )
        }
        #expect(controller.sessionSnapshot(for: connectionID)?.grantedPaneIDs.isEmpty == true)
    }

    @Test func disabledSourceRevokesLiveSession() throws {
        let source = makeSource()
        let controller = try activeController(source: source)
        source.isEnabled = false

        #expect(throws: TerminalContext.BrokerError.serviceDisabled) {
            try controller.surfaces(for: connectionID, at: now)
        }
        #expect(controller.sessionSnapshot(for: connectionID)?.state == .revoked)
    }

    @Test func privateOriginCannotCreateAgentSession() throws {
        let source = makeSource()
        source.metadata = source.metadata.map {
            $0.id == originPaneID ? .privateContext(id: originPaneID) : $0
        }
        let controller = TerminalContextBrokerController(source: source)

        #expect(throws: TerminalContext.BrokerError.privateContext) {
            try controller.connect(
                connectionID: connectionID,
                originPaneID: originPaneID,
                at: now
            )
        }
        #expect(controller.sessionSnapshot(for: connectionID) == nil)
    }

    @Test func enteringPrivateContextRevokesOriginSession() throws {
        let source = makeSource()
        let controller = try activeController(source: source)
        var endedConnectionID: TerminalContext.BrokerConnectionID?
        controller.onSessionEnded = { endedConnectionID = $0 }

        source.metadata = source.metadata.map {
            $0.id == originPaneID ? .privateContext(id: originPaneID) : $0
        }
        #expect(throws: TerminalContext.BrokerError.sessionInactive(.revoked)) {
            try controller.surfaces(for: connectionID, at: now)
        }

        #expect(controller.sessionSnapshot(for: connectionID)?.state == .revoked)
        #expect(endedConnectionID == connectionID)
    }

    @Test func transientPrivateOriginCannotRestoreSessionAuthority() throws {
        let source = makeSource()
        let controller = TerminalContextBrokerController(source: source)
        _ = try controller.connect(
            connectionID: connectionID,
            originPaneID: originPaneID,
            at: now
        )

        controller.privacyStateDidChange(true, for: originPaneID, at: now)
        controller.privacyStateDidChange(false, for: originPaneID, at: now)

        #expect(throws: TerminalContext.BrokerError.sessionInactive(.revoked)) {
            try controller.authorize(connectionID, at: now)
        }
        #expect(controller.sessionSnapshot(for: connectionID)?.state == .revoked)
    }

    @Test func invalidCommandLimitIsRejectedBeforeStoreRead() throws {
        let source = makeSource()
        let controller = try activeController(source: source)

        #expect(
            throws: TerminalContext.BrokerControllerError.invalidCommandLimit(
                requested: 101,
                maximum: 100
            )
        ) {
            try controller.commands(
                paneID: originPaneID,
                limit: 101,
                for: connectionID,
                at: now
            )
        }
    }

    @Test func waitDoesNotReturnAfterSessionDisconnect() async throws {
        let source = makeSource()
        source.suspendWaits = true
        let controller = try activeController(source: source)

        let wait = Task { @MainActor in
            try await controller.waitForChange(
                after: TerminalContext.Revision(rawValue: 1),
                for: connectionID,
                at: now
            )
        }
        while !source.hasPendingWait {
            await Task.yield()
        }

        controller.disconnect(connectionID, at: now)
        source.resumeWait()

        do {
            _ = try await wait.value
            Issue.record("wait returned after its session disconnected")
        } catch let error as TerminalContext.BrokerError {
            #expect(error == .connectionNotFound)
        }
    }

    @Test func userOfferedAttachmentsAreConsumedOnceAndAuditedWithoutContent() throws {
        let source = makeSource()
        let controller = try activeController(source: source)

        let offered = try controller.offerAttachmentFromUserAction(
            paneID: sharedPaneID,
            kind: .selection,
            text: "selected output",
            for: connectionID,
            at: now
        )

        #expect(
            try controller.consumeAttachments(for: connectionID, at: now) == [offered]
        )
        #expect(try controller.consumeAttachments(for: connectionID, at: now).isEmpty)
        #expect(controller.auditRecords.contains {
            $0.kind == .attachmentOffered &&
                $0.paneID == sharedPaneID &&
                $0.sessionID != nil
        })
        #expect(controller.auditRecords.contains {
            $0.kind == .attachmentConsumed &&
                $0.errorCode == nil
        })
    }

    @Test func privateTransitionDeletesQueuedAttachments() throws {
        let source = makeSource()
        let controller = try activeController(source: source)
        _ = try controller.offerAttachmentFromUserAction(
            paneID: sharedPaneID,
            kind: .visibleScreen,
            text: "visible output",
            for: connectionID,
            at: now
        )

        source.metadata = source.metadata.map {
            $0.id == sharedPaneID ? .privateContext(id: sharedPaneID) : $0
        }
        controller.privacyStateDidChange(true, for: sharedPaneID, at: now)

        #expect(try controller.consumeAttachments(for: connectionID, at: now).isEmpty)
        #expect(throws: TerminalContext.BrokerError.privateContext) {
            try controller.offerAttachmentFromUserAction(
                paneID: sharedPaneID,
                kind: .selection,
                text: "secret",
                for: connectionID,
                at: now
            )
        }
    }

    private func activeController(
        source: StubBrokerSource
    ) throws -> TerminalContextBrokerController {
        let controller = TerminalContextBrokerController(source: source)
        _ = try controller.connect(
            connectionID: connectionID,
            originPaneID: originPaneID,
            at: now
        )
        _ = try controller.authorize(connectionID, at: now)
        return controller
    }

    private func makeSource() -> StubBrokerSource {
        StubBrokerSource(
            topology: TerminalContext.TopologySnapshot(
                appInstanceID: appInstanceID,
                revision: TerminalContext.Revision(rawValue: 1),
                windows: [
                    TerminalContext.TopologySnapshot.Window(
                        id: TerminalContext.WindowID(),
                        tabs: [
                            TerminalContext.TopologySnapshot.Tab(
                                id: TerminalContext.TabID(),
                                panes: [
                                    TerminalContext.TopologySnapshot.Pane(id: originPaneID),
                                    TerminalContext.TopologySnapshot.Pane(id: sharedPaneID),
                                ]
                            ),
                        ]
                    ),
                ]
            ),
            metadata: [
                paneMetadata(id: originPaneID, title: "agent"),
                paneMetadata(id: sharedPaneID, title: "tests"),
            ]
        )
    }

    private func paneMetadata(
        id: TerminalContext.PaneID,
        title: String
    ) -> TerminalContext.PaneMetadata {
        TerminalContext.PaneMetadata(
            id: id,
            title: title,
            cwd: "/tmp/project",
            foregroundExecutable: "zsh",
            commandState: .idle,
            lastExitStatus: 0,
            isFocused: id == originPaneID
        )
    }

    private func command(
        id: TerminalContext.CommandID,
        paneID: TerminalContext.PaneID,
        state: TerminalContext.CommandState
    ) -> TerminalContext.CommandSummary {
        TerminalContext.CommandSummary(
            id: id,
            paneID: paneID,
            state: state,
            command: "true",
            cwd: "/tmp/project",
            startedAt: TerminalContext.Timestamp(rawValue: now),
            finishedAt: state == .completed ? TerminalContext.Timestamp(rawValue: now) : nil,
            exitStatus: state == .completed ? 0 : nil,
            contentRevision: TerminalContext.Revision(rawValue: 1),
            outputAvailable: true
        )
    }
}

@MainActor
private final class StubBrokerSource: TerminalContextBrokerSource {
    var isEnabled = true
    var suspendWaits = false
    var topology: TerminalContext.TopologySnapshot
    var metadata: [TerminalContext.PaneMetadata]
    var commandsByPane: [TerminalContext.PaneID: [TerminalContext.CommandSummary]] = [:]
    private var waitContinuation: CheckedContinuation<
        TerminalContext.WaitResult,
        any Error
    >?

    var hasPendingWait: Bool { waitContinuation != nil }

    init(
        topology: TerminalContext.TopologySnapshot,
        metadata: [TerminalContext.PaneMetadata]
    ) {
        self.topology = topology
        self.metadata = metadata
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
        try TerminalContext.CommandContentSnapshot.boundedTail(
            commandID: commandID,
            contentRevision: TerminalContext.Revision(rawValue: 1),
            state: .completed,
            text: "ok\n",
            maxBytes: maxBytes
        )
    }

    func waitForChange(
        after revision: TerminalContext.Revision,
        timeoutMilliseconds: UInt64
    ) async throws -> TerminalContext.WaitResult {
        let result = TerminalContext.WaitResult(
            revision: topology.revision,
            changed: revision < topology.revision,
            timedOut: revision == topology.revision,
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
        guard suspendWaits else { return result }
        return try await withCheckedThrowingContinuation { continuation in
            waitContinuation = continuation
        }
    }

    func resumeWait() {
        guard let continuation = waitContinuation else { return }
        waitContinuation = nil
        continuation.resume(
            returning: TerminalContext.WaitResult(
                revision: topology.revision,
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
        )
    }
}
