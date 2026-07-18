import Foundation

#if os(macOS)

/// Bridges a direct user attachment offer to the service-owned ephemeral store.
@MainActor
final class TerminalContextXPCAttachmentOffering: TerminalContext.AttachmentOffering {
    private let broker: TerminalContextXPCBrokerCoordinator

    init(broker: TerminalContextXPCBrokerCoordinator) {
        self.broker = broker
    }

    func offerFromUserAction(
        to sessionID: TerminalContext.AgentSessionID,
        sourcePaneID: TerminalContext.PaneID,
        sourceIsPrivate: Bool,
        kind: TerminalContext.AttachmentKind,
        text: String,
        at date: Date
    ) async throws {
        guard !sourceIsPrivate else {
            throw TerminalContext.AttachmentStoreError.privateContext
        }

        try await withCheckedThrowingContinuation { continuation in
            _ = broker.offerAttachment(
                agentSessionID: sessionID,
                sourcePaneID: sourcePaneID,
                kind: kind,
                text: text
            ) { result in
                continuation.resume(with: result.map { _ in () })
            }
        }
    }
}

#endif
