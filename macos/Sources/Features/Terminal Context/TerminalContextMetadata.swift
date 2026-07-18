import Foundation

extension TerminalContext {
    enum PaneCommandState: String, Codable, Sendable {
        case idle
        case running
        case unknown
    }

    enum SharingState: String, Codable, Sendable {
        case origin
        case shared
        case notShared = "not_shared"
        case `private`
    }

    /// The complete pane metadata allowlist. Private panes use the same type,
    /// but encode only their opaque ID and private sharing state.
    struct PaneMetadata: Codable, Equatable, Sendable {
        let id: PaneID
        let title: String?
        let cwd: String?
        let foregroundExecutable: String?
        let commandState: PaneCommandState
        let lastExitStatus: Int?
        let isFocused: Bool
        let sharing: SharingState

        enum CodingKeys: String, CodingKey {
            case id
            case title
            case cwd
            case foregroundExecutable = "foreground_executable"
            case commandState = "command_state"
            case lastExitStatus = "last_exit_status"
            case isFocused = "is_focused"
            case sharing
        }

        init(
            id: PaneID,
            title: String?,
            cwd: String?,
            foregroundExecutable: String?,
            commandState: PaneCommandState,
            lastExitStatus: Int?,
            isFocused: Bool,
            sharing: SharingState = .notShared
        ) {
            self.id = id
            self.title = Self.known(title)
            self.cwd = Self.known(cwd)
            self.foregroundExecutable = Self.known(foregroundExecutable)
            self.commandState = commandState
            self.lastExitStatus = lastExitStatus
            self.isFocused = isFocused
            self.sharing = sharing
        }

        static func privateContext(id: PaneID) -> PaneMetadata {
            PaneMetadata(
                id: id,
                title: nil,
                cwd: nil,
                foregroundExecutable: nil,
                commandState: .unknown,
                lastExitStatus: nil,
                isFocused: false,
                sharing: .private
            )
        }

        static func unknown(id: PaneID) -> PaneMetadata {
            PaneMetadata(
                id: id,
                title: nil,
                cwd: nil,
                foregroundExecutable: nil,
                commandState: .unknown,
                lastExitStatus: nil,
                isFocused: false
            )
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.init(
                id: try container.decode(PaneID.self, forKey: .id),
                title: try container.decodeIfPresent(String.self, forKey: .title),
                cwd: try container.decodeIfPresent(String.self, forKey: .cwd),
                foregroundExecutable: try container.decodeIfPresent(
                    String.self,
                    forKey: .foregroundExecutable
                ),
                commandState: try container.decodeIfPresent(
                    PaneCommandState.self,
                    forKey: .commandState
                ) ?? .unknown,
                lastExitStatus: try container.decodeIfPresent(Int.self, forKey: .lastExitStatus),
                isFocused: try container.decodeIfPresent(Bool.self, forKey: .isFocused) ?? false,
                sharing: try container.decode(SharingState.self, forKey: .sharing)
            )
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(id, forKey: .id)
            try container.encode(sharing, forKey: .sharing)
            guard sharing != .private else { return }

            try container.encode(title, forKey: .title)
            try container.encode(cwd, forKey: .cwd)
            try container.encode(foregroundExecutable, forKey: .foregroundExecutable)
            try container.encode(commandState, forKey: .commandState)
            try container.encode(lastExitStatus, forKey: .lastExitStatus)
            try container.encode(isFocused, forKey: .isFocused)
        }

        private static func known(_ value: String?) -> String? {
            guard let value, !value.isEmpty else { return nil }
            return value
        }
    }

    /// Stores only current non-private metadata. Adds and removals are covered
    /// by topology/privacy changes; only mutations of existing panes emit a
    /// metadata change category.
    struct PaneMetadataModel {
        private var metadataByPane: [PaneID: PaneMetadata] = [:]

        mutating func update(_ observations: [PaneMetadata]) -> [PaneID] {
            var seen: Set<PaneID> = []
            var next: [PaneID: PaneMetadata] = [:]
            var changed: [PaneID] = []

            for metadata in observations {
                precondition(seen.insert(metadata.id).inserted, "duplicate pane metadata identity")
                next[metadata.id] = metadata

                if let previous = metadataByPane[metadata.id], previous != metadata {
                    changed.append(metadata.id)
                }
            }

            metadataByPane = next
            return changed
        }

        @discardableResult
        mutating func update(_ metadata: PaneMetadata) -> Bool {
            let previous = metadataByPane.updateValue(metadata, forKey: metadata.id)
            return previous.map { $0 != metadata } ?? false
        }

        func metadata(for paneID: PaneID) -> PaneMetadata? {
            metadataByPane[paneID]
        }

        mutating func removePane(_ paneID: PaneID) {
            metadataByPane.removeValue(forKey: paneID)
        }

        mutating func removeAll() {
            metadataByPane.removeAll(keepingCapacity: false)
        }
    }
}
