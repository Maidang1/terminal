#if os(macOS)

import Foundation

@MainActor
protocol TerminalContextXPCPromptHandling: AnyObject {
    func authorizationRequested(
        agentSessionID: TerminalContext.AgentSessionID,
        originPaneID: TerminalContext.PaneID
    )
    func shareRequested(
        agentSessionID: TerminalContext.AgentSessionID,
        requestID: TerminalContext.ShareRequestID,
        paneID: TerminalContext.PaneID
    )
    func revealRequested(
        agentSessionID: TerminalContext.AgentSessionID,
        requestID: TerminalContext.ActionRequestID,
        paneID: TerminalContext.PaneID,
        expiresAt: Date
    )
    func createRequested(
        agentSessionID: TerminalContext.AgentSessionID,
        requestID: TerminalContext.ActionRequestID,
        sourcePaneID: TerminalContext.PaneID,
        placement: TerminalContext.SurfacePlacement,
        expiresAt: Date
    )
    func actionCancelled(requestID: TerminalContext.ActionRequestID)
    func sessionEnded(agentSessionID: TerminalContext.AgentSessionID)
}

@MainActor
extension TerminalContextXPCPromptHandling {
    func shareRequested(
        agentSessionID: TerminalContext.AgentSessionID,
        requestID: TerminalContext.ShareRequestID,
        paneID: TerminalContext.PaneID
    ) {}

    func revealRequested(
        agentSessionID: TerminalContext.AgentSessionID,
        requestID: TerminalContext.ActionRequestID,
        paneID: TerminalContext.PaneID,
        expiresAt: Date
    ) {}

    func createRequested(
        agentSessionID: TerminalContext.AgentSessionID,
        requestID: TerminalContext.ActionRequestID,
        sourcePaneID: TerminalContext.PaneID,
        placement: TerminalContext.SurfacePlacement,
        expiresAt: Date
    ) {}

    func actionCancelled(requestID: TerminalContext.ActionRequestID) {}

    func sessionEnded(agentSessionID: TerminalContext.AgentSessionID) {}
}

final class TerminalContextXPCAppProviderBridge:
    NSObject,
    TerminalContextXPCAppProviderProtocol {
    private struct WaitRegistration {
        let agentSessionID: TerminalContext.AgentSessionID
        let task: Task<Void, Never>
    }

    private static let maximumCancellationTombstones = 256

    private let store: TerminalContextStore
    private weak var promptHandler: (any TerminalContextXPCPromptHandling)?
    @MainActor private var waitTasks: [UUID: WaitRegistration] = [:]
    @MainActor private var cancelledWaitIDs: Set<UUID> = []
    @MainActor private var cancelledWaitOrder: [UUID] = []
    @MainActor private var endedAgentSessionIDs: Set<TerminalContext.AgentSessionID> = []
    @MainActor private var endedAgentSessionOrder: [TerminalContext.AgentSessionID] = []
    @MainActor private var cancelledActionRequestIDs: Set<
        TerminalContext.ActionRequestID
    > = []
    @MainActor private var cancelledActionRequestOrder: [
        TerminalContext.ActionRequestID
    ] = []

    @MainActor var pendingWaitCount: Int { waitTasks.count }

    @MainActor
    init(
        store: TerminalContextStore,
        promptHandler: (any TerminalContextXPCPromptHandling)? = nil
    ) {
        self.store = store
        self.promptHandler = promptHandler
        super.init()
    }

    func contextSnapshot(reply: @escaping (NSData?, NSError?) -> Void) {
        Task { @MainActor [store] in
            do {
                let value = TerminalContextXPCContextSnapshot(
                    isEnabled: store.isEnabled,
                    topology: store.topologySnapshot(),
                    panes: store.paneMetadataSnapshot()
                )
                try Self.reply(
                    value,
                    maximumBytes: TerminalContextXPCProviderPayload.maximumContextBytes,
                    to: reply
                )
            } catch {
                Self.reply(error, to: reply)
            }
        }
    }

    func commandSummaries(
        paneID: NSUUID,
        limit: Int,
        reply: @escaping (NSData?, NSError?) -> Void
    ) {
        Task { @MainActor [store] in
            do {
                guard store.isEnabled else {
                    throw TerminalContextXPCProviderError.contextDisabled
                }
                let paneID = TerminalContext.PaneID(rawValue: paneID as UUID)
                guard !store.isPrivate(paneID) else {
                    throw TerminalContextXPCProviderError.privateContext
                }
                guard limit > 0,
                      limit <= TerminalContextXPCProviderPayload.maximumCommands else {
                    throw TerminalContextXPCProviderError.invalidRequest
                }
                try Self.reply(
                    TerminalContextXPCCommandSummaries(
                        commands: store.commandSummaries(for: paneID, limit: limit)
                    ),
                    maximumBytes:
                        TerminalContextXPCProviderPayload.maximumCommandSummariesBytes,
                    to: reply
                )
            } catch {
                Self.reply(error, to: reply)
            }
        }
    }

    func commandContent(
        paneID: NSUUID,
        commandID: NSUUID,
        maximumBytes: Int,
        reply: @escaping (NSData?, NSError?) -> Void
    ) {
        Task { @MainActor [store] in
            do {
                guard store.isEnabled else {
                    throw TerminalContextXPCProviderError.contextDisabled
                }
                let paneID = TerminalContext.PaneID(rawValue: paneID as UUID)
                guard !store.isPrivate(paneID) else {
                    throw TerminalContextXPCProviderError.privateContext
                }
                guard maximumBytes > 0,
                      maximumBytes <= TerminalContext.CommandContentSnapshot.maximumBytes else {
                    throw TerminalContextXPCProviderError.invalidRequest
                }
                let value = try store.commandContent(
                    for: paneID,
                    commandID: TerminalContext.CommandID(rawValue: commandID as UUID),
                    maxBytes: maximumBytes
                )
                try Self.reply(
                    value,
                    maximumBytes:
                        TerminalContextXPCProviderPayload.maximumCommandContentBytes,
                    to: reply
                )
            } catch {
                Self.reply(error, to: reply)
            }
        }
    }

    func waitForChange(
        waitID: NSUUID,
        agentSessionID: NSUUID,
        afterRevision: UInt64,
        timeoutMilliseconds: UInt64,
        reply: @escaping (NSData?, NSError?) -> Void
    ) {
        let waitID = waitID as UUID
        let agentSessionID = TerminalContext.AgentSessionID(
            rawValue: agentSessionID as UUID
        )
        Task { @MainActor [weak self, store] in
            guard let self else {
                Self.reply(TerminalContextXPCProviderError.unavailable, to: reply)
                return
            }
            guard self.waitTasks[waitID] == nil,
                  timeoutMilliseconds <= TerminalContext.ChangeCoordinator
                    .maximumTimeoutMilliseconds else {
                Self.reply(TerminalContextXPCProviderError.invalidRequest, to: reply)
                return
            }
            guard !self.consumeCancelledWait(waitID),
                  !self.endedAgentSessionIDs.contains(agentSessionID) else {
                Self.reply(TerminalContextXPCProviderError.cancelled, to: reply)
                return
            }

            let task = Task { @MainActor [weak self, store] in
                defer { self?.waitTasks.removeValue(forKey: waitID) }
                do {
                    guard store.isEnabled else {
                        throw TerminalContextXPCProviderError.contextDisabled
                    }
                    let value = try await store.waitForChange(
                        after: TerminalContext.Revision(rawValue: afterRevision),
                        timeoutMilliseconds: timeoutMilliseconds
                    )
                    guard store.isEnabled else {
                        throw TerminalContextXPCProviderError.contextDisabled
                    }
                    try Self.reply(
                        value,
                        maximumBytes:
                            TerminalContextXPCProviderPayload.maximumWaitResultBytes,
                        to: reply
                    )
                } catch is CancellationError {
                    Self.reply(TerminalContextXPCProviderError.cancelled, to: reply)
                } catch {
                    Self.reply(error, to: reply)
                }
            }
            self.waitTasks[waitID] = WaitRegistration(
                agentSessionID: agentSessionID,
                task: task
            )
        }
    }

    func cancelWait(waitID: NSUUID) {
        let waitID = waitID as UUID
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let registration = self.waitTasks.removeValue(forKey: waitID) {
                registration.task.cancel()
            } else {
                self.rememberCancelledWait(waitID)
            }
        }
    }

    func requestAuthorization(agentSessionID: NSUUID, originPaneID: NSUUID) {
        Task { @MainActor [weak self] in
            self?.promptHandler?.authorizationRequested(
                agentSessionID: TerminalContext.AgentSessionID(
                    rawValue: agentSessionID as UUID
                ),
                originPaneID: TerminalContext.PaneID(rawValue: originPaneID as UUID)
            )
        }
    }

    func requestShare(
        agentSessionID: NSUUID,
        requestID: NSUUID,
        paneID: NSUUID
    ) {
        Task { @MainActor [weak self] in
            self?.promptHandler?.shareRequested(
                agentSessionID: TerminalContext.AgentSessionID(
                    rawValue: agentSessionID as UUID
                ),
                requestID: TerminalContext.ShareRequestID(rawValue: requestID as UUID),
                paneID: TerminalContext.PaneID(rawValue: paneID as UUID)
            )
        }
    }

    func requestRevealSurface(
        agentSessionID: NSUUID,
        requestID: NSUUID,
        paneID: NSUUID,
        expiresAt: Double
    ) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let sessionID = TerminalContext.AgentSessionID(rawValue: agentSessionID as UUID)
            let requestID = TerminalContext.ActionRequestID(rawValue: requestID as UUID)
            let deadline = Date(timeIntervalSince1970: expiresAt)
            guard expiresAt.isFinite,
                  deadline > Date(),
                  !self.endedAgentSessionIDs.contains(sessionID),
                  !self.consumeCancelledAction(requestID) else { return }
            self.promptHandler?.revealRequested(
                agentSessionID: sessionID,
                requestID: requestID,
                paneID: TerminalContext.PaneID(rawValue: paneID as UUID),
                expiresAt: deadline
            )
        }
    }

    func requestCreateSurface(
        agentSessionID: NSUUID,
        requestID: NSUUID,
        sourcePaneID: NSUUID,
        placement: NSString,
        expiresAt: Double
    ) {
        guard let placement = TerminalContext.SurfacePlacement(
            rawValue: placement as String
        ) else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let sessionID = TerminalContext.AgentSessionID(rawValue: agentSessionID as UUID)
            let requestID = TerminalContext.ActionRequestID(rawValue: requestID as UUID)
            let deadline = Date(timeIntervalSince1970: expiresAt)
            guard expiresAt.isFinite,
                  deadline > Date(),
                  !self.endedAgentSessionIDs.contains(sessionID),
                  !self.consumeCancelledAction(requestID) else { return }
            self.promptHandler?.createRequested(
                agentSessionID: sessionID,
                requestID: requestID,
                sourcePaneID: TerminalContext.PaneID(rawValue: sourcePaneID as UUID),
                placement: placement,
                expiresAt: deadline
            )
        }
    }

    func cancelAction(requestID: NSUUID) {
        let requestID = TerminalContext.ActionRequestID(rawValue: requestID as UUID)
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.rememberCancelledAction(requestID)
            self.promptHandler?.actionCancelled(requestID: requestID)
        }
    }

    func sessionEnded(agentSessionID: NSUUID) {
        let agentSessionID = TerminalContext.AgentSessionID(
            rawValue: agentSessionID as UUID
        )
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.rememberEndedAgentSession(agentSessionID)
            let waitIDs = self.waitTasks.compactMap { waitID, registration in
                registration.agentSessionID == agentSessionID ? waitID : nil
            }
            for waitID in waitIDs {
                self.waitTasks.removeValue(forKey: waitID)?.task.cancel()
            }
            self.promptHandler?.sessionEnded(
                agentSessionID: agentSessionID
            )
        }
    }

    @MainActor
    private func rememberCancelledWait(_ waitID: UUID) {
        guard cancelledWaitIDs.insert(waitID).inserted else { return }
        cancelledWaitOrder.append(waitID)
        while cancelledWaitOrder.count > Self.maximumCancellationTombstones {
            cancelledWaitIDs.remove(cancelledWaitOrder.removeFirst())
        }
    }

    @MainActor
    private func consumeCancelledWait(_ waitID: UUID) -> Bool {
        guard cancelledWaitIDs.remove(waitID) != nil else { return false }
        cancelledWaitOrder.removeAll { $0 == waitID }
        return true
    }

    @MainActor
    private func rememberEndedAgentSession(
        _ agentSessionID: TerminalContext.AgentSessionID
    ) {
        guard endedAgentSessionIDs.insert(agentSessionID).inserted else { return }
        endedAgentSessionOrder.append(agentSessionID)
        while endedAgentSessionOrder.count > Self.maximumCancellationTombstones {
            endedAgentSessionIDs.remove(endedAgentSessionOrder.removeFirst())
        }
    }

    @MainActor
    private func rememberCancelledAction(_ requestID: TerminalContext.ActionRequestID) {
        guard cancelledActionRequestIDs.insert(requestID).inserted else { return }
        cancelledActionRequestOrder.append(requestID)
        while cancelledActionRequestOrder.count > Self.maximumCancellationTombstones {
            cancelledActionRequestIDs.remove(cancelledActionRequestOrder.removeFirst())
        }
    }

    @MainActor
    private func consumeCancelledAction(_ requestID: TerminalContext.ActionRequestID) -> Bool {
        guard cancelledActionRequestIDs.remove(requestID) != nil else { return false }
        cancelledActionRequestOrder.removeAll { $0 == requestID }
        return true
    }

    private static func reply<Value: Encodable>(
        _ value: Value,
        maximumBytes: Int,
        to reply: @escaping (NSData?, NSError?) -> Void
    ) throws {
        let data = try TerminalContextXPCProviderPayload.encode(
            value,
            maximumBytes: maximumBytes
        )
        reply(data as NSData, nil)
    }

    private static func reply(
        _ error: Error,
        to reply: @escaping (NSData?, NSError?) -> Void
    ) {
        if let error = error as? TerminalContextXPCProviderError {
            reply(nil, error as NSError)
        } else if let error = error as? TerminalContext.WaitError {
            switch error {
            case .futureRevision:
                reply(nil, TerminalContextXPCProviderError.futureRevision as NSError)
            case .timeoutExceedsLimit:
                reply(nil, TerminalContextXPCProviderError.invalidRequest as NSError)
            }
        } else {
            reply(nil, TerminalContextXPCProviderError.unavailable as NSError)
        }
    }
}

#endif
