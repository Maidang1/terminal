import SwiftUI

@MainActor
extension TerminalContextActionRequestPresenter {
    static let appShared = TerminalContextActionRequestPresenter()
}

struct TerminalContextInspectorView: View {
    @ObservedObject var model: TerminalContextInspectorModel
    @ObservedObject private var preferences: TerminalContext.Preferences
    @ObservedObject private var actionPresenter: TerminalContextActionRequestPresenter

    init(model: TerminalContextInspectorModel) {
        self.model = model
        self.preferences = model.preferences
        self.actionPresenter = .appShared
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Label(
                    "Terminal Context",
                    systemImage: preferences.isEnabled ? "shield.lefthalf.filled" : "shield.slash"
                )
                .font(.headline)

                Spacer()

                Toggle(
                    "",
                    isOn: Binding(
                        get: { preferences.isEnabled },
                        set: model.setEnabled
                    )
                )
                .labelsHidden()
                .toggleStyle(.switch)
                .help(preferences.isEnabled ? "Disable Terminal Context" : "Enable Terminal Context")
                .accessibilityLabel("Terminal Context")
                .accessibilityIdentifier("TerminalContext.Enabled")
                .accessibilityValue(preferences.isEnabled ? "On" : "Off")

                Button(action: model.refresh) {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help("Refresh Context")
            }
            .padding(12)

            Divider()

            if preferences.isEnabled {
                if actionPresenter.currentRequest != nil {
                    TerminalContextActionRequestView(presenter: actionPresenter)
                    Divider()
                }
                if !model.authorizationPrompts.isEmpty || !model.sharePrompts.isEmpty {
                    requestList
                    Divider()
                }
                paneList
            } else {
                Spacer()
                Label("Terminal Context is off", systemImage: "power")
                    .foregroundStyle(.secondary)
                Spacer()
            }

            Divider()

            TerminalContextCodexIntegrationView(model: model.codexIntegration)

            Divider()

            HStack {
                Text("Revision \(model.snapshot.revision.rawValue)")
                Spacer()
                Text("\(model.panes.count) \(model.panes.count == 1 ? "pane" : "panes")")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .frame(height: 28)
        }
        .frame(minWidth: 480, idealWidth: 540, minHeight: 320, idealHeight: 420)
    }

    private var requestList: some View {
        VStack(spacing: 0) {
            ForEach(model.authorizationPrompts) { prompt in
                requestRow(
                    title: "Allow agent session",
                    detail: model.location(for: prompt.originPaneID),
                    allow: { model.resolveAuthorization(prompt, allow: true) },
                    deny: { model.resolveAuthorization(prompt, allow: false) }
                )
            }
            ForEach(model.sharePrompts) { prompt in
                requestRow(
                    title: "Share pane with agent",
                    detail: model.location(for: prompt.paneID),
                    allow: { model.resolveShare(prompt, allow: true) },
                    deny: { model.resolveShare(prompt, allow: false) }
                )
            }
        }
    }

    private func requestRow(
        title: String,
        detail: String,
        allow: @escaping () -> Void,
        deny: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "person.crop.circle.badge.questionmark")
                .foregroundStyle(.secondary)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button(action: deny) {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .help("Deny")
            .accessibilityLabel("Deny Terminal Context Request")

            Button(action: allow) {
                Image(systemName: "checkmark")
            }
            .buttonStyle(.borderless)
            .help("Allow")
            .accessibilityLabel("Allow Terminal Context Request")
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 46)
    }

    @ViewBuilder
    private var paneList: some View {
        if model.panes.isEmpty {
            Spacer()
            Label("No terminal panes", systemImage: "rectangle.slash")
                .foregroundStyle(.secondary)
            Spacer()
        } else {
            List(model.panes) { pane in
                HStack(spacing: 12) {
                    Image(systemName: "rectangle.split.2x1")
                        .foregroundStyle(.secondary)
                        .frame(width: 18)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(pane.displayTitle)
                                .lineLimit(1)

                            if pane.isFocused && !pane.isPrivate {
                                Image(systemName: "circle.fill")
                                    .font(.system(size: 6))
                                    .foregroundStyle(.green)
                                    .help("Focused Pane")
                            }
                        }

                        Text(pane.detail)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    Spacer()

                    if !pane.isPrivate {
                        Text(pane.commandState.rawValue.capitalized)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(width: 58, alignment: .trailing)
                    }

                    if !pane.isPrivate && !model.agentSessions.isEmpty {
                        Menu {
                            ForEach(model.agentSessions) { session in
                                Button {
                                    model.offerAttachment(
                                        from: pane,
                                        kind: .selection,
                                        to: session
                                    )
                                } label: {
                                    Label(
                                        "Selection to \(session.shortID)",
                                        systemImage: "text.cursor"
                                    )
                                }

                                Button {
                                    model.offerAttachment(
                                        from: pane,
                                        kind: .visibleScreen,
                                        to: session
                                    )
                                } label: {
                                    Label(
                                        "Visible Screen to \(session.shortID)",
                                        systemImage: "rectangle"
                                    )
                                }
                            }
                        } label: {
                            Image(systemName: "paperclip")
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .help("Share Terminal Text with Agent")
                        .accessibilityLabel("Share Terminal Text with Agent")
                    }

                    Button {
                        model.togglePrivate(pane)
                    } label: {
                        Image(systemName: pane.isPrivate ? "lock.fill" : "lock.open")
                    }
                    .buttonStyle(.borderless)
                    .help(pane.isPrivate ? "Leave Private Context" : "Enter Private Context")
                    .accessibilityLabel(
                        pane.isPrivate ? "Leave Private Context" : "Enter Private Context"
                    )
                }
                .frame(minHeight: 36)
            }
            .listStyle(.inset)
        }

        if let errorMessage = model.errorMessage {
            Text(errorMessage)
                .font(.caption)
                .foregroundStyle(.red)
                .lineLimit(2)
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
        }
    }
}

struct TerminalContextStatusAccessoryView: View {
    @ObservedObject var preferences: TerminalContext.Preferences
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: preferences.isEnabled ? "shield.lefthalf.filled" : "shield.slash")
                .frame(width: 18, height: 18)
        }
        .buttonStyle(.plain)
        .help(preferences.isEnabled ? "Terminal Context On" : "Terminal Context Off")
        .accessibilityLabel("Open Context Inspector")
        .accessibilityValue(preferences.isEnabled ? "On" : "Off")
    }
}
