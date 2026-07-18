#if os(macOS)

import Foundation
import Testing
@testable import Ghostty

@MainActor
struct TerminalContextXPCAppProviderTests {
    @Test func cancelBeforeRegistrationUsesBoundedTombstone() async throws {
        let fixture = try makeFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let waitID = UUID()
        let agentSessionID = TerminalContext.AgentSessionID()
        let reply = XPCProviderReply()

        fixture.bridge.cancelWait(waitID: waitID as NSUUID)
        fixture.bridge.waitForChange(
            waitID: waitID as NSUUID,
            agentSessionID: agentSessionID.rawValue as NSUUID,
            afterRevision: fixture.store.revision.rawValue,
            timeoutMilliseconds: 60_000,
            reply: reply.complete
        )

        let value = try #require(await reply.wait())
        #expect(providerError(value.error) == .cancelled)
        #expect(fixture.bridge.pendingWaitCount == 0)
    }

    @Test func duplicateWaitIDIsRejectedWithoutReplacingOriginalTask() async throws {
        let fixture = try makeFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let waitID = UUID()
        let agentSessionID = TerminalContext.AgentSessionID()
        let firstReply = XPCProviderReply()
        let duplicateReply = XPCProviderReply()

        fixture.bridge.waitForChange(
            waitID: waitID as NSUUID,
            agentSessionID: agentSessionID.rawValue as NSUUID,
            afterRevision: fixture.store.revision.rawValue,
            timeoutMilliseconds: 60_000,
            reply: firstReply.complete
        )
        #expect(await waitUntil { fixture.bridge.pendingWaitCount == 1 })

        fixture.bridge.waitForChange(
            waitID: waitID as NSUUID,
            agentSessionID: agentSessionID.rawValue as NSUUID,
            afterRevision: fixture.store.revision.rawValue,
            timeoutMilliseconds: 60_000,
            reply: duplicateReply.complete
        )
        let duplicate = try #require(await duplicateReply.wait())
        #expect(providerError(duplicate.error) == .invalidRequest)
        #expect(fixture.bridge.pendingWaitCount == 1)

        fixture.bridge.sessionEnded(agentSessionID: agentSessionID.rawValue as NSUUID)
        let cancelled = try #require(await firstReply.wait())
        #expect(providerError(cancelled.error) == .cancelled)
        #expect(await waitUntil { fixture.bridge.pendingWaitCount == 0 })
    }

    @Test func endedSessionRejectsLateWaitRegistration() async throws {
        let fixture = try makeFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let waitID = UUID()
        let agentSessionID = TerminalContext.AgentSessionID()
        let reply = XPCProviderReply()

        fixture.bridge.sessionEnded(agentSessionID: agentSessionID.rawValue as NSUUID)
        fixture.bridge.waitForChange(
            waitID: waitID as NSUUID,
            agentSessionID: agentSessionID.rawValue as NSUUID,
            afterRevision: fixture.store.revision.rawValue,
            timeoutMilliseconds: 60_000,
            reply: reply.complete
        )

        let value = try #require(await reply.wait())
        #expect(providerError(value.error) == .cancelled)
        #expect(fixture.bridge.pendingWaitCount == 0)
    }

    @Test func actionDeadlineIsForwardedAndCancelBeforeDeliveryIsFailClosed() async throws {
        let fixture = try makeFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
        let handler = RecordingActionPromptHandler()
        let bridge = TerminalContextXPCAppProviderBridge(
            store: fixture.store,
            promptHandler: handler
        )
        let sessionID = TerminalContext.AgentSessionID()
        let deliveredID = TerminalContext.ActionRequestID()
        let cancelledID = TerminalContext.ActionRequestID()
        let paneID = TerminalContext.PaneID()
        let deadline = Date().addingTimeInterval(5)

        bridge.requestRevealSurface(
            agentSessionID: sessionID.rawValue as NSUUID,
            requestID: deliveredID.rawValue as NSUUID,
            paneID: paneID.rawValue as NSUUID,
            expiresAt: deadline.timeIntervalSince1970
        )
        #expect(await waitUntil { handler.reveals.count == 1 })
        #expect(handler.reveals.first?.requestID == deliveredID)
        #expect(abs((handler.reveals.first?.expiresAt ?? .distantPast)
            .timeIntervalSince(deadline)) < 0.001)

        bridge.cancelAction(requestID: cancelledID.rawValue as NSUUID)
        bridge.requestRevealSurface(
            agentSessionID: sessionID.rawValue as NSUUID,
            requestID: cancelledID.rawValue as NSUUID,
            paneID: paneID.rawValue as NSUUID,
            expiresAt: deadline.timeIntervalSince1970
        )
        for _ in 0..<10 { await Task.yield() }
        #expect(handler.cancelledRequestIDs == [cancelledID])
        #expect(handler.reveals.count == 1)
    }

    private func makeFixture() throws -> (
        bridge: TerminalContextXPCAppProviderBridge,
        store: TerminalContextStore,
        defaults: UserDefaults,
        suiteName: String
    ) {
        let suiteName = "TerminalContextXPCAppProviderTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        let store = TerminalContextStore(
            preferences: TerminalContext.Preferences(defaults: defaults)
        )
        #expect(store.setEnabled(true))
        return (
            TerminalContextXPCAppProviderBridge(store: store),
            store,
            defaults,
            suiteName
        )
    }

    private func providerError(
        _ error: NSError?
    ) -> TerminalContextXPCProviderError? {
        error.flatMap(TerminalContextXPCProviderError.from)
    }

    private func waitUntil(
        _ predicate: @escaping @MainActor () -> Bool
    ) async -> Bool {
        for _ in 0..<100 {
            if predicate() { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return false
    }
}

@MainActor
private final class RecordingActionPromptHandler: TerminalContextXPCPromptHandling {
    struct Reveal {
        let requestID: TerminalContext.ActionRequestID
        let expiresAt: Date
    }

    private(set) var reveals: [Reveal] = []
    private(set) var cancelledRequestIDs: [TerminalContext.ActionRequestID] = []

    func authorizationRequested(
        agentSessionID: TerminalContext.AgentSessionID,
        originPaneID: TerminalContext.PaneID
    ) {}

    func revealRequested(
        agentSessionID: TerminalContext.AgentSessionID,
        requestID: TerminalContext.ActionRequestID,
        paneID: TerminalContext.PaneID,
        expiresAt: Date
    ) {
        reveals.append(.init(requestID: requestID, expiresAt: expiresAt))
    }

    func actionCancelled(requestID: TerminalContext.ActionRequestID) {
        cancelledRequestIDs.append(requestID)
    }
}

private final class XPCProviderReply: @unchecked Sendable {
    struct Value {
        let data: NSData?
        let error: NSError?
    }

    private let lock = NSLock()
    private var value: Value?

    func complete(_ data: NSData?, _ error: NSError?) {
        lock.lock()
        guard value == nil else {
            lock.unlock()
            return
        }
        value = Value(data: data, error: error)
        lock.unlock()
    }

    func wait() async -> Value? {
        for _ in 0..<100 {
            let value = snapshot()
            if let value { return value }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return nil
    }

    private func snapshot() -> Value? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

#endif
