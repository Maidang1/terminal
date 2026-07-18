import Foundation

extension TerminalContext {
    enum AttachmentStoreError: Error, Equatable {
        case sessionInactive
        case privateContext
        case emptyText
        case textTooLarge(actualBytes: Int, maximumBytes: Int)
        case queueFull(maximumCount: Int)
        case responseTooLarge(maximumBytes: Int)
        case encodingFailed
    }

    /// Process-lifetime storage for text explicitly offered by the user to one
    /// Agent Session. Reading is destructive so attachments cannot become a
    /// second transcript.
    struct AttachmentStore: Sendable {
        static let maximumAttachmentBytes = 256 * 1024
        static let maximumPendingCount = 16
        static let maximumEncodedResponseBytes = 896 * 1024

        private var activeSessionIDs: Set<AgentSessionID> = []
        private var pendingBySession: [AgentSessionID: [Attachment]] = [:]

        var activeSessionCount: Int { activeSessionIDs.count }

        mutating func beginSession(_ sessionID: AgentSessionID) {
            pendingBySession.removeValue(forKey: sessionID)
            activeSessionIDs.insert(sessionID)
        }

        mutating func endSession(_ sessionID: AgentSessionID) {
            activeSessionIDs.remove(sessionID)
            pendingBySession.removeValue(forKey: sessionID)
        }

        mutating func removeAll() {
            activeSessionIDs.removeAll(keepingCapacity: false)
            pendingBySession.removeAll(keepingCapacity: false)
        }

        func pendingCount(for sessionID: AgentSessionID) -> Int {
            pendingBySession[sessionID]?.count ?? 0
        }

        /// This entry point is intentionally user-action-shaped. External
        /// protocol requests can only consume attachments, never create them.
        @discardableResult
        mutating func offerFromUserAction(
            to sessionID: AgentSessionID,
            sourcePaneID: PaneID,
            sourceIsPrivate: Bool,
            kind: AttachmentKind,
            text sourceText: String,
            at date: Date,
            id: AttachmentID = AttachmentID()
        ) throws -> Attachment {
            guard activeSessionIDs.contains(sessionID) else {
                throw AttachmentStoreError.sessionInactive
            }
            guard !sourceIsPrivate else {
                throw AttachmentStoreError.privateContext
            }

            let text = sourceText
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
            let byteCount = text.utf8.count
            guard byteCount > 0 else {
                throw AttachmentStoreError.emptyText
            }
            guard byteCount <= Self.maximumAttachmentBytes else {
                throw AttachmentStoreError.textTooLarge(
                    actualBytes: byteCount,
                    maximumBytes: Self.maximumAttachmentBytes
                )
            }

            var candidate = pendingBySession[sessionID] ?? []
            guard candidate.count < Self.maximumPendingCount else {
                throw AttachmentStoreError.queueFull(
                    maximumCount: Self.maximumPendingCount
                )
            }

            let attachment = Attachment(
                id: id,
                sourcePaneID: sourcePaneID,
                kind: kind,
                createdAt: Timestamp(rawValue: date),
                text: text,
                trust: .untrustedTerminalOutput
            )
            candidate.append(attachment)

            let encoded: Data
            do {
                encoded = try JSONEncoder().encode(
                    ListAttachmentsResult(attachments: candidate)
                )
            } catch {
                throw AttachmentStoreError.encodingFailed
            }
            guard encoded.count <= Self.maximumEncodedResponseBytes else {
                throw AttachmentStoreError.responseTooLarge(
                    maximumBytes: Self.maximumEncodedResponseBytes
                )
            }

            pendingBySession[sessionID] = candidate
            return attachment
        }

        mutating func consume(
            for sessionID: AgentSessionID
        ) throws -> [Attachment] {
            guard activeSessionIDs.contains(sessionID) else {
                throw AttachmentStoreError.sessionInactive
            }
            return pendingBySession.removeValue(forKey: sessionID) ?? []
        }

        /// Entering Private Context invalidates unconsumed content from that
        /// pane even when it was explicitly offered earlier.
        mutating func removeAttachments(from sourcePaneID: PaneID) {
            for sessionID in pendingBySession.keys {
                pendingBySession[sessionID]?.removeAll {
                    $0.sourcePaneID == sourcePaneID
                }
                if pendingBySession[sessionID]?.isEmpty == true {
                    pendingBySession.removeValue(forKey: sessionID)
                }
            }
        }
    }
}
