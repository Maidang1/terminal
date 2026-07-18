import Foundation
import XCTest
@testable import TerminalContextAdapterCore

private actor FakeBroker: BrokerCalling {
    struct Call: Equatable, Sendable {
        let method: BrokerMethod
        let params: JSONValue
    }

    private var calls: [Call] = []
    private let result: JSONValue

    init(result: JSONValue = .object(["ok": true])) {
        self.result = result
    }

    func call(_ method: BrokerMethod, params: JSONValue) async throws -> JSONValue {
        calls.append(Call(method: method, params: params))
        return result
    }

    func capturedCalls() -> [Call] { calls }
}

private struct FakeRepositoryLocator: RepositoryLocating {
    let roots: [String: String]

    func repositoryRoot(for workingDirectory: String) -> String? {
        roots[workingDirectory]
    }
}

final class ToolRouterTests: XCTestCase {
    func testCatalogExposesExactlyV1Tools() {
        XCTAssertEqual(
            TerminalContextToolCatalog.names,
            Set([
                "list_surfaces",
                "list_commands",
                "read_command",
                "wait_for_change",
                "list_attachments",
                "reveal_surface",
                "create_surface",
            ])
        )
    }

    func testControlSchemasCannotCarryCommandOrArbitraryPath() throws {
        for name in ["reveal_surface", "create_surface"] {
            let definition = try XCTUnwrap(
                TerminalContextToolCatalog.definitions.first { $0.name == name }
            )
            let data = try definition.inputSchema.encoded()
            let schema = try XCTUnwrap(String(data: data, encoding: .utf8))
            XCTAssertFalse(schema.contains("command"))
            XCTAssertFalse(schema.contains("path"))
            XCTAssertTrue(schema.contains("\"additionalProperties\":false"))
        }
    }

    func testRouterRejectsUnknownFieldsBeforeBroker() async throws {
        let broker = FakeBroker()
        let router = TerminalContextToolRouter(broker: broker)

        do {
            _ = try await router.call(
                tool: "create_surface",
                arguments: [
                    "source_pane_id": .string(UUID().uuidString),
                    "placement": "tab",
                    "command": "rm -rf /",
                ]
            )
            XCTFail("expected invalid arguments")
        } catch let error as AdapterError {
            guard case .invalidArguments(let reason) = error else {
                return XCTFail("unexpected error: \(error)")
            }
            XCTAssertTrue(reason.contains("command"))
        }
        let rejectedCalls = await broker.capturedCalls()
        XCTAssertEqual(rejectedCalls, [])
    }

    func testRouterForwardsOnlyValidatedArguments() async throws {
        let broker = FakeBroker()
        let router = TerminalContextToolRouter(broker: broker)
        let paneID = UUID().uuidString

        _ = try await router.call(
            tool: "list_commands",
            arguments: ["pane_id": .string(paneID), "limit": 20]
        )

        let forwardedCalls = await broker.capturedCalls()
        XCTAssertEqual(
            forwardedCalls,
            [
                .init(
                    method: .listCommands,
                    params: .object(["pane_id": .string(paneID), "limit": 20])
                ),
            ]
        )
    }

    func testListSurfacesAddsRepositoryGroupingOnlyInAdapter() async throws {
        let firstPane = UUID().uuidString
        let secondPane = UUID().uuidString
        let broker = FakeBroker(result: .object([
            "panes": .array([
                .object(["id": .string(firstPane), "cwd": "/repo/a"]),
                .object(["id": .string(secondPane), "cwd": "/repo/b"]),
            ]),
        ]))
        let router = TerminalContextToolRouter(
            broker: broker,
            repositoryLocator: FakeRepositoryLocator(
                roots: ["/repo/a": "/repo", "/repo/b": "/repo"]
            )
        )

        let result = try await router.call(tool: "list_surfaces", arguments: nil)
        let repositories = try XCTUnwrap(result.objectValue?["repositories"]?.arrayValue)
        XCTAssertEqual(repositories.count, 1)
        XCTAssertEqual(repositories[0].objectValue?["root"], "/repo")
        XCTAssertEqual(
            repositories[0].objectValue?["pane_ids"],
            .array([firstPane, secondPane].sorted().map(JSONValue.string))
        )
    }
}
