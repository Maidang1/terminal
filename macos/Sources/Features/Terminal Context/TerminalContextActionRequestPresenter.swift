import Combine

/// Non-modal presentation state for embedding action approval in app UI.
@MainActor
final class TerminalContextActionRequestPresenter: ObservableObject,
    TerminalContext.ActionRequestPresenting {
    @Published private(set) var currentRequest: TerminalContext.ActionRequest?

    private var pendingDecision: PendingDecision?

    func present(
        _ request: TerminalContext.ActionRequest
    ) async -> TerminalContext.ActionPresentationDecision {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard currentRequest == nil, pendingDecision == nil else {
                    assertionFailure(
                        "ActionRequestCoordinator must serialize presentations"
                    )
                    continuation.resume(returning: .deny)
                    return
                }

                pendingDecision = PendingDecision(
                    requestID: request.id,
                    continuation: continuation
                )
                currentRequest = request
            }
        } onCancel: { [weak self] in
            Task { @MainActor in
                self?.cancelPresentation(for: request.id)
            }
        }
    }

    @discardableResult
    func approveCurrent() -> Bool {
        resolveCurrent(as: .approve)
    }

    @discardableResult
    func denyCurrent() -> Bool {
        resolveCurrent(as: .deny)
    }

    func cancelPresentation(for requestID: TerminalContext.ActionRequestID) {
        _ = resolveCurrent(as: .deny, matching: requestID)
    }

    private func resolveCurrent(
        as decision: TerminalContext.ActionPresentationDecision,
        matching requestID: TerminalContext.ActionRequestID? = nil
    ) -> Bool {
        guard let request = currentRequest,
              requestID == nil || request.id == requestID,
              let pendingDecision,
              pendingDecision.requestID == request.id else {
            return false
        }

        currentRequest = nil
        self.pendingDecision = nil
        return pendingDecision.resolve(as: decision)
    }

    deinit {
        pendingDecision?.resolve(as: .deny)
    }
}

private final class PendingDecision {
    let requestID: TerminalContext.ActionRequestID

    private var continuation: CheckedContinuation<
        TerminalContext.ActionPresentationDecision,
        Never
    >?

    init(
        requestID: TerminalContext.ActionRequestID,
        continuation: CheckedContinuation<
            TerminalContext.ActionPresentationDecision,
            Never
        >
    ) {
        self.requestID = requestID
        self.continuation = continuation
    }

    @discardableResult
    func resolve(as decision: TerminalContext.ActionPresentationDecision) -> Bool {
        guard let continuation else { return false }
        self.continuation = nil
        continuation.resume(returning: decision)
        return true
    }

    deinit {
        continuation?.resume(returning: .deny)
    }
}
