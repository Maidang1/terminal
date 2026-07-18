import Foundation

public actor TerminalContextToolRouter {
    private let broker: any BrokerCalling
    private let repositoryLocator: any RepositoryLocating

    public init(
        broker: any BrokerCalling,
        repositoryLocator: any RepositoryLocating = FilesystemRepositoryLocator()
    ) {
        self.broker = broker
        self.repositoryLocator = repositoryLocator
    }

    public func call(
        tool name: String,
        arguments: [String: JSONValue]?
    ) async throws -> JSONValue {
        guard let method = BrokerMethod(rawValue: name), method != .hello else {
            throw AdapterError.invalidArguments("unknown tool")
        }
        let values = arguments ?? [:]
        let params = try validatedParameters(for: method, values: values)
        let result = try await broker.call(method, params: params)
        if method == .listSurfaces {
            return RepositoryGrouping.addingGroups(to: result, locator: repositoryLocator)
        }
        return result
    }

    private func validatedParameters(
        for method: BrokerMethod,
        values: [String: JSONValue]
    ) throws -> JSONValue {
        switch method {
        case .hello:
            throw AdapterError.invalidArguments("hello is internal")
        case .listSurfaces, .listAttachments:
            try requireKeys(values, allowed: [])
            return .object([:])
        case .listCommands:
            try requireKeys(values, allowed: ["pane_id", "limit"])
            _ = try uuid("pane_id", in: values)
            if let limit = values["limit"] {
                _ = try integer(limit, named: "limit", range: 1...100)
            }
            return .object(values)
        case .readCommand:
            try requireKeys(
                values,
                allowed: ["pane_id", "command_id", "max_bytes", "tail_lines"]
            )
            _ = try uuid("pane_id", in: values)
            _ = try uuid("command_id", in: values)
            if let maximum = values["max_bytes"] {
                _ = try integer(maximum, named: "max_bytes", range: 1...1_048_576)
            }
            if let tailLines = values["tail_lines"], tailLines != .null {
                throw AdapterError.invalidArguments("tail_lines must be null in V1")
            }
            return .object(values)
        case .waitForChange:
            try requireKeys(values, allowed: ["after_revision", "timeout_ms"])
            guard let revision = values["after_revision"] else {
                throw AdapterError.invalidArguments("after_revision is required")
            }
            _ = try integer(revision, named: "after_revision", range: 0...Int64.max)
            if let timeout = values["timeout_ms"] {
                _ = try integer(timeout, named: "timeout_ms", range: 0...60_000)
            }
            return .object(values)
        case .revealSurface:
            try requireKeys(values, allowed: ["pane_id"])
            _ = try uuid("pane_id", in: values)
            return .object(values)
        case .createSurface:
            try requireKeys(values, allowed: ["source_pane_id", "placement"])
            _ = try uuid("source_pane_id", in: values)
            guard let placement = values["placement"]?.stringValue,
                  ["tab", "split_horizontal", "split_vertical"].contains(placement) else {
                throw AdapterError.invalidArguments("placement is invalid")
            }
            return .object(values)
        }
    }

    private func requireKeys(
        _ values: [String: JSONValue],
        allowed: Set<String>
    ) throws {
        let unexpected = Set(values.keys).subtracting(allowed)
        guard unexpected.isEmpty else {
            throw AdapterError.invalidArguments(
                "unexpected fields: \(unexpected.sorted().joined(separator: ", "))"
            )
        }
    }

    private func uuid(
        _ name: String,
        in values: [String: JSONValue]
    ) throws -> UUID {
        guard let value = values[name]?.stringValue,
              let identifier = UUID(uuidString: value) else {
            throw AdapterError.invalidArguments("\(name) must be a UUID")
        }
        return identifier
    }

    private func integer(
        _ value: JSONValue,
        named name: String,
        range: ClosedRange<Int64>
    ) throws -> Int64 {
        guard let integer = value.integerValue, range.contains(integer) else {
            throw AdapterError.invalidArguments("\(name) is outside its allowed range")
        }
        return integer
    }
}
