import Foundation

extension TerminalContext {
    enum Change: Sendable {
        case topology
        case commands(PaneID)
        case content(PaneID)
        case metadata(PaneID)
        case privacy(PaneID)
    }

    struct ChangeSummary: Codable, Equatable, Sendable {
        let topologyChanged: Bool
        let commandPaneIDs: [PaneID]
        let contentPaneIDs: [PaneID]
        let metadataPaneIDs: [PaneID]
        let privacyPaneIDs: [PaneID]
        let truncatedBefore: Bool
        let truncatedPaneIDs: Bool

        enum CodingKeys: String, CodingKey {
            case topologyChanged = "topology_changed"
            case commandPaneIDs = "command_pane_ids"
            case contentPaneIDs = "content_pane_ids"
            case metadataPaneIDs = "metadata_pane_ids"
            case privacyPaneIDs = "privacy_pane_ids"
            case truncatedBefore = "truncated_before"
            case truncatedPaneIDs = "truncated_pane_ids"
        }
    }

    struct WaitResult: Codable, Equatable, Sendable {
        let revision: Revision
        let changed: Bool
        let timedOut: Bool
        let changes: ChangeSummary

        enum CodingKeys: String, CodingKey {
            case revision
            case changed
            case timedOut = "timed_out"
            case changes
        }
    }

    enum WaitError: Error, Equatable {
        case futureRevision(requested: Revision, current: Revision)
        case timeoutExceedsLimit(requestedMilliseconds: UInt64, maximumMilliseconds: UInt64)
    }

    /// A bounded journal for App Instance changes. It retains enough detail for
    /// efficient waits while making history loss explicit so callers can resync.
    struct ChangeJournal {
        private struct Entry {
            let revision: Revision
            let change: Change
        }

        private let capacity: Int
        private let maximumPaneIDsPerSummary: Int
        private var entries: [Entry] = []

        private(set) var revision: Revision = .zero

        init(capacity: Int = 256, maximumPaneIDsPerSummary: Int = 100) {
            precondition(capacity > 0, "change journal capacity must be positive")
            precondition(
                maximumPaneIDsPerSummary > 0,
                "change summary pane ID limit must be positive"
            )
            self.capacity = capacity
            self.maximumPaneIDsPerSummary = maximumPaneIDsPerSummary
        }

        @discardableResult
        mutating func record(_ change: Change) -> Revision {
            revision = revision.advanced()
            entries.append(Entry(revision: revision, change: change))
            if entries.count > capacity {
                entries.removeFirst(entries.count - capacity)
            }
            return revision
        }

        func result(after requestedRevision: Revision, timedOut: Bool = false) throws -> WaitResult {
            guard requestedRevision <= revision else {
                throw WaitError.futureRevision(requested: requestedRevision, current: revision)
            }

            let relevantEntries = entries.filter { $0.revision > requestedRevision }
            let truncatedBefore = entries.first.map { oldest in
                requestedRevision.rawValue < oldest.revision.rawValue - 1
            } ?? false

            var topologyChanged = false
            var commandPaneIDs: [PaneID] = []
            var contentPaneIDs: [PaneID] = []
            var metadataPaneIDs: [PaneID] = []
            var privacyPaneIDs: [PaneID] = []
            var seenPaneIDs: Set<PaneID> = []
            var truncatedPaneIDs = false

            func append(_ paneID: PaneID, to paneIDs: inout [PaneID]) {
                guard !paneIDs.contains(paneID) else { return }
                if seenPaneIDs.contains(paneID) {
                    paneIDs.append(paneID)
                    return
                }
                guard seenPaneIDs.count < maximumPaneIDsPerSummary else {
                    truncatedPaneIDs = true
                    return
                }

                seenPaneIDs.insert(paneID)
                paneIDs.append(paneID)
            }

            for entry in relevantEntries {
                switch entry.change {
                case .topology:
                    topologyChanged = true
                case .commands(let paneID):
                    append(paneID, to: &commandPaneIDs)
                case .content(let paneID):
                    append(paneID, to: &contentPaneIDs)
                case .metadata(let paneID):
                    append(paneID, to: &metadataPaneIDs)
                case .privacy(let paneID):
                    append(paneID, to: &privacyPaneIDs)
                }
            }

            let changed = requestedRevision < revision
            return WaitResult(
                revision: revision,
                changed: changed,
                timedOut: timedOut && !changed,
                changes: ChangeSummary(
                    topologyChanged: topologyChanged,
                    commandPaneIDs: commandPaneIDs,
                    contentPaneIDs: contentPaneIDs,
                    metadataPaneIDs: metadataPaneIDs,
                    privacyPaneIDs: privacyPaneIDs,
                    truncatedBefore: truncatedBefore,
                    truncatedPaneIDs: truncatedPaneIDs
                )
            )
        }
    }

    /// Resolves one-shot waits when the bounded journal advances. Pending
    /// continuations exist only for the caller's requested timeout.
    @MainActor
    final class ChangeCoordinator {
        nonisolated static let defaultTimeoutMilliseconds: UInt64 = 30_000
        nonisolated static let maximumTimeoutMilliseconds: UInt64 = 60_000

        private struct PendingWait {
            let afterRevision: Revision
            let continuation: CheckedContinuation<WaitResult, Error>
            let timeoutTask: Task<Void, Never>
        }

        private var journal: ChangeJournal
        private var pendingWaits: [UUID: PendingWait] = [:]

        var revision: Revision { journal.revision }
        var pendingWaitCount: Int { pendingWaits.count }

        init(journal: ChangeJournal = ChangeJournal()) {
            self.journal = journal
        }

        @discardableResult
        func record(_ change: Change) -> Revision {
            let revision = journal.record(change)
            resumeChangedWaits()
            return revision
        }

        func currentResult(after revision: Revision) throws -> WaitResult {
            try journal.result(after: revision)
        }

        func wait(
            after revision: Revision,
            timeoutMilliseconds: UInt64 = defaultTimeoutMilliseconds
        ) async throws -> WaitResult {
            guard timeoutMilliseconds <= Self.maximumTimeoutMilliseconds else {
                throw WaitError.timeoutExceedsLimit(
                    requestedMilliseconds: timeoutMilliseconds,
                    maximumMilliseconds: Self.maximumTimeoutMilliseconds
                )
            }

            let current = try journal.result(after: revision)
            if current.changed { return current }
            if timeoutMilliseconds == 0 {
                return try journal.result(after: revision, timedOut: true)
            }

            let id = UUID()
            return try await withTaskCancellationHandler {
                try Task.checkCancellation()
                return try await withCheckedThrowingContinuation { continuation in
                    let timeoutTask = Task { @MainActor [weak self] in
                        try? await Task.sleep(
                            nanoseconds: timeoutMilliseconds * 1_000_000
                        )
                        guard !Task.isCancelled else { return }
                        self?.timeoutWait(id)
                    }
                    pendingWaits[id] = PendingWait(
                        afterRevision: revision,
                        continuation: continuation,
                        timeoutTask: timeoutTask
                    )
                }
            } onCancel: {
                Task { @MainActor [weak self] in
                    self?.cancelWait(id)
                }
            }
        }

        private func resumeChangedWaits() {
            let readyIDs = pendingWaits.compactMap { id, wait in
                wait.afterRevision < journal.revision ? id : nil
            }

            for id in readyIDs {
                guard let wait = pendingWaits.removeValue(forKey: id) else { continue }
                wait.timeoutTask.cancel()
                do {
                    wait.continuation.resume(
                        returning: try journal.result(after: wait.afterRevision)
                    )
                } catch {
                    wait.continuation.resume(throwing: error)
                }
            }
        }

        private func timeoutWait(_ id: UUID) {
            guard let wait = pendingWaits.removeValue(forKey: id) else { return }
            do {
                wait.continuation.resume(
                    returning: try journal.result(
                        after: wait.afterRevision,
                        timedOut: true
                    )
                )
            } catch {
                wait.continuation.resume(throwing: error)
            }
        }

        private func cancelWait(_ id: UUID) {
            guard let wait = pendingWaits.removeValue(forKey: id) else { return }
            wait.timeoutTask.cancel()
            wait.continuation.resume(throwing: CancellationError())
        }
    }
}
