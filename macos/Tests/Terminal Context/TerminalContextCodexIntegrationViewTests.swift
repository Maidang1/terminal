import Foundation
import SwiftUI
import Testing
@testable import Ghostty

#if os(macOS)

@MainActor
struct TerminalContextCodexIntegrationViewTests {
    @Test func unrefreshedViewIsInertAndHasNoLifecycleActions() async {
        let lifecycle = CodexViewLifecycleSpy()
        let model = TerminalContextCodexIntegrationModel(lifecycle: lifecycle)
        _ = TerminalContextCodexIntegrationView(model: model)
        let presentation = makePresentation(health: nil)

        #expect(presentation.statusTitle == "Not checked")
        #expect(presentation.version == nil)
        #expect(presentation.actions.isEmpty)
        #expect(!presentation.isBusy)
        #expect(await lifecycle.invocationCount == 0)
    }

    @Test func notInstalledOnlyOffersInstall() {
        let presentation = makePresentation(
            health: makeCodexViewHealth(.notInstalled)
        )

        #expect(presentation.statusTitle == "Not installed")
        #expect(presentation.actions.map(\.kind) == [.install])
        #expect(presentation.actions.first?.title == "Install")
    }

    @Test func healthyOffersUpgradeDisableAndUninstall() {
        let presentation = makePresentation(
            health: makeCodexViewHealth(.healthy, version: "0.2.0")
        )

        #expect(presentation.statusTitle == "Ready")
        #expect(presentation.version == "0.2.0")
        #expect(presentation.tone == .healthy)
        #expect(presentation.actions.map(\.kind) == [.upgrade, .disable, .uninstall])
    }

    @Test func disabledOffersEnableUpgradeAndUninstall() {
        let presentation = makePresentation(
            health: makeCodexViewHealth(.disabled, version: "0.2.0")
        )

        #expect(presentation.statusTitle == "Disabled")
        #expect(presentation.actions.map(\.kind) == [.install, .upgrade, .uninstall])
        #expect(presentation.actions.first?.title == "Enable")
    }

    @Test func unhealthyOffersRepairAndRemovalWithIssueDetail() {
        let issue = TerminalContextCodexIntegrationIssue(
            code: .adapterUnavailable,
            detail: "Adapter executable is unavailable"
        )
        let presentation = makePresentation(
            health: makeCodexViewHealth(.unhealthy, issues: [issue])
        )

        #expect(presentation.statusTitle == "Needs attention")
        #expect(presentation.tone == .warning)
        #expect(presentation.issueDetail == issue.detail)
        #expect(presentation.actions.map(\.kind) == [.upgrade, .uninstall])
    }

    @Test func busyPresentationOnlyExposesProgressAndCancellationState() {
        let presentation = makePresentation(
            health: makeCodexViewHealth(.healthy, version: "0.2.0"),
            activity: .running(.upgrade)
        )

        #expect(presentation.isBusy)
        #expect(presentation.runningOperation == .upgrade)
        #expect(presentation.runningTitle == "Upgrading")
        #expect(presentation.actions.isEmpty)
    }

    @Test func structuredFailureIsPreservedForRendering() {
        let failure = TerminalContextCodexIntegrationModel.Failure(
            operation: .install,
            kind: .lifecycle(errorType: "TestCodexError"),
            message: "Codex is unavailable"
        )
        let presentation = makePresentation(
            health: makeCodexViewHealth(.notInstalled),
            failure: failure
        )

        #expect(presentation.failure == failure)
        #expect(presentation.failure?.operation == .install)
        #expect(
            presentation.failure?.kind == .lifecycle(errorType: "TestCodexError")
        )
    }
}

private actor CodexViewLifecycleSpy: TerminalContextCodexIntegrationLifecycle {
    private(set) var invocationCount = 0

    func install() async throws -> TerminalContextCodexIntegrationHealth {
        invocationCount += 1
        return makeCodexViewHealth(.healthy)
    }

    func health() async throws -> TerminalContextCodexIntegrationHealth {
        invocationCount += 1
        return makeCodexViewHealth(.notInstalled)
    }

    func upgrade() async throws -> TerminalContextCodexIntegrationHealth {
        invocationCount += 1
        return makeCodexViewHealth(.healthy)
    }

    func disable() async throws -> TerminalContextCodexIntegrationHealth {
        invocationCount += 1
        return makeCodexViewHealth(.disabled)
    }

    func uninstall() async throws -> TerminalContextCodexIntegrationHealth {
        invocationCount += 1
        return makeCodexViewHealth(.notInstalled)
    }
}

private func makePresentation(
    health: TerminalContextCodexIntegrationHealth?,
    activity: TerminalContextCodexIntegrationModel.Activity = .idle,
    failure: TerminalContextCodexIntegrationModel.Failure? = nil
) -> TerminalContextCodexIntegrationPresentation {
    TerminalContextCodexIntegrationPresentation(
        health: health,
        activity: activity,
        failure: failure
    )
}

private func makeCodexViewHealth(
    _ state: TerminalContextCodexIntegrationHealth.State,
    version: String? = nil,
    issues: [TerminalContextCodexIntegrationIssue] = []
) -> TerminalContextCodexIntegrationHealth {
    TerminalContextCodexIntegrationHealth(
        state: state,
        issues: issues,
        installedPluginURL: URL(fileURLWithPath: "/unused-codex-view-plugin"),
        pluginVersion: version,
        marketplaceRegistered: state != .notInstalled,
        codexPluginRegistered: state == .healthy,
        codexPluginEnabled: state == .healthy
    )
}

#endif
