import Foundation

extension TerminalContext {
    enum BrokerProtocolMethod: String, Codable, CaseIterable, Sendable {
        case hello
        case listSurfaces = "list_surfaces"
        case listCommands = "list_commands"
        case readCommand = "read_command"
        case waitForChange = "wait_for_change"
        case listAttachments = "list_attachments"
        case revealSurface = "reveal_surface"
        case createSurface = "create_surface"
    }

    enum JSONRPCID: Codable, Equatable, Hashable, Sendable {
        case integer(Int64)
        case string(String)

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let integer = try? container.decode(Int64.self) {
                self = .integer(integer)
                return
            }
            if let string = try? container.decode(String.self) {
                self = .string(string)
                return
            }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "JSON-RPC id must be an integer or string"
            )
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            switch self {
            case .integer(let value):
                try container.encode(value)
            case .string(let value):
                try container.encode(value)
            }
        }
    }

    enum JSONLineFramingError: Error, Equatable, Sendable {
        case emptyFrame
        case frameTooLarge(maximumBytes: Int)
        case tooManyFrames(maximumFrames: Int)
        case truncatedFrame(byteCount: Int)
    }

    /// Incrementally splits a byte stream into bounded JSONL payloads. The
    /// delimiter and an optional CR are not returned as part of the payload.
    struct JSONLineFramer: Sendable {
        static let defaultMaximumFrameBytes = 1024 * 1024
        static let defaultMaximumFramesPerAppend = 16

        let maximumFrameBytes: Int
        let maximumFramesPerAppend: Int
        private var pending = Data()

        init(
            maximumFrameBytes: Int = Self.defaultMaximumFrameBytes,
            maximumFramesPerAppend: Int = Self.defaultMaximumFramesPerAppend
        ) {
            precondition(maximumFrameBytes > 0, "JSONL frame limit must be positive")
            precondition(maximumFramesPerAppend > 0, "JSONL frame count must be positive")
            self.maximumFrameBytes = maximumFrameBytes
            self.maximumFramesPerAppend = maximumFramesPerAppend
        }

        mutating func append(_ bytes: Data) throws -> [Data] {
            var frames: [Data] = []

            for byte in bytes {
                if byte == 0x0A {
                    if pending.last == 0x0D {
                        pending.removeLast()
                    }
                    guard !pending.isEmpty else {
                        pending.removeAll(keepingCapacity: true)
                        throw JSONLineFramingError.emptyFrame
                    }

                    guard frames.count < maximumFramesPerAppend else {
                        pending.removeAll(keepingCapacity: false)
                        throw JSONLineFramingError.tooManyFrames(
                            maximumFrames: maximumFramesPerAppend
                        )
                    }
                    frames.append(pending)
                    pending.removeAll(keepingCapacity: true)
                    continue
                }

                pending.append(byte)
                let isPermittedTrailingCarriageReturn =
                    pending.count == maximumFrameBytes + 1 && pending.last == 0x0D
                guard pending.count <= maximumFrameBytes || isPermittedTrailingCarriageReturn else {
                    pending.removeAll(keepingCapacity: false)
                    throw JSONLineFramingError.frameTooLarge(
                        maximumBytes: maximumFrameBytes
                    )
                }
            }

            return frames
        }

        mutating func finish() throws {
            guard pending.isEmpty else {
                let byteCount = pending.count
                pending.removeAll(keepingCapacity: false)
                throw JSONLineFramingError.truncatedFrame(byteCount: byteCount)
            }
        }
    }

    struct BrokerProtocolVersion: Codable, Equatable, Sendable {
        static let current = BrokerProtocolVersion(major: 1, minor: 0)

        let major: UInt
        let minor: UInt
    }

    struct BrokerProtocolFeature: RawRepresentable, Codable, Equatable, Hashable, Sendable {
        static let terminalContext = BrokerProtocolFeature(rawValue: "terminal_context")
        static let attachments = BrokerProtocolFeature(rawValue: "attachments")
        static let revealSurface = BrokerProtocolFeature(rawValue: "reveal_surface")
        static let createSurface = BrokerProtocolFeature(rawValue: "create_surface")
        static let known: [BrokerProtocolFeature] = [
            .terminalContext,
            .attachments,
            .revealSurface,
            .createSurface,
        ]

        let rawValue: String

        init(rawValue: String) {
            self.rawValue = rawValue
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            self.init(rawValue: try container.decode(String.self))
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            try container.encode(rawValue)
        }
    }

    enum BrokerProtocolNegotiationError: Error, Equatable, Sendable {
        case incompatibleVersion(clientMajor: UInt, serverMajor: UInt)
    }

    struct HelloParams: Codable, Equatable, Sendable {
        let protocolVersion: BrokerProtocolVersion
        let features: [BrokerProtocolFeature]
        let originPaneID: PaneID

        enum CodingKeys: String, CodingKey {
            case protocolVersion = "protocol_version"
            case features
            case originPaneID = "origin_pane_id"
        }
    }

    struct HelloResult: Codable, Equatable, Sendable {
        let protocolVersion: BrokerProtocolVersion
        let features: [BrokerProtocolFeature]

        enum CodingKeys: String, CodingKey {
            case protocolVersion = "protocol_version"
            case features
        }
    }

    struct NoParams: Codable, Equatable, Sendable {}

    struct ListSurfacesResult: Codable, Equatable, Sendable {
        let topology: TopologySnapshot
        let panes: [PaneMetadata]
        let originPaneID: PaneID
        let revision: Revision

        enum CodingKeys: String, CodingKey {
            case topology
            case panes
            case originPaneID = "origin_pane_id"
            case revision
        }
    }

    struct ListCommandsParams: Codable, Equatable, Sendable {
        static let defaultLimit = 20
        static let maximumLimit = 100

        let paneID: PaneID
        let limit: Int

        enum CodingKeys: String, CodingKey {
            case paneID = "pane_id"
            case limit
        }

        init(paneID: PaneID, limit: Int = Self.defaultLimit) {
            self.paneID = paneID
            self.limit = limit
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.init(
                paneID: try container.decode(PaneID.self, forKey: .paneID),
                limit: try container.decodeIfPresent(Int.self, forKey: .limit) ?? Self.defaultLimit
            )
        }

        fileprivate func validate() throws {
            guard limit > 0, limit <= Self.maximumLimit else {
                throw BrokerParameterError.invalidListCommandLimit
            }
        }
    }

    struct ListCommandsResult: Codable, Equatable, Sendable {
        let commands: [CommandSummary]
    }

    struct ReadCommandParams: Codable, Equatable, Sendable {
        let paneID: PaneID
        let commandID: CommandID
        let maxBytes: Int
        let tailLines: Int?

        enum CodingKeys: String, CodingKey {
            case paneID = "pane_id"
            case commandID = "command_id"
            case maxBytes = "max_bytes"
            case tailLines = "tail_lines"
        }

        init(
            paneID: PaneID,
            commandID: CommandID,
            maxBytes: Int = CommandContentSnapshot.defaultMaxBytes,
            tailLines: Int? = nil
        ) {
            self.paneID = paneID
            self.commandID = commandID
            self.maxBytes = maxBytes
            self.tailLines = tailLines
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.init(
                paneID: try container.decode(PaneID.self, forKey: .paneID),
                commandID: try container.decode(CommandID.self, forKey: .commandID),
                maxBytes: try container.decodeIfPresent(Int.self, forKey: .maxBytes) ??
                    CommandContentSnapshot.defaultMaxBytes,
                tailLines: try container.decodeIfPresent(Int.self, forKey: .tailLines)
            )
        }

        fileprivate func validate() throws {
            guard maxBytes > 0, maxBytes <= CommandContentSnapshot.maximumBytes else {
                throw BrokerParameterError.invalidReadCommandLimit
            }
            guard tailLines.map({ $0 > 0 }) ?? true else {
                throw BrokerParameterError.invalidTailLineLimit
            }
        }
    }

    struct WaitForChangeParams: Codable, Equatable, Sendable {
        let afterRevision: Revision
        let timeoutMilliseconds: UInt64

        enum CodingKeys: String, CodingKey {
            case afterRevision = "after_revision"
            case timeoutMilliseconds = "timeout_ms"
        }

        init(
            afterRevision: Revision,
            timeoutMilliseconds: UInt64 = ChangeCoordinator.defaultTimeoutMilliseconds
        ) {
            self.afterRevision = afterRevision
            self.timeoutMilliseconds = timeoutMilliseconds
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.init(
                afterRevision: try container.decode(Revision.self, forKey: .afterRevision),
                timeoutMilliseconds: try container.decodeIfPresent(
                    UInt64.self,
                    forKey: .timeoutMilliseconds
                ) ?? ChangeCoordinator.defaultTimeoutMilliseconds
            )
        }

        fileprivate func validate() throws {
            guard timeoutMilliseconds <= ChangeCoordinator.maximumTimeoutMilliseconds else {
                throw BrokerParameterError.invalidWaitTimeout
            }
        }
    }

    enum AttachmentIdentity {}
    typealias AttachmentID = EphemeralID<AttachmentIdentity>

    enum AttachmentKind: String, Codable, Sendable {
        case selection
        case visibleScreen = "visible_screen"
    }

    struct Attachment: Codable, Equatable, Sendable {
        let id: AttachmentID
        let sourcePaneID: PaneID
        let kind: AttachmentKind
        let createdAt: Timestamp
        let text: String
        let trust: ContentTrust

        enum CodingKeys: String, CodingKey {
            case id
            case sourcePaneID = "source_pane_id"
            case kind
            case createdAt = "created_at"
            case text
            case trust
        }
    }

    struct ListAttachmentsResult: Codable, Equatable, Sendable {
        let attachments: [Attachment]
    }

    private struct ExactParameterKey: CodingKey {
        let stringValue: String
        let intValue: Int?

        init?(stringValue: String) {
            self.stringValue = stringValue
            self.intValue = nil
        }

        init?(intValue: Int) {
            self.stringValue = String(intValue)
            self.intValue = intValue
        }

        static func require(
            _ expectedKeys: Set<String>,
            from decoder: Decoder
        ) throws {
            let container = try decoder.container(keyedBy: Self.self)
            let actualKeys = Set(container.allKeys.map(\.stringValue))
            guard actualKeys == expectedKeys else {
                throw DecodingError.dataCorrupted(
                    .init(
                        codingPath: decoder.codingPath,
                        debugDescription: "Expected exactly parameters \(expectedKeys.sorted())"
                    )
                )
            }
        }
    }

    struct RevealSurfaceParams: Codable, Equatable, Sendable {
        let paneID: PaneID

        enum CodingKeys: String, CodingKey {
            case paneID = "pane_id"
        }

        init(paneID: PaneID) {
            self.paneID = paneID
        }

        init(from decoder: Decoder) throws {
            try ExactParameterKey.require([CodingKeys.paneID.rawValue], from: decoder)
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.init(paneID: try container.decode(PaneID.self, forKey: .paneID))
        }
    }

    enum ActionRequestStatus: String, Codable, Sendable {
        case pending
        case accepted
        case denied
        case expired
        case failed
    }

    struct RevealSurfaceResult: Codable, Equatable, Sendable {
        let status: ActionRequestStatus
    }

    enum SurfacePlacement: String, Codable, Hashable, Sendable {
        case tab
        case splitHorizontal = "split_horizontal"
        case splitVertical = "split_vertical"
    }

    struct CreateSurfaceParams: Codable, Equatable, Sendable {
        let sourcePaneID: PaneID
        let placement: SurfacePlacement

        enum CodingKeys: String, CodingKey {
            case sourcePaneID = "source_pane_id"
            case placement
        }

        init(sourcePaneID: PaneID, placement: SurfacePlacement) {
            self.sourcePaneID = sourcePaneID
            self.placement = placement
        }

        init(from decoder: Decoder) throws {
            try ExactParameterKey.require(
                [CodingKeys.sourcePaneID.rawValue, CodingKeys.placement.rawValue],
                from: decoder
            )
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.init(
                sourcePaneID: try container.decode(PaneID.self, forKey: .sourcePaneID),
                placement: try container.decode(SurfacePlacement.self, forKey: .placement)
            )
        }
    }

    struct CreateSurfaceResult: Codable, Equatable, Sendable {
        let status: ActionRequestStatus
        let paneID: PaneID?

        enum CodingKeys: String, CodingKey {
            case status
            case paneID = "pane_id"
        }
    }

    enum BrokerProtocolRequest: Equatable, Sendable {
        case hello(id: JSONRPCID, params: HelloParams)
        case listSurfaces(id: JSONRPCID, params: NoParams)
        case listCommands(id: JSONRPCID, params: ListCommandsParams)
        case readCommand(id: JSONRPCID, params: ReadCommandParams)
        case waitForChange(id: JSONRPCID, params: WaitForChangeParams)
        case listAttachments(id: JSONRPCID, params: NoParams)
        case revealSurface(id: JSONRPCID, params: RevealSurfaceParams)
        case createSurface(id: JSONRPCID, params: CreateSurfaceParams)

        var id: JSONRPCID {
            switch self {
            case .hello(let id, _),
                 .listSurfaces(let id, _),
                 .listCommands(let id, _),
                 .readCommand(let id, _),
                 .waitForChange(let id, _),
                 .listAttachments(let id, _),
                 .revealSurface(let id, _),
                 .createSurface(let id, _):
                return id
            }
        }

        var method: BrokerProtocolMethod {
            switch self {
            case .hello: .hello
            case .listSurfaces: .listSurfaces
            case .listCommands: .listCommands
            case .readCommand: .readCommand
            case .waitForChange: .waitForChange
            case .listAttachments: .listAttachments
            case .revealSurface: .revealSurface
            case .createSurface: .createSurface
            }
        }
    }

    enum BrokerProtocolErrorCode: String, Codable, Sendable {
        case parseError = "parse_error"
        case invalidRequest = "invalid_request"
        case methodNotFound = "method_not_found"
        case invalidParams = "invalid_params"
        case internalError = "internal_error"
        case serviceDisabled = "service_disabled"
        case incompatibleVersion = "incompatible_version"
        case unauthorizedClient = "unauthorized_client"
        case authorizationRequired = "authorization_required"
        case sharingRequired = "sharing_required"
        case privateContext = "private_context"
        case surfaceNotFound = "surface_not_found"
        case commandExpired = "command_expired"
        case selfObservationDenied = "self_observation_denied"
        case invalidRevision = "invalid_revision"
        case invalidTimeout = "invalid_timeout"
        case requestDenied = "request_denied"
        case rateLimited = "rate_limited"
        case overloaded
        case unavailable

        var jsonRPCCode: Int {
            switch self {
            case .parseError: -32700
            case .invalidRequest: -32600
            case .methodNotFound: -32601
            case .invalidParams: -32602
            case .internalError: -32603
            default: -32000
            }
        }

        var defaultMessage: String {
            switch self {
            case .parseError: "Invalid JSON"
            case .invalidRequest: "Invalid JSON-RPC request"
            case .methodNotFound: "Method not found"
            case .invalidParams: "Invalid method parameters"
            case .internalError: "Internal error"
            case .serviceDisabled: "Terminal context service is disabled"
            case .incompatibleVersion: "Protocol major versions are incompatible"
            case .unauthorizedClient: "Client identity is not authorized"
            case .authorizationRequired: "Connection requires authorization"
            case .sharingRequired: "Pane sharing is required"
            case .privateContext: "Pane is private"
            case .surfaceNotFound: "Surface was not found"
            case .commandExpired: "Command content is no longer available"
            case .selfObservationDenied: "Active agent command cannot observe itself"
            case .invalidRevision: "Revision is invalid"
            case .invalidTimeout: "Timeout is invalid"
            case .requestDenied: "Request was denied"
            case .rateLimited: "Request rate limit exceeded"
            case .overloaded: "Broker is overloaded"
            case .unavailable: "Terminal context is temporarily unavailable"
            }
        }
    }

    enum BrokerRetryHint: String, Codable, Sendable {
        case never
        case afterApproval = "after_approval"
        case afterDiscovery = "after_discovery"
        case afterUpgrade = "after_upgrade"
        case withBackoff = "with_backoff"
        case later
    }

    struct BrokerProtocolErrorData: Codable, Equatable, Sendable {
        let code: BrokerProtocolErrorCode
        let retry: BrokerRetryHint
        let retryAfterMilliseconds: UInt64?

        enum CodingKeys: String, CodingKey {
            case code
            case retry
            case retryAfterMilliseconds = "retry_after_ms"
        }
    }

    struct JSONRPCErrorObject: Codable, Equatable, Sendable {
        let code: Int
        let message: String
        let data: BrokerProtocolErrorData
    }

    struct JSONRPCErrorResponse: Codable, Equatable, Sendable {
        let jsonrpc: String
        let id: JSONRPCID?
        let error: JSONRPCErrorObject

        enum CodingKeys: String, CodingKey {
            case jsonrpc
            case id
            case error
        }

        init(id: JSONRPCID?, error: JSONRPCErrorObject) {
            self.jsonrpc = "2.0"
            self.id = id
            self.error = error
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let jsonrpc = try container.decode(String.self, forKey: .jsonrpc)
            guard jsonrpc == "2.0" else {
                throw DecodingError.dataCorruptedError(
                    forKey: .jsonrpc,
                    in: container,
                    debugDescription: "unsupported JSON-RPC version"
                )
            }
            self.jsonrpc = jsonrpc
            self.id = try container.decodeIfPresent(JSONRPCID.self, forKey: .id)
            self.error = try container.decode(JSONRPCErrorObject.self, forKey: .error)
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(jsonrpc, forKey: .jsonrpc)
            if let id {
                try container.encode(id, forKey: .id)
            } else {
                try container.encodeNil(forKey: .id)
            }
            try container.encode(error, forKey: .error)
        }
    }

    struct JSONRPCSuccessResponse<Result: Codable & Equatable & Sendable>:
        Codable,
        Equatable,
        Sendable {
        let jsonrpc: String
        let id: JSONRPCID
        let result: Result

        enum CodingKeys: String, CodingKey {
            case jsonrpc
            case id
            case result
        }

        init(id: JSONRPCID, result: Result) {
            self.jsonrpc = "2.0"
            self.id = id
            self.result = result
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let jsonrpc = try container.decode(String.self, forKey: .jsonrpc)
            guard jsonrpc == "2.0" else {
                throw DecodingError.dataCorruptedError(
                    forKey: .jsonrpc,
                    in: container,
                    debugDescription: "unsupported JSON-RPC version"
                )
            }
            self.jsonrpc = jsonrpc
            self.id = try container.decode(JSONRPCID.self, forKey: .id)
            self.result = try container.decode(Result.self, forKey: .result)
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(jsonrpc, forKey: .jsonrpc)
            try container.encode(id, forKey: .id)
            try container.encode(result, forKey: .result)
        }
    }

    struct BrokerRequestDecodingFailure: Error, Equatable, Sendable {
        enum Reason: Equatable, Sendable {
            case parseError
            case invalidRequest
            case unknownMethod(String)
            case invalidParams(BrokerProtocolMethod)
        }

        let reason: Reason
        let requestID: JSONRPCID?
    }

    private enum BrokerParameterError: Error {
        case invalidListCommandLimit
        case invalidReadCommandLimit
        case invalidTailLineLimit
        case invalidWaitTimeout
    }

    enum BrokerProtocolCodec {
        private struct RequestHeader: Decodable {
            let jsonrpc: String
            let id: JSONRPCID
            let method: String
        }

        private struct PartialRequestHeader: Decodable {
            let id: JSONRPCID?
        }

        private struct ParametersEnvelope<Params: Decodable>: Decodable {
            let params: Params?
        }

        private struct RequestEnvelope<Params: Encodable>: Encodable {
            let jsonrpc = "2.0"
            let id: JSONRPCID
            let method: BrokerProtocolMethod
            let params: Params
        }

        static func decodeRequest(_ data: Data) throws -> BrokerProtocolRequest {
            let decoder = JSONDecoder()
            let jsonObject: Any
            do {
                jsonObject = try JSONSerialization.jsonObject(with: data)
            } catch {
                throw BrokerRequestDecodingFailure(reason: .parseError, requestID: nil)
            }

            guard jsonObject is [String: Any] else {
                throw BrokerRequestDecodingFailure(reason: .invalidRequest, requestID: nil)
            }

            let requestID = try? decoder.decode(PartialRequestHeader.self, from: data).id
            let header: RequestHeader
            do {
                header = try decoder.decode(RequestHeader.self, from: data)
            } catch {
                throw BrokerRequestDecodingFailure(
                    reason: .invalidRequest,
                    requestID: requestID ?? nil
                )
            }

            guard header.jsonrpc == "2.0" else {
                throw BrokerRequestDecodingFailure(
                    reason: .invalidRequest,
                    requestID: header.id
                )
            }
            guard let method = BrokerProtocolMethod(rawValue: header.method) else {
                throw BrokerRequestDecodingFailure(
                    reason: .unknownMethod(header.method),
                    requestID: header.id
                )
            }

            do {
                switch method {
                case .hello:
                    return .hello(
                        id: header.id,
                        params: try decodeRequiredParams(HelloParams.self, from: data)
                    )
                case .listSurfaces:
                    return .listSurfaces(
                        id: header.id,
                        params: try decodeParams(NoParams.self, from: data) ?? NoParams()
                    )
                case .listCommands:
                    let params = try decodeRequiredParams(ListCommandsParams.self, from: data)
                    try params.validate()
                    return .listCommands(id: header.id, params: params)
                case .readCommand:
                    let params = try decodeRequiredParams(ReadCommandParams.self, from: data)
                    try params.validate()
                    return .readCommand(id: header.id, params: params)
                case .waitForChange:
                    let params = try decodeRequiredParams(WaitForChangeParams.self, from: data)
                    try params.validate()
                    return .waitForChange(id: header.id, params: params)
                case .listAttachments:
                    return .listAttachments(
                        id: header.id,
                        params: try decodeParams(NoParams.self, from: data) ?? NoParams()
                    )
                case .revealSurface:
                    return .revealSurface(
                        id: header.id,
                        params: try decodeRequiredParams(RevealSurfaceParams.self, from: data)
                    )
                case .createSurface:
                    return .createSurface(
                        id: header.id,
                        params: try decodeRequiredParams(CreateSurfaceParams.self, from: data)
                    )
                }
            } catch {
                throw BrokerRequestDecodingFailure(
                    reason: .invalidParams(method),
                    requestID: header.id
                )
            }
        }

        static func encodeRequest(_ request: BrokerProtocolRequest) throws -> Data {
            switch request {
            case .hello(let id, let params):
                try encodeRequest(id: id, method: .hello, params: params)
            case .listSurfaces(let id, let params):
                try encodeRequest(id: id, method: .listSurfaces, params: params)
            case .listCommands(let id, let params):
                try encodeRequest(id: id, method: .listCommands, params: params)
            case .readCommand(let id, let params):
                try encodeRequest(id: id, method: .readCommand, params: params)
            case .waitForChange(let id, let params):
                try encodeRequest(id: id, method: .waitForChange, params: params)
            case .listAttachments(let id, let params):
                try encodeRequest(id: id, method: .listAttachments, params: params)
            case .revealSurface(let id, let params):
                try encodeRequest(id: id, method: .revealSurface, params: params)
            case .createSurface(let id, let params):
                try encodeRequest(id: id, method: .createSurface, params: params)
            }
        }

        static func negotiateHello(
            _ params: HelloParams,
            serverVersion: BrokerProtocolVersion = .current,
            serverFeatures: Set<BrokerProtocolFeature> = Set(BrokerProtocolFeature.known)
        ) throws -> HelloResult {
            guard params.protocolVersion.major == serverVersion.major else {
                throw BrokerProtocolNegotiationError.incompatibleVersion(
                    clientMajor: params.protocolVersion.major,
                    serverMajor: serverVersion.major
                )
            }

            let clientFeatures = Set(params.features)
            let negotiatedFeatures = BrokerProtocolFeature.known.filter {
                clientFeatures.contains($0) && serverFeatures.contains($0)
            }
            return HelloResult(
                protocolVersion: BrokerProtocolVersion(
                    major: serverVersion.major,
                    minor: min(params.protocolVersion.minor, serverVersion.minor)
                ),
                features: negotiatedFeatures
            )
        }

        static func makeErrorResponse(
            id: JSONRPCID?,
            code: BrokerProtocolErrorCode,
            retry: BrokerRetryHint = .never,
            retryAfterMilliseconds: UInt64? = nil
        ) -> JSONRPCErrorResponse {
            JSONRPCErrorResponse(
                id: id,
                error: JSONRPCErrorObject(
                    code: code.jsonRPCCode,
                    message: code.defaultMessage,
                    data: BrokerProtocolErrorData(
                        code: code,
                        retry: retry,
                        retryAfterMilliseconds: retryAfterMilliseconds
                    )
                )
            )
        }

        static func errorResponse(
            for failure: BrokerRequestDecodingFailure
        ) -> JSONRPCErrorResponse {
            let code: BrokerProtocolErrorCode
            switch failure.reason {
            case .parseError:
                code = .parseError
            case .invalidRequest:
                code = .invalidRequest
            case .unknownMethod:
                code = .methodNotFound
            case .invalidParams:
                code = .invalidParams
            }
            return makeErrorResponse(id: failure.requestID, code: code)
        }

        private static func decodeParams<Params: Decodable>(
            _ type: Params.Type,
            from data: Data
        ) throws -> Params? {
            try JSONDecoder().decode(ParametersEnvelope<Params>.self, from: data).params
        }

        private static func decodeRequiredParams<Params: Decodable>(
            _ type: Params.Type,
            from data: Data
        ) throws -> Params {
            guard let params = try decodeParams(type, from: data) else {
                throw BrokerParameterError.invalidReadCommandLimit
            }
            return params
        }

        private static func encodeRequest<Params: Encodable>(
            id: JSONRPCID,
            method: BrokerProtocolMethod,
            params: Params
        ) throws -> Data {
            try JSONEncoder().encode(
                RequestEnvelope(id: id, method: method, params: params)
            )
        }
    }
}
