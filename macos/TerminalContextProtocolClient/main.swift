import Darwin
import Foundation
import Security

private enum ClientError: Error, CustomStringConvertible {
    case invalidArguments
    case invalidPaneID
    case pathTooLong
    case systemCall(String, Int32)
    case responseTooLarge
    case connectionClosed
    case unauthorizedBroker
    case brokerExecutableUnavailable
    case brokerCodeInvalid

    var description: String {
        switch self {
        case .invalidArguments:
            "usage: terminal-context-protocol-client --socket PATH --pane UUID [--list-surfaces]"
        case .invalidPaneID:
            "invalid pane UUID"
        case .pathTooLong:
            "Unix socket path is too long"
        case .systemCall(let operation, let code):
            "\(operation) failed: \(String(cString: strerror(code)))"
        case .responseTooLarge:
            "broker response exceeded 1 MiB"
        case .connectionClosed:
            "broker closed the connection"
        case .unauthorizedBroker:
            "socket peer is not the bundled broker service"
        case .brokerExecutableUnavailable:
            "bundled broker service executable is unavailable"
        case .brokerCodeInvalid:
            "bundled broker service code identity is invalid"
        }
    }
}

private struct Arguments {
    let socketPath: String
    let paneID: UUID
    let listSurfaces: Bool

    init(_ values: [String]) throws {
        var socketPath: String?
        var paneID: UUID?
        var listSurfaces = false
        var index = 1

        while index < values.count {
            switch values[index] {
            case "--socket" where index + 1 < values.count:
                socketPath = values[index + 1]
                index += 2
            case "--pane" where index + 1 < values.count:
                guard let value = UUID(uuidString: values[index + 1]) else {
                    throw ClientError.invalidPaneID
                }
                paneID = value
                index += 2
            case "--list-surfaces":
                listSurfaces = true
                index += 1
            default:
                throw ClientError.invalidArguments
            }
        }

        guard let socketPath, let paneID else {
            throw ClientError.invalidArguments
        }
        self.socketPath = socketPath
        self.paneID = paneID
        self.listSurfaces = listSurfaces
    }
}

private struct Request<Params: Encodable>: Encodable {
    let jsonrpc = "2.0"
    let id: Int
    let method: String
    let params: Params
}

private struct HelloParams: Encodable {
    struct Version: Encodable {
        let major = 1
        let minor = 0
    }

    let protocolVersion = Version()
    let features = ["terminal_context"]
    let originPaneID: UUID

    enum CodingKeys: String, CodingKey {
        case protocolVersion = "protocol_version"
        case features
        case originPaneID = "origin_pane_id"
    }
}

private struct EmptyParams: Encodable {}

private func connect(to path: String) throws -> Int32 {
    let pathBytes = path.utf8CString
    guard pathBytes.count <= MemoryLayout.size(ofValue: sockaddr_un().sun_path) else {
        throw ClientError.pathTooLong
    }

    let fileDescriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    guard fileDescriptor >= 0 else {
        throw ClientError.systemCall("socket", errno)
    }

    guard fcntl(fileDescriptor, F_SETFD, FD_CLOEXEC) != -1 else {
        let code = errno
        _ = Darwin.close(fileDescriptor)
        throw ClientError.systemCall("fcntl", code)
    }

    var noSignal: Int32 = 1
    guard setsockopt(
        fileDescriptor,
        SOL_SOCKET,
        SO_NOSIGPIPE,
        &noSignal,
        socklen_t(MemoryLayout.size(ofValue: noSignal))
    ) == 0 else {
        let code = errno
        _ = Darwin.close(fileDescriptor)
        throw ClientError.systemCall("setsockopt", code)
    }

    var address = sockaddr_un()
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    address.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &address.sun_path) { destination in
        pathBytes.withUnsafeBytes { source in
            destination.copyBytes(from: source)
        }
    }

    let result = withUnsafePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            Darwin.connect(
                fileDescriptor,
                $0,
                socklen_t(MemoryLayout<sockaddr_un>.size)
            )
        }
    }
    guard result == 0 else {
        let code = errno
        _ = Darwin.close(fileDescriptor)
        throw ClientError.systemCall("connect", code)
    }
    do {
        try validateBroker(fileDescriptor: fileDescriptor)
    } catch {
        _ = Darwin.close(fileDescriptor)
        throw error
    }
    return fileDescriptor
}

private func validateBroker(fileDescriptor: Int32) throws {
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
        throw ClientError.unauthorizedBroker
    }

    var peerUID: uid_t = 0
    var peerGID: gid_t = 0
    guard getpeereid(fileDescriptor, &peerUID, &peerGID) == 0,
          peerUID == geteuid(),
          peerUID == uid_t(auditToken.val.1) else {
        throw ClientError.unauthorizedBroker
    }

    let expectedURL = try expectedBrokerExecutableURL()
    let actualURL = try executableURL(auditToken: auditToken)
    guard actualURL == expectedURL else {
        throw ClientError.unauthorizedBroker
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
        throw ClientError.unauthorizedBroker
    }

    let runningHash = try runningCodeHash(auditToken: auditToken)
    let expectedHash = try staticCodeHash(executableURL: expectedURL)
    guard runningHash == expectedHash else {
        throw ClientError.unauthorizedBroker
    }
}

private func expectedBrokerExecutableURL() throws -> URL {
    guard let helperURL = Bundle.main.executableURL else {
        throw ClientError.brokerExecutableUnavailable
    }
    let contentsURL = helperURL
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    let brokerURL = contentsURL
        .appendingPathComponent("XPCServices", isDirectory: true)
        .appendingPathComponent("TerminalContextBrokerService.xpc", isDirectory: true)
        .appendingPathComponent("Contents/MacOS/TerminalContextBrokerService")
        .standardizedFileURL
        .resolvingSymlinksInPath()
    guard FileManager.default.isExecutableFile(atPath: brokerURL.path) else {
        throw ClientError.brokerExecutableUnavailable
    }
    return brokerURL
}

private func executableURL(auditToken: audit_token_t) throws -> URL {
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
        throw ClientError.unauthorizedBroker
    }
    return URL(fileURLWithPath: path)
        .standardizedFileURL
        .resolvingSymlinksInPath()
}

private func runningCodeHash(auditToken: audit_token_t) throws -> Data {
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
        throw ClientError.brokerCodeInvalid
    }

    var staticCode: SecStaticCode?
    guard SecCodeCopyStaticCode(dynamicCode, SecCSFlags(), &staticCode) == errSecSuccess,
          let staticCode else {
        throw ClientError.brokerCodeInvalid
    }
    return try codeHash(staticCode)
}

private func staticCodeHash(executableURL: URL) throws -> Data {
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
        throw ClientError.brokerCodeInvalid
    }
    return try codeHash(staticCode)
}

private func codeHash(_ staticCode: SecStaticCode) throws -> Data {
    var signingInformation: CFDictionary?
    guard SecCodeCopySigningInformation(
        staticCode,
        SecCSFlags(rawValue: kSecCSSigningInformation),
        &signingInformation
    ) == errSecSuccess,
        let information = signingInformation as NSDictionary?,
        let hash = information[kSecCodeInfoUnique as String] as? Data,
        !hash.isEmpty else {
        throw ClientError.brokerCodeInvalid
    }
    return hash
}

private func send<Request: Encodable>(_ request: Request, to fileDescriptor: Int32) throws {
    var data = try JSONEncoder().encode(request)
    data.append(0x0A)

    try data.withUnsafeBytes { bytes in
        var written = 0
        while written < bytes.count {
            let result = Darwin.write(
                fileDescriptor,
                bytes.baseAddress?.advanced(by: written),
                bytes.count - written
            )
            if result < 0, errno == EINTR { continue }
            guard result > 0 else {
                throw ClientError.systemCall("write", errno)
            }
            written += result
        }
    }
}

private func readResponse(from fileDescriptor: Int32) throws -> Data {
    let maximumBytes = 1024 * 1024
    var response = Data()
    var byte: UInt8 = 0

    while true {
        let result = Darwin.read(fileDescriptor, &byte, 1)
        if result < 0, errno == EINTR { continue }
        guard result > 0 else {
            if result == 0 { throw ClientError.connectionClosed }
            throw ClientError.systemCall("read", errno)
        }
        if byte == 0x0A { return response }
        response.append(byte)
        guard response.count <= maximumBytes else {
            throw ClientError.responseTooLarge
        }
    }
}

private func printResponse(_ response: Data) {
    FileHandle.standardOutput.write(response)
    FileHandle.standardOutput.write(Data([0x0A]))
}

do {
    let arguments = try Arguments(CommandLine.arguments)
    let fileDescriptor = try connect(to: arguments.socketPath)
    defer { _ = Darwin.close(fileDescriptor) }

    try send(
        Request(
            id: 1,
            method: "hello",
            params: HelloParams(originPaneID: arguments.paneID)
        ),
        to: fileDescriptor
    )
    printResponse(try readResponse(from: fileDescriptor))

    if arguments.listSurfaces {
        try send(
            Request(id: 2, method: "list_surfaces", params: EmptyParams()),
            to: fileDescriptor
        )
        printResponse(try readResponse(from: fileDescriptor))
    }
} catch {
    let message = (error as? ClientError)?.description ?? error.localizedDescription
    FileHandle.standardError.write(Data("error: \(message)\n".utf8))
    exit(EXIT_FAILURE)
}
