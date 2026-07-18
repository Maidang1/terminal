import Foundation

public struct AdapterToolDefinition: Equatable, Sendable {
    public let name: String
    public let description: String
    public let inputSchema: JSONValue
    public let readOnly: Bool

    public init(
        name: String,
        description: String,
        inputSchema: JSONValue,
        readOnly: Bool
    ) {
        self.name = name
        self.description = description
        self.inputSchema = inputSchema
        self.readOnly = readOnly
    }
}

public enum TerminalContextToolCatalog {
    public static let definitions: [AdapterToolDefinition] = [
        AdapterToolDefinition(
            name: BrokerMethod.listSurfaces.rawValue,
            description: "List non-private terminal surfaces and allowlisted metadata in this App instance.",
            inputSchema: emptyObjectSchema,
            readOnly: true
        ),
        AdapterToolDefinition(
            name: BrokerMethod.listCommands.rawValue,
            description: "List bounded semantic command summaries for an authorized terminal pane.",
            inputSchema: objectSchema(
                properties: [
                    "pane_id": uuidSchema,
                    "limit": integerSchema(minimum: 1, maximum: 100),
                ],
                required: ["pane_id"]
            ),
            readOnly: true
        ),
        AdapterToolDefinition(
            name: BrokerMethod.readCommand.rawValue,
            description: "Read bounded untrusted text for one authorized semantic command block.",
            inputSchema: objectSchema(
                properties: [
                    "pane_id": uuidSchema,
                    "command_id": uuidSchema,
                    "max_bytes": integerSchema(minimum: 1, maximum: 1_048_576),
                    "tail_lines": .object(["type": "null"]),
                ],
                required: ["pane_id", "command_id"]
            ),
            readOnly: true
        ),
        AdapterToolDefinition(
            name: BrokerMethod.waitForChange.rawValue,
            description: "Wait once for a bounded terminal context revision change.",
            inputSchema: objectSchema(
                properties: [
                    "after_revision": integerSchema(minimum: 0, maximum: Int64.max),
                    "timeout_ms": integerSchema(minimum: 0, maximum: 60_000),
                ],
                required: ["after_revision"]
            ),
            readOnly: true
        ),
        AdapterToolDefinition(
            name: BrokerMethod.listAttachments.rawValue,
            description: "Consume immutable terminal text attachments explicitly shared with this Agent session.",
            inputSchema: emptyObjectSchema,
            readOnly: true
        ),
        AdapterToolDefinition(
            name: BrokerMethod.revealSurface.rawValue,
            description: "Request a non-focusing visual reveal of an existing terminal pane.",
            inputSchema: objectSchema(
                properties: ["pane_id": uuidSchema],
                required: ["pane_id"]
            ),
            readOnly: false
        ),
        AdapterToolDefinition(
            name: BrokerMethod.createSurface.rawValue,
            description: "Request a confirmed tab or split that clones only an existing pane directory.",
            inputSchema: objectSchema(
                properties: [
                    "source_pane_id": uuidSchema,
                    "placement": .object([
                        "type": "string",
                        "enum": .array(["tab", "split_horizontal", "split_vertical"]),
                    ]),
                ],
                required: ["source_pane_id", "placement"]
            ),
            readOnly: false
        ),
    ]

    public static let names = Set(definitions.map(\.name))

    private static let emptyObjectSchema: JSONValue = objectSchema(
        properties: [:],
        required: []
    )

    private static let uuidSchema: JSONValue = .object([
        "type": "string",
        "format": "uuid",
    ])

    private static func integerSchema(minimum: Int64, maximum: Int64) -> JSONValue {
        .object([
            "type": "integer",
            "minimum": .integer(minimum),
            "maximum": .integer(maximum),
        ])
    }

    private static func objectSchema(
        properties: [String: JSONValue],
        required: [String]
    ) -> JSONValue {
        .object([
            "type": "object",
            "properties": .object(properties),
            "required": .array(required.map(JSONValue.string)),
            "additionalProperties": false,
        ])
    }
}
