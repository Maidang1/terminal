import Foundation
import Testing
@testable import Ghostty

struct TerminalContextAttachmentTests {
    private let firstSession = TerminalContext.AgentSessionID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000801")!
    )
    private let secondSession = TerminalContext.AgentSessionID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000802")!
    )
    private let paneID = TerminalContext.PaneID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000803")!
    )
    private let otherPaneID = TerminalContext.PaneID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000804")!
    )
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    @Test func attachmentsAreSessionScopedAndConsumedExactlyOnce() throws {
        var store = TerminalContext.AttachmentStore()
        store.beginSession(firstSession)
        store.beginSession(secondSession)

        let offered = try store.offerFromUserAction(
            to: firstSession,
            sourcePaneID: paneID,
            sourceIsPrivate: false,
            kind: .selection,
            text: "line one\r\nline two",
            at: now
        )

        #expect(try store.consume(for: secondSession).isEmpty)
        let consumed = try store.consume(for: firstSession)
        #expect(consumed == [offered])
        #expect(consumed[0].text == "line one\nline two")
        #expect(consumed[0].trust == .untrustedTerminalOutput)
        #expect(try store.consume(for: firstSession).isEmpty)
    }

    @Test func inactiveSessionsCannotOfferOrConsume() {
        var store = TerminalContext.AttachmentStore()

        #expect(throws: TerminalContext.AttachmentStoreError.sessionInactive) {
            try store.offerFromUserAction(
                to: firstSession,
                sourcePaneID: paneID,
                sourceIsPrivate: false,
                kind: .selection,
                text: "selection",
                at: now
            )
        }
        #expect(throws: TerminalContext.AttachmentStoreError.sessionInactive) {
            try store.consume(for: firstSession)
        }
    }

    @Test func sessionEndAndStoreResetDeletePendingContent() throws {
        var store = TerminalContext.AttachmentStore()
        store.beginSession(firstSession)
        _ = try store.offerFromUserAction(
            to: firstSession,
            sourcePaneID: paneID,
            sourceIsPrivate: false,
            kind: .visibleScreen,
            text: "visible",
            at: now
        )

        store.endSession(firstSession)
        #expect(store.activeSessionCount == 0)
        #expect(store.pendingCount(for: firstSession) == 0)
        #expect(throws: TerminalContext.AttachmentStoreError.sessionInactive) {
            try store.consume(for: firstSession)
        }

        store.beginSession(firstSession)
        store.beginSession(secondSession)
        store.removeAll()
        #expect(store.activeSessionCount == 0)
        #expect(store.pendingCount(for: firstSession) == 0)
    }

    @Test func privatePanesCannotOfferAndPrivacyRemovesQueuedContent() throws {
        var store = TerminalContext.AttachmentStore()
        store.beginSession(firstSession)

        #expect(throws: TerminalContext.AttachmentStoreError.privateContext) {
            try store.offerFromUserAction(
                to: firstSession,
                sourcePaneID: paneID,
                sourceIsPrivate: true,
                kind: .selection,
                text: "secret",
                at: now
            )
        }

        _ = try store.offerFromUserAction(
            to: firstSession,
            sourcePaneID: paneID,
            sourceIsPrivate: false,
            kind: .selection,
            text: "remove me",
            at: now
        )
        _ = try store.offerFromUserAction(
            to: firstSession,
            sourcePaneID: otherPaneID,
            sourceIsPrivate: false,
            kind: .selection,
            text: "keep me",
            at: now
        )

        store.removeAttachments(from: paneID)
        let remaining = try store.consume(for: firstSession)
        #expect(remaining.map(\.sourcePaneID) == [otherPaneID])
    }

    @Test func rawAndEncodedPayloadLimitsAreEnforcedWithoutPartialInsert() throws {
        var store = TerminalContext.AttachmentStore()
        store.beginSession(firstSession)

        #expect(throws: TerminalContext.AttachmentStoreError.emptyText) {
            try store.offerFromUserAction(
                to: firstSession,
                sourcePaneID: paneID,
                sourceIsPrivate: false,
                kind: .selection,
                text: "",
                at: now
            )
        }

        let oversized = String(
            repeating: "x",
            count: TerminalContext.AttachmentStore.maximumAttachmentBytes + 1
        )
        #expect(throws: TerminalContext.AttachmentStoreError.textTooLarge(
            actualBytes: oversized.utf8.count,
            maximumBytes: TerminalContext.AttachmentStore.maximumAttachmentBytes
        )) {
            try store.offerFromUserAction(
                to: firstSession,
                sourcePaneID: paneID,
                sourceIsPrivate: false,
                kind: .selection,
                text: oversized,
                at: now
            )
        }

        let escapeExpanded = String(repeating: "\0", count: 200 * 1024)
        #expect(throws: TerminalContext.AttachmentStoreError.responseTooLarge(
            maximumBytes: TerminalContext.AttachmentStore.maximumEncodedResponseBytes
        )) {
            try store.offerFromUserAction(
                to: firstSession,
                sourcePaneID: paneID,
                sourceIsPrivate: false,
                kind: .visibleScreen,
                text: escapeExpanded,
                at: now
            )
        }
        #expect(store.pendingCount(for: firstSession) == 0)
    }

    @Test func queueCountIsBounded() throws {
        var store = TerminalContext.AttachmentStore()
        store.beginSession(firstSession)

        for index in 0..<TerminalContext.AttachmentStore.maximumPendingCount {
            _ = try store.offerFromUserAction(
                to: firstSession,
                sourcePaneID: paneID,
                sourceIsPrivate: false,
                kind: .selection,
                text: "item \(index)",
                at: now
            )
        }

        #expect(throws: TerminalContext.AttachmentStoreError.queueFull(
            maximumCount: TerminalContext.AttachmentStore.maximumPendingCount
        )) {
            try store.offerFromUserAction(
                to: firstSession,
                sourcePaneID: paneID,
                sourceIsPrivate: false,
                kind: .selection,
                text: "one too many",
                at: now
            )
        }
        #expect(
            store.pendingCount(for: firstSession) ==
                TerminalContext.AttachmentStore.maximumPendingCount
        )
    }
}
