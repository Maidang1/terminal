import Combine
import Foundation

@MainActor
final class TerminalContextInspectorModel: ObservableObject {
    struct AuthorizationPrompt: Identifiable, Equatable {
        let agentSessionID: TerminalContext.AgentSessionID
        let originPaneID: TerminalContext.PaneID

        var id: TerminalContext.AgentSessionID { agentSessionID }
    }

    struct SharePrompt: Identifiable, Equatable {
        let agentSessionID: TerminalContext.AgentSessionID
        let requestID: TerminalContext.ShareRequestID
        let paneID: TerminalContext.PaneID

        var id: TerminalContext.ShareRequestID { requestID }
    }

    struct AgentSessionRow: Identifiable, Equatable {
        let id: TerminalContext.AgentSessionID
        let originPaneID: TerminalContext.PaneID

        var shortID: String {
            String(id.description.prefix(8)).lowercased()
        }
    }

    struct PaneRow: Identifiable, Equatable {
        let id: TerminalContext.PaneID
        let windowNumber: Int
        let tabNumber: Int
        let paneNumber: Int
        let isPrivate: Bool
        let title: String?
        let cwd: String?
        let commandState: TerminalContext.PaneCommandState
        let isFocused: Bool

        var location: String {
            "W\(windowNumber) / T\(tabNumber) / P\(paneNumber)"
        }

        var shortID: String {
            String(id.description.prefix(8)).lowercased()
        }

        var displayTitle: String {
            guard !isPrivate else { return location }
            return title ?? location
        }

        var detail: String {
            guard !isPrivate else { return shortID }
            return cwd ?? shortID
        }
    }

    let preferences: TerminalContext.Preferences

    @Published private(set) var snapshot: TerminalContext.TopologySnapshot
    @Published private(set) var panes: [PaneRow] = []
    @Published private(set) var authorizationPrompts: [AuthorizationPrompt] = []
    @Published private(set) var sharePrompts: [SharePrompt] = []
    @Published private(set) var agentSessions: [AgentSessionRow] = []
    @Published private(set) var errorMessage: String?

    let codexIntegration: TerminalContextCodexIntegrationModel

    private let store: TerminalContextStore
    private let broker: TerminalContextXPCBrokerCoordinator?
    private let attachmentCoordinator: TerminalContextAttachmentCoordinator?
    private var waitTask: Task<Void, Never>?

    var onRequestPresented: (() -> Void)?

    var isRunning: Bool { waitTask != nil }

    init(
        store: TerminalContextStore,
        preferences: TerminalContext.Preferences,
        broker: TerminalContextXPCBrokerCoordinator? = nil,
        attachmentCoordinator: TerminalContextAttachmentCoordinator? = nil,
        codexIntegration: TerminalContextCodexIntegrationModel? = nil
    ) {
        self.store = store
        self.preferences = preferences
        self.broker = broker
        self.attachmentCoordinator = attachmentCoordinator
        self.codexIntegration = codexIntegration ?? TerminalContextCodexIntegrationModel()
        self.snapshot = TerminalContext.TopologySnapshot(
            appInstanceID: store.appInstanceID,
            revision: store.revision,
            windows: []
        )

    }

    func receiveAuthorizationPrompt(
        agentSessionID: TerminalContext.AgentSessionID,
        originPaneID: TerminalContext.PaneID
    ) {
        guard !authorizationPrompts.contains(where: {
            $0.agentSessionID == agentSessionID
        }) else { return }
        authorizationPrompts.append(AuthorizationPrompt(
            agentSessionID: agentSessionID,
            originPaneID: originPaneID
        ))
        onRequestPresented?()
    }

    func receiveSharePrompt(
        agentSessionID: TerminalContext.AgentSessionID,
        requestID: TerminalContext.ShareRequestID,
        paneID: TerminalContext.PaneID
    ) {
        guard !sharePrompts.contains(where: {
            $0.requestID == requestID
        }) else { return }
        sharePrompts.append(SharePrompt(
            agentSessionID: agentSessionID,
            requestID: requestID,
            paneID: paneID
        ))
        onRequestPresented?()
    }

    func receiveSessionEnded(_ agentSessionID: TerminalContext.AgentSessionID) {
        authorizationPrompts.removeAll { $0.agentSessionID == agentSessionID }
        sharePrompts.removeAll { $0.agentSessionID == agentSessionID }
        agentSessions.removeAll { $0.id == agentSessionID }
    }

    func receiveSessionAuthorized(
        _ agentSessionID: TerminalContext.AgentSessionID,
        originPaneID: TerminalContext.PaneID
    ) {
        guard !agentSessions.contains(where: { $0.id == agentSessionID }) else { return }
        agentSessions.append(AgentSessionRow(
            id: agentSessionID,
            originPaneID: originPaneID
        ))
    }

    func start() {
        refresh()
        guard waitTask == nil else { return }

        waitTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var revision = self.snapshot.revision

            while !Task.isCancelled {
                do {
                    let result = try await self.store.waitForChange(after: revision)
                    guard !Task.isCancelled else { return }
                    revision = result.revision
                    self.refresh()
                    revision = self.snapshot.revision
                } catch is CancellationError {
                    return
                } catch {
                    self.errorMessage = error.localizedDescription
                    return
                }
            }
        }
    }

    func stop() {
        waitTask?.cancel()
        waitTask = nil
    }

    func refresh() {
        snapshot = store.topologySnapshot()
        let metadataByPane = Dictionary(
            uniqueKeysWithValues: store.paneMetadataSnapshot().map { ($0.id, $0) }
        )
        panes = snapshot.windows.enumerated().flatMap { windowIndex, window in
            window.tabs.enumerated().flatMap { tabIndex, tab in
                tab.panes.enumerated().map { paneIndex, pane in
                    let metadata = metadataByPane[pane.id] ?? .unknown(id: pane.id)
                    return PaneRow(
                        id: pane.id,
                        windowNumber: windowIndex + 1,
                        tabNumber: tabIndex + 1,
                        paneNumber: paneIndex + 1,
                        isPrivate: store.isPrivate(pane.id),
                        title: metadata.title,
                        cwd: metadata.cwd,
                        commandState: metadata.commandState,
                        isFocused: metadata.isFocused
                    )
                }
            }
        }
        errorMessage = nil
    }

    func setEnabled(_ enabled: Bool) {
        _ = store.setEnabled(enabled)
        refresh()
    }

    func togglePrivate(_ pane: PaneRow) {
        do {
            try store.setPrivate(!pane.isPrivate, for: pane.id)
            refresh()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func offerAttachment(
        from pane: PaneRow,
        kind: TerminalContext.AttachmentKind,
        to session: AgentSessionRow
    ) {
        guard !pane.isPrivate,
              agentSessions.contains(where: { $0.id == session.id }),
              let attachmentCoordinator else {
            errorMessage = "Terminal text cannot be shared with that agent session."
            return
        }

        Task { @MainActor [weak self] in
            do {
                try await attachmentCoordinator.offerFromUserAction(
                    paneID: pane.id,
                    kind: kind,
                    to: session.id
                )
                self?.errorMessage = nil
            } catch {
                self?.errorMessage = "Unable to share terminal text: \(error.localizedDescription)"
            }
        }
    }

    func resolveAuthorization(
        _ prompt: AuthorizationPrompt,
        allow: Bool
    ) {
        guard let broker else {
            errorMessage = "The Terminal Context broker is unavailable."
            return
        }
        guard broker.resolveAuthorization(
            agentSessionID: prompt.agentSessionID,
            allow: allow,
            completion: { [weak self] result in
                guard let self else { return }
                switch result {
                case .success:
                    if allow {
                        self.receiveSessionAuthorized(
                            prompt.agentSessionID,
                            originPaneID: prompt.originPaneID
                        )
                    }
                case .failure(let failure):
                    self.errorMessage = failure.message
                    self.receiveAuthorizationPrompt(
                        agentSessionID: prompt.agentSessionID,
                        originPaneID: prompt.originPaneID
                    )
                }
            }
        ) else {
            return
        }
        authorizationPrompts.removeAll { $0.agentSessionID == prompt.agentSessionID }
    }

    func resolveShare(
        _ prompt: SharePrompt,
        allow: Bool
    ) {
        guard let broker else {
            errorMessage = "The Terminal Context broker is unavailable."
            return
        }
        guard broker.resolveShare(
            requestID: prompt.requestID,
            allow: allow,
            completion: { [weak self] result in
                guard let self else { return }
                switch result {
                case .success:
                    self.refresh()
                case .failure(let failure):
                    self.errorMessage = failure.message
                }
            }
        ) else {
            return
        }
        sharePrompts.removeAll { $0.requestID == prompt.requestID }
    }

    func location(for paneID: TerminalContext.PaneID) -> String {
        panes.first { $0.id == paneID }?.location ?? String(paneID.description.prefix(8)).lowercased()
    }
}
