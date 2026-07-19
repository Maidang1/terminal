#if os(macOS)
import Darwin
import Foundation
import Security

extension TerminalContext {
    struct LocalProcessIdentity: Equatable, Hashable, Sendable {
        private static let maximumDirectChildren = 64

        let processID: pid_t
        let startSeconds: UInt64
        let startMicroseconds: UInt64

        static func current(processID: pid_t) throws -> LocalProcessIdentity {
            guard let node = currentNode(processID: processID) else {
                throw LocalPeerFactCollectionError.ancestryUnavailable
            }
            return node.identity
        }

        static func currentNode(processID: pid_t) -> LocalProcessAncestryNode? {
            var processInfo = proc_bsdinfo()
            let expectedSize = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard processID > 0,
                  proc_pidinfo(
                    processID,
                    PROC_PIDTBSDINFO,
                    0,
                    &processInfo,
                    expectedSize
                  ) == expectedSize,
                  processInfo.pbi_pid == UInt32(bitPattern: processID) else {
                return nil
            }
            return LocalProcessAncestryNode(
                identity: LocalProcessIdentity(
                    processID: processID,
                    startSeconds: processInfo.pbi_start_tvsec,
                    startMicroseconds: processInfo.pbi_start_tvusec
                ),
                parentProcessID: pid_t(processInfo.pbi_ppid)
            )
        }

        /// Resolves the stable user process below Ghostty's macOS login(1)
        /// wrapper. The wrapper is setuid root, so its birth identity cannot be
        /// inspected by the user process even though its child shell can be.
        static func paneShellRoot(processID: pid_t) -> LocalProcessIdentity? {
            paneShellRoot(
                processID: processID,
                node: { currentNode(processID: $0) },
                directChildren: directChildProcessIDs
            )
        }

        static func paneShellRoot(
            processID: pid_t,
            node: (pid_t) -> LocalProcessAncestryNode?,
            directChildren: (pid_t) -> [pid_t]
        ) -> LocalProcessIdentity? {
            if let identity = node(processID)?.identity { return identity }

            let childIdentities: [LocalProcessIdentity] = directChildren(processID)
                .compactMap { childID in
                    guard let childNode = node(childID),
                          childNode.parentProcessID == processID else { return nil }
                    return childNode.identity
                }
            guard childIdentities.count == 1 else { return nil }
            return childIdentities[0]
        }

        private static func directChildProcessIDs(of processID: pid_t) -> [pid_t] {
            guard processID > 0 else { return [] }
            var processIDs = [pid_t](repeating: 0, count: maximumDirectChildren)
            let count = proc_listchildpids(
                processID,
                &processIDs,
                Int32(processIDs.count * MemoryLayout<pid_t>.size)
            )
            guard count > 0, Int(count) <= processIDs.count else { return [] }
            return processIDs.prefix(Int(count)).filter { $0 > 0 }
        }
    }

    struct LocalProcessAncestryNode: Equatable, Sendable {
        let identity: LocalProcessIdentity
        let parentProcessID: pid_t
    }

    struct LocalPeerFacts: Equatable, Sendable {
        let effectiveUID: uid_t
        let processID: pid_t
        let processIDVersion: UInt32
        let executableCanonicalPath: String
        let executableCodeHash: Data
        let processAncestry: [LocalProcessIdentity]
    }

    struct LocalPeerClaim: Equatable, Sendable {
        let appInstanceID: AppInstanceID
        let originPaneID: PaneID
    }

    struct LocalPeerExpectedBuild: Equatable, Sendable {
        let effectiveUID: uid_t
        let appBundleURL: URL
        let adapterExecutableURL: URL
        let adapterExecutableCodeHash: Data
        let appInstanceID: AppInstanceID
    }

    struct ValidatedLocalPeer: Equatable, Sendable {
        let processID: pid_t
        let processIDVersion: UInt32
        let processIdentity: LocalProcessIdentity
        let originPaneID: PaneID
    }

    enum LocalPeerValidationError: String, Error, Equatable, Sendable {
        case configuredAdapterOutsideBundle = "configured_adapter_outside_bundle"
        case invalidCurrentBuildCodeHash = "invalid_current_build_code_hash"
        case peerUIDMismatch = "peer_uid_mismatch"
        case peerExecutableOutsideBundle = "peer_executable_outside_bundle"
        case peerExecutablePathMismatch = "peer_executable_path_mismatch"
        case peerExecutableCodeHashMismatch = "peer_executable_code_hash_mismatch"
        case peerAncestryMismatch = "peer_ancestry_mismatch"
        case appInstanceMismatch = "app_instance_mismatch"
        case originPaneUnknown = "origin_pane_unknown"
        case originShellNotInPeerAncestry = "origin_shell_not_in_peer_ancestry"
    }

    /// Pure validation policy for a single running app instance. It compares
    /// the current ad-hoc CDHash but requires no persistent developer identity.
    struct LocalPeerPolicy: Sendable {
        let expectedBuild: LocalPeerExpectedBuild
        let shellProcessIdentitiesByPaneID: [PaneID: LocalProcessIdentity]

        static func currentBuild(
            appBundleURL: URL = Bundle.main.bundleURL,
            adapterExecutableURL: URL,
            appInstanceID: AppInstanceID,
            shellProcessIdentitiesByPaneID: [PaneID: LocalProcessIdentity]
        ) throws -> LocalPeerPolicy {
            let canonicalBundleURL = LocalPeerPath.canonicalURL(appBundleURL)
            let canonicalAdapterURL = LocalPeerPath.canonicalURL(adapterExecutableURL)
            guard LocalPeerPath.contains(canonicalAdapterURL, in: canonicalBundleURL) else {
                throw LocalPeerValidationError.configuredAdapterOutsideBundle
            }
            let codeHash = try LocalPeerFactCollector.executableCodeHash(
                at: canonicalAdapterURL
            )
            return LocalPeerPolicy(
                expectedBuild: LocalPeerExpectedBuild(
                    effectiveUID: geteuid(),
                    appBundleURL: canonicalBundleURL,
                    adapterExecutableURL: canonicalAdapterURL,
                    adapterExecutableCodeHash: codeHash,
                    appInstanceID: appInstanceID
                ),
                shellProcessIdentitiesByPaneID: shellProcessIdentitiesByPaneID
            )
        }

        func validate(
            facts: LocalPeerFacts,
            claim: LocalPeerClaim
        ) throws -> ValidatedLocalPeer {
            let bundleURL = LocalPeerPath.canonicalURL(expectedBuild.appBundleURL)
            let expectedExecutableURL = LocalPeerPath.canonicalURL(
                expectedBuild.adapterExecutableURL
            )
            guard LocalPeerPath.contains(expectedExecutableURL, in: bundleURL) else {
                throw LocalPeerValidationError.configuredAdapterOutsideBundle
            }
            guard !expectedBuild.adapterExecutableCodeHash.isEmpty else {
                throw LocalPeerValidationError.invalidCurrentBuildCodeHash
            }
            guard facts.effectiveUID == expectedBuild.effectiveUID else {
                throw LocalPeerValidationError.peerUIDMismatch
            }

            let peerExecutableURL = LocalPeerPath.canonicalURL(
                URL(fileURLWithPath: facts.executableCanonicalPath)
            )
            guard LocalPeerPath.contains(peerExecutableURL, in: bundleURL) else {
                throw LocalPeerValidationError.peerExecutableOutsideBundle
            }
            guard peerExecutableURL.path == expectedExecutableURL.path else {
                throw LocalPeerValidationError.peerExecutablePathMismatch
            }
            guard facts.executableCodeHash == expectedBuild.adapterExecutableCodeHash else {
                throw LocalPeerValidationError.peerExecutableCodeHashMismatch
            }
            guard let peerProcessIdentity = facts.processAncestry.first,
                  peerProcessIdentity.processID == facts.processID else {
                throw LocalPeerValidationError.peerAncestryMismatch
            }
            guard claim.appInstanceID == expectedBuild.appInstanceID else {
                throw LocalPeerValidationError.appInstanceMismatch
            }
            guard let shellProcessIdentity =
                    shellProcessIdentitiesByPaneID[claim.originPaneID] else {
                throw LocalPeerValidationError.originPaneUnknown
            }
            guard facts.processAncestry.contains(shellProcessIdentity) else {
                throw LocalPeerValidationError.originShellNotInPeerAncestry
            }

            return ValidatedLocalPeer(
                processID: facts.processID,
                processIDVersion: facts.processIDVersion,
                processIdentity: peerProcessIdentity,
                originPaneID: claim.originPaneID
            )
        }
    }

    enum LocalPeerFactCollectionError: String, Error, Equatable, Sendable {
        case peerCredentialsUnavailable = "peer_credentials_unavailable"
        case peerProcessIDUnavailable = "peer_process_id_unavailable"
        case executablePathUnavailable = "executable_path_unavailable"
        case executableCodeHashUnavailable = "executable_code_hash_unavailable"
        case peerIdentityMismatch = "peer_identity_mismatch"
        case ancestryUnavailable = "ancestry_unavailable"
        case ancestryLimitExceeded = "ancestry_limit_exceeded"
    }

    enum LocalPeerExitMonitorError: Error, Equatable, Sendable {
        case processIdentityChanged
    }

    /// Watches the exact validated adapter process. The birth identity checks
    /// close the registration race before the kernel process source owns it.
    final class LocalPeerExitMonitor: @unchecked Sendable {
        private let source: DispatchSourceProcess

        init(
            processIdentity: LocalProcessIdentity,
            queue: DispatchQueue = DispatchQueue(
                label: "com.mitchellh.ghostty.terminal-context.peer-exit",
                qos: .utility
            ),
            onExit: @escaping @Sendable () -> Void
        ) throws {
            guard try LocalProcessIdentity.current(
                processID: processIdentity.processID
            ) == processIdentity else {
                throw LocalPeerExitMonitorError.processIdentityChanged
            }

            let source = DispatchSource.makeProcessSource(
                identifier: processIdentity.processID,
                eventMask: .exit,
                queue: queue
            )
            self.source = source
            source.setEventHandler(handler: onExit)
            source.activate()

            guard (try? LocalProcessIdentity.current(
                processID: processIdentity.processID
            )) == processIdentity else {
                source.cancel()
                throw LocalPeerExitMonitorError.processIdentityChanged
            }
        }

        func cancel() {
            source.cancel()
        }

        deinit {
            source.cancel()
        }
    }

    /// Reads local peer identity directly from a connected Unix domain socket.
    /// The ancestry walk fails closed and is bounded to prevent untrusted peers
    /// from causing unbounded process inspection.
    struct LocalPeerFactCollector: Sendable {
        static let defaultMaximumAncestryDepth = 64

        let maximumAncestryDepth: Int

        init(maximumAncestryDepth: Int = defaultMaximumAncestryDepth) {
            precondition(maximumAncestryDepth > 0)
            self.maximumAncestryDepth = maximumAncestryDepth
        }

        func collect(fromUnixSocketFileDescriptor fileDescriptor: Int32) throws -> LocalPeerFacts {
            let auditToken = try peerAuditToken(fileDescriptor: fileDescriptor)
            let effectiveUID = uid_t(auditToken.val.1)
            let processID = pid_t(bitPattern: auditToken.val.5)
            let processIDVersion = auditToken.val.7
            let credentialUID = try peerEffectiveUID(fileDescriptor: fileDescriptor)
            let credentialProcessID = try peerProcessID(fileDescriptor: fileDescriptor)
            guard effectiveUID == credentialUID,
                  processID == credentialProcessID else {
                throw LocalPeerFactCollectionError.peerIdentityMismatch
            }
            let executableURL = try Self.executableURL(auditToken: auditToken)
            let ancestry = try processAncestry(startingAt: processID)
            let codeHash = try Self.executableCodeHash(auditToken: auditToken)

            return LocalPeerFacts(
                effectiveUID: effectiveUID,
                processID: processID,
                processIDVersion: processIDVersion,
                executableCanonicalPath: executableURL.path,
                executableCodeHash: codeHash,
                processAncestry: ancestry
            )
        }

        static func executableCodeHash(at executableURL: URL) throws -> Data {
            var staticCode: SecStaticCode?
            guard SecStaticCodeCreateWithPath(
                executableURL as CFURL,
                SecCSFlags(),
                &staticCode
            ) == errSecSuccess,
                let staticCode else {
                throw LocalPeerFactCollectionError.executableCodeHashUnavailable
            }
            guard SecStaticCodeCheckValidity(
                staticCode,
                SecCSFlags(rawValue: kSecCSStrictValidate),
                nil
            ) == errSecSuccess else {
                throw LocalPeerFactCollectionError.executableCodeHashUnavailable
            }
            return try codeHash(for: staticCode)
        }

        private static func executableCodeHash(
            auditToken: audit_token_t
        ) throws -> Data {
            var token = auditToken
            let tokenData = withUnsafeBytes(of: &token) { Data($0) }
            let attributes = [
                kSecGuestAttributeAudit as String: tokenData as NSData,
            ] as CFDictionary
            var dynamicCode: SecCode?
            guard SecCodeCopyGuestWithAttributes(
                nil,
                attributes,
                SecCSFlags(),
                &dynamicCode
            ) == errSecSuccess,
                let dynamicCode else {
                throw LocalPeerFactCollectionError.executableCodeHashUnavailable
            }
            guard SecCodeCheckValidity(
                dynamicCode,
                SecCSFlags(rawValue: kSecCSStrictValidate),
                nil
            ) == errSecSuccess else {
                throw LocalPeerFactCollectionError.executableCodeHashUnavailable
            }

            var staticCode: SecStaticCode?
            guard SecCodeCopyStaticCode(
                dynamicCode,
                SecCSFlags(),
                &staticCode
            ) == errSecSuccess,
                let staticCode else {
                throw LocalPeerFactCollectionError.executableCodeHashUnavailable
            }
            return try codeHash(for: staticCode)
        }

        private static func codeHash(for staticCode: SecStaticCode) throws -> Data {
            var signingInformation: CFDictionary?
            guard SecCodeCopySigningInformation(
                staticCode,
                SecCSFlags(rawValue: kSecCSSigningInformation),
                &signingInformation
            ) == errSecSuccess,
                let information = signingInformation as NSDictionary?,
                let codeHash = information[kSecCodeInfoUnique as String] as? Data,
                !codeHash.isEmpty else {
                throw LocalPeerFactCollectionError.executableCodeHashUnavailable
            }
            return codeHash
        }

        private func peerAuditToken(
            fileDescriptor: Int32
        ) throws -> audit_token_t {
            var token = audit_token_t()
            var valueSize = socklen_t(MemoryLayout<audit_token_t>.size)
            guard getsockopt(
                fileDescriptor,
                SOL_LOCAL,
                LOCAL_PEERTOKEN,
                &token,
                &valueSize
            ) == 0,
                valueSize == MemoryLayout<audit_token_t>.size else {
                throw LocalPeerFactCollectionError.peerCredentialsUnavailable
            }
            return token
        }

        private func peerEffectiveUID(fileDescriptor: Int32) throws -> uid_t {
            var effectiveUID: uid_t = 0
            var effectiveGID: gid_t = 0
            guard getpeereid(fileDescriptor, &effectiveUID, &effectiveGID) == 0 else {
                throw LocalPeerFactCollectionError.peerCredentialsUnavailable
            }
            return effectiveUID
        }

        private func peerProcessID(fileDescriptor: Int32) throws -> pid_t {
            var processID: pid_t = 0
            var valueSize = socklen_t(MemoryLayout<pid_t>.size)
            guard getsockopt(
                fileDescriptor,
                SOL_LOCAL,
                LOCAL_PEERPID,
                &processID,
                &valueSize
            ) == 0,
                valueSize == MemoryLayout<pid_t>.size,
                processID > 0 else {
                throw LocalPeerFactCollectionError.peerProcessIDUnavailable
            }
            return processID
        }

        private static func executableURL(
            auditToken: audit_token_t
        ) throws -> URL {
            var token = auditToken
            var pathBuffer = [CChar](
                repeating: 0,
                count: Int(PATH_MAX) * 4
            )
            let byteCount = proc_pidpath_audittoken(
                &token,
                &pathBuffer,
                UInt32(pathBuffer.count)
            )
            guard byteCount > 0,
                  byteCount < pathBuffer.count,
                  let terminatorIndex = pathBuffer.firstIndex(of: 0),
                  terminatorIndex > 0,
                  let path = String(
                    bytes: pathBuffer[..<terminatorIndex].map(UInt8.init(bitPattern:)),
                    encoding: .utf8
                  ) else {
                throw LocalPeerFactCollectionError.executablePathUnavailable
            }
            return LocalPeerPath.canonicalURL(URL(fileURLWithPath: path))
        }

        private func processAncestry(
            startingAt processID: pid_t
        ) throws -> [LocalProcessIdentity] {
            try Self.assembleProcessAncestry(
                startingAt: processID,
                maximumDepth: maximumAncestryDepth,
                node: LocalProcessIdentity.currentNode
            )
        }

        static func assembleProcessAncestry(
            startingAt processID: pid_t,
            maximumDepth: Int,
            node: (pid_t) -> LocalProcessAncestryNode?
        ) throws -> [LocalProcessIdentity] {
            precondition(maximumDepth > 0)
            var ancestry: [LocalProcessIdentity] = []
            var seen: Set<pid_t> = []
            var currentProcessID = processID

            while currentProcessID > 0 {
                guard ancestry.count < maximumDepth else {
                    throw LocalPeerFactCollectionError.ancestryLimitExceeded
                }
                guard seen.insert(currentProcessID).inserted else {
                    throw LocalPeerFactCollectionError.ancestryUnavailable
                }

                guard let node = node(currentProcessID) else {
                    guard !ancestry.isEmpty else {
                        throw LocalPeerFactCollectionError.ancestryUnavailable
                    }
                    return ancestry
                }
                guard node.identity.processID == currentProcessID else {
                    throw LocalPeerFactCollectionError.ancestryUnavailable
                }
                ancestry.append(node.identity)
                guard node.parentProcessID > 1 else { return ancestry }
                currentProcessID = node.parentProcessID
            }

            return ancestry
        }
    }

    private enum LocalPeerPath {
        static func canonicalURL(_ url: URL) -> URL {
            url.standardizedFileURL.resolvingSymlinksInPath()
        }

        static func contains(_ candidateURL: URL, in directoryURL: URL) -> Bool {
            let candidateComponents = canonicalURL(candidateURL).pathComponents
            let directoryComponents = canonicalURL(directoryURL).pathComponents
            return candidateComponents.count > directoryComponents.count &&
                candidateComponents.starts(with: directoryComponents)
        }
    }

}
#endif
