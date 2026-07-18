import Foundation
import Testing
@testable import Ghostty

struct TerminalContextActionTests {
    private let firstSession = TerminalContext.AgentSessionID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000901")!
    )
    private let secondSession = TerminalContext.AgentSessionID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000902")!
    )
    private let paneID = TerminalContext.PaneID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000903")!
    )
    private let otherPaneID = TerminalContext.PaneID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000904")!
    )
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    @Test func identicalPendingRequestsCoalesceAndPresentationIsGlobal() throws {
        var model = TerminalContext.ActionRequestModel()
        model.beginSession(firstSession)
        model.beginSession(secondSession)

        let first = try model.request(.reveal(paneID: paneID), for: firstSession, at: now)
        let repeated = try model.request(.reveal(paneID: paneID), for: firstSession, at: now)
        _ = try model.request(.reveal(paneID: otherPaneID), for: secondSession, at: now)

        guard case .pending(let requestID, true) = first else {
            Issue.record("first request was not admitted")
            return
        }
        #expect(repeated == .pending(requestID: requestID, isNew: false))
        #expect(model.pendingCount == 2)
        #expect(model.nextPresentation(at: now)?.id == requestID)
        #expect(model.nextPresentation(at: now) == nil)

        _ = try model.beginExecution(requestID, at: now)
        _ = try model.resolve(requestID, status: .accepted)
        #expect(model.nextPresentation(at: now)?.sessionID == secondSession)
    }

    @Test func denialSuppressesTheSameSessionAndKind() throws {
        var model = TerminalContext.ActionRequestModel()
        model.beginSession(firstSession)
        model.beginSession(secondSession)
        let admission = try model.request(
            .create(sourcePaneID: paneID, placement: .tab),
            for: firstSession,
            at: now
        )
        guard case .pending(let requestID, _) = admission else {
            Issue.record("request was not admitted")
            return
        }

        _ = try model.resolve(requestID, status: .denied)
        #expect(
            try model.request(
                .create(sourcePaneID: paneID, placement: .tab),
                for: firstSession,
                at: now
            ) == .denied
        )
        #expect(
            try model.request(
                .create(sourcePaneID: paneID, placement: .tab),
                for: secondSession,
                at: now
            ) != .denied
        )
    }

    @Test func requestsAreRateLimitedPerSession() throws {
        let configuration = TerminalContext.ActionRequestConfiguration(
            maximumPendingRequests: 8,
            maximumRequestsPerSessionWindow: 2,
            requestWindowMilliseconds: 1_000,
            requestLifetimeMilliseconds: 5_000
        )
        var model = TerminalContext.ActionRequestModel(configuration: configuration)
        model.beginSession(firstSession)

        for pane in [paneID, otherPaneID] {
            let admission = try model.request(.reveal(paneID: pane), for: firstSession, at: now)
            guard case .pending(let requestID, _) = admission else { continue }
            _ = try model.resolve(requestID, status: .failed)
        }

        #expect(throws: TerminalContext.ActionRequestError.rateLimited(
            retryAfterMilliseconds: 1_000
        )) {
            try model.request(
                .create(sourcePaneID: paneID, placement: .splitHorizontal),
                for: firstSession,
                at: now
            )
        }
    }

    @Test func expiryAndSessionEndReleaseThePresentationSlot() throws {
        let configuration = TerminalContext.ActionRequestConfiguration(
            requestLifetimeMilliseconds: 100
        )
        var model = TerminalContext.ActionRequestModel(configuration: configuration)
        model.beginSession(firstSession)
        model.beginSession(secondSession)
        _ = try model.request(.reveal(paneID: paneID), for: firstSession, at: now)
        _ = try model.request(.reveal(paneID: otherPaneID), for: secondSession, at: now)
        #expect(model.nextPresentation(at: now)?.sessionID == firstSession)

        let expired = model.expire(at: now.addingTimeInterval(0.101))
        #expect(expired.count == 2)
        #expect(expired.allSatisfy { $0.status == .expired })
        #expect(model.presentedRequestID == nil)

        _ = try model.request(.reveal(paneID: paneID), for: firstSession, at: now)
        #expect(model.nextPresentation(at: now)?.sessionID == firstSession)
        let ended = model.endSession(firstSession)
        #expect(ended.count == 1)
        #expect(model.presentedRequestID == nil)
    }

    @Test func createAcceptanceRequiresResultPaneAndRevealNeverReturnsOne() throws {
        var model = TerminalContext.ActionRequestModel()
        model.beginSession(firstSession)
        let create = try model.request(
            .create(sourcePaneID: paneID, placement: .splitVertical),
            for: firstSession,
            at: now
        )
        guard case .pending(let createID, _) = create else { return }
        #expect(model.nextPresentation(at: now)?.id == createID)
        #expect(throws: TerminalContext.ActionRequestError.invalidResolution) {
            try model.resolve(createID, status: .accepted)
        }
        _ = try model.beginExecution(createID, at: now)
        let accepted = try model.resolve(
            createID,
            status: .accepted,
            paneID: otherPaneID
        )
        #expect(accepted.paneID == otherPaneID)

        let reveal = try model.request(.reveal(paneID: paneID), for: firstSession, at: now)
        guard case .pending(let revealID, _) = reveal else { return }
        #expect(model.nextPresentation(at: now)?.id == revealID)
        _ = try model.beginExecution(revealID, at: now)
        #expect(throws: TerminalContext.ActionRequestError.invalidResolution) {
            try model.resolve(revealID, status: .accepted, paneID: otherPaneID)
        }
        let failed = try model.resolve(revealID, status: .failed)
        #expect(failed.status == .failed)
        #expect(failed.paneID == nil)
    }

    @Test func inactiveSessionCannotCreateRequests() {
        var model = TerminalContext.ActionRequestModel()
        #expect(throws: TerminalContext.ActionRequestError.sessionInactive) {
            try model.request(.reveal(paneID: paneID), for: firstSession, at: now)
        }
    }

    @Test func executingRequestCanOnlyBeCompletedByTheApp() throws {
        let configuration = TerminalContext.ActionRequestConfiguration(
            requestLifetimeMilliseconds: 100,
            executionLeaseMilliseconds: 500
        )
        var model = TerminalContext.ActionRequestModel(configuration: configuration)
        model.beginSession(firstSession)
        let admission = try model.request(
            .reveal(paneID: paneID),
            for: firstSession,
            at: now
        )
        guard case .pending(let requestID, _) = admission else { return }
        #expect(model.nextPresentation(at: now)?.id == requestID)
        let lease = try model.beginExecution(
            requestID,
            at: now.addingTimeInterval(0.05)
        )

        #expect(model.endSession(firstSession).isEmpty)
        #expect(model.contains(requestID))
        #expect(model.expire(at: now.addingTimeInterval(0.2)).isEmpty)
        #expect(model.expire(at: lease.expiresAt.rawValue) == [])
        #expect(model.contains(requestID))
        #expect(try model.resolve(requestID, status: .accepted) == .init(
            requestID: requestID,
            status: .accepted,
            paneID: nil
        ))
    }
}
