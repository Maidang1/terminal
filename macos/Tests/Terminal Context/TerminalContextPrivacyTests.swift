import Foundation
import Testing
@testable import Ghostty

@MainActor
struct TerminalContextPrivacyTests {
    private let firstPaneID = TerminalContext.PaneID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000201")!
    )
    private let secondPaneID = TerminalContext.PaneID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000202")!
    )

    @Test func contextPreferenceDefaultsOffAndPersists() throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let first = TerminalContext.Preferences(defaults: defaults)
        #expect(!first.isEnabled)
        #expect(first.setEnabled(true))
        #expect(first.isEnabled)

        let reloaded = TerminalContext.Preferences(defaults: defaults)
        #expect(reloaded.isEnabled)
        #expect(!reloaded.setEnabled(true))
        #expect(reloaded.setEnabled(false))
        #expect(!reloaded.isEnabled)
    }

    @Test func disabledStoreDoesNotExposeTopologyOrCommands() throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = TerminalContextStore(
            preferences: TerminalContext.Preferences(defaults: defaults)
        )

        let snapshot = store.topologySnapshot()

        #expect(!store.isEnabled)
        #expect(snapshot.windows.isEmpty)
        #expect(snapshot.revision == .zero)
        #expect(store.commandSummaries(for: firstPaneID).isEmpty)
    }

    @Test func preferenceChangesAdvanceOneAppRevision() async throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = TerminalContextStore(
            preferences: TerminalContext.Preferences(defaults: defaults)
        )

        #expect(store.setEnabled(true))
        #expect(!store.setEnabled(true))
        #expect(store.setEnabled(false))

        let result = try await store.waitForChange(
            after: .zero,
            timeoutMilliseconds: 0
        )
        #expect(result.revision.rawValue == 2)
        #expect(result.changed)
        #expect(result.changes.topologyChanged)
    }

    @Test func privateStateIsIdempotentAndRejectsStalePanes() throws {
        var privacy = TerminalContext.PrivacyModel()
        let livePaneIDs: Set = [firstPaneID]

        #expect(try privacy.setPrivate(true, for: firstPaneID, livePaneIDs: livePaneIDs))
        #expect(privacy.isPrivate(firstPaneID))
        #expect(!privacy.allowsContent(for: firstPaneID))
        #expect(try !privacy.setPrivate(true, for: firstPaneID, livePaneIDs: livePaneIDs))
        #expect(try privacy.setPrivate(false, for: firstPaneID, livePaneIDs: livePaneIDs))
        #expect(!privacy.isPrivate(firstPaneID))
        #expect(privacy.allowsContent(for: firstPaneID))

        #expect(throws: TerminalContext.PrivacyError.paneNotFound(secondPaneID)) {
            try privacy.setPrivate(true, for: secondPaneID, livePaneIDs: livePaneIDs)
        }
    }

    @Test func closedPanesAndContextResetClearPrivateState() throws {
        var privacy = TerminalContext.PrivacyModel()
        let livePaneIDs: Set = [firstPaneID, secondPaneID]
        try privacy.setPrivate(true, for: firstPaneID, livePaneIDs: livePaneIDs)
        try privacy.setPrivate(true, for: secondPaneID, livePaneIDs: livePaneIDs)

        privacy.removePanes(notIn: [secondPaneID])
        #expect(!privacy.isPrivate(firstPaneID))
        #expect(privacy.isPrivate(secondPaneID))

        privacy.removeAll()
        #expect(!privacy.isPrivate(secondPaneID))
    }

    @Test func privacyChangeEncodingUsesDedicatedCategory() throws {
        var journal = TerminalContext.ChangeJournal()
        journal.record(.privacy(firstPaneID))

        let result = try journal.result(after: .zero)

        #expect(result.revision.rawValue == 1)
        #expect(result.changes.privacyPaneIDs == [firstPaneID])
        #expect(!result.changes.topologyChanged)
        #expect(result.changes.commandPaneIDs.isEmpty)
    }

    private func makeDefaults() throws -> (UserDefaults, String) {
        let suiteName = "TerminalContextTests.\(UUID().uuidString)"
        return (try #require(UserDefaults(suiteName: suiteName)), suiteName)
    }
}
