import SwiftUI

#if os(macOS)

struct TerminalContextActionRequestPresentation: Equatable {
    let title: String
    let sourcePaneTitle: String
    let placementTitle: String?
    let systemImage: String
    let accessibilityValue: String

    init(request: TerminalContext.ActionRequest) {
        let sourcePaneID = request.kind.sourcePaneID
        let shortPaneID = String(sourcePaneID.description.prefix(8)).lowercased()
        sourcePaneTitle = "Source pane \(shortPaneID)"

        switch request.kind {
        case .reveal:
            title = "Reveal pane"
            placementTitle = nil
            systemImage = "eye"
            accessibilityValue = "Reveal source pane \(sourcePaneID.description)"

        case .create(_, let placement):
            let placementTitle = Self.title(for: placement)
            title = "Create \(placementTitle.lowercased())"
            self.placementTitle = placementTitle
            systemImage = "plus.rectangle"
            accessibilityValue = "Create \(placementTitle.lowercased()) from source pane " +
                sourcePaneID.description
        }
    }

    private static func title(
        for placement: TerminalContext.SurfacePlacement
    ) -> String {
        switch placement {
        case .tab: "Tab"
        case .splitHorizontal: "Horizontal"
        case .splitVertical: "Vertical"
        }
    }
}

struct TerminalContextActionRequestView: View {
    enum AccessibilityIdentifier {
        static let request = "TerminalContext.ActionRequest"
        static let action = "TerminalContext.ActionRequest.Action"
        static let sourcePane = "TerminalContext.ActionRequest.SourcePane"
        static let deny = "TerminalContext.ActionRequest.Deny"
        static let approve = "TerminalContext.ActionRequest.Approve"
    }

    @ObservedObject var presenter: TerminalContextActionRequestPresenter

    var presentation: TerminalContextActionRequestPresentation? {
        presenter.currentRequest.map(TerminalContextActionRequestPresentation.init)
    }

    @ViewBuilder
    var body: some View {
        if let presentation {
            HStack(spacing: 8) {
                Image(systemName: presentation.systemImage)
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 1) {
                    Text(presentation.title)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .accessibilityIdentifier(AccessibilityIdentifier.action)

                    Text(presentation.sourcePaneTitle)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .accessibilityIdentifier(AccessibilityIdentifier.sourcePane)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .layoutPriority(1)

                HStack(spacing: 6) {
                    Button(action: { _ = presenter.denyCurrent() }) {
                        Image(systemName: "xmark")
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(.borderless)
                    .help("Deny Terminal Action Request")
                    .accessibilityLabel("Deny Terminal Action Request")
                    .accessibilityIdentifier(AccessibilityIdentifier.deny)

                    Button(action: { _ = presenter.approveCurrent() }) {
                        Image(systemName: "checkmark")
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(.borderless)
                    .help("Approve Terminal Action Request")
                    .accessibilityLabel("Approve Terminal Action Request")
                    .accessibilityIdentifier(AccessibilityIdentifier.approve)
                }
                .fixedSize()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Terminal Action Request")
            .accessibilityValue(presentation.accessibilityValue)
            .accessibilityIdentifier(AccessibilityIdentifier.request)
        }
    }
}

#endif
