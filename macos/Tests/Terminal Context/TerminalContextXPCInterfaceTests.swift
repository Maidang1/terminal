#if os(macOS)

import Foundation
import ObjectiveC.runtime
import Testing
@testable import Ghostty

struct TerminalContextXPCInterfaceTests {
    private let appExecutableURL = URL(
        fileURLWithPath: "/Applications/Ghostty.app/Contents/MacOS/ghostty"
    )
    private let cdHash = Data((0..<20).map(UInt8.init))

    @Test func serviceInterfacePublishesStableTypedSelectors() {
        let interface = TerminalContextXPCInterface.makeServiceInterface()
        let selectors = [
            "pingWithReply:",
            "configureWithSessionID:configuration:reply:",
            "startWithSessionID:reply:",
            "stopWithSessionID:reply:",
            "resolveAuthorizationWithAgentSessionID:allow:reply:",
            "resolveShareWithRequestID:allow:reply:",
            "completeActionWithRequestID:status:createdPaneID:reply:",
            "beginActionExecutionWithRequestID:reply:",
            "offerAttachmentWithAgentSessionID:sourcePaneID:kind:text:reply:",
        ]

        #expect(NSStringFromProtocol(interface.protocol) == "TerminalContextXPCServiceProtocol")
        for name in selectors {
            let description = protocol_getMethodDescription(
                interface.protocol,
                NSSelectorFromString(name),
                true,
                true
            )
            #expect(description.name != nil, "Missing required selector: \(name)")
        }
    }

    @Test func appProviderInterfacePublishesOnlyMethodSpecificSelectors() {
        let interface = TerminalContextXPCInterface.makeAppProviderInterface()
        let selectors = [
            "contextSnapshotWithReply:",
            "commandSummariesWithPaneID:limit:reply:",
            "commandContentWithPaneID:commandID:maximumBytes:reply:",
            "waitForChangeWithWaitID:agentSessionID:afterRevision:timeoutMilliseconds:reply:",
            "cancelWaitWithWaitID:",
            "requestAuthorizationWithAgentSessionID:originPaneID:",
            "requestShareWithAgentSessionID:requestID:paneID:",
            "requestRevealSurfaceWithAgentSessionID:requestID:paneID:expiresAt:",
            "requestCreateSurfaceWithAgentSessionID:requestID:sourcePaneID:placement:expiresAt:",
            "cancelActionWithRequestID:",
            "sessionEndedWithAgentSessionID:",
        ]

        #expect(NSStringFromProtocol(interface.protocol) == "TerminalContextXPCAppProviderProtocol")
        for name in selectors {
            let description = protocol_getMethodDescription(
                interface.protocol,
                NSSelectorFromString(name),
                true,
                true
            )
            #expect(description.name != nil, "Missing required selector: \(name)")
        }
    }

    @Test func appConnectionIsOptInAndInvalidatable() {
        let connection = TerminalContextXPCConnection()

        #expect(!connection.isConnected)
        #expect(connection.connect())
        #expect(connection.isConnected)
        connection.invalidate()
        #expect(!connection.isConnected)
    }

    @Test func signingRequirementUsesExactValidatedCDHash() throws {
        #expect(
            try TerminalContextXPCCodeSigning.requirement(for: cdHash) ==
                "cdhash H\"000102030405060708090a0b0c0d0e0f10111213\""
        )
        #expect(
            throws: TerminalContextXPCSecurityError.invalidCDHashLength(19)
        ) {
            try TerminalContextXPCCodeSigning.requirement(for: cdHash.dropLast())
        }
    }

    @Test func bundleLayoutDerivesOnlyTheContainingApplication() throws {
        let appURL = URL(fileURLWithPath: "/Applications/Ghostty.app")
        let serviceURL = TerminalContextXPCCodeSigning.embeddedServiceBundleURL(
            in: appURL
        )

        #expect(
            try TerminalContextXPCCodeSigning.containingApplicationBundleURL(
                for: serviceURL
            ) == appURL
        )
        #expect(throws: TerminalContextXPCSecurityError.self) {
            try TerminalContextXPCCodeSigning.containingApplicationBundleURL(
                for: URL(fileURLWithPath: "/tmp/TerminalContextBrokerService.xpc")
            )
        }
    }

    @Test func peerPolicyRequiresAuditBoundCurrentAdHocExecutable() throws {
        let expected = codeIdentity()
        let accepted = peerIdentity(codeIdentity: expected)

        try TerminalContextXPCCodeSigning.validate(
            peer: accepted,
            expectedUserIdentifier: 501,
            expectedCodeIdentity: expected
        )

        #expect(
            throws: TerminalContextXPCSecurityError.userIdentifierMismatch(
                expected: 501,
                actual: 502
            )
        ) {
            try TerminalContextXPCCodeSigning.validate(
                peer: peerIdentity(userID: 502, codeIdentity: expected),
                expectedUserIdentifier: 501,
                expectedCodeIdentity: expected
            )
        }
        #expect(throws: TerminalContextXPCSecurityError.invalidProcessIdentifier(0)) {
            try TerminalContextXPCCodeSigning.validate(
                peer: peerIdentity(processID: 0, codeIdentity: expected),
                expectedUserIdentifier: 501,
                expectedCodeIdentity: expected
            )
        }
        #expect(
            throws: TerminalContextXPCSecurityError.invalidAuditSessionIdentifier(-1)
        ) {
            try TerminalContextXPCCodeSigning.validate(
                peer: peerIdentity(auditSessionID: -1, codeIdentity: expected),
                expectedUserIdentifier: 501,
                expectedCodeIdentity: expected
            )
        }
        #expect(throws: TerminalContextXPCSecurityError.self) {
            try TerminalContextXPCCodeSigning.validate(
                peer: peerIdentity(codeIdentity: codeIdentity(
                    executableURL: URL(fileURLWithPath: "/tmp/ghostty")
                )),
                expectedUserIdentifier: 501,
                expectedCodeIdentity: expected
            )
        }
        #expect(throws: TerminalContextXPCSecurityError.cdHashMismatch) {
            try TerminalContextXPCCodeSigning.validate(
                peer: peerIdentity(codeIdentity: codeIdentity(
                    cdHash: Data(repeating: 0xff, count: 20)
                )),
                expectedUserIdentifier: 501,
                expectedCodeIdentity: expected
            )
        }
        #expect(throws: TerminalContextXPCSecurityError.self) {
            try TerminalContextXPCCodeSigning.validate(
                peer: peerIdentity(codeIdentity: codeIdentity(isAdHoc: false)),
                expectedUserIdentifier: 501,
                expectedCodeIdentity: expected
            )
        }
    }

    @Test func brokerConfigurationIsTypedBoundedAndRoundTrips() throws {
        let configuration = brokerConfiguration()
        let encoded = try configuration.encoded()
        let decoded = try TerminalContextXPCBrokerConfiguration.decode(encoded)

        #expect(decoded == configuration)
        #expect(decoded.shellProcessIdentitiesByPaneID.count == 1)
        #expect(encoded.count <= TerminalContextXPCBrokerConfiguration.maximumEncodedBytes)

        #expect(
            throws: TerminalContextXPCConfigurationError.encodedPayloadTooLarge(
                actualBytes: TerminalContextXPCBrokerConfiguration.maximumEncodedBytes + 1,
                maximumBytes: TerminalContextXPCBrokerConfiguration.maximumEncodedBytes
            )
        ) {
            try TerminalContextXPCBrokerConfiguration.decode(
                Data(
                    repeating: 0,
                    count: TerminalContextXPCBrokerConfiguration.maximumEncodedBytes + 1
                )
            )
        }
    }

    @Test func brokerConfigurationRejectsDuplicatePaneAndInvalidIdentity() {
        let binding = brokerConfiguration().paneShellBindings[0]
        let duplicate = TerminalContextXPCBrokerConfiguration(
            appInstanceID: TerminalContext.AppInstanceID(),
            expectedAdapter: brokerConfiguration().expectedAdapter,
            paneShellBindings: [binding, binding]
        )
        #expect(
            throws: TerminalContextXPCConfigurationError.duplicatePaneID(binding.paneID)
        ) {
            try duplicate.validate()
        }

        let invalidIdentity = TerminalContextXPCBrokerConfiguration(
            appInstanceID: TerminalContext.AppInstanceID(),
            expectedAdapter: brokerConfiguration().expectedAdapter,
            paneShellBindings: [
                .init(
                    paneID: TerminalContext.PaneID(),
                    shellProcessIdentity: .init(
                        processID: 0,
                        startSeconds: 1,
                        startMicroseconds: 0
                    )
                ),
            ]
        )
        #expect(throws: TerminalContextXPCConfigurationError.self) {
            try invalidIdentity.validate()
        }
    }

    @Test func listenerConnectionBudgetIsHardBoundedAndReclaimable() {
        let budget = TerminalContextXPCConnectionBudget(maximumConnections: 2)
        let firstID = UUID()
        let secondID = UUID()

        #expect(budget.reserve(firstID) == firstID)
        #expect(budget.reserve(secondID) == secondID)
        #expect(budget.reserve() == nil)
        #expect(budget.connectionCount == 2)

        budget.release(firstID)
        #expect(budget.connectionCount == 1)
        #expect(budget.reserve() != nil)
    }

    @Test func appConnectionFailsClosedBeforeResumeForInvalidBundle() {
        let connection = TerminalContextXPCConnection(
            appBundleURL: URL(fileURLWithPath: "/tmp/missing-ghostty.app")
        )
        var securityError: Error?

        #expect(!connection.connect(securityFailureHandler: { securityError = $0 }))
        #expect(!connection.isConnected)
        #expect(securityError != nil)
    }

    @Test func bundledServiceAnswersPing() {
        let connection = TerminalContextXPCConnection()
        let completion = DispatchSemaphore(value: 0)
        var response: (version: Int, name: String)?
        var proxyError: Error?

        var securityError: Error?
        guard connection.connect(securityFailureHandler: { securityError = $0 }) else {
            Issue.record("XPC security setup failed: \(String(describing: securityError))")
            return
        }
        defer { connection.invalidate() }

        guard let service = connection.remoteService(errorHandler: { error in
            proxyError = error
            completion.signal()
        }) else {
            Issue.record("Expected a remote XPC proxy")
            return
        }
        service.ping { version, name in
            response = (version, name as String)
            completion.signal()
        }

        #expect(completion.wait(timeout: .now() + 3) == .success)
        #expect(proxyError == nil)
        #expect(response?.version == TerminalContextXPCInterface.protocolVersion)
        #expect(response?.name == "terminal-context-broker")
    }

    @Test func bundledServiceCreatesValidatedUnavailableTransport() throws {
        let connection = TerminalContextXPCConnection()
        var securityError: Error?
        guard connection.connect(securityFailureHandler: { securityError = $0 }) else {
            Issue.record("XPC security setup failed: \(String(describing: securityError))")
            return
        }
        defer { connection.invalidate() }

        var proxyError: Error?
        guard let service = connection.remoteService(errorHandler: { proxyError = $0 }) else {
            Issue.record("Expected a remote XPC proxy")
            return
        }
        let sessionID = UUID()
        let paneID = TerminalContext.PaneID()
        let helperURL = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers", isDirectory: true)
            .appendingPathComponent("terminal-context-protocol-client")
        let configuration = try TerminalContextXPCBrokerConfiguration.current(
            appInstanceID: TerminalContext.AppInstanceID(),
            adapterExecutableURL: helperURL,
            shellProcessIdentitiesByPaneID: [
                paneID: try TerminalContext.LocalProcessIdentity.current(
                    processID: getpid()
                ),
            ]
        )

        let configured = DispatchSemaphore(value: 0)
        var configurationResult: (Bool, NSError?)?
        service.configure(
            sessionID: sessionID as NSUUID,
            configuration: try configuration.encoded() as NSData
        ) { accepted, error in
            configurationResult = (accepted, error)
            configured.signal()
        }
        #expect(configured.wait(timeout: .now() + 3) == .success)
        #expect(configurationResult?.0 == true)
        #expect(configurationResult?.1 == nil)

        let started = DispatchSemaphore(value: 0)
        var startResult: (String?, NSError?)?
        service.start(sessionID: sessionID as NSUUID) { socketPath, error in
            startResult = (socketPath as String?, error)
            started.signal()
        }
        #expect(started.wait(timeout: .now() + 3) == .success)
        #expect(startResult?.1 == nil)
        guard let socketPath = startResult?.0 else {
            Issue.record("Expected the service-owned Unix socket path")
            return
        }

        defer {
            let stopped = DispatchSemaphore(value: 0)
            service.stop(sessionID: sessionID as NSUUID) { _, _ in stopped.signal() }
            _ = stopped.wait(timeout: .now() + 3)
        }

        let standardOutput = Pipe()
        let client = Process()
        client.executableURL = helperURL
        client.arguments = [
            "--socket", socketPath,
            "--pane", paneID.description,
        ]
        client.standardOutput = standardOutput
        client.standardError = FileHandle.nullDevice
        try client.run()
        client.waitUntilExit()

        let output = standardOutput.fileHandleForReading.readDataToEndOfFile()
        #expect(client.terminationStatus == 0)
        guard let newlineIndex = output.firstIndex(of: 0x0A) else {
            Issue.record("Expected a newline-delimited helper response")
            return
        }
        let response = try JSONDecoder().decode(
            TerminalContext.JSONRPCErrorResponse.self,
            from: Data(output[..<newlineIndex])
        )
        #expect(response.error.data.code.rawValue == "unavailable")
        #expect(proxyError == nil)
    }

    @Test func serviceIdentityAndVersionAreStable() {
        #expect(
            TerminalContextXPCInterface.serviceName ==
                "com.mitchellh.ghostty.TerminalContextBrokerService"
        )
        #expect(TerminalContextXPCInterface.protocolVersion == 1)
    }

    private func codeIdentity(
        executableURL: URL? = nil,
        cdHash: Data? = nil,
        isAdHoc: Bool = true
    ) -> TerminalContextXPCCodeIdentity {
        TerminalContextXPCCodeIdentity(
            executableURL: executableURL ?? appExecutableURL,
            cdHash: cdHash ?? self.cdHash,
            isAdHoc: isAdHoc
        )
    }

    private func peerIdentity(
        userID: uid_t = 501,
        processID: pid_t = 4_001,
        auditSessionID: Int32 = 10,
        codeIdentity: TerminalContextXPCCodeIdentity
    ) -> TerminalContextXPCPeerIdentity {
        TerminalContextXPCPeerIdentity(
            effectiveUserIdentifier: userID,
            processIdentifier: processID,
            auditSessionIdentifier: auditSessionID,
            codeIdentity: codeIdentity
        )
    }

    private func brokerConfiguration() -> TerminalContextXPCBrokerConfiguration {
        TerminalContextXPCBrokerConfiguration(
            appInstanceID: TerminalContext.AppInstanceID(),
            expectedAdapter: .init(
                executableURL: URL(
                    fileURLWithPath:
                        "/Applications/Ghostty.app/Contents/Helpers/terminal-context-protocol-client"
                ),
                cdHash: cdHash
            ),
            paneShellBindings: [
                .init(
                    paneID: TerminalContext.PaneID(),
                    shellProcessIdentity: .init(
                        processID: 123,
                        startSeconds: 1_700_000_000,
                        startMicroseconds: 123_456
                    )
                ),
            ]
        )
    }
}

#endif
