import Foundation

public enum BrokerMethod: String, CaseIterable, Sendable {
    case hello
    case listSurfaces = "list_surfaces"
    case listCommands = "list_commands"
    case readCommand = "read_command"
    case waitForChange = "wait_for_change"
    case listAttachments = "list_attachments"
    case revealSurface = "reveal_surface"
    case createSurface = "create_surface"
}

public struct BrokerRPCRequest: Encodable, Equatable, Sendable {
    public let jsonrpc = "2.0"
    public let id: Int64
    public let method: String
    public let params: JSONValue

    public init(id: Int64, method: BrokerMethod, params: JSONValue) {
        self.id = id
        self.method = method.rawValue
        self.params = params
    }
}

public struct BrokerRemoteError: Error, Codable, Equatable, Sendable {
    public struct Details: Codable, Equatable, Sendable {
        public let code: String
        public let retry: String
        public let retryAfterMilliseconds: UInt64?

        enum CodingKeys: String, CodingKey {
            case code
            case retry
            case retryAfterMilliseconds = "retry_after_ms"
        }
    }

    public let code: Int
    public let message: String
    public let data: Details
}

public struct BrokerRPCResponse: Decodable, Equatable, Sendable {
    public let jsonrpc: String
    public let id: Int64?
    public let result: JSONValue?
    public let error: BrokerRemoteError?

    public func validatedResult(expectedID: Int64) throws -> JSONValue {
        guard jsonrpc == "2.0", id == expectedID else {
            throw AdapterError.invalidBrokerResponse
        }
        if let error { throw error }
        guard let result else { throw AdapterError.invalidBrokerResponse }
        return result
    }
}

public enum AdapterError: Error, Equatable, Sendable, CustomStringConvertible {
    case unavailable(String)
    case invalidConfiguration(String)
    case invalidArguments(String)
    case invalidBrokerResponse
    case requestTooLarge(maximumBytes: Int)
    case responseTooLarge(maximumBytes: Int)
    case connectionClosed
    case deadlineExceeded
    case unauthorizedBroker
    case systemCall(operation: String, code: Int32)

    public var description: String {
        switch self {
        case .unavailable(let reason):
            "Terminal Context unavailable: \(reason)"
        case .invalidConfiguration(let reason):
            "Invalid Terminal Context configuration: \(reason)"
        case .invalidArguments(let reason):
            "Invalid tool arguments: \(reason)"
        case .invalidBrokerResponse:
            "Broker returned an invalid response"
        case .requestTooLarge(let maximumBytes):
            "Broker request exceeded \(maximumBytes) bytes"
        case .responseTooLarge(let maximumBytes):
            "Broker response exceeded \(maximumBytes) bytes"
        case .connectionClosed:
            "Broker closed the connection"
        case .deadlineExceeded:
            "Broker request deadline exceeded"
        case .unauthorizedBroker:
            "Socket peer is not the bundled Terminal Context broker"
        case .systemCall(let operation, let code):
            "\(operation) failed with errno \(code)"
        }
    }
}

public struct AdapterRuntimeConfiguration: Equatable, Sendable {
    public static let socketVariable = "TERMINAL_CONTEXT_SOCKET"
    public static let paneVariable = "TERMINAL_PANE_ID"

    public let socketPath: String
    public let originPaneID: UUID

    public init(socketPath: String, originPaneID: UUID) throws {
        guard socketPath.utf8.count <= 103, socketPath.hasPrefix("/") else {
            throw AdapterError.invalidConfiguration("socket path is not a bounded absolute path")
        }
        self.socketPath = socketPath
        self.originPaneID = originPaneID
    }

    public static func load(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> AdapterRuntimeConfiguration {
        guard let socketPath = environment[socketVariable], !socketPath.isEmpty else {
            throw AdapterError.unavailable("launch this Codex process inside an enabled terminal pane")
        }
        guard let paneValue = environment[paneVariable], let paneID = UUID(uuidString: paneValue) else {
            throw AdapterError.unavailable("origin pane discovery metadata is missing")
        }
        return try AdapterRuntimeConfiguration(socketPath: socketPath, originPaneID: paneID)
    }
}
