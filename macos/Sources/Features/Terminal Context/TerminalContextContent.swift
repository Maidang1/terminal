import Foundation

extension TerminalContext {
    enum CommandContentError: Error, Equatable {
        case invalidLimit(requested: Int, maximum: Int)
        case commandNotFound
        case commandExpired
        case unavailable
    }

    enum ContentTrust: String, Codable, Sendable {
        case untrustedTerminalOutput = "untrusted_terminal_output"
    }

    struct CommandContentSnapshot: Codable, Equatable, Sendable {
        static let defaultMaxBytes = 256 * 1024
        static let maximumBytes = 1024 * 1024

        let commandID: CommandID
        let contentRevision: Revision
        let state: CommandState
        let text: String
        let truncatedBefore: Bool
        let truncatedAfter: Bool
        let byteCount: Int
        let trust: ContentTrust

        enum CodingKeys: String, CodingKey {
            case commandID = "command_id"
            case contentRevision = "content_revision"
            case state
            case text
            case truncatedBefore = "truncated_before"
            case truncatedAfter = "truncated_after"
            case byteCount = "byte_count"
            case trust
        }

        static func boundedTail(
            commandID: CommandID,
            contentRevision: Revision,
            state: CommandState,
            text sourceText: String,
            sourceTruncatedBefore: Bool = false,
            sourceTruncatedAfter: Bool = false,
            maxBytes: Int = defaultMaxBytes
        ) throws -> CommandContentSnapshot {
            guard maxBytes > 0, maxBytes <= maximumBytes else {
                throw CommandContentError.invalidLimit(
                    requested: maxBytes,
                    maximum: maximumBytes
                )
            }

            let normalized = sourceText
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
            let bytes = Array(normalized.utf8)
            var start = max(0, bytes.count - maxBytes)
            while start < bytes.count, bytes[start] & 0xC0 == 0x80 {
                start += 1
            }

            let boundedText = String(decoding: bytes[start...], as: UTF8.self)
            return CommandContentSnapshot(
                commandID: commandID,
                contentRevision: contentRevision,
                state: state,
                text: boundedText,
                truncatedBefore: sourceTruncatedBefore || start > 0,
                truncatedAfter: sourceTruncatedAfter,
                byteCount: boundedText.utf8.count,
                trust: .untrustedTerminalOutput
            )
        }
    }
}
