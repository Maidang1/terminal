import Foundation
import GhosttyKit

extension TerminalContext {
    enum AttachmentTextError: Error, Equatable, Sendable {
        case unavailable
        case noSelection
        case invalidUTF8
        case textTooLarge(actualBytes: Int, maximumBytes: Int)
    }

    @MainActor
    protocol AttachmentTextSourceReading {
        func readBytes(
            from paneID: PaneID,
            kind: AttachmentKind,
            maximumBytes: Int
        ) throws -> Data
    }

    @MainActor
    protocol AttachmentTextReading {
        func readText(from paneID: PaneID, kind: AttachmentKind) throws -> String
    }

    /// Boundary implemented by the owner of `AttachmentStore`. It deliberately
    /// mirrors `AttachmentStore.offerFromUserAction` and exposes no consume API.
    @MainActor
    protocol AttachmentOffering {
        func offerFromUserAction(
            to sessionID: AgentSessionID,
            sourcePaneID: PaneID,
            sourceIsPrivate: Bool,
            kind: AttachmentKind,
            text: String,
            at date: Date
        ) async throws
    }
}

/// Reads current terminal bytes without using a pasteboard or retaining text.
@MainActor
final class TerminalContextGhosttyAttachmentTextSourceReader:
    TerminalContext.AttachmentTextSourceReading {
    private let store: TerminalContextStore

    init(store: TerminalContextStore) {
        self.store = store
    }

    func readBytes(
        from paneID: TerminalContext.PaneID,
        kind: TerminalContext.AttachmentKind,
        maximumBytes: Int
    ) throws -> Data {
        guard let source = store.attachmentTextSource(for: paneID),
              let surface = source.surfaceView.surface else {
            throw TerminalContext.AttachmentTextError.unavailable
        }

        var text = ghostty_text_s()
        let didRead: Bool
        switch kind {
        case .selection:
            guard ghostty_surface_has_selection(surface) else {
                throw TerminalContext.AttachmentTextError.noSelection
            }
            didRead = ghostty_surface_read_selection(surface, &text)
            guard didRead else {
                if !ghostty_surface_has_selection(surface) {
                    throw TerminalContext.AttachmentTextError.noSelection
                }
                throw TerminalContext.AttachmentTextError.unavailable
            }
        case .visibleScreen:
            let selection = ghostty_selection_s(
                top_left: ghostty_point_s(
                    tag: GHOSTTY_POINT_VIEWPORT,
                    coord: GHOSTTY_POINT_COORD_TOP_LEFT,
                    x: 0,
                    y: 0
                ),
                bottom_right: ghostty_point_s(
                    tag: GHOSTTY_POINT_VIEWPORT,
                    coord: GHOSTTY_POINT_COORD_BOTTOM_RIGHT,
                    x: 0,
                    y: 0
                ),
                rectangle: false
            )
            didRead = ghostty_surface_read_text(surface, selection, &text)
            guard didRead else {
                throw TerminalContext.AttachmentTextError.unavailable
            }
        }

        defer { ghostty_surface_free_text(surface, &text) }
        let actualBytes = text.text_len > UInt(Int.max)
            ? Int.max
            : Int(text.text_len)
        guard actualBytes <= maximumBytes else {
            throw TerminalContext.AttachmentTextError.textTooLarge(
                actualBytes: actualBytes,
                maximumBytes: maximumBytes
            )
        }
        guard actualBytes > 0 else { return Data() }
        guard let pointer = text.text else {
            throw TerminalContext.AttachmentTextError.unavailable
        }
        return Data(bytes: pointer, count: actualBytes)
    }
}

/// Strictly decodes and normalizes bounded terminal bytes for an attachment.
@MainActor
final class TerminalContextAttachmentTextReader: TerminalContext.AttachmentTextReading {
    private let source: any TerminalContext.AttachmentTextSourceReading
    private let maximumBytes: Int

    init(
        source: any TerminalContext.AttachmentTextSourceReading,
        maximumBytes: Int = TerminalContext.AttachmentStore.maximumAttachmentBytes
    ) {
        precondition(maximumBytes > 0)
        precondition(
            maximumBytes <= TerminalContext.AttachmentStore.maximumAttachmentBytes
        )
        self.source = source
        self.maximumBytes = maximumBytes
    }

    convenience init(store: TerminalContextStore) {
        self.init(
            source: TerminalContextGhosttyAttachmentTextSourceReader(store: store)
        )
    }

    func readText(
        from paneID: TerminalContext.PaneID,
        kind: TerminalContext.AttachmentKind
    ) throws -> String {
        let bytes = try source.readBytes(
            from: paneID,
            kind: kind,
            maximumBytes: maximumBytes
        )
        guard bytes.count <= maximumBytes else {
            throw TerminalContext.AttachmentTextError.textTooLarge(
                actualBytes: bytes.count,
                maximumBytes: maximumBytes
            )
        }
        guard let text = String(data: bytes, encoding: .utf8) else {
            throw TerminalContext.AttachmentTextError.invalidUTF8
        }
        return text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }
}

/// Handles a direct user offer without storing terminal text itself.
@MainActor
final class TerminalContextAttachmentCoordinator {
    private let reader: any TerminalContext.AttachmentTextReading
    private let offering: any TerminalContext.AttachmentOffering
    private let now: () -> Date

    init(
        reader: any TerminalContext.AttachmentTextReading,
        offering: any TerminalContext.AttachmentOffering,
        now: @escaping () -> Date = Date.init
    ) {
        self.reader = reader
        self.offering = offering
        self.now = now
    }

    func offerFromUserAction(
        paneID: TerminalContext.PaneID,
        kind: TerminalContext.AttachmentKind,
        to sessionID: TerminalContext.AgentSessionID
    ) async throws {
        let text = try reader.readText(from: paneID, kind: kind)
        try await offering.offerFromUserAction(
            to: sessionID,
            sourcePaneID: paneID,
            sourceIsPrivate: false,
            kind: kind,
            text: text,
            at: now()
        )
    }
}
