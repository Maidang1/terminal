import Foundation
import Testing
@testable import Ghostty

@MainActor
struct TerminalContextActionRequestPresenterTests {
    private let sessionID = TerminalContext.AgentSessionID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000B01")!
    )
    private let paneID = TerminalContext.PaneID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000B02")!
    )
    private let secondPaneID = TerminalContext.PaneID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000B03")!
    )

    @Test func approveCurrentResumesThePendingPresentationOnce() async {
        let presenter = TerminalContextActionRequestPresenter()
        let request = makeRequest(idSuffix: "B11")
        let task = presentationTask(request, using: presenter)
        await eventually { presenter.currentRequest == request }

        #expect(presenter.approveCurrent())
        #expect(await task.value == .approve)
        #expect(presenter.currentRequest == nil)
        #expect(!presenter.approveCurrent())
    }

    @Test func denyCurrentResumesThePendingPresentationOnce() async {
        let presenter = TerminalContextActionRequestPresenter()
        let request = makeRequest(idSuffix: "B12")
        let task = presentationTask(request, using: presenter)
        await eventually { presenter.currentRequest == request }

        #expect(presenter.denyCurrent())
        #expect(await task.value == .deny)
        #expect(presenter.currentRequest == nil)
        #expect(!presenter.denyCurrent())
    }

    @Test func cancellationDeniesOnlyTheMatchingPresentation() async {
        let presenter = TerminalContextActionRequestPresenter()
        let request = makeRequest(idSuffix: "B13")
        let task = presentationTask(request, using: presenter)
        await eventually { presenter.currentRequest == request }

        presenter.cancelPresentation(for: request.id)

        #expect(await task.value == .deny)
        #expect(presenter.currentRequest == nil)
    }

    @Test func repeatedResolutionCannotChangeTheDecision() async {
        let presenter = TerminalContextActionRequestPresenter()
        let request = makeRequest(idSuffix: "B14")
        let task = presentationTask(request, using: presenter)
        await eventually { presenter.currentRequest == request }

        #expect(presenter.approveCurrent())
        #expect(!presenter.denyCurrent())
        presenter.cancelPresentation(for: request.id)

        #expect(await task.value == .approve)
        #expect(presenter.currentRequest == nil)
    }

    @Test func staleAndUnknownCancellationIDsDoNotResolveCurrentRequest() async {
        let presenter = TerminalContextActionRequestPresenter()
        let staleRequest = makeRequest(idSuffix: "B15")
        let staleTask = presentationTask(staleRequest, using: presenter)
        await eventually { presenter.currentRequest == staleRequest }
        presenter.cancelPresentation(for: staleRequest.id)
        #expect(await staleTask.value == .deny)

        let currentRequest = makeRequest(
            idSuffix: "B16",
            kind: .create(sourcePaneID: secondPaneID, placement: .tab)
        )
        let currentTask = presentationTask(currentRequest, using: presenter)
        await eventually { presenter.currentRequest == currentRequest }

        presenter.cancelPresentation(for: staleRequest.id)
        presenter.cancelPresentation(for: actionRequestID(suffix: "B17"))

        #expect(presenter.currentRequest == currentRequest)
        #expect(presenter.approveCurrent())
        #expect(await currentTask.value == .approve)
    }

    @Test func cancellingTheAwaitingTaskDeniesAndClearsPresentation() async {
        let presenter = TerminalContextActionRequestPresenter()
        let request = makeRequest(idSuffix: "B18")
        let task = presentationTask(request, using: presenter)
        await eventually { presenter.currentRequest == request }

        task.cancel()

        #expect(await task.value == .deny)
        #expect(presenter.currentRequest == nil)
    }

    private func presentationTask(
        _ request: TerminalContext.ActionRequest,
        using presenter: TerminalContextActionRequestPresenter
    ) -> Task<TerminalContext.ActionPresentationDecision, Never> {
        Task { @MainActor in
            await presenter.present(request)
        }
    }

    private func makeRequest(
        idSuffix: String,
        kind: TerminalContext.ActionRequestKind? = nil
    ) -> TerminalContext.ActionRequest {
        TerminalContext.ActionRequest(
            id: actionRequestID(suffix: idSuffix),
            sessionID: sessionID,
            kind: kind ?? .reveal(paneID: paneID),
            createdAt: TerminalContext.Timestamp(
                rawValue: Date(timeIntervalSince1970: 1_700_000_000)
            ),
            expiresAt: TerminalContext.Timestamp(
                rawValue: Date(timeIntervalSince1970: 1_700_000_030)
            )
        )
    }

    private func actionRequestID(
        suffix: String
    ) -> TerminalContext.ActionRequestID {
        TerminalContext.ActionRequestID(
            rawValue: UUID(
                uuidString: "00000000-0000-4000-8000-000000000\(suffix)"
            )!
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
