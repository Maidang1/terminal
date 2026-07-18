import Foundation
import Testing
@testable import Ghostty

struct TerminalContextContentTests {
    private let commandID = TerminalContext.CommandID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000030")!
    )

    @Test func boundedTailUsesProtocolDefaultsAndTrustLabel() throws {
        let snapshot = try TerminalContext.CommandContentSnapshot.boundedTail(
            commandID: commandID,
            contentRevision: TerminalContext.Revision(rawValue: 7),
            state: .running,
            text: "output"
        )

        #expect(snapshot.text == "output")
        #expect(snapshot.byteCount == 6)
        #expect(!snapshot.truncatedBefore)
        #expect(!snapshot.truncatedAfter)
        #expect(snapshot.trust == .untrustedTerminalOutput)
    }

    @Test func tailTruncationPreservesUTF8Boundaries() throws {
        let snapshot = try TerminalContext.CommandContentSnapshot.boundedTail(
            commandID: commandID,
            contentRevision: .zero,
            state: .running,
            text: "prefix-middle-end",
            maxBytes: 7
        )
        let unicode = try TerminalContext.CommandContentSnapshot.boundedTail(
            commandID: commandID,
            contentRevision: .zero,
            state: .running,
            text: "aa中-end",
            maxBytes: 6
        )

        #expect(snapshot.text == "dle-end")
        #expect(snapshot.byteCount == 7)
        #expect(snapshot.truncatedBefore)
        #expect(unicode.text == "-end")
        #expect(unicode.byteCount == 4)
        #expect(unicode.truncatedBefore)
    }

    @Test func normalizesLogicalNewlinesBeforeBounding() throws {
        let snapshot = try TerminalContext.CommandContentSnapshot.boundedTail(
            commandID: commandID,
            contentRevision: .zero,
            state: .completed,
            text: "one\r\ntwo\rthree"
        )

        #expect(snapshot.text == "one\ntwo\nthree")
        #expect(snapshot.byteCount == 13)
    }

    @Test func invalidLimitsAreRejected() {
        #expect(throws: TerminalContext.CommandContentError.invalidLimit(
            requested: 0,
            maximum: TerminalContext.CommandContentSnapshot.maximumBytes
        )) {
            try TerminalContext.CommandContentSnapshot.boundedTail(
                commandID: commandID,
                contentRevision: .zero,
                state: .running,
                text: "",
                maxBytes: 0
            )
        }
    }

    @Test func encodingMatchesCommandContentProtocol() throws {
        let snapshot = try TerminalContext.CommandContentSnapshot.boundedTail(
            commandID: commandID,
            contentRevision: TerminalContext.Revision(rawValue: 9),
            state: .completed,
            text: "done",
            sourceTruncatedAfter: true
        )
        let data = try JSONEncoder().encode(snapshot)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])

        #expect(json["command_id"] as? String == commandID.rawValue.uuidString)
        #expect((json["content_revision"] as? NSNumber)?.uint64Value == 9)
        #expect(json["state"] as? String == "completed")
        #expect(json["text"] as? String == "done")
        #expect(json["truncated_before"] as? Bool == false)
        #expect(json["truncated_after"] as? Bool == true)
        #expect((json["byte_count"] as? NSNumber)?.intValue == 4)
        #expect(json["trust"] as? String == "untrusted_terminal_output")
    }
}
