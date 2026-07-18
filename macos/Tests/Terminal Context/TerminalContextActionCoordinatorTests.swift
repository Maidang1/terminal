import Foundation
import Testing
@testable import Ghostty

@MainActor
struct TerminalContextActionCoordinatorTests {
    private let firstSession = TerminalContext.AgentSessionID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000A01")!
    )
    private let secondSession = TerminalContext.AgentSessionID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000A02")!
    )
    private let firstPane = TerminalContext.PaneID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000A03")!
    )
    private let secondPane = TerminalContext.PaneID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000A04")!
    )
    private let createdPane = TerminalContext.PaneID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000A05")!
    )
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    @Test func presentationsAreSerializedGlobally() async throws {
        let presenter = ControlledActionPresenter()
        let executor = FakeTerminalActionExecutor(panes: [firstPane, secondPane])
        let coordinator = makeCoordinator(presenter: presenter, executor: executor)
        var resolutions: [TerminalContext.ActionRequestResolution] = []
        coordinator.onResolution = { resolutions.append($0) }
        coordinator.beginSession(firstSession)
        coordinator.beginSession(secondSession)

        _ = try coordinator.request(.reveal(paneID: firstPane), for: firstSession)
        _ = try coordinator.request(.reveal(paneID: secondPane), for: secondSession)

        await eventually { presenter.requests.count == 1 }
        #expect(presenter.requests.map(\.kind) == [.reveal(paneID: firstPane)])

        presenter.resolveNext(.approve)
        await eventually { presenter.requests.count == 2 }
        #expect(presenter.requests.map(\.kind) == [
            .reveal(paneID: firstPane),
            .reveal(paneID: secondPane),
        ])

        presenter.resolveNext(.approve)
        await eventually { resolutions.count == 2 }
        #expect(executor.revealedPaneIDs == [firstPane, secondPane])
        #expect(resolutions.map(\.status) == [.accepted, .accepted])
    }

    @Test func duplicateDeliveryWithTheSameIDIsIdempotent() async throws {
        let presenter = ControlledActionPresenter()
        let executor = FakeTerminalActionExecutor(panes: [firstPane])
        let coordinator = makeCoordinator(presenter: presenter, executor: executor)
        let requestID = TerminalContext.ActionRequestID()
        var resolutions: [TerminalContext.ActionRequestResolution] = []
        coordinator.onResolution = { resolutions.append($0) }
        coordinator.beginSession(firstSession)

        let first = try coordinator.request(
            .reveal(paneID: firstPane),
            for: firstSession,
            id: requestID
        )
        let duplicate = try coordinator.request(
            .reveal(paneID: firstPane),
            for: firstSession,
            id: requestID
        )

        #expect(first == .pending(requestID: requestID, isNew: true))
        #expect(duplicate == .pending(requestID: requestID, isNew: false))
        await eventually { presenter.requests.count == 1 }
        #expect(resolutions.isEmpty)

        presenter.resolveNext(.approve)
        await eventually { resolutions.count == 1 }
        #expect(resolutions.first?.requestID == requestID)
        #expect(resolutions.first?.status == .accepted)
        #expect(executor.revealedPaneIDs == [firstPane])
    }

    @Test func denialSuppressesRepeatedKindWithoutExecuting() async throws {
        let executor = FakeTerminalActionExecutor(panes: [firstPane])
        let coordinator = TerminalContext.ActionRequestCoordinator(
            executor: executor,
            now: { self.now }
        )
        var resolutions: [TerminalContext.ActionRequestResolution] = []
        coordinator.onResolution = { resolutions.append($0) }
        coordinator.beginSession(firstSession)

        _ = try coordinator.request(
            .create(sourcePaneID: firstPane, placement: .tab),
            for: firstSession
        )
        await eventually { resolutions.count == 1 }

        let repeated = try coordinator.request(
            .create(sourcePaneID: firstPane, placement: .tab),
            for: firstSession
        )
        #expect(repeated == .denied)
        #expect(resolutions.map(\.status) == [.denied])
        #expect(executor.createdSurfaces.isEmpty)
    }

    @Test func endingPresentedSessionAdvancesToTheNextRequest() async throws {
        let presenter = ControlledActionPresenter()
        let executor = FakeTerminalActionExecutor(panes: [firstPane, secondPane])
        let coordinator = makeCoordinator(presenter: presenter, executor: executor)
        coordinator.beginSession(firstSession)
        coordinator.beginSession(secondSession)

        let first = try coordinator.request(.reveal(paneID: firstPane), for: firstSession)
        _ = try coordinator.request(.reveal(paneID: secondPane), for: secondSession)
        await eventually { presenter.requests.count == 1 }

        let ended = coordinator.endSession(firstSession)
        guard case .pending(let firstRequestID, _) = first else {
            Issue.record("first request was not pending")
            return
        }
        #expect(ended.map(\.status) == [.expired])
        #expect(presenter.cancelledRequestIDs == [firstRequestID])
        await eventually { presenter.requests.count == 2 }

        presenter.resolveNext(.approve)
        await eventually { executor.revealedPaneIDs == [secondPane] }
    }

    @Test func expiringPresentedRequestCancelsAndAdvancesQueue() async throws {
        let presenter = ControlledActionPresenter()
        let executor = FakeTerminalActionExecutor(panes: [firstPane, secondPane])
        let model = TerminalContext.ActionRequestModel(configuration: .init(
            requestLifetimeMilliseconds: 1_000
        ))
        var clock = now
        let coordinator = TerminalContext.ActionRequestCoordinator(
            model: model,
            presenter: presenter,
            executor: executor,
            now: { clock }
        )
        coordinator.beginSession(firstSession)
        coordinator.beginSession(secondSession)

        let first = try coordinator.request(.reveal(paneID: firstPane), for: firstSession)
        await eventually { presenter.requests.count == 1 }

        clock = now.addingTimeInterval(0.5)
        _ = try coordinator.request(.reveal(paneID: secondPane), for: secondSession)
        clock = now.addingTimeInterval(1.1)
        let expired = coordinator.expire()

        guard case .pending(let firstRequestID, _) = first else {
            Issue.record("first request was not pending")
            return
        }
        #expect(expired.map(\.requestID) == [firstRequestID])
        #expect(expired.map(\.status) == [.expired])
        #expect(presenter.cancelledRequestIDs == [firstRequestID])
        await eventually { presenter.requests.count == 2 }

        presenter.resolveNext(.approve)
        await eventually { executor.revealedPaneIDs == [secondPane] }
    }

    @Test func presentedRequestExpiresFromItsDeadlineTimer() async throws {
        let presenter = ControlledActionPresenter()
        let executor = FakeTerminalActionExecutor(panes: [firstPane])
        let sleeper = ControlledActionDeadlineSleeper()
        let model = TerminalContext.ActionRequestModel(configuration: .init(
            requestLifetimeMilliseconds: 1_000
        ))
        var clock = now
        let coordinator = TerminalContext.ActionRequestCoordinator(
            model: model,
            presenter: presenter,
            executor: executor,
            deadlineSleeper: sleeper,
            now: { clock }
        )
        var resolutions: [TerminalContext.ActionRequestResolution] = []
        coordinator.onResolution = { resolutions.append($0) }
        coordinator.beginSession(firstSession)

        let admission = try coordinator.request(
            .reveal(paneID: firstPane),
            for: firstSession
        )
        await eventually {
            presenter.requests.count == 1 && sleeper.waitingCount == 1
        }

        clock = now.addingTimeInterval(1.1)
        sleeper.fireNext()
        await eventually { presenter.cancelledRequestIDs.count == 1 }

        guard case .pending(let requestID, _) = admission else {
            Issue.record("request was not pending")
            return
        }
        #expect(resolutions.isEmpty)
        #expect(presenter.cancelledRequestIDs == [requestID])
        #expect(executor.revealedPaneIDs.isEmpty)
    }

    @Test func cancellationBeforeLeasePreventsExecutionAndResolution() async throws {
        let presenter = ControlledActionPresenter()
        let executor = FakeTerminalActionExecutor(panes: [firstPane])
        let leases = ControlledExecutionLeaseGranter()
        let coordinator = TerminalContext.ActionRequestCoordinator(
            presenter: presenter,
            executor: executor,
            now: { self.now },
            beginExecutionLease: leases.begin
        )
        var resolutions: [TerminalContext.ActionRequestResolution] = []
        coordinator.onResolution = { resolutions.append($0) }
        coordinator.beginSession(firstSession)

        let admission = try coordinator.request(.reveal(paneID: firstPane), for: firstSession)
        guard case .pending(let requestID, _) = admission else { return }
        await eventually { presenter.requests.count == 1 }
        presenter.resolveNext(.approve)
        await eventually { leases.requestIDs == [requestID] }

        #expect(coordinator.cancel(requestID))
        leases.grantNext(expiresAt: now.addingTimeInterval(1))
        for _ in 0..<10 { await Task.yield() }
        #expect(resolutions.isEmpty)
        #expect(executor.revealedPaneIDs.isEmpty)
    }

    @Test func synchronousMutationOccursOnlyAfterBrokerLease() async throws {
        let presenter = ControlledActionPresenter()
        let executor = FakeTerminalActionExecutor(
            panes: [firstPane],
            createdPaneID: createdPane
        )
        let leases = ControlledExecutionLeaseGranter()
        let coordinator = TerminalContext.ActionRequestCoordinator(
            presenter: presenter,
            executor: executor,
            now: { self.now },
            beginExecutionLease: leases.begin
        )
        var resolutions: [TerminalContext.ActionRequestResolution] = []
        coordinator.onResolution = { resolutions.append($0) }
        coordinator.beginSession(firstSession)

        _ = try coordinator.request(
            .create(sourcePaneID: firstPane, placement: .tab),
            for: firstSession
        )
        await eventually { presenter.requests.count == 1 }
        presenter.resolveNext(.approve)
        await eventually { leases.requestIDs.count == 1 }
        #expect(executor.createdSurfaces.isEmpty)

        leases.grantNext(expiresAt: now.addingTimeInterval(1))
        await eventually { resolutions.count == 1 }
        #expect(executor.createdSurfaces.count == 1)
        #expect(resolutions.first?.status == .accepted)
    }

    @Test func sessionEndWhileLeaseIsInFlightStillCompletesGrantedAction() async throws {
        let presenter = ControlledActionPresenter()
        let executor = FakeTerminalActionExecutor(panes: [firstPane])
        let leases = ControlledExecutionLeaseGranter()
        let coordinator = TerminalContext.ActionRequestCoordinator(
            presenter: presenter,
            executor: executor,
            now: { self.now },
            beginExecutionLease: leases.begin
        )
        var resolutions: [TerminalContext.ActionRequestResolution] = []
        coordinator.onResolution = { resolutions.append($0) }
        coordinator.beginSession(firstSession)

        _ = try coordinator.request(.reveal(paneID: firstPane), for: firstSession)
        await eventually { presenter.requests.count == 1 }
        presenter.resolveNext(.approve)
        await eventually { leases.requestIDs.count == 1 }

        #expect(coordinator.endSession(firstSession).isEmpty)
        leases.grantNext(expiresAt: now.addingTimeInterval(1))

        await eventually { resolutions.count == 1 }
        #expect(executor.revealedPaneIDs == [firstPane])
        #expect(resolutions.first?.status == .accepted)
    }

    @Test func expiredLeaseGrantReportsFailedWithoutMutation() async throws {
        let presenter = ControlledActionPresenter()
        let executor = FakeTerminalActionExecutor(panes: [firstPane])
        let leases = ControlledExecutionLeaseGranter()
        let coordinator = TerminalContext.ActionRequestCoordinator(
            presenter: presenter,
            executor: executor,
            now: { self.now },
            beginExecutionLease: leases.begin
        )
        var resolutions: [TerminalContext.ActionRequestResolution] = []
        coordinator.onResolution = { resolutions.append($0) }
        coordinator.beginSession(firstSession)

        _ = try coordinator.request(.reveal(paneID: firstPane), for: firstSession)
        await eventually { presenter.requests.count == 1 }
        presenter.resolveNext(.approve)
        await eventually { leases.requestIDs.count == 1 }
        leases.grantNext(expiresAt: now.addingTimeInterval(-1))

        await eventually { resolutions.count == 1 }
        #expect(executor.revealedPaneIDs.isEmpty)
        #expect(resolutions.first?.status == .failed)
    }

    @Test func stopCancelsThePresentedRequestAndClearsPendingWork() async throws {
        let presenter = ControlledActionPresenter()
        let executor = FakeTerminalActionExecutor(panes: [firstPane, secondPane])
        let coordinator = makeCoordinator(presenter: presenter, executor: executor)
        var resolutions: [TerminalContext.ActionRequestResolution] = []
        coordinator.onResolution = { resolutions.append($0) }
        coordinator.beginSession(firstSession)
        coordinator.beginSession(secondSession)

        _ = try coordinator.request(.reveal(paneID: firstPane), for: firstSession)
        _ = try coordinator.request(.reveal(paneID: secondPane), for: secondSession)
        await eventually { presenter.requests.count == 1 }

        let stopped = coordinator.stop()
        #expect(stopped.count == 2)
        #expect(stopped.allSatisfy { $0.status == .expired })
        #expect(coordinator.pendingCount == 0)
        #expect(presenter.cancelledRequestIDs.count == 1)
        for _ in 0..<10 { await Task.yield() }
        #expect(resolutions.isEmpty)
    }

    @Test func stalePaneFailsWithoutPresenting() async throws {
        let presenter = RecordingActionPresenter(decisions: [.approve])
        let executor = FakeTerminalActionExecutor()
        let coordinator = makeCoordinator(presenter: presenter, executor: executor)
        var resolutions: [TerminalContext.ActionRequestResolution] = []
        coordinator.onResolution = { resolutions.append($0) }
        var presentationCount = 0
        coordinator.onPresentation = { _ in presentationCount += 1 }
        coordinator.beginSession(firstSession)

        _ = try coordinator.request(.reveal(paneID: firstPane), for: firstSession)
        await eventually { resolutions.count == 1 }

        #expect(resolutions.map(\.status) == [.failed])
        #expect(presenter.requests.isEmpty)
        #expect(presentationCount == 0)
        #expect(executor.revealedPaneIDs.isEmpty)
    }

    @Test func executorFailureMapsToFailedResolution() async throws {
        let presenter = RecordingActionPresenter(decisions: [.approve])
        let executor = FakeTerminalActionExecutor(
            panes: [firstPane],
            createdPaneID: createdPane
        )
        executor.createError = .unavailable
        let coordinator = makeCoordinator(presenter: presenter, executor: executor)
        var resolutions: [TerminalContext.ActionRequestResolution] = []
        coordinator.onResolution = { resolutions.append($0) }
        coordinator.beginSession(firstSession)

        _ = try coordinator.request(
            .create(sourcePaneID: firstPane, placement: .splitVertical),
            for: firstSession
        )
        await eventually { resolutions.count == 1 }

        #expect(executor.createdSurfaces == [
            .init(sourcePaneID: firstPane, placement: .splitVertical),
        ])
        #expect(resolutions.first?.status == .failed)
        #expect(resolutions.first?.paneID == nil)
    }

    @Test func approvedCreateReturnsOnlyTheCreatedPaneIdentity() async throws {
        let presenter = RecordingActionPresenter(decisions: [.approve])
        let executor = FakeTerminalActionExecutor(
            panes: [firstPane],
            createdPaneID: createdPane
        )
        let coordinator = makeCoordinator(presenter: presenter, executor: executor)
        var resolutions: [TerminalContext.ActionRequestResolution] = []
        coordinator.onResolution = { resolutions.append($0) }
        coordinator.beginSession(firstSession)

        _ = try coordinator.request(
            .create(sourcePaneID: firstPane, placement: .splitHorizontal),
            for: firstSession
        )
        await eventually { resolutions.count == 1 }

        #expect(resolutions.first?.status == .accepted)
        #expect(resolutions.first?.paneID == createdPane)
        #expect(executor.createdSurfaces == [
            .init(sourcePaneID: firstPane, placement: .splitHorizontal),
        ])
    }

    private func makeCoordinator(
        presenter: any TerminalContext.ActionRequestPresenting,
        executor: any TerminalContext.TerminalActionExecuting
    ) -> TerminalContext.ActionRequestCoordinator {
        TerminalContext.ActionRequestCoordinator(
            presenter: presenter,
            executor: executor,
            now: { now }
        )
    }

    private func eventually(
        _ condition: @escaping @MainActor () -> Bool,
        attempts: Int = 100
    ) async {
        for _ in 0..<attempts {
            if condition() { return }
            await Task.yield()
        }
        Issue.record("condition was not satisfied")
    }
}

@MainActor
private final class ControlledActionPresenter: TerminalContext.ActionRequestPresenting {
    private struct PendingDecision {
        let requestID: TerminalContext.ActionRequestID
        let continuation: CheckedContinuation<
            TerminalContext.ActionPresentationDecision,
            Never
        >
    }

    private(set) var requests: [TerminalContext.ActionRequest] = []
    private(set) var cancelledRequestIDs: [TerminalContext.ActionRequestID] = []
    private var pendingDecisions: [PendingDecision] = []

    func present(
        _ request: TerminalContext.ActionRequest
    ) async -> TerminalContext.ActionPresentationDecision {
        requests.append(request)
        return await withCheckedContinuation { continuation in
            pendingDecisions.append(.init(
                requestID: request.id,
                continuation: continuation
            ))
        }
    }

    func resolveNext(_ decision: TerminalContext.ActionPresentationDecision) {
        pendingDecisions.removeFirst().continuation.resume(returning: decision)
    }

    func cancelPresentation(for requestID: TerminalContext.ActionRequestID) {
        cancelledRequestIDs.append(requestID)
        guard let index = pendingDecisions.firstIndex(where: {
            $0.requestID == requestID
        }) else { return }
        pendingDecisions.remove(at: index).continuation.resume(returning: .deny)
    }
}

@MainActor
private final class RecordingActionPresenter: TerminalContext.ActionRequestPresenting {
    private var decisions: [TerminalContext.ActionPresentationDecision]
    private(set) var requests: [TerminalContext.ActionRequest] = []

    init(decisions: [TerminalContext.ActionPresentationDecision]) {
        self.decisions = decisions
    }

    func present(
        _ request: TerminalContext.ActionRequest
    ) async -> TerminalContext.ActionPresentationDecision {
        requests.append(request)
        return decisions.isEmpty ? .deny : decisions.removeFirst()
    }

    func cancelPresentation(for requestID: TerminalContext.ActionRequestID) {}
}

@MainActor
private final class FakeTerminalActionExecutor: TerminalContext.TerminalActionExecuting {
    struct CreatedSurface: Equatable {
        let sourcePaneID: TerminalContext.PaneID
        let placement: TerminalContext.SurfacePlacement
    }

    private var panes: Set<TerminalContext.PaneID>
    private let createdPaneID: TerminalContext.PaneID

    var revealError: TerminalContext.ActionExecutionError?
    var createError: TerminalContext.ActionExecutionError?
    private(set) var revealedPaneIDs: [TerminalContext.PaneID] = []
    private(set) var createdSurfaces: [CreatedSurface] = []

    init(
        panes: Set<TerminalContext.PaneID> = [],
        createdPaneID: TerminalContext.PaneID = .init()
    ) {
        self.panes = panes
        self.createdPaneID = createdPaneID
    }

    func containsPane(_ paneID: TerminalContext.PaneID) -> Bool {
        panes.contains(paneID)
    }

    func reveal(paneID: TerminalContext.PaneID) throws {
        revealedPaneIDs.append(paneID)
        if let revealError { throw revealError }
    }

    func create(
        from sourcePaneID: TerminalContext.PaneID,
        placement: TerminalContext.SurfacePlacement
    ) throws -> TerminalContext.PaneID {
        createdSurfaces.append(.init(sourcePaneID: sourcePaneID, placement: placement))
        if let createError { throw createError }
        panes.insert(createdPaneID)
        return createdPaneID
    }
}

@MainActor
private final class ControlledActionDeadlineSleeper: TerminalContext.ActionDeadlineSleeping {
    private var continuations: [
        UUID: CheckedContinuation<Void, any Error>
    ] = [:]

    var waitingCount: Int { continuations.count }

    func sleep(nanoseconds: UInt64) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    continuations[id] = continuation
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancel(id)
            }
        }
    }

    func fireNext() {
        guard let id = continuations.keys.first,
              let continuation = continuations.removeValue(forKey: id) else {
            Issue.record("no deadline sleep was pending")
            return
        }
        continuation.resume()
    }

    private func cancel(_ id: UUID) {
        continuations.removeValue(forKey: id)?.resume(
            throwing: CancellationError()
        )
    }
}

@MainActor
private final class ControlledExecutionLeaseGranter {
    private var completions: [(TerminalContext.ActionExecutionLease?) -> Void] = []
    private(set) var requestIDs: [TerminalContext.ActionRequestID] = []

    lazy var begin: TerminalContext.ActionRequestCoordinator.ExecutionLeaseHandler = {
        [weak self] requestID, completion in
        guard let self else {
            completion(nil)
            return false
        }
        self.requestIDs.append(requestID)
        self.completions.append(completion)
        return true
    }

    func grantNext(expiresAt: Date) {
        let requestID = requestIDs[requestIDs.count - completions.count]
        completions.removeFirst()(.init(
            requestID: requestID,
            expiresAt: .init(rawValue: expiresAt)
        ))
    }
}
