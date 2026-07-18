import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Ghostty

#if os(macOS)

@MainActor
struct TerminalContextActionRequestViewTests {
    private let sessionID = TerminalContext.AgentSessionID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000C01")!
    )
    private let paneID = TerminalContext.PaneID(
        rawValue: UUID(uuidString: "A1B2C3D4-1111-4222-8333-444444444444")!
    )

    @Test func revealPresentationNamesTheSourcePaneWithoutPlacement() {
        let presentation = TerminalContextActionRequestPresentation(
            request: makeRequest(kind: .reveal(paneID: paneID))
        )

        #expect(presentation.title == "Reveal pane")
        #expect(presentation.sourcePaneTitle == "Source pane a1b2c3d4")
        #expect(presentation.placementTitle == nil)
        #expect(presentation.systemImage == "eye")
        #expect(presentation.accessibilityValue.contains(paneID.description))
    }

    @Test func createPresentationNamesEverySupportedPlacement() {
        let cases: [(TerminalContext.SurfacePlacement, String, String)] = [
            (.tab, "Create tab", "Tab"),
            (.splitHorizontal, "Create horizontal", "Horizontal"),
            (.splitVertical, "Create vertical", "Vertical"),
        ]

        for (placement, title, placementTitle) in cases {
            let presentation = TerminalContextActionRequestPresentation(
                request: makeRequest(kind: .create(
                    sourcePaneID: paneID,
                    placement: placement
                ))
            )

            #expect(presentation.title == title)
            #expect(presentation.sourcePaneTitle == "Source pane a1b2c3d4")
            #expect(presentation.placementTitle == placementTitle)
            #expect(presentation.accessibilityValue.contains(placement.lowercaseTitle))
            #expect(presentation.accessibilityValue.contains(paneID.description))
        }
    }

    @Test func emptyPresenterProducesNoPresentationOrHeight() {
        let presenter = TerminalContextActionRequestPresenter()
        let view = TerminalContextActionRequestView(presenter: presenter)
        let hostingView = NSHostingView(rootView: view)
        hostingView.layoutSubtreeIfNeeded()

        #expect(view.presentation == nil)
        #expect(hostingView.fittingSize.height == 0)
    }

    @Test func renderingCurrentRequestDoesNotResolveIt() async {
        let presenter = TerminalContextActionRequestPresenter()
        let request = makeRequest(kind: .create(
            sourcePaneID: paneID,
            placement: .splitVertical
        ))
        let task = Task { @MainActor in await presenter.present(request) }
        await eventually { presenter.currentRequest == request }

        let view = TerminalContextActionRequestView(presenter: presenter)
        #expect(view.presentation?.title == "Create vertical")
        #expect(presenter.currentRequest == request)

        #expect(presenter.denyCurrent())
        #expect(await task.value == .deny)
    }

    @Test func accessibilityIdentifiersAreStableAndDistinct() {
        let identifiers = [
            TerminalContextActionRequestView.AccessibilityIdentifier.request,
            TerminalContextActionRequestView.AccessibilityIdentifier.action,
            TerminalContextActionRequestView.AccessibilityIdentifier.sourcePane,
            TerminalContextActionRequestView.AccessibilityIdentifier.deny,
            TerminalContextActionRequestView.AccessibilityIdentifier.approve,
        ]

        #expect(Set(identifiers).count == identifiers.count)
        #expect(identifiers.allSatisfy { $0.hasPrefix("TerminalContext.ActionRequest") })
    }

    private func makeRequest(
        kind: TerminalContext.ActionRequestKind
    ) -> TerminalContext.ActionRequest {
        TerminalContext.ActionRequest(
            id: TerminalContext.ActionRequestID(),
            sessionID: sessionID,
            kind: kind,
            createdAt: TerminalContext.Timestamp(
                rawValue: Date(timeIntervalSince1970: 1_700_000_000)
            ),
            expiresAt: TerminalContext.Timestamp(
                rawValue: Date(timeIntervalSince1970: 1_700_000_030)
            )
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

private extension TerminalContext.SurfacePlacement {
    var lowercaseTitle: String {
        switch self {
        case .tab: "tab"
        case .splitHorizontal: "horizontal"
        case .splitVertical: "vertical"
        }
    }
}

#endif
