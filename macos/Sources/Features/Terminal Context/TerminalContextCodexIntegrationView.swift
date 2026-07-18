import SwiftUI

#if os(macOS)

struct TerminalContextCodexIntegrationPresentation: Equatable {
    enum Tone: Equatable {
        case neutral
        case healthy
        case warning
    }

    struct Action: Identifiable, Equatable {
        enum Kind: Equatable {
            case install
            case upgrade
            case disable
            case uninstall
        }

        let kind: Kind
        let title: String
        let systemImage: String
        let help: String

        var id: Kind { kind }
    }

    let statusTitle: String
    let statusSystemImage: String
    let tone: Tone
    let version: String?
    let issueDetail: String?
    let actions: [Action]
    let runningOperation: TerminalContextCodexIntegrationModel.Operation?
    let failure: TerminalContextCodexIntegrationModel.Failure?

    var isBusy: Bool { runningOperation != nil }

    var runningTitle: String? {
        guard let runningOperation else { return nil }
        switch runningOperation {
        case .refresh: return "Refreshing"
        case .install: return "Installing"
        case .upgrade: return "Upgrading"
        case .disable: return "Disabling"
        case .uninstall: return "Uninstalling"
        }
    }

    init(
        health: TerminalContextCodexIntegrationHealth?,
        activity: TerminalContextCodexIntegrationModel.Activity,
        failure: TerminalContextCodexIntegrationModel.Failure?
    ) {
        version = health?.pluginVersion
        self.failure = failure
        if case .running(let operation) = activity {
            runningOperation = operation
        } else {
            runningOperation = nil
        }

        guard let health else {
            statusTitle = "Not checked"
            statusSystemImage = "questionmark.circle"
            tone = .neutral
            issueDetail = nil
            actions = []
            return
        }

        switch health.state {
        case .notInstalled:
            statusTitle = "Not installed"
            statusSystemImage = "shippingbox"
            tone = .neutral
            issueDetail = nil
            actions = runningOperation == nil ? [Self.installAction(title: "Install")] : []
        case .healthy:
            statusTitle = "Ready"
            statusSystemImage = "checkmark.circle.fill"
            tone = .healthy
            issueDetail = nil
            actions = runningOperation == nil ? [
                Self.upgradeAction,
                Self.disableAction,
                Self.uninstallAction,
            ] : []
        case .disabled:
            statusTitle = "Disabled"
            statusSystemImage = "pause.circle"
            tone = .neutral
            issueDetail = nil
            actions = runningOperation == nil ? [
                Self.installAction(title: "Enable"),
                Self.upgradeAction,
                Self.uninstallAction,
            ] : []
        case .unhealthy:
            statusTitle = "Needs attention"
            statusSystemImage = "exclamationmark.triangle.fill"
            tone = .warning
            issueDetail = health.issues.first?.detail
            actions = runningOperation == nil ? [
                Self.upgradeAction,
                Self.uninstallAction,
            ] : []
        }
    }

    private static func installAction(title: String) -> Action {
        Action(
            kind: .install,
            title: title,
            systemImage: "square.and.arrow.down",
            help: title == "Enable" ? "Enable Codex Integration" : "Install Codex Integration"
        )
    }

    private static let upgradeAction = Action(
        kind: .upgrade,
        title: "Upgrade",
        systemImage: "arrow.up.circle",
        help: "Upgrade Codex Integration"
    )

    private static let disableAction = Action(
        kind: .disable,
        title: "Disable",
        systemImage: "pause.circle",
        help: "Disable Codex Integration"
    )

    private static let uninstallAction = Action(
        kind: .uninstall,
        title: "Uninstall",
        systemImage: "trash",
        help: "Uninstall Codex Integration"
    )
}

struct TerminalContextCodexIntegrationView: View {
    @ObservedObject var model: TerminalContextCodexIntegrationModel

    private var presentation: TerminalContextCodexIntegrationPresentation {
        TerminalContextCodexIntegrationPresentation(
            health: model.health,
            activity: model.activity,
            failure: model.lastError
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: presentation.statusSystemImage)
                    .foregroundStyle(statusColor)
                    .frame(width: 18, height: 18)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text("Codex")
                            .font(.subheadline.weight(.medium))

                        if let version = presentation.version {
                            Text(version)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .accessibilityLabel("Version \(version)")
                        }
                    }

                    Text(presentation.statusTitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Codex Integration")
                .accessibilityValue(statusAccessibilityValue)

                Spacer(minLength: 8)

                if presentation.isBusy {
                    busyControls
                } else {
                    idleControls
                }
            }

            if let issueDetail = presentation.issueDetail {
                Text(issueDetail)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .lineLimit(2)
                    .padding(.top, 6)
                    .accessibilityLabel("Codex Integration Issue: \(issueDetail)")
            }

            if let failure = presentation.failure {
                Divider()
                    .padding(.top, 8)

                Label(failure.message, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(2)
                    .padding(.top, 8)
                    .accessibilityLabel(errorAccessibilityLabel(failure))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var idleControls: some View {
        HStack(spacing: 6) {
            Button(action: { _ = model.refresh() }) {
                Image(systemName: "arrow.clockwise")
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(.borderless)
            .help("Refresh Codex Integration")
            .accessibilityLabel("Refresh Codex Integration")
            .accessibilityIdentifier("TerminalContext.Codex.Refresh")

            if !presentation.actions.isEmpty {
                Menu {
                    ForEach(presentation.actions) { action in
                        Button(role: action.kind == .uninstall ? .destructive : nil) {
                            perform(action.kind)
                        } label: {
                            Label(action.title, systemImage: action.systemImage)
                        }
                        .help(action.help)
                        .accessibilityLabel(action.help)
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .frame(width: 18, height: 18)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Codex Integration Actions")
                .accessibilityLabel("Codex Integration Actions")
                .accessibilityIdentifier("TerminalContext.Codex.Actions")
            }
        }
    }

    private var busyControls: some View {
        HStack(spacing: 6) {
            ProgressView()
                .controlSize(.small)
                .accessibilityLabel(presentation.runningTitle ?? "Codex Integration Busy")

            if let runningTitle = presentation.runningTitle {
                Text(runningTitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Button(action: { _ = model.cancelCurrentOperation() }) {
                Image(systemName: "xmark.circle")
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(.borderless)
            .help("Cancel Codex Integration Operation")
            .accessibilityLabel("Cancel Codex Integration Operation")
            .accessibilityIdentifier("TerminalContext.Codex.Cancel")
        }
    }

    private var statusColor: Color {
        switch presentation.tone {
        case .neutral: return .secondary
        case .healthy: return .green
        case .warning: return .orange
        }
    }

    private var statusAccessibilityValue: String {
        if let version = presentation.version {
            return "\(presentation.statusTitle), version \(version)"
        }
        return presentation.statusTitle
    }

    private func perform(_ action: TerminalContextCodexIntegrationPresentation.Action.Kind) {
        switch action {
        case .install: _ = model.install()
        case .upgrade: _ = model.upgrade()
        case .disable: _ = model.disable()
        case .uninstall: _ = model.uninstall()
        }
    }

    private func errorAccessibilityLabel(
        _ failure: TerminalContextCodexIntegrationModel.Failure
    ) -> String {
        "Codex Integration \(failure.operation.rawValue) error: \(failure.message)"
    }
}

#endif
