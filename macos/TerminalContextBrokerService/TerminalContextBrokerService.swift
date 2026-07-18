import Foundation
import Darwin

final class TerminalContextBrokerService: NSObject, TerminalContextXPCServiceProtocol {
    private struct State {
        let runtime: TerminalContextBrokerServiceRuntime
        let broker: TerminalContextBrokerCore
    }

    private let queue = DispatchQueue(
        label: "com.mitchellh.ghostty.terminal-context-xpc"
    )
    private let ownerID: UUID
    private let state: Result<State, Error>

    override convenience init() {
        self.init(provider: TerminalContextBrokerUnavailableAppProvider())
    }

    init(provider: any TerminalContextBrokerAppProviding) {
        let ownerID = UUID()
        self.ownerID = ownerID
        self.state = Result {
            let appBundleURL = try TerminalContextXPCCodeSigning
                .containingApplicationBundleURL(for: Bundle.main.bundleURL)
            let broker = TerminalContextBrokerCore(provider: provider)
            let runtime = TerminalContextBrokerServiceRuntime(
                ownerID: ownerID,
                appBundleURL: appBundleURL,
                handler: broker
            )
            return State(runtime: runtime, broker: broker)
        }
        super.init()
    }

    func ping(reply: @escaping (Int, NSString) -> Void) {
        reply(
            TerminalContextXPCInterface.protocolVersion,
            "terminal-context-broker" as NSString
        )
    }

    func configure(
        sessionID: NSUUID,
        configuration: NSData,
        reply: @escaping (Bool, NSError?) -> Void
    ) {
        queue.async { [ownerID, state] in
            do {
                let state = try state.get()
                try state.runtime.configure(
                    ownerID: ownerID,
                    sessionID: sessionID as UUID,
                    encodedConfiguration: configuration as Data
                )
                reply(true, nil)
            } catch let error as NSError {
                reply(false, error)
            }
        }
    }

    func start(
        sessionID: NSUUID,
        reply: @escaping (NSString?, NSError?) -> Void
    ) {
        queue.async { [ownerID, state] in
            do {
                let state = try state.get()
                let socketURL = try state.runtime.start(
                    ownerID: ownerID,
                    sessionID: sessionID as UUID
                )
                reply(socketURL.path as NSString, nil)
            } catch let error as NSError {
                reply(nil, error)
            }
        }
    }

    func stop(
        sessionID: NSUUID,
        reply: @escaping (Bool, NSError?) -> Void
    ) {
        queue.async { [ownerID, state] in
            do {
                let state = try state.get()
                try state.runtime.stop(
                    ownerID: ownerID,
                    sessionID: sessionID as UUID
                )
                reply(true, nil)
            } catch let error as NSError {
                reply(false, error)
            }
        }
    }

    func resolveAuthorization(
        agentSessionID: NSUUID,
        allow: Bool,
        reply: @escaping (Bool, NSError?) -> Void
    ) {
        queue.async { [state] in
            do {
                try state.get().broker.resolveAuthorization(
                    agentSessionID: TerminalContext.AgentSessionID(
                        rawValue: agentSessionID as UUID
                    ),
                    allow: allow
                )
                reply(true, nil)
            } catch let error as NSError {
                reply(false, error)
            }
        }
    }

    func resolveShare(
        requestID: NSUUID,
        allow: Bool,
        reply: @escaping (Bool, NSError?) -> Void
    ) {
        queue.async { [state] in
            do {
                try state.get().broker.resolveShare(
                    requestID: TerminalContext.ShareRequestID(
                        rawValue: requestID as UUID
                    ),
                    allow: allow
                )
                reply(true, nil)
            } catch let error as NSError {
                reply(false, error)
            }
        }
    }

    func completeAction(
        requestID: NSUUID,
        status: NSString,
        createdPaneID: NSUUID?,
        reply: @escaping (Bool, NSError?) -> Void
    ) {
        queue.async { [state] in
            do {
                guard let status = TerminalContext.ActionRequestStatus(
                    rawValue: status as String
                ) else {
                    throw TerminalContextBrokerCoreError.invalidRequest
                }
                try state.get().broker.resolveAction(
                    requestID: TerminalContext.ActionRequestID(
                        rawValue: requestID as UUID
                    ),
                    status: status,
                    createdPaneID: createdPaneID.map {
                        TerminalContext.PaneID(rawValue: $0 as UUID)
                    }
                )
                reply(true, nil)
            } catch let error as NSError {
                reply(false, error)
            }
        }
    }

    func beginActionExecution(
        requestID: NSUUID,
        reply: @escaping (Bool, Double, NSError?) -> Void
    ) {
        queue.async { [state] in
            do {
                let lease = try state.get().broker.beginActionExecution(
                    requestID: TerminalContext.ActionRequestID(
                        rawValue: requestID as UUID
                    )
                )
                reply(true, lease.expiresAt.rawValue.timeIntervalSince1970, nil)
            } catch let error as NSError {
                reply(false, 0, error)
            }
        }
    }

    func offerAttachment(
        agentSessionID: NSUUID,
        sourcePaneID: NSUUID,
        kind: NSString,
        text: NSData,
        reply: @escaping (NSData?, NSError?) -> Void
    ) {
        queue.async { [state] in
            do {
                let data = text as Data
                guard data.count <= TerminalContext.AttachmentStore.maximumAttachmentBytes,
                      let text = String(data: data, encoding: .utf8),
                      let kind = TerminalContext.AttachmentKind(rawValue: kind as String) else {
                    throw TerminalContextXPCProviderError.invalidRequest
                }
                let attachment = try state.get().broker.offerAttachment(
                    agentSessionID: TerminalContext.AgentSessionID(
                        rawValue: agentSessionID as UUID
                    ),
                    sourcePaneID: TerminalContext.PaneID(
                        rawValue: sourcePaneID as UUID
                    ),
                    kind: kind,
                    text: text
                )
                let receipt = TerminalContextXPCAttachmentReceipt(
                    id: attachment.id,
                    sourcePaneID: attachment.sourcePaneID,
                    kind: attachment.kind,
                    createdAt: attachment.createdAt
                )
                let encoded = try TerminalContextXPCProviderPayload.encode(
                    receipt,
                    maximumBytes:
                        TerminalContextXPCProviderPayload.maximumAttachmentReceiptBytes
                )
                reply(encoded as NSData, nil)
            } catch let error as NSError {
                reply(nil, error)
            }
        }
    }

    func invalidate() {
        queue.async { [ownerID, state] in
            guard let state = try? state.get() else { return }
            try? state.runtime.stopAll(ownerID: ownerID)
        }
    }
}

final class TerminalContextBrokerServiceDelegate: NSObject, NSXPCListenerDelegate {
    private let validator: Result<ConnectionValidator, Error>
    private let connectionBudget = TerminalContextXPCConnectionBudget()

    override init() {
        validator = Result {
            try ConnectionValidator(
                serviceBundleURL: Bundle.main.bundleURL,
                expectedUserIdentifier: geteuid()
            )
        }
        super.init()
    }

    func listener(
        _ listener: NSXPCListener,
        shouldAcceptNewConnection newConnection: NSXPCConnection
    ) -> Bool {
        guard case .success(let validator) = validator else {
            return false
        }

        do {
            let requirement = try validator.requirement(for: newConnection)
            newConnection.setCodeSigningRequirement(requirement)
        } catch {
            return false
        }

        guard let reservationID = connectionBudget.reserve() else {
            return false
        }

        newConnection.remoteObjectInterface = TerminalContextXPCInterface
            .makeAppProviderInterface()
        let service = TerminalContextBrokerService(
            provider: TerminalContextBrokerRemoteAppProvider(
                connection: newConnection
            )
        )
        newConnection.invalidationHandler = { [connectionBudget, service] in
            service.invalidate()
            connectionBudget.release(reservationID)
        }

        newConnection.exportedInterface = TerminalContextXPCInterface.makeServiceInterface()
        newConnection.exportedObject = service
        newConnection.resume()
        return true
    }
}

private struct ConnectionValidator {
    let expectedUserIdentifier: uid_t
    let expectedAppIdentity: TerminalContextXPCCodeIdentity

    init(
        serviceBundleURL: URL,
        expectedUserIdentifier: uid_t
    ) throws {
        let appBundleURL = try TerminalContextXPCCodeSigning
            .containingApplicationBundleURL(for: serviceBundleURL)
        self.expectedUserIdentifier = expectedUserIdentifier
        self.expectedAppIdentity = try TerminalContextXPCCodeSigning
            .validatedStaticIdentity(forBundleAt: appBundleURL)
    }

    func requirement(for connection: NSXPCConnection) throws -> String {
        let processIdentifier = connection.processIdentifier
        let identity = try TerminalContextXPCCodeSigning.dynamicIdentity(
            for: processIdentifier
        )
        let peer = TerminalContextXPCPeerIdentity(
            effectiveUserIdentifier: connection.effectiveUserIdentifier,
            processIdentifier: processIdentifier,
            auditSessionIdentifier: Int32(connection.auditSessionIdentifier),
            codeIdentity: identity
        )

        try TerminalContextXPCCodeSigning.validate(
            peer: peer,
            expectedUserIdentifier: expectedUserIdentifier,
            expectedCodeIdentity: expectedAppIdentity
        )
        return try TerminalContextXPCCodeSigning.requirement(
            for: expectedAppIdentity.cdHash
        )
    }
}
