import Foundation

public protocol BrokerTransport: Sendable {
    func roundTrip(_ request: Data, timeoutMilliseconds: Int) async throws -> Data
    func close() async
}

public protocol BrokerCalling: Sendable {
    func call(_ method: BrokerMethod, params: JSONValue) async throws -> JSONValue
}

public actor TerminalContextBrokerClient: BrokerCalling {
    public static let maximumRequestBytes = 64 * 1024
    public static let ordinaryTimeoutMilliseconds = 10_000
    public static let waitDeadlineAllowanceMilliseconds = 5_000
    public static let actionTimeoutMilliseconds = 35_000

    private let transport: any BrokerTransport
    private let originPaneID: UUID
    private var nextRequestID: Int64 = 1
    private var negotiated = false

    public init(transport: any BrokerTransport, originPaneID: UUID) {
        self.transport = transport
        self.originPaneID = originPaneID
    }

    deinit {
        let transport = transport
        Task { await transport.close() }
    }

    public func call(
        _ method: BrokerMethod,
        params: JSONValue = .object([:])
    ) async throws -> JSONValue {
        if method != .hello, !negotiated {
            _ = try await negotiate()
        }

        let timeoutMilliseconds: Int
        if method == .waitForChange,
           case .object(let values) = params,
           let value = values["timeout_ms"]?.integerValue,
           value >= 0,
           value <= 60_000 {
            timeoutMilliseconds = Int(value) + Self.waitDeadlineAllowanceMilliseconds
        } else if method == .revealSurface || method == .createSurface {
            timeoutMilliseconds = Self.actionTimeoutMilliseconds
        } else {
            timeoutMilliseconds = Self.ordinaryTimeoutMilliseconds
        }
        return try await send(method, params: params, timeoutMilliseconds: timeoutMilliseconds)
    }

    public func shutdown() async {
        negotiated = false
        await transport.close()
    }

    private func negotiate() async throws -> JSONValue {
        let result = try await send(
            .hello,
            params: .object([
                "protocol_version": .object([
                    "major": 1,
                    "minor": 0,
                ]),
                "features": .array([
                    "terminal_context",
                    "attachments",
                    "reveal_surface",
                    "create_surface",
                ]),
                "origin_pane_id": .string(originPaneID.uuidString.lowercased()),
            ]),
            timeoutMilliseconds: Self.ordinaryTimeoutMilliseconds
        )
        negotiated = true
        return result
    }

    private func send(
        _ method: BrokerMethod,
        params: JSONValue,
        timeoutMilliseconds: Int
    ) async throws -> JSONValue {
        let id = nextRequestID
        guard nextRequestID < Int64.max else {
            throw AdapterError.unavailable("request identifier space exhausted")
        }
        nextRequestID += 1

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let request = try encoder.encode(BrokerRPCRequest(id: id, method: method, params: params))
        guard request.count <= Self.maximumRequestBytes else {
            throw AdapterError.requestTooLarge(maximumBytes: Self.maximumRequestBytes)
        }

        let responseData = try await transport.roundTrip(
            request,
            timeoutMilliseconds: timeoutMilliseconds
        )
        let response: BrokerRPCResponse
        do {
            response = try JSONDecoder().decode(BrokerRPCResponse.self, from: responseData)
        } catch {
            throw AdapterError.invalidBrokerResponse
        }
        return try response.validatedResult(expectedID: id)
    }
}
