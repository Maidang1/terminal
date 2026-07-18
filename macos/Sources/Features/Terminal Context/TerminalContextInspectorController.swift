import AppKit
import SwiftUI

@MainActor
protocol TerminalContextInspectorVisibilityPresenting {
    func presentNonactivating(_ window: NSWindow)
}

@MainActor
protocol TerminalContextInspectorApplicationVisibility: AnyObject {
    var isHidden: Bool { get }
    func unhideWithoutActivation()
}

extension NSApplication: TerminalContextInspectorApplicationVisibility {}

@MainActor
struct TerminalContextInspectorWindowPresenter:
    TerminalContextInspectorVisibilityPresenting
{
    func presentNonactivating(_ window: NSWindow) {
        window.orderFront(nil)
    }
}

@MainActor
final class TerminalContextInspectorController: NSWindowController, NSWindowDelegate {
    private let model: TerminalContextInspectorModel
    private let applicationVisibility: any TerminalContextInspectorApplicationVisibility
    private let visibilityPresenter: any TerminalContextInspectorVisibilityPresenting

    init(
        model: TerminalContextInspectorModel,
        applicationVisibility: (any TerminalContextInspectorApplicationVisibility)? = nil,
        visibilityPresenter: (any TerminalContextInspectorVisibilityPresenting)? = nil
    ) {
        self.model = model
        self.applicationVisibility = applicationVisibility ?? NSApplication.shared
        self.visibilityPresenter = visibilityPresenter ??
            TerminalContextInspectorWindowPresenter()

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 420),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Context Inspector"
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 480, height: 320)
        window.contentView = NSHostingView(rootView: TerminalContextInspectorView(model: model))

        super.init(window: window)
        window.delegate = self
        model.onRequestPresented = { [weak self] in
            self?.presentRequest()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show() {
        model.start()
        window?.center()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func presentAuthorization(
        agentSessionID: TerminalContext.AgentSessionID,
        originPaneID: TerminalContext.PaneID
    ) {
        model.receiveAuthorizationPrompt(
            agentSessionID: agentSessionID,
            originPaneID: originPaneID
        )
    }

    func presentShare(
        agentSessionID: TerminalContext.AgentSessionID,
        requestID: TerminalContext.ShareRequestID,
        paneID: TerminalContext.PaneID
    ) {
        model.receiveSharePrompt(
            agentSessionID: agentSessionID,
            requestID: requestID,
            paneID: paneID
        )
    }

    func sessionEnded(_ agentSessionID: TerminalContext.AgentSessionID) {
        model.receiveSessionEnded(agentSessionID)
    }

    /// Makes pending actions visible without activating Ghostty or taking key focus.
    func presentActionRequest() {
        model.start()
        guard let window else { return }
        if applicationVisibility.isHidden {
            applicationVisibility.unhideWithoutActivation()
        }
        window.center()
        visibilityPresenter.presentNonactivating(window)
    }

    func windowWillClose(_ notification: Notification) {
        model.stop()
    }

    private func presentRequest() {
        model.start()
        window?.center()
        window?.orderFrontRegardless()
    }
}
