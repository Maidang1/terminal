import Foundation

extension TerminalContext {
    enum CommandIdentity {}

    typealias CommandID = EphemeralID<CommandIdentity>

    /// Correlates libghostty's surface-local semantic IDs with App-owned
    /// Command IDs. Both directions are pruned with the bounded timeline so a
    /// long-lived pane cannot accumulate one entry per command forever.
    struct SemanticCommandIndex<SurfaceKey: Hashable> {
        struct Source: Hashable {
            let surfaceKey: SurfaceKey
            let semanticID: UInt64
        }

        private var commandIDsBySource: [Source: CommandID] = [:]
        private var sourcesByCommandID: [CommandID: Source] = [:]

        var count: Int { sourcesByCommandID.count }

        mutating func associate(
            surfaceKey: SurfaceKey,
            semanticID: UInt64,
            commandID: CommandID
        ) {
            let source = Source(surfaceKey: surfaceKey, semanticID: semanticID)

            if let previousSource = sourcesByCommandID[commandID],
               previousSource != source {
                commandIDsBySource.removeValue(forKey: previousSource)
            }
            if let previousCommandID = commandIDsBySource[source],
               previousCommandID != commandID {
                sourcesByCommandID.removeValue(forKey: previousCommandID)
            }

            commandIDsBySource[source] = commandID
            sourcesByCommandID[commandID] = source
        }

        func commandID(surfaceKey: SurfaceKey, semanticID: UInt64) -> CommandID? {
            commandIDsBySource[Source(surfaceKey: surfaceKey, semanticID: semanticID)]
        }

        func source(for commandID: CommandID) -> Source? {
            sourcesByCommandID[commandID]
        }

        mutating func retain(
            surfaceKeys: Set<SurfaceKey>,
            commandIDs: Set<CommandID>
        ) {
            sourcesByCommandID = sourcesByCommandID.filter {
                commandIDs.contains($0.key) && surfaceKeys.contains($0.value.surfaceKey)
            }
            commandIDsBySource = Dictionary(
                uniqueKeysWithValues: sourcesByCommandID.map { ($0.value, $0.key) }
            )
        }

        mutating func removeCommands(_ commandIDs: Set<CommandID>) {
            for commandID in commandIDs {
                guard let source = sourcesByCommandID.removeValue(forKey: commandID) else {
                    continue
                }
                commandIDsBySource.removeValue(forKey: source)
            }
        }

        mutating func removeAll() {
            commandIDsBySource.removeAll(keepingCapacity: false)
            sourcesByCommandID.removeAll(keepingCapacity: false)
        }
    }

    enum CommandState: String, Codable, Sendable {
        case running
        case completed
    }

    /// A protocol timestamp that always encodes as an RFC3339 string.
    struct Timestamp: RawRepresentable, Codable, Equatable, Sendable, Comparable {
        private static let format = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

        let rawValue: Date

        init(rawValue: Date) {
            self.rawValue = rawValue
        }

        static func < (lhs: Timestamp, rhs: Timestamp) -> Bool {
            lhs.rawValue < rhs.rawValue
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            let value = try container.decode(String.self)

            do {
                self.init(rawValue: try Date(value, strategy: Self.format))
            } catch {
                throw DecodingError.dataCorruptedError(
                    in: container,
                    debugDescription: "invalid RFC3339 timestamp"
                )
            }
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            try container.encode(rawValue.formatted(Self.format))
        }

        func subtracting(nanoseconds: UInt64) -> Timestamp {
            Timestamp(
                rawValue: rawValue.addingTimeInterval(-Double(nanoseconds) / 1_000_000_000)
            )
        }
    }

    struct CommandSummary: Codable, Equatable, Sendable {
        let id: CommandID
        let paneID: PaneID
        let state: CommandState
        let command: String?
        let cwd: String?
        let startedAt: Timestamp
        let finishedAt: Timestamp?
        let exitStatus: Int?
        let contentRevision: Revision
        let outputAvailable: Bool

        enum CodingKeys: String, CodingKey {
            case id
            case paneID = "pane_id"
            case state
            case command
            case cwd
            case startedAt = "started_at"
            case finishedAt = "finished_at"
            case exitStatus = "exit_status"
            case contentRevision = "content_revision"
            case outputAvailable = "output_available"
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(id, forKey: .id)
            try container.encode(paneID, forKey: .paneID)
            try container.encode(state, forKey: .state)

            if let command {
                try container.encode(command, forKey: .command)
            } else {
                try container.encodeNil(forKey: .command)
            }

            if let cwd {
                try container.encode(cwd, forKey: .cwd)
            } else {
                try container.encodeNil(forKey: .cwd)
            }

            try container.encode(startedAt, forKey: .startedAt)
            if let finishedAt {
                try container.encode(finishedAt, forKey: .finishedAt)
            } else {
                try container.encodeNil(forKey: .finishedAt)
            }

            if let exitStatus {
                try container.encode(exitStatus, forKey: .exitStatus)
            } else {
                try container.encodeNil(forKey: .exitStatus)
            }

            try container.encode(contentRevision, forKey: .contentRevision)
            try container.encode(outputAvailable, forKey: .outputAvailable)
        }
    }

    /// Pure per-pane Command Block state. Completed values are replaced once,
    /// at the running-to-completed transition, and never mutated afterward.
    struct CommandTimeline {
        enum StartResult: Equatable {
            case started(CommandSummary)
            case alreadyRunning(CommandSummary)
        }

        private let capacityPerPane: Int
        private var summariesByPane: [PaneID: [CommandSummary]] = [:]

        init(capacityPerPane: Int = 100) {
            precondition(capacityPerPane > 0, "command timeline capacity must be positive")
            self.capacityPerPane = capacityPerPane
        }

        mutating func start(
            paneID: PaneID,
            command: String?,
            cwd: String?,
            at startedAt: Timestamp,
            id: CommandID = CommandID()
        ) -> StartResult {
            if let running = runningCommand(for: paneID) {
                return .alreadyRunning(running)
            }

            let summary = CommandSummary(
                id: id,
                paneID: paneID,
                state: .running,
                command: known(command),
                cwd: known(cwd),
                startedAt: startedAt,
                finishedAt: nil,
                exitStatus: nil,
                contentRevision: .zero,
                outputAvailable: false
            )
            append(summary)
            return .started(summary)
        }

        @discardableResult
        mutating func advanceRunningContent(
            paneID: PaneID,
            to revision: Revision,
            outputAvailable: Bool
        ) -> CommandSummary? {
            guard var summaries = summariesByPane[paneID],
                  let index = summaries.lastIndex(where: { $0.state == .running }) else {
                return nil
            }

            let current = summaries[index]
            guard revision >= current.contentRevision else { return current }
            guard revision > current.contentRevision ||
                    outputAvailable != current.outputAvailable else {
                return current
            }

            let updated = CommandSummary(
                id: current.id,
                paneID: current.paneID,
                state: current.state,
                command: current.command,
                cwd: current.cwd,
                startedAt: current.startedAt,
                finishedAt: current.finishedAt,
                exitStatus: current.exitStatus,
                contentRevision: revision,
                outputAvailable: outputAvailable
            )
            summaries[index] = updated
            summariesByPane[paneID] = summaries
            return updated
        }

        @discardableResult
        mutating func finish(
            paneID: PaneID,
            commandID: CommandID? = nil,
            exitStatus: Int?,
            at finishedAt: Timestamp
        ) -> CommandSummary? {
            guard var summaries = summariesByPane[paneID],
                  let index = summaries.lastIndex(where: {
                    $0.state == .running && (commandID == nil || $0.id == commandID)
                  }) else {
                return nil
            }

            let running = summaries[index]
            let completed = CommandSummary(
                id: running.id,
                paneID: running.paneID,
                state: .completed,
                command: running.command,
                cwd: running.cwd,
                startedAt: running.startedAt,
                finishedAt: max(finishedAt, running.startedAt),
                exitStatus: exitStatus,
                contentRevision: running.contentRevision,
                outputAvailable: running.outputAvailable
            )
            summaries[index] = completed
            summariesByPane[paneID] = summaries
            return completed
        }

        /// Records the shell-integration completion event currently exposed by
        /// libghostty. If a start event was observed, this closes that block.
        /// Otherwise it reconstructs timing from the semantic marker duration
        /// while leaving unavailable command fields explicitly unknown.
        @discardableResult
        mutating func recordCompletion(
            paneID: PaneID,
            command: String?,
            cwd: String?,
            exitStatus: Int?,
            durationNanoseconds: UInt64,
            at finishedAt: Timestamp,
            id: CommandID = CommandID()
        ) -> CommandSummary {
            if let completed = finish(
                paneID: paneID,
                exitStatus: exitStatus,
                at: finishedAt
            ) {
                return completed
            }

            let summary = CommandSummary(
                id: id,
                paneID: paneID,
                state: .completed,
                command: known(command),
                cwd: known(cwd),
                startedAt: finishedAt.subtracting(nanoseconds: durationNanoseconds),
                finishedAt: finishedAt,
                exitStatus: exitStatus,
                contentRevision: .zero,
                outputAvailable: false
            )
            append(summary)
            return summary
        }

        func commands(for paneID: PaneID, limit: Int = 20) -> [CommandSummary] {
            guard limit > 0, let summaries = summariesByPane[paneID] else { return [] }
            return Array(summaries.suffix(limit).reversed())
        }

        func command(id: CommandID, for paneID: PaneID) -> CommandSummary? {
            summariesByPane[paneID]?.first(where: { $0.id == id })
        }

        var retainedCommandIDs: Set<CommandID> {
            Set(summariesByPane.values.joined().map(\.id))
        }

        func runningCommand(for paneID: PaneID) -> CommandSummary? {
            summariesByPane[paneID]?.last(where: { $0.state == .running })
        }

        func paneCommandState(for paneID: PaneID) -> PaneCommandState {
            if runningCommand(for: paneID) != nil { return .running }
            if summariesByPane[paneID]?.contains(where: { $0.state == .completed }) == true {
                return .idle
            }
            return .unknown
        }

        func lastExitStatus(for paneID: PaneID) -> Int? {
            summariesByPane[paneID]?
                .last(where: { $0.state == .completed })?
                .exitStatus
        }

        mutating func removePane(_ paneID: PaneID) {
            summariesByPane.removeValue(forKey: paneID)
        }

        mutating func removePanes(notIn livePaneIDs: Set<PaneID>) {
            summariesByPane = summariesByPane.filter { livePaneIDs.contains($0.key) }
        }

        private mutating func append(_ summary: CommandSummary) {
            var summaries = summariesByPane[summary.paneID, default: []]
            summaries.append(summary)

            while summaries.count > capacityPerPane {
                guard let completedIndex = summaries.firstIndex(where: { $0.state == .completed }) else {
                    break
                }
                summaries.remove(at: completedIndex)
            }

            summariesByPane[summary.paneID] = summaries
        }

        private func known(_ value: String?) -> String? {
            guard let value, !value.isEmpty else { return nil }
            return value
        }
    }
}
