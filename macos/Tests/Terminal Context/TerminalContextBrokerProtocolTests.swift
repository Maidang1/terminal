import Foundation
import Testing
@testable import Ghostty

struct TerminalContextBrokerProtocolTests {
    private let paneID = TerminalContext.PaneID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000201")!
    )
    private let commandID = TerminalContext.CommandID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000202")!
    )

    @Test func framerHandlesFragmentedAndMultipleFrames() throws {
        var framer = TerminalContext.JSONLineFramer(maximumFrameBytes: 64)

        #expect(try framer.append(Data("{\"jsonrpc\":\"".utf8)).isEmpty)
        let frames = try framer.append(Data("2.0\"}\n{\"id\":2}\n".utf8))

        #expect(frames.map { String(decoding: $0, as: UTF8.self) } == [
            #"{"jsonrpc":"2.0"}"#,
            #"{"id":2}"#,
        ])
        try framer.finish()
    }

    @Test func framerAcceptsCRLFWithoutReturningCarriageReturn() throws {
        var framer = TerminalContext.JSONLineFramer(maximumFrameBytes: 8)

        let frames = try framer.append(Data("12345678\r\n{}\r\n".utf8))

        #expect(frames == [Data("12345678".utf8), Data("{}".utf8)])
    }

    @Test func framerRejectsEmptyOversizedAndTruncatedFrames() throws {
        var emptyFramer = TerminalContext.JSONLineFramer(maximumFrameBytes: 4)
        #expect(throws: TerminalContext.JSONLineFramingError.emptyFrame) {
            try emptyFramer.append(Data("\n".utf8))
        }

        var oversizedFramer = TerminalContext.JSONLineFramer(maximumFrameBytes: 4)
        #expect(throws: TerminalContext.JSONLineFramingError.frameTooLarge(maximumBytes: 4)) {
            try oversizedFramer.append(Data("12345".utf8))
        }

        var truncatedFramer = TerminalContext.JSONLineFramer(maximumFrameBytes: 4)
        _ = try truncatedFramer.append(Data("123".utf8))
        #expect(throws: TerminalContext.JSONLineFramingError.truncatedFrame(byteCount: 3)) {
            try truncatedFramer.finish()
        }
    }

    @Test func framerRecoversAfterRejectedFrame() throws {
        var framer = TerminalContext.JSONLineFramer(maximumFrameBytes: 2)
        #expect(throws: TerminalContext.JSONLineFramingError.frameTooLarge(maximumBytes: 2)) {
            try framer.append(Data("bad".utf8))
        }

        let frames = try framer.append(Data("{}\n".utf8))
        #expect(frames == [Data("{}".utf8)])
    }

    @Test func framerBoundsFramesProducedByOneAppend() throws {
        var framer = TerminalContext.JSONLineFramer(
            maximumFrameBytes: 8,
            maximumFramesPerAppend: 2
        )

        #expect(
            throws: TerminalContext.JSONLineFramingError.tooManyFrames(
                maximumFrames: 2
            )
        ) {
            try framer.append(Data("{}\n{}\n{}\n".utf8))
        }
    }

    @Test func allRequestMethodsRoundTripThroughTypedCases() throws {
        let id = TerminalContext.JSONRPCID.string("request")
        let requests: [TerminalContext.BrokerProtocolRequest] = [
            .hello(
                id: id,
                params: .init(
                    protocolVersion: .current,
                    features: [.terminalContext, .attachments],
                    originPaneID: paneID
                )
            ),
            .listSurfaces(id: id, params: .init()),
            .listCommands(id: id, params: .init(paneID: paneID)),
            .readCommand(
                id: id,
                params: .init(paneID: paneID, commandID: commandID)
            ),
            .waitForChange(
                id: id,
                params: .init(afterRevision: .init(rawValue: 7))
            ),
            .listAttachments(id: id, params: .init()),
            .revealSurface(id: id, params: .init(paneID: paneID)),
            .createSurface(
                id: id,
                params: .init(sourcePaneID: paneID, placement: .splitVertical)
            ),
        ]

        for request in requests {
            let data = try TerminalContext.BrokerProtocolCodec.encodeRequest(request)
            let decoded = try TerminalContext.BrokerProtocolCodec.decodeRequest(data)
            #expect(decoded == request)
        }

        #expect(requests.map(\.method) == TerminalContext.BrokerProtocolMethod.allCases)
    }

    @Test func noParameterMethodsAllowOmittedParams() throws {
        let request = try TerminalContext.BrokerProtocolCodec.decodeRequest(
            Data(#"{"jsonrpc":"2.0","id":1,"method":"list_surfaces"}"#.utf8)
        )

        #expect(request == .listSurfaces(id: .integer(1), params: .init()))
    }

    @Test func parameterDefaultsAndSnakeCaseMatchProtocol() throws {
        let listRequest = try TerminalContext.BrokerProtocolCodec.decodeRequest(
            Data(
                #"{"jsonrpc":"2.0","id":1,"method":"list_commands","params":{"pane_id":"\#(paneID.description)"}}"#.utf8
            )
        )
        let readRequest = try TerminalContext.BrokerProtocolCodec.decodeRequest(
            Data(
                #"{"jsonrpc":"2.0","id":2,"method":"read_command","params":{"pane_id":"\#(paneID.description)","command_id":"\#(commandID.description)"}}"#.utf8
            )
        )
        let waitRequest = try TerminalContext.BrokerProtocolCodec.decodeRequest(
            Data(
                #"{"jsonrpc":"2.0","id":3,"method":"wait_for_change","params":{"after_revision":0}}"#.utf8
            )
        )

        guard case .listCommands(_, let listParams) = listRequest,
              case .readCommand(_, let readParams) = readRequest,
              case .waitForChange(_, let waitParams) = waitRequest else {
            Issue.record("Expected typed requests")
            return
        }
        #expect(listParams.limit == TerminalContext.ListCommandsParams.defaultLimit)
        #expect(readParams.maxBytes == TerminalContext.CommandContentSnapshot.defaultMaxBytes)
        #expect(readParams.tailLines == nil)
        #expect(
            waitParams.timeoutMilliseconds ==
                TerminalContext.ChangeCoordinator.defaultTimeoutMilliseconds
        )
    }

    @Test func actionMethodsAcceptOnlyTheirDocumentedRawSchemas() throws {
        let reveal = try TerminalContext.BrokerProtocolCodec.decodeRequest(
            Data(
                #"{"jsonrpc":"2.0","id":20,"method":"reveal_surface","params":{"pane_id":"\#(paneID.description)"}}"#.utf8
            )
        )
        #expect(reveal == .revealSurface(id: .integer(20), params: .init(paneID: paneID)))

        let placements: [(String, TerminalContext.SurfacePlacement)] = [
            ("tab", .tab),
            ("split_horizontal", .splitHorizontal),
            ("split_vertical", .splitVertical),
        ]
        for (rawPlacement, placement) in placements {
            let create = try TerminalContext.BrokerProtocolCodec.decodeRequest(
                Data(
                    #"{"jsonrpc":"2.0","id":21,"method":"create_surface","params":{"source_pane_id":"\#(paneID.description)","placement":"\#(rawPlacement)"}}"#.utf8
                )
            )
            #expect(
                create == .createSurface(
                    id: .integer(21),
                    params: .init(sourcePaneID: paneID, placement: placement)
                )
            )
        }
    }

    @Test func revealSurfaceRejectsEveryUnknownRawParameter() throws {
        let unknownFields = [
            #""command":"echo unsafe""#,
            #""cwd":"/tmp""#,
            #""path":"/tmp/file""#,
            #""text":"unsafe""#,
            #""env":{"TOKEN":"secret"}"#,
            #""future":true"#,
        ]

        for unknownField in unknownFields {
            let data = Data(
                """
                {"jsonrpc":"2.0","id":22,"method":"reveal_surface","params":{
                  "pane_id":"\(paneID.description)",\(unknownField)
                }}
                """.utf8
            )
            let failure = try decodingFailure(for: data)
            #expect(failure == .init(
                reason: .invalidParams(.revealSurface),
                requestID: .integer(22)
            ))
            #expect(
                TerminalContext.BrokerProtocolCodec.errorResponse(for: failure).error.data.code ==
                    .invalidParams
            )
        }
    }

    @Test func createSurfaceRejectsEveryUnknownRawParameterAndInvalidPlacement() throws {
        let unknownFields = [
            #""command":"echo unsafe""#,
            #""cwd":"/tmp""#,
            #""path":"/tmp/file""#,
            #""text":"unsafe""#,
            #""env":{"TOKEN":"secret"}"#,
            #""future":true"#,
        ]

        for unknownField in unknownFields {
            let data = Data(
                """
                {"jsonrpc":"2.0","id":23,"method":"create_surface","params":{
                  "source_pane_id":"\(paneID.description)",
                  "placement":"tab",\(unknownField)
                }}
                """.utf8
            )
            #expect(try decodingFailure(for: data) == .init(
                reason: .invalidParams(.createSurface),
                requestID: .integer(23)
            ))
        }

        let invalidPlacement = Data(
            #"{"jsonrpc":"2.0","id":24,"method":"create_surface","params":{"source_pane_id":"\#(paneID.description)","placement":"window"}}"#.utf8
        )
        #expect(try decodingFailure(for: invalidPlacement) == .init(
            reason: .invalidParams(.createSurface),
            requestID: .integer(24)
        ))
    }

    @Test func waitTimeoutAcceptsHardLimitAndRejectsOneMillisecondMore() throws {
        let maximum = TerminalContext.ChangeCoordinator.maximumTimeoutMilliseconds
        let accepted = try TerminalContext.BrokerProtocolCodec.decodeRequest(
            Data(
                #"{"jsonrpc":"2.0","id":1,"method":"wait_for_change","params":{"after_revision":0,"timeout_ms":\#(maximum)}}"#.utf8
            )
        )
        guard case .waitForChange(_, let params) = accepted else {
            Issue.record("Expected a typed wait request")
            return
        }
        #expect(params.timeoutMilliseconds == maximum)

        let rejected = Data(
            #"{"jsonrpc":"2.0","id":2,"method":"wait_for_change","params":{"after_revision":0,"timeout_ms":\#(maximum + 1)}}"#.utf8
        )
        #expect(try decodingFailure(for: rejected) == .init(
            reason: .invalidParams(.waitForChange),
            requestID: .integer(2)
        ))
    }

    @Test func invalidMethodAndParamsProduceStructuredErrors() throws {
        let unknownData = Data(
            #"{"jsonrpc":"2.0","id":"abc","method":"execute","params":{"command":"rm -rf /"}}"#.utf8
        )
        let invalidParamsData = Data(
            #"{"jsonrpc":"2.0","id":3,"method":"list_commands","params":{"pane_id":"\#(paneID.description)","limit":101}}"#.utf8
        )

        let unknownFailure = try decodingFailure(for: unknownData)
        #expect(unknownFailure == .init(
            reason: .unknownMethod("execute"),
            requestID: .string("abc")
        ))
        let unknownResponse = TerminalContext.BrokerProtocolCodec.errorResponse(
            for: unknownFailure
        )
        #expect(unknownResponse.error.code == -32601)
        #expect(unknownResponse.error.data.code == .methodNotFound)
        #expect(unknownResponse.error.data.retry == .never)

        let paramsFailure = try decodingFailure(for: invalidParamsData)
        #expect(paramsFailure == .init(
            reason: .invalidParams(.listCommands),
            requestID: .integer(3)
        ))
        #expect(
            TerminalContext.BrokerProtocolCodec.errorResponse(for: paramsFailure).error.code ==
                -32602
        )
    }

    @Test func malformedJSONAndInvalidEnvelopeHaveDifferentErrors() throws {
        let parseFailure = try decodingFailure(for: Data("{".utf8))
        let envelopeFailure = try decodingFailure(
            for: Data(#"{"jsonrpc":"1.0","id":4,"method":"list_surfaces"}"#.utf8)
        )

        #expect(parseFailure == .init(reason: .parseError, requestID: nil))
        #expect(envelopeFailure == .init(reason: .invalidRequest, requestID: .integer(4)))
        #expect(
            TerminalContext.BrokerProtocolCodec.errorResponse(for: parseFailure).error.code ==
                -32700
        )
        #expect(
            TerminalContext.BrokerProtocolCodec.errorResponse(for: envelopeFailure).error.code ==
                -32600
        )
    }

    @Test func handshakeNegotiatesMajorMinorAndKnownFeatures() throws {
        let futureFeature = TerminalContext.BrokerProtocolFeature(rawValue: "future_feature")
        let result = try TerminalContext.BrokerProtocolCodec.negotiateHello(
            .init(
                protocolVersion: .init(major: 1, minor: 5),
                features: [
                    .createSurface,
                    .terminalContext,
                    .attachments,
                    futureFeature,
                ],
                originPaneID: paneID
            ),
            serverVersion: .init(major: 1, minor: 2),
            serverFeatures: [.terminalContext, .createSurface]
        )

        #expect(result.protocolVersion == .init(major: 1, minor: 2))
        #expect(result.features == [.terminalContext, .createSurface])
    }

    @Test func handshakeRejectsDifferentMajorVersion() {
        let params = TerminalContext.HelloParams(
            protocolVersion: .init(major: 2, minor: 0),
            features: [.terminalContext],
            originPaneID: paneID
        )

        #expect(throws: TerminalContext.BrokerProtocolNegotiationError.incompatibleVersion(
            clientMajor: 2,
            serverMajor: 1
        )) {
            try TerminalContext.BrokerProtocolCodec.negotiateHello(params)
        }
    }

    @Test func successAndErrorResponsesUseStableJSONRPCShape() throws {
        let success = TerminalContext.JSONRPCSuccessResponse(
            id: TerminalContext.JSONRPCID.integer(8),
            result: TerminalContext.RevealSurfaceResult(status: .pending)
        )
        let successData = try JSONEncoder().encode(success)
        var successJSON = try #require(
            JSONSerialization.jsonObject(with: successData) as? [String: Any]
        )
        #expect(successJSON["jsonrpc"] as? String == "2.0")
        #expect((successJSON["id"] as? NSNumber)?.intValue == 8)
        #expect((successJSON["result"] as? [String: Any])?["status"] as? String == "pending")

        successJSON["future_field"] = true
        let extendedData = try JSONSerialization.data(withJSONObject: successJSON)
        let decoded = try JSONDecoder().decode(
            TerminalContext.JSONRPCSuccessResponse<TerminalContext.RevealSurfaceResult>.self,
            from: extendedData
        )
        #expect(decoded == success)

        let failure = TerminalContext.BrokerProtocolCodec.makeErrorResponse(
            id: .integer(8),
            code: .rateLimited,
            retry: .withBackoff,
            retryAfterMilliseconds: 250
        )
        let failureData = try JSONEncoder().encode(failure)
        let failureJSON = try #require(
            JSONSerialization.jsonObject(with: failureData) as? [String: Any]
        )
        let error = try #require(failureJSON["error"] as? [String: Any])
        let data = try #require(error["data"] as? [String: Any])
        #expect((error["code"] as? NSNumber)?.intValue == -32000)
        #expect(data["code"] as? String == "rate_limited")
        #expect(data["retry"] as? String == "with_backoff")
        #expect((data["retry_after_ms"] as? NSNumber)?.uint64Value == 250)

        let parseFailure = TerminalContext.BrokerProtocolCodec.makeErrorResponse(
            id: nil,
            code: .parseError
        )
        let parseData = try JSONEncoder().encode(parseFailure)
        let parseJSON = try #require(
            JSONSerialization.jsonObject(with: parseData) as? [String: Any]
        )
        #expect(parseJSON["id"] is NSNull)

        let wrongVersion = Data(
            #"{"jsonrpc":"1.0","id":8,"result":{"status":"pending"}}"#.utf8
        )
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(
                TerminalContext.JSONRPCSuccessResponse<
                    TerminalContext.RevealSurfaceResult
                >.self,
                from: wrongVersion
            )
        }
    }

    @Test func typedDomainResultRoundTrips() throws {
        let topology = TerminalContext.TopologySnapshot(
            appInstanceID: .init(
                rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000203")!
            ),
            revision: .init(rawValue: 9),
            windows: []
        )
        let result = TerminalContext.ListSurfacesResult(
            topology: topology,
            panes: [.unknown(id: paneID)],
            originPaneID: paneID,
            revision: .init(rawValue: 9)
        )
        let response = TerminalContext.JSONRPCSuccessResponse(
            id: TerminalContext.JSONRPCID.string("surface-list"),
            result: result
        )

        let data = try JSONEncoder().encode(response)
        let decoded = try JSONDecoder().decode(
            TerminalContext.JSONRPCSuccessResponse<TerminalContext.ListSurfacesResult>.self,
            from: data
        )

        #expect(decoded == response)
    }

    private func decodingFailure(
        for data: Data
    ) throws -> TerminalContext.BrokerRequestDecodingFailure {
        do {
            _ = try TerminalContext.BrokerProtocolCodec.decodeRequest(data)
            Issue.record("Expected request decoding to fail")
            throw TestFailure.expectedDecodingFailure
        } catch let failure as TerminalContext.BrokerRequestDecodingFailure {
            return failure
        }
    }

    private enum TestFailure: Error {
        case expectedDecodingFailure
    }
}
