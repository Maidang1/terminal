import Darwin
import Foundation
import Testing
@testable import Ghostty

struct TerminalContextLocalPeerTests {
    private let appInstanceID = TerminalContext.AppInstanceID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000401")!
    )
    private let otherAppInstanceID = TerminalContext.AppInstanceID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000402")!
    )
    private let originPaneID = TerminalContext.PaneID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000403")!
    )
    private let expectedUID: uid_t = 501
    private let peerProcessID: pid_t = 4_001
    private let shellProcessID: pid_t = 3_001
    private let currentBuildCodeHash = Data(repeating: 0xA1, count: 20)
    private let appBundleURL = URL(fileURLWithPath: "/Applications/Terminal.app")
    private let adapterExecutableURL = URL(
        fileURLWithPath: "/Applications/Terminal.app/Contents/Helpers/terminal-context-adapter"
    )
    private var peerIdentity: TerminalContext.LocalProcessIdentity {
        .init(processID: peerProcessID, startSeconds: 100, startMicroseconds: 1)
    }
    private var shellIdentity: TerminalContext.LocalProcessIdentity {
        .init(processID: shellProcessID, startSeconds: 90, startMicroseconds: 2)
    }
    private var initIdentity: TerminalContext.LocalProcessIdentity {
        .init(processID: 1, startSeconds: 1, startMicroseconds: 0)
    }

    @Test func rejectsNonBundledExecutable() {
        #expect(throws: TerminalContext.LocalPeerValidationError.peerExecutableOutsideBundle) {
            try policy().validate(
                facts: facts(executablePath: "/tmp/terminal-context-adapter"),
                claim: claim()
            )
        }
    }

    @Test func rejectsAnotherExecutableInsideBundle() {
        let otherHelper = appBundleURL
            .appendingPathComponent("Contents/Helpers/unrelated-helper")
            .path

        #expect(throws: TerminalContext.LocalPeerValidationError.peerExecutablePathMismatch) {
            try policy().validate(
                facts: facts(executablePath: otherHelper),
                claim: claim()
            )
        }
    }

    @Test func rejectsDifferentRunningCodeIdentity() {
        #expect(
            throws: TerminalContext.LocalPeerValidationError
                .peerExecutableCodeHashMismatch
        ) {
            try policy().validate(
                facts: facts(executableCodeHash: Data(repeating: 0xB2, count: 20)),
                claim: claim()
            )
        }
    }

    @Test func rejectsClaimForAnotherAppInstance() {
        #expect(throws: TerminalContext.LocalPeerValidationError.appInstanceMismatch) {
            try policy().validate(
                facts: facts(),
                claim: claim(appInstanceID: otherAppInstanceID)
            )
        }
    }

    @Test func rejectsPeerOutsideClaimedPaneShellAncestry() {
        #expect(
            throws: TerminalContext.LocalPeerValidationError.originShellNotInPeerAncestry
        ) {
            try policy().validate(
                facts: facts(
                    processAncestry: [
                        peerIdentity,
                        .init(processID: shellProcessID, startSeconds: 91, startMicroseconds: 2),
                        initIdentity,
                    ]
                ),
                claim: claim()
            )
        }
    }

    @Test func rejectsPeerWithAnotherEffectiveUID() {
        #expect(throws: TerminalContext.LocalPeerValidationError.peerUIDMismatch) {
            try policy().validate(
                facts: facts(effectiveUID: 502),
                claim: claim()
            )
        }
    }

    @Test func acceptsCurrentBundledAdapterFromClaimedPaneShell() throws {
        let validated = try policy().validate(facts: facts(), claim: claim())

        #expect(validated.processID == peerProcessID)
        #expect(validated.processIDVersion == 7)
        #expect(validated.processIdentity == peerIdentity)
        #expect(validated.originPaneID == originPaneID)
    }

    @Test func exitMonitorTracksExactProcessBirthIdentity() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["10"]
        try process.run()
        defer {
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
        }

        let identity = try TerminalContext.LocalProcessIdentity.current(
            processID: process.processIdentifier
        )
        let exited = DispatchSemaphore(value: 0)
        let monitor = try TerminalContext.LocalPeerExitMonitor(
            processIdentity: identity
        ) {
            exited.signal()
        }

        process.terminate()
        #expect(exited.wait(timeout: .now() + 2) == .success)
        monitor.cancel()
    }

    @Test func exitMonitorRejectsReusedProcessIDIdentity() throws {
        let current = try TerminalContext.LocalProcessIdentity.current(
            processID: getpid()
        )
        let stale = TerminalContext.LocalProcessIdentity(
            processID: current.processID,
            startSeconds: current.startSeconds + 1,
            startMicroseconds: current.startMicroseconds
        )

        #expect(
            throws: TerminalContext.LocalPeerExitMonitorError.processIdentityChanged
        ) {
            try TerminalContext.LocalPeerExitMonitor(processIdentity: stale) {}
        }
    }

    @Test func paneShellRootUsesReadableDirectProcess() {
        let direct = TerminalContext.LocalProcessIdentity(
            processID: 100,
            startSeconds: 10,
            startMicroseconds: 1
        )

        let resolved = TerminalContext.LocalProcessIdentity.paneShellRoot(
            processID: direct.processID,
            node: { processID in
                #expect(processID == direct.processID)
                return .init(identity: direct, parentProcessID: 1)
            },
            directChildren: { _ in
                Issue.record("Readable processes must not enumerate children.")
                return []
            }
        )

        #expect(resolved == direct)
    }

    @Test func paneShellRootUsesUniqueReadableLoginChild() {
        let loginProcessID: pid_t = 100
        let shell = TerminalContext.LocalProcessIdentity(
            processID: 101,
            startSeconds: 11,
            startMicroseconds: 2
        )

        let resolved = TerminalContext.LocalProcessIdentity.paneShellRoot(
            processID: loginProcessID,
            node: { processID in
                guard processID == shell.processID else { return nil }
                return .init(identity: shell, parentProcessID: loginProcessID)
            },
            directChildren: { processID in
                #expect(processID == loginProcessID)
                return [shell.processID]
            }
        )

        #expect(resolved == shell)
    }

    @Test func paneShellRootRejectsAmbiguousReadableChildren() {
        let first = TerminalContext.LocalProcessIdentity(
            processID: 101,
            startSeconds: 11,
            startMicroseconds: 2
        )
        let second = TerminalContext.LocalProcessIdentity(
            processID: 102,
            startSeconds: 12,
            startMicroseconds: 3
        )

        let resolved = TerminalContext.LocalProcessIdentity.paneShellRoot(
            processID: 100,
            node: { processID in
                switch processID {
                case first.processID:
                    return .init(identity: first, parentProcessID: 100)
                case second.processID:
                    return .init(identity: second, parentProcessID: 100)
                default: return nil
                }
            },
            directChildren: { _ in [first.processID, second.processID] }
        )

        #expect(resolved == nil)
    }

    @Test func paneShellRootRejectsChildThatWasReparented() {
        let shell = TerminalContext.LocalProcessIdentity(
            processID: 101,
            startSeconds: 11,
            startMicroseconds: 2
        )

        let resolved = TerminalContext.LocalProcessIdentity.paneShellRoot(
            processID: 100,
            node: { processID in
                guard processID == shell.processID else { return nil }
                return .init(identity: shell, parentProcessID: 1)
            },
            directChildren: { _ in [shell.processID] }
        )

        #expect(resolved == nil)
    }

    @Test func ancestryReturnsReadablePrefixAboveSetuidWrapper() throws {
        let adapter = TerminalContext.LocalProcessIdentity(
            processID: 300,
            startSeconds: 30,
            startMicroseconds: 3
        )
        let shell = TerminalContext.LocalProcessIdentity(
            processID: 200,
            startSeconds: 20,
            startMicroseconds: 2
        )
        let nodes: [pid_t: TerminalContext.LocalProcessAncestryNode] = [
            adapter.processID: .init(identity: adapter, parentProcessID: shell.processID),
            shell.processID: .init(identity: shell, parentProcessID: 100),
        ]

        let ancestry = try TerminalContext.LocalPeerFactCollector.assembleProcessAncestry(
            startingAt: adapter.processID,
            maximumDepth: 8,
            node: { nodes[$0] }
        )

        #expect(ancestry == [adapter, shell])
    }

    @Test func ancestryRejectsUnreadableStartingProcess() {
        #expect(throws: TerminalContext.LocalPeerFactCollectionError.ancestryUnavailable) {
            try TerminalContext.LocalPeerFactCollector.assembleProcessAncestry(
                startingAt: 300,
                maximumDepth: 8,
                node: { _ in nil }
            )
        }
    }

    @Test func collectsFactsFromConnectedUnixSocket() throws {
        var sockets: [Int32] = [-1, -1]
        let result = socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets)
        #expect(result == 0)
        guard result == 0 else { return }
        defer {
            close(sockets[0])
            close(sockets[1])
        }

        let peerFacts = try TerminalContext.LocalPeerFactCollector().collect(
            fromUnixSocketFileDescriptor: sockets[0]
        )

        #expect(peerFacts.effectiveUID == geteuid())
        #expect(peerFacts.processID == getpid())
        #expect(peerFacts.processIDVersion > 0)
        #expect(peerFacts.processAncestry.first?.processID == getpid())
        #expect(peerFacts.executableCanonicalPath.hasPrefix("/"))
        #expect(!peerFacts.executableCodeHash.isEmpty)
    }

    private func policy() -> TerminalContext.LocalPeerPolicy {
        TerminalContext.LocalPeerPolicy(
            expectedBuild: TerminalContext.LocalPeerExpectedBuild(
                effectiveUID: expectedUID,
                appBundleURL: appBundleURL,
                adapterExecutableURL: adapterExecutableURL,
                adapterExecutableCodeHash: currentBuildCodeHash,
                appInstanceID: appInstanceID
            ),
            shellProcessIdentitiesByPaneID: [originPaneID: shellIdentity]
        )
    }

    private func claim(
        appInstanceID: TerminalContext.AppInstanceID? = nil
    ) -> TerminalContext.LocalPeerClaim {
        TerminalContext.LocalPeerClaim(
            appInstanceID: appInstanceID ?? self.appInstanceID,
            originPaneID: originPaneID
        )
    }

    private func facts(
        effectiveUID: uid_t? = nil,
        executablePath: String? = nil,
        executableCodeHash: Data? = nil,
        processAncestry: [TerminalContext.LocalProcessIdentity]? = nil
    ) -> TerminalContext.LocalPeerFacts {
        TerminalContext.LocalPeerFacts(
            effectiveUID: effectiveUID ?? expectedUID,
            processID: peerProcessID,
            processIDVersion: 7,
            executableCanonicalPath: executablePath ?? adapterExecutableURL.path,
            executableCodeHash: executableCodeHash ?? currentBuildCodeHash,
            processAncestry: processAncestry ?? [
                peerIdentity,
                shellIdentity,
                initIdentity,
            ]
        )
    }
}
