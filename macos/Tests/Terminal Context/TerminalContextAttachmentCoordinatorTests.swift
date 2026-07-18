import Foundation
import Testing
@testable import Ghostty

@MainActor
struct TerminalContextAttachmentCoordinatorTests {
    private let sessionID = TerminalContext.AgentSessionID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000C01")!
    )
    private let paneID = TerminalContext.PaneID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000C02")!
    )
    private let stalePaneID = TerminalContext.PaneID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000C03")!
    )
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    @Test func readerHandlesBothKindsAndNormalizesUTF8Text() throws {
        let source = FakeAttachmentTextSourceReader(livePaneIDs: [paneID])
        source.setResult(
            .success(Data("第一行\r\nsecond\r".utf8)),
            for: .selection
        )
        source.setResult(
            .success(Data("viewport α\nviewport β".utf8)),
            for: .visibleScreen
        )
        let reader = TerminalContextAttachmentTextReader(source: source)

        let selection = try reader.readText(from: paneID, kind: .selection)
        let visible = try reader.readText(from: paneID, kind: .visibleScreen)

        #expect(selection == "第一行\nsecond\n")
        #expect(visible == "viewport α\nviewport β")
        #expect(source.requests.map(\.kindRawValue) == [
            "selection",
            "visible_screen",
        ])
        #expect(source.requests.allSatisfy {
            $0.maximumBytes == TerminalContext.AttachmentStore.maximumAttachmentBytes
        })
    }

    @Test func missingSelectionIsReportedWithoutFallbackText() {
        let source = FakeAttachmentTextSourceReader(livePaneIDs: [paneID])
        source.setResult(.failure(.noSelection), for: .selection)
        let reader = TerminalContextAttachmentTextReader(source: source)

        expectTextError(.noSelection) {
            _ = try reader.readText(from: paneID, kind: .selection)
        }
    }

    @Test func privateAndStalePanesAreUnavailable() {
        let source = FakeAttachmentTextSourceReader(
            livePaneIDs: [paneID],
            privatePaneIDs: [paneID]
        )
        let reader = TerminalContextAttachmentTextReader(source: source)

        expectTextError(.unavailable) {
            _ = try reader.readText(from: paneID, kind: .selection)
        }
        expectTextError(.unavailable) {
            _ = try reader.readText(from: stalePaneID, kind: .visibleScreen)
        }
        #expect(source.requests.isEmpty)
    }

    @Test func readerEnforcesThe256KiBBoundary() throws {
        let maximum = TerminalContext.AttachmentStore.maximumAttachmentBytes
        let source = FakeAttachmentTextSourceReader(livePaneIDs: [paneID])
        let reader = TerminalContextAttachmentTextReader(source: source)

        source.setResult(
            .success(Data(repeating: 0x61, count: maximum)),
            for: .selection
        )
        #expect(try reader.readText(from: paneID, kind: .selection).utf8.count == maximum)

        source.setResult(
            .success(Data(repeating: 0x61, count: maximum + 1)),
            for: .visibleScreen
        )
        expectTextError(.textTooLarge(
            actualBytes: maximum + 1,
            maximumBytes: maximum
        )) {
            _ = try reader.readText(from: paneID, kind: .visibleScreen)
        }
    }

    @Test func readerRejectsInvalidUTF8() {
        let source = FakeAttachmentTextSourceReader(livePaneIDs: [paneID])
        source.setResult(
            .success(Data([0xF0, 0x28, 0x8C, 0x28])),
            for: .selection
        )
        let reader = TerminalContextAttachmentTextReader(source: source)

        expectTextError(.invalidUTF8) {
            _ = try reader.readText(from: paneID, kind: .selection)
        }
    }

    @Test func coordinatorOffersThroughTheAttachmentStoreBoundary() async throws {
        let source = FakeAttachmentTextSourceReader(livePaneIDs: [paneID])
        source.setResult(.success(Data("selected\r\ntext".utf8)), for: .selection)
        source.setResult(.success(Data("visible text".utf8)), for: .visibleScreen)
        let offering = StoreBackedAttachmentOffering(sessionID: sessionID)
        let coordinator = TerminalContextAttachmentCoordinator(
            reader: TerminalContextAttachmentTextReader(source: source),
            offering: offering,
            now: { now }
        )

        _ = try await coordinator.offerFromUserAction(
            paneID: paneID,
            kind: .selection,
            to: sessionID
        )
        _ = try await coordinator.offerFromUserAction(
            paneID: paneID,
            kind: .visibleScreen,
            to: sessionID
        )
        let attachments = try offering.consume(for: sessionID)

        #expect(attachments.map(\.sourcePaneID) == [paneID, paneID])
        #expect(attachments.map(\.kind.rawValue) == [
            "selection",
            "visible_screen",
        ])
        #expect(attachments.map(\.text) == ["selected\ntext", "visible text"])
        #expect(attachments.allSatisfy { $0.createdAt.rawValue == now })
        #expect(attachments.allSatisfy {
            $0.trust == .untrustedTerminalOutput
        })
        #expect(offering.sourcePrivacyValues == [false, false])
    }

    @Test func readerFailureNeverReachesTheOfferBoundary() async {
        let source = FakeAttachmentTextSourceReader(livePaneIDs: [paneID])
        source.setResult(.failure(.noSelection), for: .selection)
        let offering = StoreBackedAttachmentOffering(sessionID: sessionID)
        let coordinator = TerminalContextAttachmentCoordinator(
            reader: TerminalContextAttachmentTextReader(source: source),
            offering: offering
        )

        await expectAsyncTextError(.noSelection) {
            _ = try await coordinator.offerFromUserAction(
                paneID: paneID,
                kind: .selection,
                to: sessionID
            )
        }
        #expect(offering.offerCount == 0)
    }

    private func expectTextError(
        _ expected: TerminalContext.AttachmentTextError,
        operation: @MainActor () throws -> Void
    ) {
        do {
            try operation()
            Issue.record("Expected attachment text error: \(expected)")
        } catch let error as TerminalContext.AttachmentTextError {
            #expect(error == expected)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    private func expectAsyncTextError(
        _ expected: TerminalContext.AttachmentTextError,
        operation: @MainActor () async throws -> Void
    ) async {
        do {
            try await operation()
            Issue.record("Expected attachment text error: \(expected)")
        } catch let error as TerminalContext.AttachmentTextError {
            #expect(error == expected)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }
}

@MainActor
private final class FakeAttachmentTextSourceReader:
    TerminalContext.AttachmentTextSourceReading {
    struct Request: Equatable {
        let paneID: TerminalContext.PaneID
        let kindRawValue: String
        let maximumBytes: Int
    }

    var livePaneIDs: Set<TerminalContext.PaneID>
    var privatePaneIDs: Set<TerminalContext.PaneID>
    private var results: [
        String: Result<Data, TerminalContext.AttachmentTextError>
    ] = [:]
    private(set) var requests: [Request] = []

    init(
        livePaneIDs: Set<TerminalContext.PaneID>,
        privatePaneIDs: Set<TerminalContext.PaneID> = []
    ) {
        self.livePaneIDs = livePaneIDs
        self.privatePaneIDs = privatePaneIDs
    }

    func setResult(
        _ result: Result<Data, TerminalContext.AttachmentTextError>,
        for kind: TerminalContext.AttachmentKind
    ) {
        results[kind.rawValue] = result
    }

    func readBytes(
        from paneID: TerminalContext.PaneID,
        kind: TerminalContext.AttachmentKind,
        maximumBytes: Int
    ) throws -> Data {
        guard livePaneIDs.contains(paneID),
              !privatePaneIDs.contains(paneID) else {
            throw TerminalContext.AttachmentTextError.unavailable
        }
        requests.append(.init(
            paneID: paneID,
            kindRawValue: kind.rawValue,
            maximumBytes: maximumBytes
        ))
        return try results[kind.rawValue, default: .success(Data())].get()
    }
}

@MainActor
private final class StoreBackedAttachmentOffering: TerminalContext.AttachmentOffering {
    private var store = TerminalContext.AttachmentStore()
    private(set) var sourcePrivacyValues: [Bool] = []
    private(set) var offerCount = 0

    init(sessionID: TerminalContext.AgentSessionID) {
        store.beginSession(sessionID)
    }

    func offerFromUserAction(
        to sessionID: TerminalContext.AgentSessionID,
        sourcePaneID: TerminalContext.PaneID,
        sourceIsPrivate: Bool,
        kind: TerminalContext.AttachmentKind,
        text: String,
        at date: Date
    ) async throws {
        offerCount += 1
        sourcePrivacyValues.append(sourceIsPrivate)
        _ = try store.offerFromUserAction(
            to: sessionID,
            sourcePaneID: sourcePaneID,
            sourceIsPrivate: sourceIsPrivate,
            kind: kind,
            text: text,
            at: date
        )
    }

    func consume(
        for sessionID: TerminalContext.AgentSessionID
    ) throws -> [TerminalContext.Attachment] {
        try store.consume(for: sessionID)
    }
}
