import AppKit
import Foundation
import Testing
@testable import Ghostty

@MainActor
struct TerminalContextInspectorTests {
    @Test func modelControlsEnablementAndRefreshesSnapshot() throws {
        let suiteName = "TerminalContextInspectorTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let preferences = TerminalContext.Preferences(defaults: defaults)
        let store = TerminalContextStore(preferences: preferences)
        let model = TerminalContextInspectorModel(
            store: store,
            preferences: preferences
        )

        #expect(!preferences.isEnabled)
        #expect(model.snapshot.revision == .zero)
        #expect(model.panes.isEmpty)

        model.setEnabled(true)
        #expect(preferences.isEnabled)
        #expect(model.snapshot.revision.rawValue == 1)

        model.setEnabled(false)
        #expect(!preferences.isEnabled)
        #expect(model.snapshot.revision.rawValue == 2)
        #expect(model.panes.isEmpty)
    }

    @Test func modelWaitLoopOnlyRunsWhileInspectorIsOpen() throws {
        let suiteName = "TerminalContextInspectorTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let preferences = TerminalContext.Preferences(defaults: defaults)
        let model = TerminalContextInspectorModel(
            store: TerminalContextStore(preferences: preferences),
            preferences: preferences
        )

        model.start()
        #expect(model.isRunning)

        model.stop()
        #expect(!model.isRunning)
    }

    @Test func xpcSessionPromptsCoalesceAndEndTogether() throws {
        let suiteName = "TerminalContextInspectorTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let preferences = TerminalContext.Preferences(defaults: defaults)
        let model = TerminalContextInspectorModel(
            store: TerminalContextStore(preferences: preferences),
            preferences: preferences
        )
        let sessionID = TerminalContext.AgentSessionID()
        let originPaneID = TerminalContext.PaneID()
        let sharedPaneID = TerminalContext.PaneID()
        let requestID = TerminalContext.ShareRequestID()

        for _ in 0..<2 {
            model.receiveAuthorizationPrompt(
                agentSessionID: sessionID,
                originPaneID: originPaneID
            )
            model.receiveSharePrompt(
                agentSessionID: sessionID,
                requestID: requestID,
                paneID: sharedPaneID
            )
        }

        #expect(model.authorizationPrompts.count == 1)
        #expect(model.authorizationPrompts.first?.originPaneID == originPaneID)
        #expect(model.sharePrompts.count == 1)
        #expect(model.sharePrompts.first?.paneID == sharedPaneID)

        model.receiveSessionAuthorized(sessionID, originPaneID: originPaneID)
        model.receiveSessionAuthorized(sessionID, originPaneID: originPaneID)
        #expect(model.agentSessions == [
            .init(id: sessionID, originPaneID: originPaneID),
        ])

        model.receiveSessionEnded(sessionID)
        #expect(model.authorizationPrompts.isEmpty)
        #expect(model.sharePrompts.isEmpty)
        #expect(model.agentSessions.isEmpty)
    }

    @Test func actionRequestUnhidesWithoutActivationOnlyWhenNeeded() throws {
        let suiteName = "TerminalContextInspectorTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let preferences = TerminalContext.Preferences(defaults: defaults)
        let model = TerminalContextInspectorModel(
            store: TerminalContextStore(preferences: preferences),
            preferences: preferences
        )
        defer { model.stop() }
        let applicationVisibility = RecordingInspectorApplicationVisibility(
            isHidden: true
        )
        let presenter = RecordingInspectorVisibilityPresenter()
        let controller = TerminalContextInspectorController(
            model: model,
            applicationVisibility: applicationVisibility,
            visibilityPresenter: presenter
        )
        let window = try #require(controller.window)
        window.orderOut(nil)

        controller.presentActionRequest()

        #expect(model.isRunning)
        #expect(presenter.presentedWindows.count == 1)
        #expect(presenter.presentedWindows.first === window)
        #expect(applicationVisibility.unhideWithoutActivationCount == 1)

        controller.presentActionRequest()

        #expect(presenter.presentedWindows.count == 2)
        #expect(applicationVisibility.unhideWithoutActivationCount == 1)
    }

    @Test func actionWindowPresenterOnlyOrdersFront() {
        let window = RecordingInspectorWindow(
            contentRect: .zero,
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )

        TerminalContextInspectorWindowPresenter().presentNonactivating(window)

        #expect(window.orderFrontCount == 1)
        #expect(window.makeKeyAndOrderFrontCount == 0)
        #expect(window.orderFrontRegardlessCount == 0)
    }
}

@MainActor
private final class RecordingInspectorApplicationVisibility:
    TerminalContextInspectorApplicationVisibility
{
    var isHidden: Bool
    private(set) var unhideWithoutActivationCount = 0

    init(isHidden: Bool) {
        self.isHidden = isHidden
    }

    func unhideWithoutActivation() {
        unhideWithoutActivationCount += 1
        isHidden = false
    }
}

@MainActor
private final class RecordingInspectorVisibilityPresenter:
    TerminalContextInspectorVisibilityPresenting
{
    private(set) var presentedWindows: [NSWindow] = []

    func presentNonactivating(_ window: NSWindow) {
        presentedWindows.append(window)
    }
}

@MainActor
private final class RecordingInspectorWindow: NSWindow {
    private(set) var orderFrontCount = 0
    private(set) var makeKeyAndOrderFrontCount = 0
    private(set) var orderFrontRegardlessCount = 0

    override func orderFront(_ sender: Any?) {
        orderFrontCount += 1
    }

    override func makeKeyAndOrderFront(_ sender: Any?) {
        makeKeyAndOrderFrontCount += 1
    }

    override func orderFrontRegardless() {
        orderFrontRegardlessCount += 1
    }
}
