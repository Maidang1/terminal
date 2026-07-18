import Foundation
import GhosttyKit
import Testing
@testable import Ghostty

@MainActor
struct TerminalContextGhosttyActionExecutorTests {
    private let sourcePaneID = TerminalContext.PaneID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000B01")!
    )
    private let firstCreatedPaneID = TerminalContext.PaneID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000B02")!
    )
    private let secondCreatedPaneID = TerminalContext.PaneID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000B03")!
    )

    @Test func revealOnlyHighlightsAnActionablePane() throws {
        let recorder = SourceRecorder(pwd: nil, createdPaneID: firstCreatedPaneID)
        let executor = makeExecutor(recorder: recorder)

        #expect(executor.containsPane(sourcePaneID))
        try executor.reveal(paneID: sourcePaneID)

        #expect(recorder.highlightCount == 1)
        #expect(recorder.createRequests.isEmpty)
    }

    @Test func unavailableSourceCannotRevealOrCreate() {
        let recorder = SourceRecorder(pwd: "/repo", createdPaneID: firstCreatedPaneID)
        let executor = makeExecutor(recorder: recorder, sourceAvailable: false)

        #expect(!executor.containsPane(sourcePaneID))
        expectActionError(.unavailable) {
            try executor.reveal(paneID: sourcePaneID)
        }
        expectActionError(.unavailable) {
            _ = try executor.create(from: sourcePaneID, placement: .tab)
        }
        #expect(recorder.highlightCount == 0)
        #expect(recorder.createRequests.isEmpty)
    }

    @Test func allPlacementsForceTrustedPWDAndReturnTheExactCreatedPane() throws {
        let thirdCreatedPaneID = TerminalContext.PaneID()
        let cases = [
            (
                TerminalContext.SurfacePlacement.tab,
                firstCreatedPaneID,
                GHOSTTY_SURFACE_CONTEXT_TAB
            ),
            (
                TerminalContext.SurfacePlacement.splitHorizontal,
                secondCreatedPaneID,
                GHOSTTY_SURFACE_CONTEXT_SPLIT
            ),
            (
                TerminalContext.SurfacePlacement.splitVertical,
                thirdCreatedPaneID,
                GHOSTTY_SURFACE_CONTEXT_SPLIT
            ),
        ]

        for (placement, createdPaneID, expectedContext) in cases {
            let recorder = SourceRecorder(
                pwd: "/stale/source",
                createdPaneID: createdPaneID
            )
            let executor = makeExecutor(recorder: recorder)
            recorder.pwd = "/trusted/source"

            let result = try executor.create(
                from: sourcePaneID,
                placement: placement
            )

            #expect(result == createdPaneID)
            let request = try #require(recorder.createRequests.first)
            #expect(recorder.createRequests.count == 1)
            #expect(request.placement == placement)
            #expect(request.configuration.workingDirectory == "/trusted/source")
            #expect(request.configuration.command == nil)
            #expect(request.configuration.context == expectedContext)
        }
    }

    @Test func missingOrEmptyPWDDoesNotInvokeCreation() {
        for pwd in [nil, ""] as [String?] {
            let recorder = SourceRecorder(pwd: pwd, createdPaneID: firstCreatedPaneID)
            let executor = makeExecutor(recorder: recorder)

            expectActionError(.unavailable) {
                _ = try executor.create(from: sourcePaneID, placement: .tab)
            }
            #expect(recorder.createRequests.isEmpty)
        }
    }

    @Test func unrelatedPaneIdentityCannotBeMisattributedToCreation() throws {
        let unrelatedPaneID = secondCreatedPaneID
        let recorder = SourceRecorder(
            pwd: "/trusted/source",
            createdPaneID: firstCreatedPaneID
        )
        recorder.unrelatedPaneID = unrelatedPaneID
        let executor = makeExecutor(recorder: recorder)

        let result = try executor.create(
            from: sourcePaneID,
            placement: .splitHorizontal
        )

        #expect(result == firstCreatedPaneID)
        #expect(result != unrelatedPaneID)
        #expect(recorder.createRequests.count == 1)
    }

    @Test func controllerFailureDoesNotReturnAPaneIdentity() {
        let recorder = SourceRecorder(
            pwd: "/trusted/source",
            createdPaneID: firstCreatedPaneID
        )
        recorder.createError = .failed
        let executor = makeExecutor(recorder: recorder)

        expectActionError(.failed) {
            _ = try executor.create(from: sourcePaneID, placement: .splitVertical)
        }
    }

    private func makeExecutor(
        recorder: SourceRecorder,
        sourceAvailable: Bool = true
    ) -> TerminalContextGhosttyActionExecutor {
        let sourcePaneID = self.sourcePaneID
        let driver = TerminalContextGhosttyActionDriver { requestedPaneID in
            guard sourceAvailable, requestedPaneID == sourcePaneID else { return nil }
            return recorder.source
        }
        return TerminalContextGhosttyActionExecutor(
            driver: driver
        )
    }

    private func expectActionError(
        _ expected: TerminalContext.ActionExecutionError,
        operation: @MainActor () throws -> Void
    ) {
        do {
            try operation()
            Issue.record("Expected action error: \(expected)")
        } catch let error as TerminalContext.ActionExecutionError {
            #expect(error == expected)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }
}

@MainActor
private final class SourceRecorder {
    struct CreateRequest {
        let placement: TerminalContext.SurfacePlacement
        let configuration: Ghostty.SurfaceConfiguration
    }

    var pwd: String?
    var unrelatedPaneID: TerminalContext.PaneID?
    var createError: TerminalContext.ActionExecutionError?
    private(set) var highlightCount = 0
    private(set) var createRequests: [CreateRequest] = []
    private let createdPaneID: TerminalContext.PaneID

    init(
        pwd: String?,
        createdPaneID: TerminalContext.PaneID
    ) {
        self.pwd = pwd
        self.createdPaneID = createdPaneID
    }

    var source: TerminalContextGhosttyActionDriver.Source {
        .init(
            currentPWD: { [weak self] in self?.pwd },
            highlight: { [weak self] in self?.highlightCount += 1 },
            create: { [weak self] placement, configuration in
                guard let self else {
                    throw TerminalContext.ActionExecutionError.unavailable
                }
                if let createError { throw createError }
                self.createRequests.append(.init(
                    placement: placement,
                    configuration: configuration
                ))
                return self.createdPaneID.rawValue
            }
        )
    }
}
