import Foundation
import Testing
@testable import Ghostty

struct TerminalContextCommandTests {
    private let paneID = TerminalContext.PaneID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000010")!
    )
    private let commandID = TerminalContext.CommandID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000020")!
    )
    private let start = TerminalContext.Timestamp(
        rawValue: Date(timeIntervalSince1970: 1_700_000_000)
    )

    @Test func startCreatesRunningCommand() throws {
        var timeline = TerminalContext.CommandTimeline()

        let result = timeline.start(
            paneID: paneID,
            command: "cargo test",
            cwd: "/work",
            at: start,
            id: commandID
        )
        let summary = try #require(startedCommand(from: result))

        #expect(summary.id == commandID)
        #expect(summary.paneID == paneID)
        #expect(summary.state == .running)
        #expect(summary.command == "cargo test")
        #expect(summary.cwd == "/work")
        #expect(summary.finishedAt == nil)
        #expect(summary.exitStatus == nil)
        #expect(summary.contentRevision == .zero)
        #expect(!summary.outputAvailable)
    }

    @Test func duplicateStartKeepsOriginalRunningCommand() throws {
        var timeline = TerminalContext.CommandTimeline()
        _ = timeline.start(
            paneID: paneID,
            command: "first",
            cwd: "/one",
            at: start,
            id: commandID
        )

        let result = timeline.start(
            paneID: paneID,
            command: "second",
            cwd: "/two",
            at: TerminalContext.Timestamp(rawValue: start.rawValue.addingTimeInterval(1))
        )
        let existing = try #require(alreadyRunningCommand(from: result))

        #expect(existing.id == commandID)
        #expect(existing.command == "first")
        #expect(timeline.commands(for: paneID).count == 1)
    }

    @Test func semanticIndexReplacesAndPrunesBothDirections() throws {
        var index = TerminalContext.SemanticCommandIndex<String>()
        let secondCommandID = TerminalContext.CommandID()
        let thirdCommandID = TerminalContext.CommandID()

        index.associate(surfaceKey: "pane-1", semanticID: 1, commandID: commandID)
        index.associate(surfaceKey: "pane-1", semanticID: 2, commandID: secondCommandID)
        index.associate(surfaceKey: "pane-2", semanticID: 1, commandID: thirdCommandID)
        #expect(index.count == 3)

        index.associate(surfaceKey: "pane-1", semanticID: 1, commandID: secondCommandID)
        #expect(index.count == 2)
        #expect(index.commandID(surfaceKey: "pane-1", semanticID: 2) == nil)
        #expect(index.source(for: commandID) == nil)
        #expect(index.source(for: secondCommandID)?.semanticID == 1)

        index.retain(surfaceKeys: ["pane-1"], commandIDs: [secondCommandID])
        #expect(index.count == 1)
        #expect(index.source(for: thirdCommandID) == nil)

        index.removeCommands([secondCommandID])
        #expect(index.count == 0)
        #expect(index.commandID(surfaceKey: "pane-1", semanticID: 1) == nil)
    }

    @Test func runningContentRevisionOnlyMovesForward() throws {
        var timeline = TerminalContext.CommandTimeline()
        _ = timeline.start(paneID: paneID, command: nil, cwd: nil, at: start)

        let advancedValue = timeline.advanceRunningContent(
            paneID: paneID,
            to: TerminalContext.Revision(rawValue: 3),
            outputAvailable: true
        )
        let staleValue = timeline.advanceRunningContent(
            paneID: paneID,
            to: TerminalContext.Revision(rawValue: 2),
            outputAvailable: false
        )
        let advanced = try #require(advancedValue)
        let stale = try #require(staleValue)

        #expect(advanced.contentRevision.rawValue == 3)
        #expect(advanced.outputAvailable)
        #expect(stale == advanced)
    }

    @Test func runningAvailabilityMayChangeAtSameRevision() throws {
        var timeline = TerminalContext.CommandTimeline()
        _ = timeline.start(paneID: paneID, command: nil, cwd: nil, at: start)

        let updatedValue = timeline.advanceRunningContent(
            paneID: paneID,
            to: .zero,
            outputAvailable: true
        )
        let updated = try #require(updatedValue)

        #expect(updated.contentRevision == .zero)
        #expect(updated.outputAvailable)
    }

    @Test func finishCreatesImmutableCompletedValue() throws {
        var timeline = TerminalContext.CommandTimeline()
        _ = timeline.start(
            paneID: paneID,
            command: "swift test",
            cwd: "/repo",
            at: start,
            id: commandID
        )
        _ = timeline.advanceRunningContent(
            paneID: paneID,
            to: TerminalContext.Revision(rawValue: 4),
            outputAvailable: true
        )
        let finish = TerminalContext.Timestamp(
            rawValue: start.rawValue.addingTimeInterval(5)
        )

        let completedValue = timeline.finish(
            paneID: paneID,
            exitStatus: 0,
            at: finish
        )
        let completed = try #require(completedValue)
        let repeatedFinish = timeline.finish(
            paneID: paneID,
            exitStatus: 9,
            at: TerminalContext.Timestamp(rawValue: finish.rawValue.addingTimeInterval(1))
        )
        let stored = try #require(timeline.commands(for: paneID).first)

        #expect(completed.state == .completed)
        #expect(completed.finishedAt == finish)
        #expect(completed.exitStatus == 0)
        #expect(completed.contentRevision.rawValue == 4)
        #expect(completed.outputAvailable)
        #expect(repeatedFinish == nil)
        #expect(stored == completed)
    }

    @Test func finishWithSemanticIdentityCannotCloseAnotherRunningCommand() throws {
        var timeline = TerminalContext.CommandTimeline()
        _ = timeline.start(
            paneID: paneID,
            command: "current",
            cwd: nil,
            at: start,
            id: commandID
        )

        let staleFinish = timeline.finish(
            paneID: paneID,
            commandID: TerminalContext.CommandID(),
            exitStatus: 0,
            at: start
        )

        #expect(staleFinish == nil)
        #expect(timeline.runningCommand(for: paneID)?.id == commandID)
    }

    @Test func completionMarkerReconstructsTimingAndKeepsUnknownFields() {
        var timeline = TerminalContext.CommandTimeline()
        let finish = TerminalContext.Timestamp(
            rawValue: start.rawValue.addingTimeInterval(8)
        )

        let completed = timeline.recordCompletion(
            paneID: paneID,
            command: nil,
            cwd: nil,
            exitStatus: 7,
            durationNanoseconds: 2_000_000_000,
            at: finish,
            id: commandID
        )

        #expect(completed.state == .completed)
        #expect(completed.command == nil)
        #expect(completed.cwd == nil)
        #expect(completed.startedAt.rawValue == finish.rawValue.addingTimeInterval(-2))
        #expect(completed.finishedAt == finish)
        #expect(completed.exitStatus == 7)
    }

    @Test func completionMarkerClosesObservedRunningCommand() {
        var timeline = TerminalContext.CommandTimeline()
        _ = timeline.start(
            paneID: paneID,
            command: "make",
            cwd: "/src",
            at: start,
            id: commandID
        )
        let finish = TerminalContext.Timestamp(
            rawValue: start.rawValue.addingTimeInterval(1)
        )

        let completed = timeline.recordCompletion(
            paneID: paneID,
            command: "ignored",
            cwd: "/ignored",
            exitStatus: 0,
            durationNanoseconds: 9_000_000_000,
            at: finish
        )

        #expect(completed.id == commandID)
        #expect(completed.command == "make")
        #expect(completed.cwd == "/src")
        #expect(completed.startedAt == start)
        #expect(completed.finishedAt == finish)
    }

    @Test func commandsAreNewestFirstAndBounded() {
        var timeline = TerminalContext.CommandTimeline(capacityPerPane: 2)

        for offset in 0..<3 {
            _ = timeline.recordCompletion(
                paneID: paneID,
                command: "command-\(offset)",
                cwd: nil,
                exitStatus: 0,
                durationNanoseconds: 1,
                at: TerminalContext.Timestamp(
                    rawValue: start.rawValue.addingTimeInterval(Double(offset))
                )
            )
        }

        let commands = timeline.commands(for: paneID, limit: 10)
        #expect(commands.map(\.command) == ["command-2", "command-1"])
    }

    @Test func removingClosedPaneDropsItsTimeline() {
        var timeline = TerminalContext.CommandTimeline()
        _ = timeline.recordCompletion(
            paneID: paneID,
            command: "pwd",
            cwd: nil,
            exitStatus: 0,
            durationNanoseconds: 1,
            at: start
        )

        timeline.removePanes(notIn: [])

        #expect(timeline.commands(for: paneID).isEmpty)
    }

    @Test func removingPrivatePaneDropsItsTimeline() {
        var timeline = TerminalContext.CommandTimeline()
        _ = timeline.recordCompletion(
            paneID: paneID,
            command: "secret",
            cwd: nil,
            exitStatus: 0,
            durationNanoseconds: 1,
            at: start
        )

        timeline.removePane(paneID)

        #expect(timeline.commands(for: paneID).isEmpty)
    }

    @Test func encodingUsesProtocolKeysRFC3339AndNullUnknowns() throws {
        var timeline = TerminalContext.CommandTimeline()
        let summary = timeline.recordCompletion(
            paneID: paneID,
            command: nil,
            cwd: nil,
            exitStatus: nil,
            durationNanoseconds: 0,
            at: start,
            id: commandID
        )

        let data = try JSONEncoder().encode(summary)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])

        #expect(json["id"] as? String == commandID.rawValue.uuidString)
        #expect(json["pane_id"] as? String == paneID.rawValue.uuidString)
        #expect(json["state"] as? String == "completed")
        #expect(json["command"] is NSNull)
        #expect(json["cwd"] is NSNull)
        #expect(json["started_at"] as? String == "2023-11-14T22:13:20.000Z")
        #expect(json["finished_at"] as? String == "2023-11-14T22:13:20.000Z")
        #expect(json["exit_status"] is NSNull)
        #expect((json["content_revision"] as? NSNumber)?.uint64Value == 0)
        #expect(json["output_available"] as? Bool == false)
    }

    private func startedCommand(
        from result: TerminalContext.CommandTimeline.StartResult
    ) -> TerminalContext.CommandSummary? {
        guard case .started(let summary) = result else { return nil }
        return summary
    }

    private func alreadyRunningCommand(
        from result: TerminalContext.CommandTimeline.StartResult
    ) -> TerminalContext.CommandSummary? {
        guard case .alreadyRunning(let summary) = result else { return nil }
        return summary
    }
}
