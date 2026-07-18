import Foundation
import Testing
@testable import Ghostty

@MainActor
struct TerminalContextChangeTests {
    private let firstPaneID = TerminalContext.PaneID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000101")!
    )
    private let secondPaneID = TerminalContext.PaneID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000102")!
    )

    @Test func journalRevisionAdvancesForEveryChange() {
        var journal = TerminalContext.ChangeJournal()

        let first = journal.record(.topology)
        let second = journal.record(.commands(firstPaneID))

        #expect(first.rawValue == 1)
        #expect(second.rawValue == 2)
        #expect(journal.revision == second)
    }

    @Test func resultAggregatesAndDeduplicatesChanges() throws {
        var journal = TerminalContext.ChangeJournal()
        journal.record(.topology)
        journal.record(.commands(firstPaneID))
        journal.record(.commands(firstPaneID))
        journal.record(.content(firstPaneID))
        journal.record(.metadata(secondPaneID))
        journal.record(.privacy(secondPaneID))

        let result = try journal.result(after: .zero)

        #expect(result.revision.rawValue == 6)
        #expect(result.changed)
        #expect(!result.timedOut)
        #expect(result.changes.topologyChanged)
        #expect(result.changes.commandPaneIDs == [firstPaneID])
        #expect(result.changes.contentPaneIDs == [firstPaneID])
        #expect(result.changes.metadataPaneIDs == [secondPaneID])
        #expect(result.changes.privacyPaneIDs == [secondPaneID])
        #expect(!result.changes.truncatedBefore)
        #expect(!result.changes.truncatedPaneIDs)
    }

    @Test func resultMarksEvictedHistory() throws {
        var journal = TerminalContext.ChangeJournal(capacity: 2)
        journal.record(.topology)
        journal.record(.commands(firstPaneID))
        journal.record(.commands(secondPaneID))

        let result = try journal.result(after: .zero)

        #expect(result.revision.rawValue == 3)
        #expect(result.changes.truncatedBefore)
        #expect(!result.changes.topologyChanged)
        #expect(result.changes.commandPaneIDs == [firstPaneID, secondPaneID])
    }

    @Test func resultBoundsChangedPaneIDs() throws {
        var journal = TerminalContext.ChangeJournal(maximumPaneIDsPerSummary: 1)
        journal.record(.commands(firstPaneID))
        journal.record(.content(firstPaneID))
        journal.record(.commands(secondPaneID))

        let result = try journal.result(after: .zero)

        #expect(result.changes.commandPaneIDs == [firstPaneID])
        #expect(result.changes.contentPaneIDs == [firstPaneID])
        #expect(result.changes.truncatedPaneIDs)
    }

    @Test func futureRevisionIsRejected() {
        let journal = TerminalContext.ChangeJournal()
        let future = TerminalContext.Revision(rawValue: 1)

        do {
            _ = try journal.result(after: future)
            Issue.record("Expected a future revision to be rejected")
        } catch let error as TerminalContext.WaitError {
            #expect(error == .futureRevision(requested: future, current: .zero))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func zeroTimeoutReturnsImmediatelyWithoutSubscription() async throws {
        let coordinator = TerminalContext.ChangeCoordinator()

        let result = try await coordinator.wait(after: .zero, timeoutMilliseconds: 0)

        #expect(!result.changed)
        #expect(result.timedOut)
        #expect(result.revision == .zero)
        #expect(coordinator.pendingWaitCount == 0)
    }

    @Test func pendingWaitResumesOnChange() async throws {
        let coordinator = TerminalContext.ChangeCoordinator()
        let task = Task { @MainActor in
            try await coordinator.wait(after: .zero, timeoutMilliseconds: 1_000)
        }
        await Task.yield()
        #expect(coordinator.pendingWaitCount == 1)

        coordinator.record(.commands(firstPaneID))
        let result = try await task.value

        #expect(result.changed)
        #expect(!result.timedOut)
        #expect(result.revision.rawValue == 1)
        #expect(result.changes.commandPaneIDs == [firstPaneID])
        #expect(coordinator.pendingWaitCount == 0)
    }

    @Test func elapsedTimeoutRemovesPendingWait() async throws {
        let coordinator = TerminalContext.ChangeCoordinator()

        let result = try await coordinator.wait(
            after: .zero,
            timeoutMilliseconds: 5
        )

        #expect(!result.changed)
        #expect(result.timedOut)
        #expect(coordinator.pendingWaitCount == 0)
    }

    @Test func cancellationRemovesPendingWait() async {
        let coordinator = TerminalContext.ChangeCoordinator()
        let task = Task { @MainActor in
            try await coordinator.wait(after: .zero, timeoutMilliseconds: 1_000)
        }
        await Task.yield()
        #expect(coordinator.pendingWaitCount == 1)

        task.cancel()
        do {
            _ = try await task.value
            Issue.record("Expected the wait to be cancelled")
        } catch is CancellationError {
            // Expected.
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        #expect(coordinator.pendingWaitCount == 0)
    }

    @Test func timeoutAboveHardLimitIsRejected() async {
        let coordinator = TerminalContext.ChangeCoordinator()
        let requested = TerminalContext.ChangeCoordinator.maximumTimeoutMilliseconds + 1

        do {
            _ = try await coordinator.wait(
                after: .zero,
                timeoutMilliseconds: requested
            )
            Issue.record("Expected timeout above hard limit to be rejected")
        } catch let error as TerminalContext.WaitError {
            #expect(error == .timeoutExceedsLimit(
                requestedMilliseconds: requested,
                maximumMilliseconds: TerminalContext.ChangeCoordinator.maximumTimeoutMilliseconds
            ))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        #expect(coordinator.pendingWaitCount == 0)
    }

    @Test func resultEncodingMatchesProtocolShape() throws {
        var journal = TerminalContext.ChangeJournal()
        journal.record(.topology)
        journal.record(.commands(firstPaneID))
        let result = try journal.result(after: .zero)

        let data = try JSONEncoder().encode(result)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let changes = try #require(json["changes"] as? [String: Any])

        #expect((json["revision"] as? NSNumber)?.uint64Value == 2)
        #expect(json["changed"] as? Bool == true)
        #expect(json["timed_out"] as? Bool == false)
        #expect(changes["topology_changed"] as? Bool == true)
        #expect(changes["command_pane_ids"] as? [String] == [firstPaneID.description])
        #expect(changes["content_pane_ids"] as? [String] == [])
        #expect(changes["metadata_pane_ids"] as? [String] == [])
        #expect(changes["privacy_pane_ids"] as? [String] == [])
        #expect(changes["truncated_before"] as? Bool == false)
        #expect(changes["truncated_pane_ids"] as? Bool == false)
    }
}
