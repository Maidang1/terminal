import Foundation
import XCTest
@testable import TerminalContextAdapterCore

private actor FakeTransport: BrokerTransport {
    private var requests: [Data] = []
    private var timeouts: [Int] = []
    private let response: @Sendable (Data) throws -> Data

    init(response: @escaping @Sendable (Data) throws -> Data) {
        self.response = response
    }

    func roundTrip(_ request: Data, timeoutMilliseconds: Int) async throws -> Data {
        requests.append(request)
        timeouts.append(timeoutMilliseconds)
        return try response(request)
    }

    func close() async {}

    func capturedRequests() -> [Data] { requests }
    func capturedTimeouts() -> [Int] { timeouts }
}

final class BrokerClientTests: XCTestCase {
    func testNegotiatesExactlyOnceBeforeToolRequests() async throws {
        let transport = FakeTransport { request in
            let object = try XCTUnwrap(
                JSONSerialization.jsonObject(with: request) as? [String: Any]
            )
            let id = try XCTUnwrap(object["id"] as? NSNumber).int64Value
            let method = try XCTUnwrap(object["method"] as? String)
            let result: [String: Any] = method == "hello"
                ? ["protocol_version": ["major": 1, "minor": 0], "features": ["terminal_context"]]
                : ["ok": true]
            return try JSONSerialization.data(withJSONObject: [
                "jsonrpc": "2.0",
                "id": id,
                "result": result,
            ])
        }
        let client = TerminalContextBrokerClient(
            transport: transport,
            originPaneID: UUID(uuidString: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee")!
        )

        _ = try await client.call(.listSurfaces, params: .object([:]))
        _ = try await client.call(.listAttachments, params: .object([:]))

        let requests = await transport.capturedRequests()
        let methods = try requests.map { request in
            let object = try XCTUnwrap(
                JSONSerialization.jsonObject(with: request) as? [String: Any]
            )
            return try XCTUnwrap(object["method"] as? String)
        }
        XCTAssertEqual(methods, ["hello", "list_surfaces", "list_attachments"])
    }

    func testPreservesStableBrokerError() async throws {
        let transport = FakeTransport { request in
            let object = try XCTUnwrap(
                JSONSerialization.jsonObject(with: request) as? [String: Any]
            )
            let id = try XCTUnwrap(object["id"] as? NSNumber).int64Value
            let method = try XCTUnwrap(object["method"] as? String)
            if method == "hello" {
                return try JSONSerialization.data(withJSONObject: [
                    "jsonrpc": "2.0",
                    "id": id,
                    "result": [
                        "protocol_version": ["major": 1, "minor": 0],
                        "features": ["terminal_context"],
                    ],
                ])
            }
            return try JSONSerialization.data(withJSONObject: [
                "jsonrpc": "2.0",
                "id": id,
                "error": [
                    "code": -32000,
                    "message": "Connection requires authorization",
                    "data": [
                        "code": "authorization_required",
                        "retry": "after_approval",
                    ],
                ],
            ])
        }
        let client = TerminalContextBrokerClient(transport: transport, originPaneID: UUID())

        do {
            _ = try await client.call(.listSurfaces, params: .object([:]))
            XCTFail("expected remote error")
        } catch let error as BrokerRemoteError {
            XCTAssertEqual(error.data.code, "authorization_required")
            XCTAssertEqual(error.data.retry, "after_approval")
        }
    }

    func testActionsAllowTheFullConfirmationLifetime() async throws {
        let transport = FakeTransport { request in
            let object = try XCTUnwrap(
                JSONSerialization.jsonObject(with: request) as? [String: Any]
            )
            let id = try XCTUnwrap(object["id"] as? NSNumber).int64Value
            let method = try XCTUnwrap(object["method"] as? String)
            let result: [String: Any] = method == "hello"
                ? ["protocol_version": ["major": 1, "minor": 0], "features": ["terminal_context"]]
                : ["status": "pending"]
            return try JSONSerialization.data(withJSONObject: [
                "jsonrpc": "2.0",
                "id": id,
                "result": result,
            ])
        }
        let client = TerminalContextBrokerClient(
            transport: transport,
            originPaneID: UUID()
        )

        _ = try await client.call(
            .revealSurface,
            params: .object(["pane_id": .string(UUID().uuidString)])
        )
        _ = try await client.call(
            .createSurface,
            params: .object([
                "source_pane_id": .string(UUID().uuidString),
                "placement": .string("tab"),
            ])
        )

        let timeouts = await transport.capturedTimeouts()
        XCTAssertEqual(
            timeouts,
            [
                TerminalContextBrokerClient.ordinaryTimeoutMilliseconds,
                TerminalContextBrokerClient.actionTimeoutMilliseconds,
                TerminalContextBrokerClient.actionTimeoutMilliseconds,
            ]
        )
    }

    func testMissingEnvironmentIsClearUnavailable() {
        XCTAssertThrowsError(try AdapterRuntimeConfiguration.load(environment: [:])) { error in
            guard case AdapterError.unavailable(let reason) = error else {
                return XCTFail("unexpected error: \(error)")
            }
            XCTAssertTrue(reason.contains("inside an enabled terminal pane"))
        }
    }
}
