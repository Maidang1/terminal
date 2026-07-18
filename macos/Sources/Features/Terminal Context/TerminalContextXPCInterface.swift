#if os(macOS)

import Foundation
import Security

/// Objective-C/XPC-safe boundary between Ghostty and its bundled broker
/// service. Each operation is method-level and typed; external JSON is never
/// forwarded to the App process.
@objc(TerminalContextXPCServiceProtocol)
protocol TerminalContextXPCServiceProtocol {
    func ping(reply: @escaping (Int, NSString) -> Void)

    func configure(
        sessionID: NSUUID,
        configuration: NSData,
        reply: @escaping (Bool, NSError?) -> Void
    )

    func start(
        sessionID: NSUUID,
        reply: @escaping (NSString?, NSError?) -> Void
    )

    func stop(
        sessionID: NSUUID,
        reply: @escaping (Bool, NSError?) -> Void
    )

    func resolveAuthorization(
        agentSessionID: NSUUID,
        allow: Bool,
        reply: @escaping (Bool, NSError?) -> Void
    )

    func resolveShare(
        requestID: NSUUID,
        allow: Bool,
        reply: @escaping (Bool, NSError?) -> Void
    )

    func completeAction(
        requestID: NSUUID,
        status: NSString,
        createdPaneID: NSUUID?,
        reply: @escaping (Bool, NSError?) -> Void
    )

    func beginActionExecution(
        requestID: NSUUID,
        reply: @escaping (Bool, Double, NSError?) -> Void
    )

    func offerAttachment(
        agentSessionID: NSUUID,
        sourcePaneID: NSUUID,
        kind: NSString,
        text: NSData,
        reply: @escaping (NSData?, NSError?) -> Void
    )
}

@objc(TerminalContextXPCAppProviderProtocol)
protocol TerminalContextXPCAppProviderProtocol: AnyObject {
    func contextSnapshot(
        reply: @escaping (NSData?, NSError?) -> Void
    )

    func commandSummaries(
        paneID: NSUUID,
        limit: Int,
        reply: @escaping (NSData?, NSError?) -> Void
    )

    func commandContent(
        paneID: NSUUID,
        commandID: NSUUID,
        maximumBytes: Int,
        reply: @escaping (NSData?, NSError?) -> Void
    )

    func waitForChange(
        waitID: NSUUID,
        agentSessionID: NSUUID,
        afterRevision: UInt64,
        timeoutMilliseconds: UInt64,
        reply: @escaping (NSData?, NSError?) -> Void
    )

    func cancelWait(waitID: NSUUID)

    func requestAuthorization(
        agentSessionID: NSUUID,
        originPaneID: NSUUID
    )

    func requestShare(
        agentSessionID: NSUUID,
        requestID: NSUUID,
        paneID: NSUUID
    )

    func requestRevealSurface(
        agentSessionID: NSUUID,
        requestID: NSUUID,
        paneID: NSUUID,
        expiresAt: Double
    )

    func requestCreateSurface(
        agentSessionID: NSUUID,
        requestID: NSUUID,
        sourcePaneID: NSUUID,
        placement: NSString,
        expiresAt: Double
    )

    func cancelAction(requestID: NSUUID)

    func sessionEnded(agentSessionID: NSUUID)
}

enum TerminalContextXPCInterface {
    static let serviceName = "com.mitchellh.ghostty.TerminalContextBrokerService"
    static let serviceBundleName = "TerminalContextBrokerService.xpc"
    static let protocolVersion = 1

    static func makeServiceInterface() -> NSXPCInterface {
        NSXPCInterface(with: TerminalContextXPCServiceProtocol.self)
    }

    static func makeAppProviderInterface() -> NSXPCInterface {
        NSXPCInterface(with: TerminalContextXPCAppProviderProtocol.self)
    }
}

struct TerminalContextXPCContextSnapshot: Codable, Equatable, Sendable {
    let isEnabled: Bool
    let topology: TerminalContext.TopologySnapshot
    let panes: [TerminalContext.PaneMetadata]

    enum CodingKeys: String, CodingKey {
        case isEnabled = "is_enabled"
        case topology
        case panes
    }
}

struct TerminalContextXPCCommandSummaries: Codable, Equatable, Sendable {
    let commands: [TerminalContext.CommandSummary]
}

struct TerminalContextXPCAttachmentReceipt: Codable, Equatable, Sendable {
    let id: TerminalContext.AttachmentID
    let sourcePaneID: TerminalContext.PaneID
    let kind: TerminalContext.AttachmentKind
    let createdAt: TerminalContext.Timestamp

    enum CodingKeys: String, CodingKey {
        case id
        case sourcePaneID = "source_pane_id"
        case kind
        case createdAt = "created_at"
    }
}

enum TerminalContextXPCProviderPayload {
    static let maximumContextBytes = 512 * 1024
    static let maximumCommandSummariesBytes = 512 * 1024
    static let maximumCommandContentBytes =
        TerminalContext.CommandContentSnapshot.maximumBytes + 64 * 1024
    static let maximumWaitResultBytes = 64 * 1024
    static let maximumAttachmentReceiptBytes = 64 * 1024
    static let maximumPanes = 256
    static let maximumCommands = 100
    static let maximumChangePaneIDs = 100

    static func encode<Value: Encodable>(
        _ value: Value,
        maximumBytes: Int
    ) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(value)
        guard data.count <= maximumBytes else {
            throw TerminalContextXPCProviderError.payloadTooLarge(
                actualBytes: data.count,
                maximumBytes: maximumBytes
            )
        }
        return data
    }

    static func decode<Value: Decodable>(
        _ type: Value.Type,
        from data: Data,
        maximumBytes: Int
    ) throws -> Value {
        guard data.count <= maximumBytes else {
            throw TerminalContextXPCProviderError.payloadTooLarge(
                actualBytes: data.count,
                maximumBytes: maximumBytes
            )
        }
        return try JSONDecoder().decode(type, from: data)
    }
}

enum TerminalContextXPCProviderError: Error, Equatable, CustomNSError {
    case unavailable
    case contextDisabled
    case privateContext
    case invalidRequest
    case timedOut
    case futureRevision
    case cancelled
    case payloadTooLarge(actualBytes: Int, maximumBytes: Int)

    static let errorDomain = "com.mitchellh.ghostty.TerminalContextAppProvider"

    var errorCode: Int {
        switch self {
        case .unavailable: 1
        case .contextDisabled: 2
        case .privateContext: 3
        case .invalidRequest: 4
        case .timedOut: 5
        case .payloadTooLarge: 6
        case .futureRevision: 7
        case .cancelled: 8
        }
    }

    var errorUserInfo: [String: Any] {
        let description = switch self {
        case .unavailable:
            "The App context provider is unavailable."
        case .contextDisabled:
            "Terminal Context is disabled."
        case .privateContext:
            "The requested pane is private."
        case .invalidRequest:
            "The App context provider request is invalid."
        case .timedOut:
            "The App context provider did not reply before its deadline."
        case .futureRevision:
            "The requested Terminal Context revision is in the future."
        case .cancelled:
            "The App context provider request was cancelled."
        case .payloadTooLarge:
            "The App context provider payload exceeds its method limit."
        }
        return [NSLocalizedDescriptionKey: description]
    }

    static func from(_ error: NSError) -> TerminalContextXPCProviderError? {
        guard error.domain == errorDomain else { return nil }
        switch error.code {
        case 1: return .unavailable
        case 2: return .contextDisabled
        case 3: return .privateContext
        case 4: return .invalidRequest
        case 5: return .timedOut
        case 6:
            return .payloadTooLarge(actualBytes: 0, maximumBytes: 0)
        case 7: return .futureRevision
        case 8: return .cancelled
        default:
            return nil
        }
    }
}

final class TerminalContextXPCUnavailableAppProvider:
    NSObject,
    TerminalContextXPCAppProviderProtocol {
    private func unavailable(_ reply: @escaping (NSData?, NSError?) -> Void) {
        reply(nil, TerminalContextXPCProviderError.unavailable as NSError)
    }

    func contextSnapshot(reply: @escaping (NSData?, NSError?) -> Void) {
        unavailable(reply)
    }

    func commandSummaries(
        paneID: NSUUID,
        limit: Int,
        reply: @escaping (NSData?, NSError?) -> Void
    ) {
        unavailable(reply)
    }

    func commandContent(
        paneID: NSUUID,
        commandID: NSUUID,
        maximumBytes: Int,
        reply: @escaping (NSData?, NSError?) -> Void
    ) {
        unavailable(reply)
    }

    func waitForChange(
        waitID: NSUUID,
        agentSessionID: NSUUID,
        afterRevision: UInt64,
        timeoutMilliseconds: UInt64,
        reply: @escaping (NSData?, NSError?) -> Void
    ) {
        unavailable(reply)
    }

    func cancelWait(waitID: NSUUID) {}

    func requestAuthorization(agentSessionID: NSUUID, originPaneID: NSUUID) {}

    func requestShare(
        agentSessionID: NSUUID,
        requestID: NSUUID,
        paneID: NSUUID
    ) {}

    func requestRevealSurface(
        agentSessionID: NSUUID,
        requestID: NSUUID,
        paneID: NSUUID,
        expiresAt: Double
    ) {}

    func requestCreateSurface(
        agentSessionID: NSUUID,
        requestID: NSUUID,
        sourcePaneID: NSUUID,
        placement: NSString,
        expiresAt: Double
    ) {}

    func cancelAction(requestID: NSUUID) {}

    func sessionEnded(agentSessionID: NSUUID) {}
}

struct TerminalContextXPCCodeIdentity: Equatable, Sendable {
    let executableURL: URL
    let cdHash: Data
    let isAdHoc: Bool
}

struct TerminalContextXPCPeerIdentity: Equatable, Sendable {
    let effectiveUserIdentifier: uid_t
    let processIdentifier: pid_t
    let auditSessionIdentifier: Int32
    let codeIdentity: TerminalContextXPCCodeIdentity
}

enum TerminalContextXPCSecurityError: Error, Equatable {
    case invalidCDHashLength(Int)
    case invalidServiceBundleLocation(URL)
    case missingBundleExecutable(URL)
    case malformedSigningInformation(URL)
    case codeIsNotAdHoc(URL)
    case invalidProcessIdentifier(pid_t)
    case invalidAuditSessionIdentifier(Int32)
    case userIdentifierMismatch(expected: uid_t, actual: uid_t)
    case executablePathMismatch(expected: URL, actual: URL)
    case cdHashMismatch
    case securityFramework(operation: String, status: OSStatus)
}

enum TerminalContextXPCCodeSigning {
    static let cdHashByteCount = 20

    static func requirement(for cdHash: Data) throws -> String {
        guard cdHash.count == cdHashByteCount else {
            throw TerminalContextXPCSecurityError.invalidCDHashLength(cdHash.count)
        }

        let hexadecimal = cdHash.map { String(format: "%02x", $0) }.joined()
        let source = "cdhash H\"\(hexadecimal)\""
        var parsedRequirement: SecRequirement?
        let status = SecRequirementCreateWithString(
            source as CFString,
            SecCSFlags(),
            &parsedRequirement
        )
        guard status == errSecSuccess, parsedRequirement != nil else {
            throw TerminalContextXPCSecurityError.securityFramework(
                operation: "SecRequirementCreateWithString",
                status: status
            )
        }
        return source
    }

    static func embeddedServiceBundleURL(in appBundleURL: URL) -> URL {
        appBundleURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("XPCServices", isDirectory: true)
            .appendingPathComponent(
                TerminalContextXPCInterface.serviceBundleName,
                isDirectory: true
            )
    }

    static func containingApplicationBundleURL(
        for serviceBundleURL: URL
    ) throws -> URL {
        let serviceURL = canonicalURL(serviceBundleURL)
        let xpcServicesURL = serviceURL.deletingLastPathComponent()
        let contentsURL = xpcServicesURL.deletingLastPathComponent()
        let appBundleURL = contentsURL.deletingLastPathComponent()

        guard serviceURL.lastPathComponent == TerminalContextXPCInterface.serviceBundleName,
              xpcServicesURL.lastPathComponent == "XPCServices",
              contentsURL.lastPathComponent == "Contents",
              appBundleURL.pathExtension == "app" else {
            throw TerminalContextXPCSecurityError.invalidServiceBundleLocation(serviceURL)
        }
        return appBundleURL
    }

    static func validatedStaticIdentity(
        forBundleAt bundleURL: URL
    ) throws -> TerminalContextXPCCodeIdentity {
        let expectedExecutableURL = try executableURL(forBundleAt: bundleURL)
        let identity = try staticIdentity(forBundleAt: bundleURL)

        guard identity.isAdHoc else {
            throw TerminalContextXPCSecurityError.codeIsNotAdHoc(identity.executableURL)
        }
        guard canonicalURL(identity.executableURL) == canonicalURL(expectedExecutableURL) else {
            throw TerminalContextXPCSecurityError.executablePathMismatch(
                expected: canonicalURL(expectedExecutableURL),
                actual: canonicalURL(identity.executableURL)
            )
        }
        return identity
    }

    static func validatedStaticIdentity(
        forExecutableAt executableURL: URL
    ) throws -> TerminalContextXPCCodeIdentity {
        let expectedExecutableURL = canonicalURL(executableURL)
        let identity = try staticIdentity(at: expectedExecutableURL)

        guard identity.isAdHoc else {
            throw TerminalContextXPCSecurityError.codeIsNotAdHoc(identity.executableURL)
        }
        guard canonicalURL(identity.executableURL) == expectedExecutableURL else {
            throw TerminalContextXPCSecurityError.executablePathMismatch(
                expected: expectedExecutableURL,
                actual: canonicalURL(identity.executableURL)
            )
        }
        return identity
    }

    static func dynamicIdentity(
        for processIdentifier: pid_t
    ) throws -> TerminalContextXPCCodeIdentity {
        guard processIdentifier > 0 else {
            throw TerminalContextXPCSecurityError.invalidProcessIdentifier(processIdentifier)
        }

        let attributes = [
            kSecGuestAttributePid: NSNumber(value: processIdentifier),
        ] as CFDictionary
        var dynamicCode: SecCode?
        var status = SecCodeCopyGuestWithAttributes(
            nil,
            attributes,
            SecCSFlags(),
            &dynamicCode
        )
        guard status == errSecSuccess, let dynamicCode else {
            throw TerminalContextXPCSecurityError.securityFramework(
                operation: "SecCodeCopyGuestWithAttributes",
                status: status
            )
        }

        status = SecCodeCheckValidity(dynamicCode, SecCSFlags(), nil)
        guard status == errSecSuccess else {
            throw TerminalContextXPCSecurityError.securityFramework(
                operation: "SecCodeCheckValidity",
                status: status
            )
        }

        var staticCode: SecStaticCode?
        status = SecCodeCopyStaticCode(
            dynamicCode,
            SecCSFlags(),
            &staticCode
        )
        guard status == errSecSuccess, let staticCode else {
            throw TerminalContextXPCSecurityError.securityFramework(
                operation: "SecCodeCopyStaticCode",
                status: status
            )
        }
        try validate(staticCode, operation: "SecStaticCodeCheckValidity(dynamic)")
        return try identity(from: staticCode)
    }

    static func validate(
        peer: TerminalContextXPCPeerIdentity,
        expectedUserIdentifier: uid_t,
        expectedCodeIdentity: TerminalContextXPCCodeIdentity
    ) throws {
        guard peer.processIdentifier > 0 else {
            throw TerminalContextXPCSecurityError.invalidProcessIdentifier(
                peer.processIdentifier
            )
        }
        guard peer.auditSessionIdentifier >= 0 else {
            throw TerminalContextXPCSecurityError.invalidAuditSessionIdentifier(
                peer.auditSessionIdentifier
            )
        }
        guard peer.effectiveUserIdentifier == expectedUserIdentifier else {
            throw TerminalContextXPCSecurityError.userIdentifierMismatch(
                expected: expectedUserIdentifier,
                actual: peer.effectiveUserIdentifier
            )
        }
        guard expectedCodeIdentity.isAdHoc else {
            throw TerminalContextXPCSecurityError.codeIsNotAdHoc(
                expectedCodeIdentity.executableURL
            )
        }
        guard peer.codeIdentity.isAdHoc else {
            throw TerminalContextXPCSecurityError.codeIsNotAdHoc(
                peer.codeIdentity.executableURL
            )
        }

        let expectedExecutableURL = canonicalURL(expectedCodeIdentity.executableURL)
        let actualExecutableURL = canonicalURL(peer.codeIdentity.executableURL)
        guard actualExecutableURL == expectedExecutableURL else {
            throw TerminalContextXPCSecurityError.executablePathMismatch(
                expected: expectedExecutableURL,
                actual: actualExecutableURL
            )
        }
        guard peer.codeIdentity.cdHash == expectedCodeIdentity.cdHash else {
            throw TerminalContextXPCSecurityError.cdHashMismatch
        }
    }

    static func canonicalURL(_ url: URL) -> URL {
        url.standardizedFileURL.resolvingSymlinksInPath()
    }

    static func contains(_ candidateURL: URL, in directoryURL: URL) -> Bool {
        let candidateComponents = canonicalURL(candidateURL).pathComponents
        let directoryComponents = canonicalURL(directoryURL).pathComponents
        return candidateComponents.count > directoryComponents.count &&
            candidateComponents.starts(with: directoryComponents)
    }

    private static func staticIdentity(
        forBundleAt bundleURL: URL
    ) throws -> TerminalContextXPCCodeIdentity {
        try staticIdentity(at: canonicalURL(bundleURL))
    }

    private static func staticIdentity(
        at url: URL
    ) throws -> TerminalContextXPCCodeIdentity {
        var staticCode: SecStaticCode?
        let status = SecStaticCodeCreateWithPath(
            canonicalURL(url) as CFURL,
            SecCSFlags(),
            &staticCode
        )
        guard status == errSecSuccess, let staticCode else {
            throw TerminalContextXPCSecurityError.securityFramework(
                operation: "SecStaticCodeCreateWithPath",
                status: status
            )
        }

        try validate(staticCode, operation: "SecStaticCodeCheckValidity(static)")
        return try identity(from: staticCode)
    }

    private static func validate(
        _ staticCode: SecStaticCode,
        operation: String
    ) throws {
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate)
        let status = SecStaticCodeCheckValidity(staticCode, flags, nil)
        guard status == errSecSuccess else {
            throw TerminalContextXPCSecurityError.securityFramework(
                operation: operation,
                status: status
            )
        }
    }

    private static func identity(
        from staticCode: SecStaticCode
    ) throws -> TerminalContextXPCCodeIdentity {
        var signingInformation: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        let status = SecCodeCopySigningInformation(
            staticCode,
            flags,
            &signingInformation
        )
        guard status == errSecSuccess,
              let information = signingInformation as? [CFString: Any],
              let executableURL = information[kSecCodeInfoMainExecutable] as? URL,
              let cdHash = information[kSecCodeInfoUnique] as? Data,
              let signatureFlags = information[kSecCodeInfoFlags] as? NSNumber,
              cdHash.count == cdHashByteCount else {
            let partialInformation = signingInformation as? [CFString: Any]
            let path = partialInformation?[kSecCodeInfoMainExecutable] as? URL ??
                URL(fileURLWithPath: "/")
            if status != errSecSuccess {
                throw TerminalContextXPCSecurityError.securityFramework(
                    operation: "SecCodeCopySigningInformation",
                    status: status
                )
            }
            throw TerminalContextXPCSecurityError.malformedSigningInformation(path)
        }

        let codeFlags = SecCodeSignatureFlags(rawValue: signatureFlags.uint32Value)
        return TerminalContextXPCCodeIdentity(
            executableURL: canonicalURL(executableURL),
            cdHash: cdHash,
            isAdHoc: codeFlags.contains(.adhoc)
        )
    }

    private static func executableURL(forBundleAt bundleURL: URL) throws -> URL {
        guard let executableURL = Bundle(url: canonicalURL(bundleURL))?.executableURL else {
            throw TerminalContextXPCSecurityError.missingBundleExecutable(bundleURL)
        }
        return canonicalURL(executableURL)
    }
}

extension TerminalContext.LocalProcessIdentity: Codable {
    private enum CodingKeys: String, CodingKey {
        case processID = "process_id"
        case startSeconds = "start_seconds"
        case startMicroseconds = "start_microseconds"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            processID: try container.decode(pid_t.self, forKey: .processID),
            startSeconds: try container.decode(UInt64.self, forKey: .startSeconds),
            startMicroseconds: try container.decode(UInt64.self, forKey: .startMicroseconds)
        )
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(processID, forKey: .processID)
        try container.encode(startSeconds, forKey: .startSeconds)
        try container.encode(startMicroseconds, forKey: .startMicroseconds)
    }
}

enum TerminalContextXPCConfigurationError: Error, Equatable, CustomNSError {
    case encodedPayloadTooLarge(actualBytes: Int, maximumBytes: Int)
    case emptyPaneBindings
    case tooManyPaneBindings(actual: Int, maximum: Int)
    case duplicatePaneID(TerminalContext.PaneID)
    case invalidAdapterURL(URL)
    case invalidAdapterCDHashLength(Int)
    case invalidShellProcessIdentity(TerminalContext.PaneID)

    static let errorDomain = "com.mitchellh.ghostty.TerminalContextBrokerConfiguration"

    var errorCode: Int {
        switch self {
        case .encodedPayloadTooLarge: 1
        case .emptyPaneBindings: 2
        case .tooManyPaneBindings: 3
        case .duplicatePaneID: 4
        case .invalidAdapterURL: 5
        case .invalidAdapterCDHashLength: 6
        case .invalidShellProcessIdentity: 7
        }
    }

    var errorUserInfo: [String: Any] {
        let description = switch self {
        case .encodedPayloadTooLarge:
            "The broker configuration exceeds its encoded size limit."
        case .emptyPaneBindings:
            "The broker configuration contains no pane shell identities."
        case .tooManyPaneBindings:
            "The broker configuration contains too many pane shell identities."
        case .duplicatePaneID:
            "The broker configuration contains a duplicate pane identity."
        case .invalidAdapterURL:
            "The configured adapter URL is not an exact canonical file URL."
        case .invalidAdapterCDHashLength:
            "The configured adapter CDHash is not 20 bytes."
        case .invalidShellProcessIdentity:
            "The configured shell process birth identity is invalid."
        }
        return [NSLocalizedDescriptionKey: description]
    }
}

/// The only configuration accepted by the XPC service. It contains identity
/// material, never terminal content, authorization state, or a generic endpoint.
struct TerminalContextXPCBrokerConfiguration: Codable, Equatable, Sendable {
    static let maximumEncodedBytes = 64 * 1024
    static let maximumPaneBindings = 256

    struct ExpectedAdapter: Codable, Equatable, Sendable {
        let executableURL: URL
        let cdHash: Data

        enum CodingKeys: String, CodingKey {
            case executableURL = "executable_url"
            case cdHash = "cdhash"
        }
    }

    struct PaneShellBinding: Codable, Equatable, Sendable {
        let paneID: TerminalContext.PaneID
        let shellProcessIdentity: TerminalContext.LocalProcessIdentity

        enum CodingKeys: String, CodingKey {
            case paneID = "pane_id"
            case shellProcessIdentity = "shell_process_identity"
        }
    }

    let appInstanceID: TerminalContext.AppInstanceID
    let expectedAdapter: ExpectedAdapter
    let paneShellBindings: [PaneShellBinding]

    enum CodingKeys: String, CodingKey {
        case appInstanceID = "app_instance_id"
        case expectedAdapter = "expected_adapter"
        case paneShellBindings = "pane_shell_bindings"
    }

    static func current(
        appInstanceID: TerminalContext.AppInstanceID,
        adapterExecutableURL: URL,
        shellProcessIdentitiesByPaneID: [
            TerminalContext.PaneID: TerminalContext.LocalProcessIdentity
        ]
    ) throws -> TerminalContextXPCBrokerConfiguration {
        let identity = try TerminalContextXPCCodeSigning.validatedStaticIdentity(
            forExecutableAt: adapterExecutableURL
        )
        let bindings = shellProcessIdentitiesByPaneID
            .map { PaneShellBinding(paneID: $0.key, shellProcessIdentity: $0.value) }
            .sorted { $0.paneID.description < $1.paneID.description }
        let configuration = TerminalContextXPCBrokerConfiguration(
            appInstanceID: appInstanceID,
            expectedAdapter: ExpectedAdapter(
                executableURL: identity.executableURL,
                cdHash: identity.cdHash
            ),
            paneShellBindings: bindings
        )
        try configuration.validate()
        return configuration
    }

    static func decode(_ data: Data) throws -> TerminalContextXPCBrokerConfiguration {
        guard data.count <= maximumEncodedBytes else {
            throw TerminalContextXPCConfigurationError.encodedPayloadTooLarge(
                actualBytes: data.count,
                maximumBytes: maximumEncodedBytes
            )
        }
        let configuration = try JSONDecoder().decode(Self.self, from: data)
        try configuration.validate()
        return configuration
    }

    func encoded() throws -> Data {
        try validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(self)
        guard data.count <= Self.maximumEncodedBytes else {
            throw TerminalContextXPCConfigurationError.encodedPayloadTooLarge(
                actualBytes: data.count,
                maximumBytes: Self.maximumEncodedBytes
            )
        }
        return data
    }

    var shellProcessIdentitiesByPaneID: [
        TerminalContext.PaneID: TerminalContext.LocalProcessIdentity
    ] {
        Dictionary(uniqueKeysWithValues: paneShellBindings.map {
            ($0.paneID, $0.shellProcessIdentity)
        })
    }

    func validate() throws {
        let adapterURL = expectedAdapter.executableURL
        guard adapterURL.isFileURL,
              adapterURL.path.hasPrefix("/"),
              adapterURL == TerminalContextXPCCodeSigning.canonicalURL(adapterURL) else {
            throw TerminalContextXPCConfigurationError.invalidAdapterURL(adapterURL)
        }
        guard expectedAdapter.cdHash.count == TerminalContextXPCCodeSigning.cdHashByteCount else {
            throw TerminalContextXPCConfigurationError.invalidAdapterCDHashLength(
                expectedAdapter.cdHash.count
            )
        }
        guard !paneShellBindings.isEmpty else {
            throw TerminalContextXPCConfigurationError.emptyPaneBindings
        }
        guard paneShellBindings.count <= Self.maximumPaneBindings else {
            throw TerminalContextXPCConfigurationError.tooManyPaneBindings(
                actual: paneShellBindings.count,
                maximum: Self.maximumPaneBindings
            )
        }

        var paneIDs: Set<TerminalContext.PaneID> = []
        for binding in paneShellBindings {
            guard paneIDs.insert(binding.paneID).inserted else {
                throw TerminalContextXPCConfigurationError.duplicatePaneID(binding.paneID)
            }
            let identity = binding.shellProcessIdentity
            guard identity.processID > 0,
                  identity.startSeconds > 0,
                  identity.startMicroseconds < 1_000_000 else {
                throw TerminalContextXPCConfigurationError.invalidShellProcessIdentity(
                    binding.paneID
                )
            }
        }
    }
}

/// Thread-safe admission budget for listener connections. Session limits are
/// per connection; this cap bounds their aggregate memory impact.
final class TerminalContextXPCConnectionBudget: @unchecked Sendable {
    let maximumConnections: Int

    private let lock = NSLock()
    private var reservations: Set<UUID> = []

    init(maximumConnections: Int = 4) {
        precondition(maximumConnections > 0)
        self.maximumConnections = maximumConnections
    }

    var connectionCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return reservations.count
    }

    func reserve(_ reservationID: UUID = UUID()) -> UUID? {
        lock.lock()
        defer { lock.unlock() }
        guard reservations.count < maximumConnections else { return nil }
        reservations.insert(reservationID)
        return reservationID
    }

    func release(_ reservationID: UUID) {
        lock.lock()
        defer { lock.unlock() }
        reservations.remove(reservationID)
    }
}

/// Small, failure-isolated connection owner for App-side integration. Merely
/// constructing this object does not launch the service; callers opt in with
/// `connect()` and handle proxy errors at the call site.
final class TerminalContextXPCConnection {
    private let serviceRequirement: Result<String, Error>
    private let appProvider: any TerminalContextXPCAppProviderProtocol
    private let lock = NSLock()
    private var connection: NSXPCConnection?

    init(
        appBundleURL: URL = Bundle.main.bundleURL,
        expectedServiceIdentity: TerminalContextXPCCodeIdentity? = nil,
        appProvider: (any TerminalContextXPCAppProviderProtocol)? = nil
    ) {
        self.appProvider = appProvider ?? TerminalContextXPCUnavailableAppProvider()
        serviceRequirement = Result {
            let identity: TerminalContextXPCCodeIdentity
            if let expectedServiceIdentity {
                guard expectedServiceIdentity.isAdHoc else {
                    throw TerminalContextXPCSecurityError.codeIsNotAdHoc(
                        expectedServiceIdentity.executableURL
                    )
                }
                identity = expectedServiceIdentity
            } else {
                let serviceBundleURL = TerminalContextXPCCodeSigning
                    .embeddedServiceBundleURL(in: appBundleURL)
                identity = try TerminalContextXPCCodeSigning
                    .validatedStaticIdentity(forBundleAt: serviceBundleURL)
            }
            return try TerminalContextXPCCodeSigning.requirement(for: identity.cdHash)
        }
    }

    var isConnected: Bool {
        lock.lock()
        defer { lock.unlock() }
        return connection != nil
    }

    /// The validated service process after XPC has launched it. This is used
    /// only for local diagnostics and process-isolation verification.
    var serviceProcessIdentifier: pid_t? {
        lock.lock()
        defer { lock.unlock() }
        guard let connection else { return nil }
        let processIdentifier = connection.processIdentifier
        return processIdentifier > 0 ? processIdentifier : nil
    }

    @discardableResult
    func connect(
        interruptionHandler: @escaping () -> Void = {},
        invalidationHandler: @escaping () -> Void = {},
        securityFailureHandler: (Error) -> Void = { _ in }
    ) -> Bool {
        let requirement: String
        switch serviceRequirement {
        case .success(let value):
            requirement = value
        case .failure(let error):
            securityFailureHandler(error)
            return false
        }

        lock.lock()
        guard connection == nil else {
            lock.unlock()
            return true
        }

        let newConnection = NSXPCConnection(
            serviceName: TerminalContextXPCInterface.serviceName
        )
        newConnection.remoteObjectInterface = TerminalContextXPCInterface.makeServiceInterface()
        newConnection.exportedInterface = TerminalContextXPCInterface.makeAppProviderInterface()
        newConnection.exportedObject = appProvider
        newConnection.interruptionHandler = interruptionHandler
        newConnection.invalidationHandler = { [weak self, weak newConnection] in
            if let newConnection {
                self?.didInvalidate(newConnection)
            }
            invalidationHandler()
        }
        newConnection.setCodeSigningRequirement(requirement)
        connection = newConnection
        newConnection.resume()
        lock.unlock()
        return true
    }

    func remoteService(
        errorHandler: @escaping (Error) -> Void
    ) -> (any TerminalContextXPCServiceProtocol)? {
        lock.lock()
        let connection = connection
        lock.unlock()
        guard let connection else { return nil }
        return connection.remoteObjectProxyWithErrorHandler(errorHandler)
            as? any TerminalContextXPCServiceProtocol
    }

    func invalidate() {
        lock.lock()
        let connection = connection
        self.connection = nil
        lock.unlock()
        connection?.invalidate()
    }

    deinit {
        lock.lock()
        let connection = connection
        self.connection = nil
        lock.unlock()
        connection?.invalidate()
    }

    private func didInvalidate(_ invalidatedConnection: NSXPCConnection) {
        lock.lock()
        if connection === invalidatedConnection {
            connection = nil
        }
        lock.unlock()
    }
}

#endif
