import Foundation
import Testing
@testable import Ghostty

struct TerminalContextMetadataTests {
    private let firstPaneID = TerminalContext.PaneID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000301")!
    )
    private let secondPaneID = TerminalContext.PaneID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000302")!
    )
    private let timestamp = TerminalContext.Timestamp(
        rawValue: Date(timeIntervalSince1970: 1_700_000_000)
    )

    @Test func nonPrivateEncodingContainsOnlyAllowlistedKeys() throws {
        let metadata = makeMetadata(
            id: firstPaneID,
            title: "tests",
            cwd: "/local/repo",
            foregroundExecutable: nil,
            commandState: .idle,
            lastExitStatus: 0,
            isFocused: true
        )

        let data = try JSONEncoder().encode(metadata)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])

        #expect(Set(json.keys) == [
            "id",
            "title",
            "cwd",
            "foreground_executable",
            "command_state",
            "last_exit_status",
            "is_focused",
            "sharing",
        ])
        #expect(json["id"] as? String == firstPaneID.description)
        #expect(json["title"] as? String == "tests")
        #expect(json["cwd"] as? String == "/local/repo")
        #expect(json["foreground_executable"] is NSNull)
        #expect(json["command_state"] as? String == "idle")
        #expect(json["last_exit_status"] as? Int == 0)
        #expect(json["is_focused"] as? Bool == true)
        #expect(json["sharing"] as? String == "not_shared")
    }

    @Test func privateEncodingContainsOnlyOpaqueIdentityAndSharing() throws {
        let metadata = TerminalContext.PaneMetadata.privateContext(id: firstPaneID)

        let data = try JSONEncoder().encode(metadata)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])

        #expect(Set(json.keys) == ["id", "sharing"])
        #expect(json["id"] as? String == firstPaneID.description)
        #expect(json["sharing"] as? String == "private")
    }

    @Test func emptySemanticStringsDegradeToUnknown() {
        let metadata = makeMetadata(
            id: firstPaneID,
            title: "",
            cwd: "",
            foregroundExecutable: "",
            commandState: .unknown,
            lastExitStatus: nil,
            isFocused: false
        )

        #expect(metadata.title == nil)
        #expect(metadata.cwd == nil)
        #expect(metadata.foregroundExecutable == nil)
    }

    @Test func modelReportsOnlyChangesToExistingPaneMetadata() {
        var model = TerminalContext.PaneMetadataModel()
        let first = makeMetadata(id: firstPaneID, title: "first")
        let second = makeMetadata(id: secondPaneID, title: "second")

        #expect(model.update([first]).isEmpty)
        #expect(model.update([first, second]).isEmpty)
        #expect(model.update([first, second]).isEmpty)

        let changedFirst = makeMetadata(id: firstPaneID, title: "changed")
        #expect(model.update([changedFirst]) == [firstPaneID])
        #expect(model.metadata(for: secondPaneID) == nil)
    }

    @Test func commandTimelineProvidesMetadataStateWithoutGuessing() {
        var timeline = TerminalContext.CommandTimeline()

        #expect(timeline.paneCommandState(for: firstPaneID) == .unknown)
        #expect(timeline.lastExitStatus(for: firstPaneID) == nil)

        _ = timeline.start(
            paneID: firstPaneID,
            command: nil,
            cwd: nil,
            at: timestamp
        )
        #expect(timeline.paneCommandState(for: firstPaneID) == .running)

        _ = timeline.finish(paneID: firstPaneID, exitStatus: 7, at: timestamp)
        #expect(timeline.paneCommandState(for: firstPaneID) == .idle)
        #expect(timeline.lastExitStatus(for: firstPaneID) == 7)
    }

    private func makeMetadata(
        id: TerminalContext.PaneID,
        title: String? = nil,
        cwd: String? = nil,
        foregroundExecutable: String? = nil,
        commandState: TerminalContext.PaneCommandState = .unknown,
        lastExitStatus: Int? = nil,
        isFocused: Bool = false
    ) -> TerminalContext.PaneMetadata {
        TerminalContext.PaneMetadata(
            id: id,
            title: title,
            cwd: cwd,
            foregroundExecutable: foregroundExecutable,
            commandState: commandState,
            lastExitStatus: lastExitStatus,
            isFocused: isFocused
        )
    }
}
