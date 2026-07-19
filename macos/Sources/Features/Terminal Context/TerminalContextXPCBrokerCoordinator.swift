#if os(macOS)

import Combine
import Foundation
import OSLog

struct TerminalContextXPCBrokerClientFailure: Error, Equatable, Sendable {
    let message: String
}

@MainActor
protocol TerminalContextXPCBrokerClient: AnyObject {
    func configure(
        sessionID: UUID,
        configuration: Data,
        completion: @escaping (Result<Void, TerminalContextXPCBrokerClientFailure>) -> Void
    )

    func start(
        sessionID: UUID,
        completion: @escaping (Result<URL, TerminalContextXPCBrokerClientFailure>) -> Void
    )

    func stop(
        sessionID: UUID,
        completion: @escaping (Result<Void, TerminalContextXPCBrokerClientFailure>) -> Void
    )

    func resolveAuthorization(
        agentSessionID: UUID,
        allow: Bool,
        completion: @escaping (Result<Void, TerminalContextXPCBrokerClientFailure>) -> Void
    )

    func resolveShare(
        requestID: UUID,
        allow: Bool,
        completion: @escaping (Result<Void, TerminalContextXPCBrokerClientFailure>) -> Void
    )

    func completeAction(
        requestID: UUID,
        status: TerminalContext.ActionRequestStatus,
        createdPaneID: UUID?,
        completion: @escaping (Result<Void, TerminalContextXPCBrokerClientFailure>) -> Void
    )

    func beginActionExecution(
        requestID: UUID,
        completion: @escaping (
            Result<TerminalContext.ActionExecutionLease, TerminalContextXPCBrokerClientFailure>
        ) -> Void
    )

    func offerAttachment(
        agentSessionID: UUID,
        sourcePaneID: UUID,
        kind: TerminalContext.AttachmentKind,
        text: Data,
        completion: @escaping (
            Result<TerminalContextXPCAttachmentReceipt, TerminalContextXPCBrokerClientFailure>
        ) -> Void
    )
}

@MainActor
extension TerminalContextXPCBrokerClient {
    func offerAttachment(
        agentSessionID: UUID,
        sourcePaneID: UUID,
        kind: TerminalContext.AttachmentKind,
        text: Data,
        completion: @escaping (
            Result<TerminalContextXPCAttachmentReceipt, TerminalContextXPCBrokerClientFailure>
        ) -> Void
    ) {
        completion(.failure(.init(message: "Attachment offers are unavailable.")))
    }
}

@MainActor
protocol TerminalContextXPCBrokerTransport: AnyObject {
    func connect(
        interruptionHandler: @escaping () -> Void,
        invalidationHandler: @escaping () -> Void,
        proxyErrorHandler: @escaping (TerminalContextXPCBrokerClientFailure) -> Void
    ) throws -> any TerminalContextXPCBrokerClient

    func invalidate()
}

enum TerminalContextXPCBrokerTransportError: Error, Equatable, LocalizedError {
    case connectionRejected(String)
    case remoteServiceUnavailable

    var errorDescription: String? {
        switch self {
        case .connectionRejected(let reason):
            "The Terminal Context broker connection was rejected: \(reason)"
        case .remoteServiceUnavailable:
            "The Terminal Context broker service is unavailable."
        }
    }
}

@MainActor
final class TerminalContextXPCBrokerServiceClient: TerminalContextXPCBrokerClient {
    private let service: any TerminalContextXPCServiceProtocol

    init(service: any TerminalContextXPCServiceProtocol) {
        self.service = service
    }

    func configure(
        sessionID: UUID,
        configuration: Data,
        completion: @escaping (Result<Void, TerminalContextXPCBrokerClientFailure>) -> Void
    ) {
        service.configure(
            sessionID: sessionID as NSUUID,
            configuration: configuration as NSData
        ) { accepted, error in
            guard accepted, error == nil else {
                completion(.failure(Self.failure(error, fallback: "Configuration was rejected.")))
                return
            }
            completion(.success(()))
        }
    }

    func start(
        sessionID: UUID,
        completion: @escaping (Result<URL, TerminalContextXPCBrokerClientFailure>) -> Void
    ) {
        service.start(sessionID: sessionID as NSUUID) { socketPath, error in
            guard error == nil,
                  let path = socketPath as String?,
                  path.hasPrefix("/"),
                  path != "/" else {
                completion(.failure(Self.failure(error, fallback: "No valid socket was returned.")))
                return
            }
            completion(.success(URL(fileURLWithPath: path).standardizedFileURL))
        }
    }

    func stop(
        sessionID: UUID,
        completion: @escaping (Result<Void, TerminalContextXPCBrokerClientFailure>) -> Void
    ) {
        service.stop(sessionID: sessionID as NSUUID) { stopped, error in
            guard stopped, error == nil else {
                completion(.failure(Self.failure(error, fallback: "The broker did not stop.")))
                return
            }
            completion(.success(()))
        }
    }

    func resolveAuthorization(
        agentSessionID: UUID,
        allow: Bool,
        completion: @escaping (Result<Void, TerminalContextXPCBrokerClientFailure>) -> Void
    ) {
        service.resolveAuthorization(
            agentSessionID: agentSessionID as NSUUID,
            allow: allow
        ) { accepted, error in
            Self.completeVoid(
                accepted: accepted,
                error: error,
                fallback: "The authorization decision was rejected.",
                completion: completion
            )
        }
    }

    func resolveShare(
        requestID: UUID,
        allow: Bool,
        completion: @escaping (Result<Void, TerminalContextXPCBrokerClientFailure>) -> Void
    ) {
        service.resolveShare(requestID: requestID as NSUUID, allow: allow) { accepted, error in
            Self.completeVoid(
                accepted: accepted,
                error: error,
                fallback: "The share decision was rejected.",
                completion: completion
            )
        }
    }

    func completeAction(
        requestID: UUID,
        status: TerminalContext.ActionRequestStatus,
        createdPaneID: UUID?,
        completion: @escaping (Result<Void, TerminalContextXPCBrokerClientFailure>) -> Void
    ) {
        service.completeAction(
            requestID: requestID as NSUUID,
            status: status.rawValue as NSString,
            createdPaneID: createdPaneID as NSUUID?
        ) { accepted, error in
            Self.completeVoid(
                accepted: accepted,
                error: error,
                fallback: "The action result was rejected.",
                completion: completion
            )
        }
    }

    func beginActionExecution(
        requestID: UUID,
        completion: @escaping (
            Result<TerminalContext.ActionExecutionLease, TerminalContextXPCBrokerClientFailure>
        ) -> Void
    ) {
        service.beginActionExecution(requestID: requestID as NSUUID) {
            granted, expiresAt, error in
            guard granted, error == nil, expiresAt.isFinite else {
                completion(.failure(Self.failure(
                    error,
                    fallback: "The action execution lease was rejected."
                )))
                return
            }
            completion(.success(.init(
                requestID: TerminalContext.ActionRequestID(rawValue: requestID),
                expiresAt: TerminalContext.Timestamp(
                    rawValue: Date(timeIntervalSince1970: expiresAt)
                )
            )))
        }
    }

    func offerAttachment(
        agentSessionID: UUID,
        sourcePaneID: UUID,
        kind: TerminalContext.AttachmentKind,
        text: Data,
        completion: @escaping (
            Result<TerminalContextXPCAttachmentReceipt, TerminalContextXPCBrokerClientFailure>
        ) -> Void
    ) {
        guard text.count <= TerminalContext.AttachmentStore.maximumAttachmentBytes else {
            completion(.failure(.init(message: "The attachment exceeds the size limit.")))
            return
        }
        service.offerAttachment(
            agentSessionID: agentSessionID as NSUUID,
            sourcePaneID: sourcePaneID as NSUUID,
            kind: kind.rawValue as NSString,
            text: text as NSData
        ) { data, error in
            do {
                guard error == nil, let data else {
                    throw Self.failure(
                        error,
                        fallback: "The attachment offer was rejected."
                    )
                }
                let receipt = try TerminalContextXPCProviderPayload.decode(
                    TerminalContextXPCAttachmentReceipt.self,
                    from: data as Data,
                    maximumBytes:
                        TerminalContextXPCProviderPayload.maximumAttachmentReceiptBytes
                )
                completion(.success(receipt))
            } catch let error as TerminalContextXPCBrokerClientFailure {
                completion(.failure(error))
            } catch {
                completion(.failure(.init(message: error.localizedDescription)))
            }
        }
    }

    private static func completeVoid(
        accepted: Bool,
        error: NSError?,
        fallback: String,
        completion: (Result<Void, TerminalContextXPCBrokerClientFailure>) -> Void
    ) {
        guard accepted, error == nil else {
            completion(.failure(failure(error, fallback: fallback)))
            return
        }
        completion(.success(()))
    }

    private static func failure(
        _ error: NSError?,
        fallback: String
    ) -> TerminalContextXPCBrokerClientFailure {
        TerminalContextXPCBrokerClientFailure(
            message: error?.localizedDescription ?? fallback
        )
    }
}

@MainActor
final class TerminalContextXPCBrokerConnectionTransport: TerminalContextXPCBrokerTransport {
    private let connection: TerminalContextXPCConnection

    init(connection: TerminalContextXPCConnection) {
        self.connection = connection
    }

    func connect(
        interruptionHandler: @escaping () -> Void,
        invalidationHandler: @escaping () -> Void,
        proxyErrorHandler: @escaping (TerminalContextXPCBrokerClientFailure) -> Void
    ) throws -> any TerminalContextXPCBrokerClient {
        var securityFailure: Error?
        guard connection.connect(
            interruptionHandler: interruptionHandler,
            invalidationHandler: invalidationHandler,
            securityFailureHandler: { securityFailure = $0 }
        ) else {
            throw TerminalContextXPCBrokerTransportError.connectionRejected(
                securityFailure?.localizedDescription ?? "unknown security failure"
            )
        }
        guard let service = connection.remoteService(errorHandler: { error in
            proxyErrorHandler(
                TerminalContextXPCBrokerClientFailure(message: error.localizedDescription)
            )
        }) else {
            connection.invalidate()
            throw TerminalContextXPCBrokerTransportError.remoteServiceUnavailable
        }
        return TerminalContextXPCBrokerServiceClient(service: service)
    }

    func invalidate() {
        connection.invalidate()
    }
}

struct TerminalContextXPCBrokerConfigurationSourceSnapshot: Equatable, Sendable {
    let isEnabled: Bool
    let appInstanceID: TerminalContext.AppInstanceID
    let livePaneIDs: [TerminalContext.PaneID]
}

@MainActor
protocol TerminalContextXPCBrokerConfigurationSource: AnyObject {
    func brokerConfigurationSourceSnapshot()
        -> TerminalContextXPCBrokerConfigurationSourceSnapshot
    func brokerShellProcessIdentity(
        for paneID: TerminalContext.PaneID
    ) -> TerminalContext.LocalProcessIdentity?
}

@MainActor
extension TerminalContextStore: TerminalContextXPCBrokerConfigurationSource {
    func brokerConfigurationSourceSnapshot()
        -> TerminalContextXPCBrokerConfigurationSourceSnapshot
    {
        let snapshot = topologySnapshot()
        let paneIDs = snapshot.windows.flatMap { window in
            window.tabs.flatMap { tab in tab.panes.map(\.id) }
        }
        return TerminalContextXPCBrokerConfigurationSourceSnapshot(
            isEnabled: isEnabled,
            appInstanceID: snapshot.appInstanceID,
            livePaneIDs: paneIDs.sorted { $0.description < $1.description }
        )
    }

    func brokerShellProcessIdentity(
        for paneID: TerminalContext.PaneID
    ) -> TerminalContext.LocalProcessIdentity? {
        childProcessIdentity(for: paneID)
    }
}

@MainActor
protocol TerminalContextXPCBrokerConfigurationCreating {
    func makeConfiguration(
        appInstanceID: TerminalContext.AppInstanceID,
        adapterExecutableURL: URL,
        shellProcessIdentitiesByPaneID: [
            TerminalContext.PaneID: TerminalContext.LocalProcessIdentity
        ]
    ) throws -> TerminalContextXPCBrokerConfiguration
}

@MainActor
struct TerminalContextXPCBrokerCurrentConfigurationFactory:
    TerminalContextXPCBrokerConfigurationCreating
{
    func makeConfiguration(
        appInstanceID: TerminalContext.AppInstanceID,
        adapterExecutableURL: URL,
        shellProcessIdentitiesByPaneID: [
            TerminalContext.PaneID: TerminalContext.LocalProcessIdentity
        ]
    ) throws -> TerminalContextXPCBrokerConfiguration {
        try TerminalContextXPCBrokerConfiguration.current(
            appInstanceID: appInstanceID,
            adapterExecutableURL: adapterExecutableURL,
            shellProcessIdentitiesByPaneID: shellProcessIdentitiesByPaneID
        )
    }
}

enum TerminalContextXPCBrokerConfigurationBuildError:
    Error,
    Equatable,
    LocalizedError
{
    case storeNotReady
    case emptyPaneBindings
    case shellIdentityUnavailable(TerminalContext.PaneID)
    case invalidConfiguration(String)

    var isRetryable: Bool {
        switch self {
        case .storeNotReady, .emptyPaneBindings, .shellIdentityUnavailable:
            true
        case .invalidConfiguration:
            false
        }
    }

    var errorDescription: String? {
        switch self {
        case .storeNotReady:
            "Terminal Context is not ready."
        case .emptyPaneBindings:
            "No live terminal pane has a shell identity yet."
        case .shellIdentityUnavailable(let paneID):
            "The shell birth identity for pane \(paneID.description) is unavailable."
        case .invalidConfiguration(let reason):
            "The broker configuration is invalid: \(reason)"
        }
    }
}

@MainActor
protocol TerminalContextXPCBrokerConfigurationBuilding: AnyObject {
    func buildConfiguration() throws -> TerminalContextXPCBrokerConfiguration
}

@MainActor
final class TerminalContextXPCBrokerStoreConfigurationBuilder:
    TerminalContextXPCBrokerConfigurationBuilding
{
    private let source: any TerminalContextXPCBrokerConfigurationSource
    private let factory: any TerminalContextXPCBrokerConfigurationCreating
    private let adapterExecutableURL: URL

    convenience init(
        store: TerminalContextStore,
        appBundleURL: URL = Bundle.main.bundleURL
    ) {
        self.init(
            source: store,
            factory: TerminalContextXPCBrokerCurrentConfigurationFactory(),
            appBundleURL: appBundleURL
        )
    }

    init(
        source: any TerminalContextXPCBrokerConfigurationSource,
        factory: any TerminalContextXPCBrokerConfigurationCreating,
        appBundleURL: URL
    ) {
        self.source = source
        self.factory = factory
        adapterExecutableURL = appBundleURL
            .standardizedFileURL
            .appendingPathComponent("Contents/Helpers", isDirectory: true)
            .appendingPathComponent(TerminalContextCodexIntegration.adapterExecutableName)
    }

    func buildConfiguration() throws -> TerminalContextXPCBrokerConfiguration {
        let snapshot = source.brokerConfigurationSourceSnapshot()
        guard snapshot.isEnabled else {
            throw TerminalContextXPCBrokerConfigurationBuildError.storeNotReady
        }
        guard !snapshot.livePaneIDs.isEmpty else {
            throw TerminalContextXPCBrokerConfigurationBuildError.emptyPaneBindings
        }

        var identities: [
            TerminalContext.PaneID: TerminalContext.LocalProcessIdentity
        ] = [:]
        for paneID in snapshot.livePaneIDs {
            guard let identity = source.brokerShellProcessIdentity(for: paneID) else {
                throw TerminalContextXPCBrokerConfigurationBuildError
                    .shellIdentityUnavailable(paneID)
            }
            identities[paneID] = identity
        }

        do {
            return try factory.makeConfiguration(
                appInstanceID: snapshot.appInstanceID,
                adapterExecutableURL: adapterExecutableURL,
                shellProcessIdentitiesByPaneID: identities
            )
        } catch let error as TerminalContextXPCBrokerConfigurationBuildError {
            throw error
        } catch {
            throw TerminalContextXPCBrokerConfigurationBuildError.invalidConfiguration(
                error.localizedDescription
            )
        }
    }
}

@MainActor
final class TerminalContextXPCBrokerCoordinator: ObservableObject {
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.mitchellh.ghostty",
        category: "terminal-context-broker"
    )

    struct RetryPolicy: Equatable, Sendable {
        let maximumConfigurationAttempts: Int
        let retryDelayNanoseconds: UInt64
        let refreshCoalescingNanoseconds: UInt64

        static let `default` = RetryPolicy(
            maximumConfigurationAttempts: 20,
            retryDelayNanoseconds: 250_000_000,
            refreshCoalescingNanoseconds: 100_000_000
        )

        init(
            maximumConfigurationAttempts: Int,
            retryDelayNanoseconds: UInt64,
            refreshCoalescingNanoseconds: UInt64
        ) {
            precondition(maximumConfigurationAttempts > 0)
            self.maximumConfigurationAttempts = maximumConfigurationAttempts
            self.retryDelayNanoseconds = retryDelayNanoseconds
            self.refreshCoalescingNanoseconds = refreshCoalescingNanoseconds
        }
    }

    struct Failure: Error, Equatable, Sendable {
        enum Kind: Equatable, Sendable {
            case connection
            case configuration
            case configure
            case start
            case interrupted
            case invalidated
            case proxy
            case resolution
            case attachment
        }

        let kind: Kind
        let message: String
    }

    enum State: Equatable, Sendable {
        case stopped
        case starting(attempt: Int)
        case running(socketURL: URL)
        case failed(Failure)
    }

    typealias Delay = @Sendable (UInt64) async throws -> Void

    @Published private(set) var state: State = .stopped

    private enum ScheduledOperation {
        case initial(generation: UInt64, attempt: Int)
        case refresh(generation: UInt64, attempt: Int)
    }

    private let transport: any TerminalContextXPCBrokerTransport
    private let configurationBuilder: any TerminalContextXPCBrokerConfigurationBuilding
    private let retryPolicy: RetryPolicy
    private let delay: Delay
    private let onSocketChanged: (URL?) -> Void

    private var desiredEnabled = false
    private var generation: UInt64 = 0
    private var sessionID: UUID?
    private var client: (any TerminalContextXPCBrokerClient)?
    private var socketURL: URL?
    private var lastConfiguration: TerminalContextXPCBrokerConfiguration?
    private var scheduledTask: Task<Void, Never>?
    private var refreshInFlight = false
    private var refreshRequested = false
    private var pendingAttachmentOffers: [
        UUID: TerminalContextXPCAttachmentOfferCompletion
    ] = [:]

    convenience init(
        store: TerminalContextStore,
        promptHandler: (any TerminalContextXPCPromptHandling)? = nil,
        appBundleURL: URL = Bundle.main.bundleURL,
        retryPolicy: RetryPolicy = .default,
        onSocketChanged: @escaping (URL?) -> Void
    ) {
        let provider = TerminalContextXPCAppProviderBridge(
            store: store,
            promptHandler: promptHandler
        )
        let connection = TerminalContextXPCConnection(
            appBundleURL: appBundleURL,
            appProvider: provider
        )
        self.init(
            transport: TerminalContextXPCBrokerConnectionTransport(
                connection: connection
            ),
            configurationBuilder: TerminalContextXPCBrokerStoreConfigurationBuilder(
                store: store,
                appBundleURL: appBundleURL
            ),
            retryPolicy: retryPolicy,
            onSocketChanged: onSocketChanged
        )
    }

    init(
        transport: any TerminalContextXPCBrokerTransport,
        configurationBuilder: any TerminalContextXPCBrokerConfigurationBuilding,
        retryPolicy: RetryPolicy = .default,
        delay: @escaping Delay = { nanoseconds in
            try await Task.sleep(nanoseconds: nanoseconds)
        },
        onSocketChanged: @escaping (URL?) -> Void
    ) {
        self.transport = transport
        self.configurationBuilder = configurationBuilder
        self.retryPolicy = retryPolicy
        self.delay = delay
        self.onSocketChanged = onSocketChanged
    }

    deinit {
        scheduledTask?.cancel()
        let pendingAttachmentOffers = Array(pendingAttachmentOffers.values)
        Task { @MainActor in
            for pending in pendingAttachmentOffers {
                pending.complete(.failure(Failure(
                    kind: .attachment,
                    message: "The attachment offer owner was released."
                )))
            }
        }
    }

    @discardableResult
    func enable() -> Bool {
        switch state {
        case .starting, .running:
            return false
        case .stopped, .failed:
            desiredEnabled = true
            beginConnection()
            return true
        }
    }

    @discardableResult
    func refreshConfiguration() -> Bool {
        guard desiredEnabled else { return false }
        if case .failed = state {
            beginConnection()
            return true
        }
        let canRefresh: Bool
        switch state {
        case .starting, .running:
            canRefresh = true
        case .stopped, .failed:
            canRefresh = false
        }
        guard canRefresh else { return false }

        let accepted = !refreshRequested
        refreshRequested = true
        if isRunning, !refreshInFlight, scheduledTask == nil {
            schedule(
                .refresh(generation: generation, attempt: 1),
                after: retryPolicy.refreshCoalescingNanoseconds
            )
        }
        return accepted
    }

    @discardableResult
    func disable() -> Bool {
        guard desiredEnabled || state != .stopped else { return false }
        desiredEnabled = false
        teardown(nextState: .stopped)
        return true
    }

    @discardableResult
    func interrupt() -> Bool {
        guard desiredEnabled || state != .stopped else { return false }
        fail(
            Failure(kind: .interrupted, message: "The broker connection was interrupted.")
        )
        return true
    }

    @discardableResult
    func invalidate() -> Bool {
        guard desiredEnabled || state != .stopped else { return false }
        desiredEnabled = false
        teardown(nextState: .stopped)
        return true
    }

    @discardableResult
    func resolveAuthorization(
        agentSessionID: TerminalContext.AgentSessionID,
        allow: Bool,
        completion: @escaping (Result<Void, Failure>) -> Void = { _ in }
    ) -> Bool {
        guard let context = resolutionContext(completion: completion) else {
            return false
        }
        context.client.resolveAuthorization(
            agentSessionID: agentSessionID.rawValue,
            allow: allow
        ) { [weak self] result in
            Task { @MainActor [weak self] in
                self?.handleResolution(
                    result,
                    generation: context.generation,
                    completion: completion
                )
            }
        }
        return true
    }

    @discardableResult
    func resolveShare(
        requestID: TerminalContext.ShareRequestID,
        allow: Bool,
        completion: @escaping (Result<Void, Failure>) -> Void = { _ in }
    ) -> Bool {
        guard let context = resolutionContext(completion: completion) else {
            return false
        }
        context.client.resolveShare(requestID: requestID.rawValue, allow: allow) {
            [weak self] result in
            Task { @MainActor [weak self] in
                self?.handleResolution(
                    result,
                    generation: context.generation,
                    completion: completion
                )
            }
        }
        return true
    }

    @discardableResult
    func resolveAction(
        requestID: TerminalContext.ActionRequestID,
        status: TerminalContext.ActionRequestStatus,
        createdPaneID: TerminalContext.PaneID?,
        completion: @escaping (Result<Void, Failure>) -> Void = { _ in }
    ) -> Bool {
        guard status == .accepted || status == .denied || status == .failed else {
            completion(.failure(Failure(
                kind: .resolution,
                message: "The App cannot complete an action with this status."
            )))
            return false
        }
        guard let context = resolutionContext(completion: completion) else {
            return false
        }
        context.client.completeAction(
            requestID: requestID.rawValue,
            status: status,
            createdPaneID: createdPaneID?.rawValue
        ) { [weak self] result in
            Task { @MainActor [weak self] in
                self?.handleResolution(
                    result,
                    generation: context.generation,
                    completion: completion
                )
            }
        }
        return true
    }

    @discardableResult
    func beginActionExecution(
        requestID: TerminalContext.ActionRequestID,
        completion: @escaping (Result<TerminalContext.ActionExecutionLease, Failure>) -> Void
    ) -> Bool {
        guard desiredEnabled, isRunning, let client else {
            completion(.failure(Failure(
                kind: .resolution,
                message: "The Terminal Context broker is not running."
            )))
            return false
        }
        let currentGeneration = generation
        client.beginActionExecution(requestID: requestID.rawValue) { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self,
                      self.isCurrent(currentGeneration),
                      self.desiredEnabled,
                      self.isRunning else {
                    completion(.failure(Failure(
                        kind: .resolution,
                        message: "The action execution lease is no longer active."
                    )))
                    return
                }
                switch result {
                case .success(let lease):
                    completion(.success(lease))
                case .failure(let failure):
                    completion(.failure(Failure(
                        kind: .resolution,
                        message: failure.message
                    )))
                }
            }
        }
        return true
    }

    @discardableResult
    func offerAttachment(
        agentSessionID: TerminalContext.AgentSessionID,
        sourcePaneID: TerminalContext.PaneID,
        kind: TerminalContext.AttachmentKind,
        text: String,
        completion: @escaping (Result<TerminalContext.Attachment, Failure>) -> Void
    ) -> Bool {
        guard desiredEnabled, isRunning, let client else {
            completion(.failure(Failure(
                kind: .attachment,
                message: "The Terminal Context broker is not running."
            )))
            return false
        }
        let normalizedText = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let data = Data(normalizedText.utf8)
        guard !data.isEmpty,
              data.count <= TerminalContext.AttachmentStore.maximumAttachmentBytes else {
            completion(.failure(Failure(
                kind: .attachment,
                message: "The attachment text is empty or exceeds the size limit."
            )))
            return false
        }

        let currentGeneration = generation
        let offerID = UUID()
        let pending = TerminalContextXPCAttachmentOfferCompletion(completion)
        pendingAttachmentOffers[offerID] = pending
        client.offerAttachment(
            agentSessionID: agentSessionID.rawValue,
            sourcePaneID: sourcePaneID.rawValue,
            kind: kind,
            text: data
        ) { [weak self, pending] result in
            Task { @MainActor [weak self, pending] in
                guard let self else {
                    pending.complete(.failure(Failure(
                        kind: .attachment,
                        message: "The attachment offer owner was released."
                    )))
                    return
                }
                guard self.pendingAttachmentOffers.removeValue(forKey: offerID) != nil else {
                    return
                }
                guard self.isCurrent(currentGeneration),
                      self.desiredEnabled,
                      self.isRunning else {
                    pending.complete(.failure(Failure(
                        kind: .attachment,
                        message: "The attachment offer is no longer active."
                    )))
                    return
                }
                switch result {
                case .success(let receipt):
                    guard receipt.sourcePaneID == sourcePaneID,
                          receipt.kind == kind else {
                        pending.complete(.failure(Failure(
                            kind: .attachment,
                            message: "The broker returned an invalid attachment receipt."
                        )))
                        return
                    }
                    pending.complete(.success(TerminalContext.Attachment(
                        id: receipt.id,
                        sourcePaneID: receipt.sourcePaneID,
                        kind: receipt.kind,
                        createdAt: receipt.createdAt,
                        text: normalizedText,
                        trust: .untrustedTerminalOutput
                    )))
                case .failure(let error):
                    pending.complete(.failure(Failure(
                        kind: .attachment,
                        message: error.message
                    )))
                }
            }
        }
        return true
    }

    private var isRunning: Bool {
        if case .running = state { return true }
        return false
    }

    private func resolutionContext(
        completion: (Result<Void, Failure>) -> Void
    ) -> (client: any TerminalContextXPCBrokerClient, generation: UInt64)? {
        guard desiredEnabled, isRunning, let client else {
            completion(
                .failure(
                    Failure(
                        kind: .resolution,
                        message: "The Terminal Context broker is not running."
                    )
                )
            )
            return nil
        }
        return (client, generation)
    }

    private func handleResolution(
        _ result: Result<Void, TerminalContextXPCBrokerClientFailure>,
        generation: UInt64,
        completion: (Result<Void, Failure>) -> Void
    ) {
        guard isCurrent(generation), desiredEnabled, isRunning else { return }
        switch result {
        case .success:
            completion(.success(()))
        case .failure(let error):
            completion(.failure(Failure(kind: .resolution, message: error.message)))
        }
    }

    private func beginConnection() {
        prepareNewGeneration()
        let currentGeneration = generation
        let newSessionID = UUID()
        sessionID = newSessionID
        state = .starting(attempt: 1)

        do {
            let client = try transport.connect(
                interruptionHandler: { [weak self] in
                    Task { @MainActor [weak self] in
                        self?.handleInterruption(generation: currentGeneration)
                    }
                },
                invalidationHandler: { [weak self] in
                    Task { @MainActor [weak self] in
                        self?.handleInvalidation(generation: currentGeneration)
                    }
                },
                proxyErrorHandler: { [weak self] error in
                    Task { @MainActor [weak self] in
                        self?.handleProxyError(error, generation: currentGeneration)
                    }
                }
            )
            guard isCurrent(currentGeneration) else {
                transport.invalidate()
                return
            }
            self.client = client
            attemptInitialConfiguration(
                generation: currentGeneration,
                attempt: 1
            )
        } catch {
            guard isCurrent(currentGeneration) else { return }
            fail(Failure(kind: .connection, message: error.localizedDescription))
        }
    }

    private func prepareNewGeneration() {
        generation &+= 1
        scheduledTask?.cancel()
        scheduledTask = nil
        refreshInFlight = false
        refreshRequested = false
        client = nil
        sessionID = nil
        lastConfiguration = nil
        clearSocket()
    }

    private func attemptInitialConfiguration(generation: UInt64, attempt: Int) {
        guard isCurrent(generation), desiredEnabled,
              let client, let sessionID else { return }
        state = .starting(attempt: attempt)

        let configuration: TerminalContextXPCBrokerConfiguration
        do {
            configuration = try configurationBuilder.buildConfiguration()
        } catch {
            handleBuildFailure(
                error,
                generation: generation,
                attempt: attempt,
                isRefresh: false
            )
            return
        }

        let encoded: Data
        do {
            encoded = try configuration.encoded()
        } catch {
            fail(Failure(kind: .configuration, message: error.localizedDescription))
            return
        }

        client.configure(sessionID: sessionID, configuration: encoded) { [weak self] result in
            Task { @MainActor [weak self] in
                self?.handleInitialConfigure(
                    result,
                    configuration: configuration,
                    generation: generation
                )
            }
        }
    }

    private func handleInitialConfigure(
        _ result: Result<Void, TerminalContextXPCBrokerClientFailure>,
        configuration: TerminalContextXPCBrokerConfiguration,
        generation: UInt64
    ) {
        guard isCurrent(generation), desiredEnabled,
              let client, let sessionID else { return }
        switch result {
        case .failure(let error):
            fail(Failure(kind: .configure, message: error.message))
        case .success:
            lastConfiguration = configuration
            client.start(sessionID: sessionID) { [weak self] result in
                Task { @MainActor [weak self] in
                    self?.handleStart(result, generation: generation)
                }
            }
        }
    }

    private func handleStart(
        _ result: Result<URL, TerminalContextXPCBrokerClientFailure>,
        generation: UInt64
    ) {
        guard isCurrent(generation), desiredEnabled else { return }
        switch result {
        case .failure(let error):
            fail(Failure(kind: .start, message: error.message))
        case .success(let socketURL):
            Self.logger.info("Broker started")
            self.socketURL = socketURL
            state = .running(socketURL: socketURL)
            onSocketChanged(socketURL)
            if refreshRequested, scheduledTask == nil {
                schedule(
                    .refresh(generation: generation, attempt: 1),
                    after: retryPolicy.refreshCoalescingNanoseconds
                )
            }
        }
    }

    private func attemptRefresh(generation: UInt64, attempt: Int) {
        guard isCurrent(generation), desiredEnabled, isRunning,
              let client, let sessionID else { return }
        refreshRequested = false
        refreshInFlight = true

        let configuration: TerminalContextXPCBrokerConfiguration
        do {
            configuration = try configurationBuilder.buildConfiguration()
        } catch {
            refreshInFlight = false
            handleBuildFailure(
                error,
                generation: generation,
                attempt: attempt,
                isRefresh: true
            )
            return
        }

        guard configuration != lastConfiguration else {
            refreshInFlight = false
            finishRefreshIfNeeded(generation: generation)
            return
        }

        let encoded: Data
        do {
            encoded = try configuration.encoded()
        } catch {
            refreshInFlight = false
            fail(Failure(kind: .configuration, message: error.localizedDescription))
            return
        }

        client.configure(sessionID: sessionID, configuration: encoded) { [weak self] result in
            Task { @MainActor [weak self] in
                self?.handleRefreshConfigure(
                    result,
                    configuration: configuration,
                    generation: generation
                )
            }
        }
    }

    private func handleRefreshConfigure(
        _ result: Result<Void, TerminalContextXPCBrokerClientFailure>,
        configuration: TerminalContextXPCBrokerConfiguration,
        generation: UInt64
    ) {
        guard isCurrent(generation), desiredEnabled, isRunning else { return }
        refreshInFlight = false
        switch result {
        case .failure(let error):
            fail(Failure(kind: .configure, message: error.message))
        case .success:
            lastConfiguration = configuration
            finishRefreshIfNeeded(generation: generation)
        }
    }

    private func finishRefreshIfNeeded(generation: UInt64) {
        guard isCurrent(generation), refreshRequested,
              scheduledTask == nil else { return }
        schedule(
            .refresh(generation: generation, attempt: 1),
            after: retryPolicy.refreshCoalescingNanoseconds
        )
    }

    private func handleBuildFailure(
        _ error: Error,
        generation: UInt64,
        attempt: Int,
        isRefresh: Bool
    ) {
        guard isCurrent(generation) else { return }
        let buildError = error as? TerminalContextXPCBrokerConfigurationBuildError
        Self.logger.debug(
            "Broker config unavailable attempt=\(attempt) refresh=\(isRefresh)"
        )
        if buildError?.isRetryable == true,
           attempt < retryPolicy.maximumConfigurationAttempts {
            let operation: ScheduledOperation = isRefresh
                ? .refresh(generation: generation, attempt: attempt + 1)
                : .initial(generation: generation, attempt: attempt + 1)
            schedule(operation, after: retryPolicy.retryDelayNanoseconds)
            return
        }
        fail(Failure(kind: .configuration, message: error.localizedDescription))
    }

    private func schedule(_ operation: ScheduledOperation, after nanoseconds: UInt64) {
        scheduledTask?.cancel()
        let delay = delay
        scheduledTask = Task { @MainActor [weak self, delay] in
            do {
                try await delay(nanoseconds)
                try Task.checkCancellation()
            } catch {
                return
            }
            guard let self else { return }
            self.scheduledTask = nil
            switch operation {
            case .initial(let generation, let attempt):
                self.attemptInitialConfiguration(
                    generation: generation,
                    attempt: attempt
                )
            case .refresh(let generation, let attempt):
                self.attemptRefresh(generation: generation, attempt: attempt)
            }
        }
    }

    private func handleInterruption(generation: UInt64) {
        guard isCurrent(generation) else { return }
        fail(Failure(kind: .interrupted, message: "The broker connection was interrupted."))
    }

    private func handleInvalidation(generation: UInt64) {
        guard isCurrent(generation) else { return }
        fail(Failure(kind: .invalidated, message: "The broker connection was invalidated."))
    }

    private func handleProxyError(
        _ error: TerminalContextXPCBrokerClientFailure,
        generation: UInt64
    ) {
        guard isCurrent(generation) else { return }
        fail(Failure(kind: .proxy, message: error.message))
    }

    private func fail(_ failure: Failure) {
        Self.logger.error(
            "Broker failed kind=\(String(describing: failure.kind), privacy: .public)"
        )
        Self.logger.error("Broker failure: \(failure.message, privacy: .public)")
        teardown(nextState: .failed(failure))
    }

    private func teardown(nextState: State) {
        generation &+= 1
        let teardownGeneration = generation
        scheduledTask?.cancel()
        scheduledTask = nil
        refreshInFlight = false
        refreshRequested = false

        let client = client
        let sessionID = sessionID
        clearSocket()
        state = nextState
        self.client = nil
        self.sessionID = nil
        lastConfiguration = nil
        let pendingAttachmentOffers = Array(self.pendingAttachmentOffers.values)
        self.pendingAttachmentOffers.removeAll(keepingCapacity: false)
        for pending in pendingAttachmentOffers {
            pending.complete(.failure(Failure(
                kind: .attachment,
                message: "The attachment offer is no longer active."
            )))
        }

        if let client, let sessionID {
            client.stop(sessionID: sessionID) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard self?.generation == teardownGeneration else { return }
                }
            }
        }
        transport.invalidate()
    }

    private func clearSocket() {
        guard socketURL != nil else { return }
        socketURL = nil
        onSocketChanged(nil)
    }

    private func isCurrent(_ generation: UInt64) -> Bool {
        self.generation == generation
    }
}

@MainActor
private final class TerminalContextXPCAttachmentOfferCompletion {
    typealias Result = Swift.Result<
        TerminalContext.Attachment,
        TerminalContextXPCBrokerCoordinator.Failure
    >

    private var completion: ((Result) -> Void)?

    init(_ completion: @escaping (Result) -> Void) {
        self.completion = completion
    }

    func complete(_ result: Result) {
        guard let completion else { return }
        self.completion = nil
        completion(result)
    }
}

#endif
