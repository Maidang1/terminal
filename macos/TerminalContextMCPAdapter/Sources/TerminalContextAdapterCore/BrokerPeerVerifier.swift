import Darwin
import Foundation
import Security

public struct BundledBrokerIdentity: Equatable, Sendable {
    public static let serviceBundleName = "TerminalContextBrokerService.xpc"
    public static let serviceExecutableName = "TerminalContextBrokerService"

    public let executableURL: URL
    public let codeHash: Data

    public static func capture(
        helperExecutableURL: URL = URL(fileURLWithPath: CommandLine.arguments[0])
    ) throws -> BundledBrokerIdentity {
        let helperURL = helperExecutableURL.standardizedFileURL.resolvingSymlinksInPath()
        let helpersURL = helperURL.deletingLastPathComponent()
        guard helpersURL.lastPathComponent == "Helpers" else {
            throw AdapterError.invalidConfiguration("adapter is not inside the App Helpers directory")
        }
        let contentsURL = helpersURL.deletingLastPathComponent()
        guard contentsURL.lastPathComponent == "Contents",
              contentsURL.deletingLastPathComponent().pathExtension == "app" else {
            throw AdapterError.invalidConfiguration("adapter is not inside a macOS App bundle")
        }

        let executableURL = contentsURL
            .appendingPathComponent("XPCServices", isDirectory: true)
            .appendingPathComponent(serviceBundleName, isDirectory: true)
            .appendingPathComponent("Contents/MacOS", isDirectory: true)
            .appendingPathComponent(serviceExecutableName)
            .standardizedFileURL
            .resolvingSymlinksInPath()
        guard FileManager.default.isExecutableFile(atPath: executableURL.path) else {
            throw AdapterError.invalidConfiguration("bundled broker executable is unavailable")
        }

        let identity = try CodeIdentity.staticIdentity(executableURL: executableURL)
        guard identity.isAdHoc else {
            throw AdapterError.unauthorizedBroker
        }
        return BundledBrokerIdentity(executableURL: executableURL, codeHash: identity.codeHash)
    }
}

public struct BundledBrokerPeerValidator: Sendable {
    public let expectedIdentity: BundledBrokerIdentity

    public init(expectedIdentity: BundledBrokerIdentity) {
        self.expectedIdentity = expectedIdentity
    }

    public func validate(fileDescriptor: Int32) throws {
        var auditToken = audit_token_t()
        var tokenSize = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getsockopt(
            fileDescriptor,
            SOL_LOCAL,
            LOCAL_PEERTOKEN,
            &auditToken,
            &tokenSize
        ) == 0,
            tokenSize == MemoryLayout<audit_token_t>.size else {
            throw AdapterError.unauthorizedBroker
        }

        var peerUID: uid_t = 0
        var peerGID: gid_t = 0
        guard getpeereid(fileDescriptor, &peerUID, &peerGID) == 0,
              peerUID == geteuid(),
              peerUID == uid_t(auditToken.val.1) else {
            throw AdapterError.unauthorizedBroker
        }

        let actualExecutableURL = try Self.executableURL(auditToken: auditToken)
        guard actualExecutableURL == expectedIdentity.executableURL else {
            throw AdapterError.unauthorizedBroker
        }

        let processID = pid_t(bitPattern: auditToken.val.5)
        var processInfo = proc_bsdinfo()
        let processInfoSize = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard processID > 0,
              proc_pidinfo(
                processID,
                PROC_PIDTBSDINFO,
                0,
                &processInfo,
                processInfoSize
              ) == processInfoSize,
              processInfo.pbi_ppid == 1 else {
            throw AdapterError.unauthorizedBroker
        }

        let runningIdentity = try CodeIdentity.dynamicIdentity(auditToken: auditToken)
        guard runningIdentity.isAdHoc,
              runningIdentity.codeHash == expectedIdentity.codeHash else {
            throw AdapterError.unauthorizedBroker
        }
    }

    private static func executableURL(auditToken: audit_token_t) throws -> URL {
        var token = auditToken
        var pathBuffer = [CChar](repeating: 0, count: Int(PATH_MAX) * 4)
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
            throw AdapterError.unauthorizedBroker
        }
        return URL(fileURLWithPath: path)
            .standardizedFileURL
            .resolvingSymlinksInPath()
    }
}

private struct CodeIdentity {
    // Security/CSCommon.h: kSecCodeSignatureAdhoc is not imported by SwiftPM.
    private static let adHocCodeFlag: UInt32 = 0x0002

    let codeHash: Data
    let isAdHoc: Bool

    static func staticIdentity(executableURL: URL) throws -> CodeIdentity {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(
            executableURL as CFURL,
            SecCSFlags(),
            &staticCode
        ) == errSecSuccess,
            let staticCode,
            SecStaticCodeCheckValidity(
                staticCode,
                SecCSFlags(rawValue: kSecCSStrictValidate),
                nil
            ) == errSecSuccess else {
            throw AdapterError.unauthorizedBroker
        }
        return try identity(staticCode)
    }

    static func dynamicIdentity(auditToken: audit_token_t) throws -> CodeIdentity {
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
            let dynamicCode,
            SecCodeCheckValidity(
                dynamicCode,
                SecCSFlags(rawValue: kSecCSStrictValidate),
                nil
            ) == errSecSuccess else {
            throw AdapterError.unauthorizedBroker
        }

        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(dynamicCode, SecCSFlags(), &staticCode) == errSecSuccess,
              let staticCode,
              SecStaticCodeCheckValidity(
                staticCode,
                SecCSFlags(rawValue: kSecCSStrictValidate),
                nil
              ) == errSecSuccess else {
            throw AdapterError.unauthorizedBroker
        }
        return try identity(staticCode)
    }

    private static func identity(_ staticCode: SecStaticCode) throws -> CodeIdentity {
        var signingInformation: CFDictionary?
        guard SecCodeCopySigningInformation(
            staticCode,
            SecCSFlags(rawValue: kSecCSSigningInformation),
            &signingInformation
        ) == errSecSuccess,
            let information = signingInformation as NSDictionary?,
            let hash = information[kSecCodeInfoUnique as String] as? Data,
            !hash.isEmpty,
            let flagsNumber = information[kSecCodeInfoFlags as String] as? NSNumber else {
            throw AdapterError.unauthorizedBroker
        }
        let isAdHoc = flagsNumber.uint32Value & adHocCodeFlag != 0
        return CodeIdentity(codeHash: hash, isAdHoc: isAdHoc)
    }
}
