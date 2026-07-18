import Foundation

extension TerminalContext {
    enum ActionPresentationDecision: Equatable, Sendable {
        case approve
        case deny
    }

    enum ActionExecutionError: Error, Equatable, Sendable {
        case unavailable
        case failed
    }

    @MainActor
    protocol ActionRequestPresenting {
        func present(_ request: ActionRequest) async -> ActionPresentationDecision

        /// Must cause an in-flight `present` call for this request to return.
        func cancelPresentation(for requestID: ActionRequestID)
    }

    @MainActor
    protocol TerminalActionExecuting {
        func containsPane(_ paneID: PaneID) -> Bool
        func reveal(paneID: PaneID) throws
        func create(
            from sourcePaneID: PaneID,
            placement: SurfacePlacement
        ) throws -> PaneID
    }

    struct DenyingActionRequestPresenter: ActionRequestPresenting {
        @MainActor
        func present(_ request: ActionRequest) async -> ActionPresentationDecision {
            .deny
        }

        @MainActor
        func cancelPresentation(for requestID: ActionRequestID) {}
    }

    struct UnavailableTerminalActionExecutor: TerminalActionExecuting {
        @MainActor
        func containsPane(_ paneID: PaneID) -> Bool { false }

        @MainActor
        func reveal(paneID: PaneID) throws {
            throw ActionExecutionError.unavailable
        }

        @MainActor
        func create(
            from sourcePaneID: PaneID,
            placement: SurfacePlacement
        ) throws -> PaneID {
            throw ActionExecutionError.unavailable
        }
    }

    @MainActor
    protocol ActionDeadlineSleeping {
        func sleep(nanoseconds: UInt64) async throws
    }

    struct SystemActionDeadlineSleeper: ActionDeadlineSleeping {
        @MainActor
        func sleep(nanoseconds: UInt64) async throws {
            try await Task.sleep(nanoseconds: nanoseconds)
        }
    }

    /// Serializes user approval and keeps terminal mutation behind a narrow,
    /// command-free executor interface.
    @MainActor
    final class ActionRequestCoordinator {
        private enum ExecutionLeaseOutcome {
            case granted(ActionExecutionLease)
            case rejected
            case indeterminate
        }

        typealias ResolutionHandler = (ActionRequestResolution) -> Void
        typealias ExecutionLeaseHandler = (
            ActionRequestID,
            @escaping (ActionExecutionLease?) -> Void
        ) -> Bool

        private var model: ActionRequestModel
        private let presenter: any ActionRequestPresenting
        private let executor: any TerminalActionExecuting
        private let deadlineSleeper: any ActionDeadlineSleeping
        private let now: () -> Date
        private let beginExecutionLease: ExecutionLeaseHandler
        private var presentationTask: Task<Void, Never>?
        private var deadlineTask: Task<Void, Never>?
        private var deadlineRequestID: ActionRequestID?
        private var sessionIDs: Set<AgentSessionID> = []
        private var leaseContinuations: [
            ActionRequestID: CheckedContinuation<ExecutionLeaseOutcome, Never>
        ] = [:]

        var onResolution: ResolutionHandler?
        var onPresentation: ((ActionRequest) -> Void)?

        init(
            model: ActionRequestModel = .init(),
            presenter: (any ActionRequestPresenting)? = nil,
            executor: (any TerminalActionExecuting)? = nil,
            deadlineSleeper: (any ActionDeadlineSleeping)? = nil,
            now: @escaping () -> Date = Date.init,
            beginExecutionLease: ExecutionLeaseHandler? = nil
        ) {
            self.model = model
            self.presenter = presenter ?? DenyingActionRequestPresenter()
            self.executor = executor ?? UnavailableTerminalActionExecutor()
            self.deadlineSleeper = deadlineSleeper ?? SystemActionDeadlineSleeper()
            self.now = now
            self.beginExecutionLease = beginExecutionLease ?? { requestID, completion in
                completion(ActionExecutionLease(
                    requestID: requestID,
                    expiresAt: Timestamp(rawValue: .distantFuture)
                ))
                return true
            }
        }

        var pendingCount: Int { model.pendingCount }

        func beginSession(_ sessionID: AgentSessionID) {
            _ = endSession(sessionID)
            model.beginSession(sessionID)
            sessionIDs.insert(sessionID)
        }

        @discardableResult
        func endSession(_ sessionID: AgentSessionID) -> [ActionRequestResolution] {
            let presentedRequestID = model.presentedRequestID
            let resolutions = model.endSession(sessionID)
            sessionIDs.remove(sessionID)
            if let presentedRequestID,
               resolutions.contains(where: { $0.requestID == presentedRequestID }) {
                cancelDeadline(for: presentedRequestID)
                presenter.cancelPresentation(for: presentedRequestID)
            }
            resolutions.forEach { finishLease($0.requestID, outcome: .rejected) }
            schedulePresentation()
            return resolutions
        }

        /// Applies a broker-owned cancellation locally. This never reports an
        /// `expired` result back to the broker.
        @discardableResult
        func cancel(_ requestID: ActionRequestID) -> Bool {
            guard let resolution = model.cancel(requestID) else { return false }
            cancelDeadline(for: requestID)
            presenter.cancelPresentation(for: requestID)
            finishLease(requestID, outcome: .rejected)
            schedulePresentation()
            return resolution.status == .expired
        }

        @discardableResult
        func cancelCurrentPresentation() -> ActionRequestResolution? {
            guard let requestID = model.presentedRequestID else { return nil }
            let resolution = resolve(requestID, status: .denied)
            cancelDeadline(for: requestID)
            presenter.cancelPresentation(for: requestID)
            publish(resolution)
            return resolution
        }

        @discardableResult
        func stop() -> [ActionRequestResolution] {
            let presentedRequestID = model.presentedRequestID
            presentationTask?.cancel()
            deadlineTask?.cancel()
            deadlineTask = nil
            deadlineRequestID = nil

            let resolutions = sessionIDs.flatMap { model.endSession($0) }
            sessionIDs.removeAll(keepingCapacity: false)
            if let presentedRequestID,
               resolutions.contains(where: { $0.requestID == presentedRequestID }) {
                presenter.cancelPresentation(for: presentedRequestID)
            }
            resolutions.forEach { finishLease($0.requestID, outcome: .rejected) }
            return resolutions
        }

        @discardableResult
        func request(
            _ kind: ActionRequestKind,
            for sessionID: AgentSessionID,
            id: ActionRequestID = ActionRequestID(),
            expiresAt: Date? = nil
        ) throws -> ActionRequestAdmission {
            let date = now()
            _ = expirePending(at: date)
            let admission: ActionRequestAdmission
            if let expiresAt {
                admission = try model.request(
                    kind,
                    for: sessionID,
                    createdAt: date,
                    expiresAt: expiresAt,
                    id: id
                )
            } else {
                admission = try model.request(
                    kind,
                    for: sessionID,
                    at: date,
                    id: id
                )
            }
            if case .pending(_, true) = admission {
                schedulePresentation()
            }
            return admission
        }

        @discardableResult
        func expire() -> [ActionRequestResolution] {
            expirePending(at: now())
        }

        private func schedulePresentation() {
            guard presentationTask == nil else { return }
            presentationTask = Task { @MainActor [weak self] in
                await self?.drainPresentations()
            }
        }

        private func drainPresentations() async {
            while !Task.isCancelled {
                let date = now()
                _ = expirePending(at: date)
                guard let request = model.nextPresentation(at: date) else { break }

                guard executor.containsPane(request.kind.sourcePaneID) else {
                    publish(resolve(request.id, status: .failed))
                    continue
                }

                scheduleDeadline(for: request)
                onPresentation?(request)
                let decision = await presenter.present(request)
                guard model.presentedRequestID == request.id else {
                    cancelDeadline(for: request.id)
                    continue
                }

                switch decision {
                case .deny:
                    publish(resolve(request.id, status: .denied))
                case .approve:
                    cancelDeadline(for: request.id)
                    do {
                        // From this point the Broker may have granted execution
                        // even if session cancellation races its XPC reply.
                        _ = try model.beginExecution(request.id, at: now())
                    } catch {
                        continue
                    }
                    switch await executionLease(for: request) {
                    case .rejected:
                        _ = model.cancel(request.id)
                        continue
                    case .indeterminate:
                        publish(resolve(request.id, status: .failed))
                        continue
                    case .granted(let lease):
                        guard model.contains(request.id),
                              lease.requestID == request.id,
                              lease.expiresAt.rawValue > now() else {
                            publish(resolve(request.id, status: .failed))
                            continue
                        }
                        publish(execute(request))
                    }
                }
                cancelDeadline(for: request.id)
            }
            presentationTask = nil
            if model.pendingCount > 0 {
                schedulePresentation()
            }
        }

        private func execute(_ request: ActionRequest) -> ActionRequestResolution? {
            do {
                switch request.kind {
                case .reveal(let paneID):
                    try executor.reveal(paneID: paneID)
                    return resolve(request.id, status: .accepted)
                case .create(let sourcePaneID, let placement):
                    let paneID = try executor.create(
                        from: sourcePaneID,
                        placement: placement
                    )
                    return resolve(request.id, status: .accepted, paneID: paneID)
                }
            } catch {
                return resolve(request.id, status: .failed)
            }
        }

        private func expirePending(at date: Date) -> [ActionRequestResolution] {
            let presentedRequestID = model.presentedRequestID
            let resolutions = model.expire(at: date)
            if let presentedRequestID,
               resolutions.contains(where: { $0.requestID == presentedRequestID }) {
                presenter.cancelPresentation(for: presentedRequestID)
            }
            for resolution in resolutions {
                cancelDeadline(for: resolution.requestID)
                finishLease(resolution.requestID, outcome: .rejected)
            }
            return resolutions
        }

        private func executionLease(
            for request: ActionRequest
        ) async -> ExecutionLeaseOutcome {
            await withCheckedContinuation { continuation in
                leaseContinuations[request.id] = continuation
                let started = beginExecutionLease(request.id) { [weak self] lease in
                    Task { @MainActor [weak self] in
                        self?.finishLease(
                            request.id,
                            outcome: lease.map(ExecutionLeaseOutcome.granted)
                                ?? .indeterminate
                        )
                    }
                }
                if !started {
                    finishLease(request.id, outcome: .rejected)
                }
            }
        }

        private func finishLease(
            _ requestID: ActionRequestID,
            outcome: ExecutionLeaseOutcome
        ) {
            leaseContinuations.removeValue(forKey: requestID)?.resume(returning: outcome)
        }

        private func scheduleDeadline(for request: ActionRequest) {
            deadlineTask?.cancel()
            deadlineRequestID = request.id

            let interval = max(0, request.expiresAt.rawValue.timeIntervalSince(now()))
            let nanoseconds = UInt64(
                min(
                    Double(UInt64.max),
                    (interval * 1_000_000_000).rounded(.up)
                )
            )
            deadlineTask = Task { @MainActor [weak self, deadlineSleeper] in
                do {
                    try await deadlineSleeper.sleep(nanoseconds: nanoseconds)
                } catch {
                    return
                }
                guard !Task.isCancelled,
                      let self,
                      self.deadlineRequestID == request.id else { return }
                _ = self.expirePending(at: self.now())
            }
        }

        private func cancelDeadline(for requestID: ActionRequestID) {
            guard deadlineRequestID == requestID else { return }
            deadlineTask?.cancel()
            deadlineTask = nil
            deadlineRequestID = nil
        }

        private func resolve(
            _ requestID: ActionRequestID,
            status: ActionRequestStatus,
            paneID: PaneID? = nil
        ) -> ActionRequestResolution? {
            try? model.resolve(requestID, status: status, paneID: paneID)
        }

        private func publish(_ resolution: ActionRequestResolution?) {
            guard let resolution else { return }
            onResolution?(resolution)
        }

    }
}
