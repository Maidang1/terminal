import AppKit

/// App-owned entry point for immutable Terminal Context snapshots.
///
/// Topology is sampled on demand from AppKit and Ghostty's existing split tree;
/// no Context work runs on input, PTY ingestion, or rendering paths.
@MainActor
final class TerminalContextStore {
    struct PaneActionSource {
        let paneID: TerminalContext.PaneID
        let surfaceView: Ghostty.SurfaceView
    }

    struct AttachmentTextSource {
        let paneID: TerminalContext.PaneID
        let surfaceView: Ghostty.SurfaceView
    }

    private enum NativeWindowIdentity: Hashable {
        case tabGroup(ObjectIdentifier)
        case standalone(ObjectIdentifier)
    }

    private typealias TopologyModel = TerminalContext.TopologyModel<
        NativeWindowIdentity,
        ObjectIdentifier,
        ObjectIdentifier
    >
    private typealias TopologyObservation = TopologyModel.Observation

    private struct NativeObservation {
        let topology: TopologyObservation
        let surfaceViewsByKey: [ObjectIdentifier: Ghostty.SurfaceView]
    }

    private typealias SemanticCommandIndex =
        TerminalContext.SemanticCommandIndex<ObjectIdentifier>

    private var topology: TopologyModel
    private var commands = TerminalContext.CommandTimeline()
    private var metadata = TerminalContext.PaneMetadataModel()
    private var privacy = TerminalContext.PrivacyModel()
    private let preferences: TerminalContext.Preferences
    private let changes = TerminalContext.ChangeCoordinator()
    private var paneIDsBySurface: [ObjectIdentifier: TerminalContext.PaneID] = [:]
    private var semanticCommandIndex = SemanticCommandIndex()
    private var semanticTrackingSurfaceKeys: Set<ObjectIdentifier> = []
    private var activeWaitCalls = 0
    private var topologyPollTask: Task<Void, Never>?

    var onEnabledStateChanged: ((Bool) -> Void)?
    var onPrivacyStateChanged: ((TerminalContext.PaneID, Bool) -> Void)?
    var onBrokerConfigurationChanged: (() -> Void)?

    init(
        preferences: TerminalContext.Preferences,
        appInstanceID: TerminalContext.AppInstanceID = TerminalContext.AppInstanceID()
    ) {
        self.preferences = preferences
        self.topology = TopologyModel(appInstanceID: appInstanceID)
    }

    convenience init() {
        self.init(preferences: TerminalContext.Preferences())
    }

    var appInstanceID: TerminalContext.AppInstanceID {
        topology.snapshot.appInstanceID
    }

    var revision: TerminalContext.Revision { changes.revision }

    var isEnabled: Bool { preferences.isEnabled }

    @discardableResult
    func setEnabled(_ enabled: Bool) -> Bool {
        guard preferences.setEnabled(enabled) else { return false }
        onEnabledStateChanged?(enabled)

        if enabled {
            let previousRevision = changes.revision
            _ = topologySnapshot()
            if changes.revision == previousRevision {
                changes.record(.topology)
            }
        } else {
            for surfaceView in observeTopology().surfaceViewsByKey.values {
                surfaceView.setSemanticCommandTrackingEnabled(false)
            }
            topologyPollTask?.cancel()
            topologyPollTask = nil
            _ = topology.update(TopologyObservation(windows: []))
            paneIDsBySurface.removeAll(keepingCapacity: false)
            semanticCommandIndex.removeAll()
            semanticTrackingSurfaceKeys.removeAll(keepingCapacity: false)
            commands.removePanes(notIn: [])
            metadata.removeAll()
            privacy.removeAll()
            changes.record(.topology)
        }

        return true
    }

    func topologySnapshot() -> TerminalContext.TopologySnapshot {
        guard isEnabled else {
            return TerminalContext.TopologySnapshot(
                appInstanceID: topology.snapshot.appInstanceID,
                revision: changes.revision,
                windows: []
            )
        }

        let nativeObservation = observeTopology()
        let observation = nativeObservation.topology
        let liveSurfaceKeys = Set(nativeObservation.surfaceViewsByKey.keys)

        let previousTopologyRevision = topology.snapshot.revision
        let topologySnapshot = topology.update(observation)
        let surfaceKeys = observation.windows.flatMap { window in
            window.tabs.flatMap { tab in tab.panes.map(\.key) }
        }

        paneIDsBySurface = Dictionary(uniqueKeysWithValues: surfaceKeys.compactMap { key in
            topology.paneID(for: key).map { (key, $0) }
        })
        let livePaneIDs = Set(paneIDsBySurface.values)
        commands.removePanes(notIn: livePaneIDs)
        privacy.removePanes(notIn: livePaneIDs)
        for (surfaceKey, surfaceView) in nativeObservation.surfaceViewsByKey {
            guard let paneID = paneIDsBySurface[surfaceKey] else { continue }

            if privacy.isPrivate(paneID) {
                if semanticTrackingSurfaceKeys.remove(surfaceKey) != nil {
                    surfaceView.setSemanticCommandTrackingEnabled(false)
                }
            } else if semanticTrackingSurfaceKeys.insert(surfaceKey).inserted {
                surfaceView.setSemanticCommandTrackingEnabled(true)
            }
        }
        semanticTrackingSurfaceKeys.formIntersection(liveSurfaceKeys)
        let retainedCommandIDs = commands.retainedCommandIDs
        semanticCommandIndex.retain(
            surfaceKeys: liveSurfaceKeys,
            commandIDs: retainedCommandIDs
        )
        refreshRunningCommandContentState(
            surfaceViewsByKey: nativeObservation.surfaceViewsByKey
        )

        let metadataChanges = metadata.update(surfaceKeys.compactMap { key in
            guard let paneID = paneIDsBySurface[key],
                  !privacy.isPrivate(paneID),
                  let surfaceView = nativeObservation.surfaceViewsByKey[key] else {
                return nil
            }
            return makeMetadata(paneID: paneID, surfaceView: surfaceView)
        })
        if topologySnapshot.revision != previousTopologyRevision {
            changes.record(.topology)
            onBrokerConfigurationChanged?()
        }
        for paneID in metadataChanges {
            changes.record(.metadata(paneID))
        }

        return TerminalContext.TopologySnapshot(
            appInstanceID: topologySnapshot.appInstanceID,
            revision: changes.revision,
            windows: topologySnapshot.windows
        )
    }

    func commandSummaries(
        for paneID: TerminalContext.PaneID,
        limit: Int = 20
    ) -> [TerminalContext.CommandSummary] {
        guard isEnabled else { return [] }
        _ = topologySnapshot()
        guard privacy.allowsContent(for: paneID) else { return [] }
        return commands.commands(for: paneID, limit: limit)
    }

    func commandContent(
        for paneID: TerminalContext.PaneID,
        commandID: TerminalContext.CommandID,
        maxBytes: Int = TerminalContext.CommandContentSnapshot.defaultMaxBytes
    ) throws -> TerminalContext.CommandContentSnapshot {
        guard maxBytes > 0,
              maxBytes <= TerminalContext.CommandContentSnapshot.maximumBytes else {
            throw TerminalContext.CommandContentError.invalidLimit(
                requested: maxBytes,
                maximum: TerminalContext.CommandContentSnapshot.maximumBytes
            )
        }
        guard isEnabled else { throw TerminalContext.CommandContentError.unavailable }
        _ = topologySnapshot()
        guard privacy.allowsContent(for: paneID) else {
            throw TerminalContext.CommandContentError.unavailable
        }
        guard let summary = commands.command(id: commandID, for: paneID) else {
            throw TerminalContext.CommandContentError.commandNotFound
        }
        guard let source = semanticCommandIndex.source(for: commandID) else {
            throw TerminalContext.CommandContentError.commandExpired
        }

        let nativeObservation = observeTopology()
        guard let surfaceView = nativeObservation.surfaceViewsByKey[source.surfaceKey] else {
            throw TerminalContext.CommandContentError.commandExpired
        }

        let output: Ghostty.SurfaceView.SemanticCommandOutput
        do {
            output = try surfaceView.readSemanticCommand(
                source.semanticID,
                maxBytes: maxBytes
            )
        } catch let error as Ghostty.SurfaceView.SemanticCommandError {
            switch error {
            case .notFound, .expired:
                throw TerminalContext.CommandContentError.commandExpired
            case .invalidLimit:
                throw TerminalContext.CommandContentError.invalidLimit(
                    requested: maxBytes,
                    maximum: TerminalContext.CommandContentSnapshot.maximumBytes
                )
            case .unavailable:
                throw TerminalContext.CommandContentError.unavailable
            }
        } catch {
            throw TerminalContext.CommandContentError.unavailable
        }

        if summary.state == .running,
           let updated = commands.advanceRunningContent(
            paneID: paneID,
            to: output.revision,
            outputAvailable: true
           ), updated != summary {
            changes.record(.content(paneID))
        }

        return try TerminalContext.CommandContentSnapshot.boundedTail(
            commandID: commandID,
            contentRevision: output.revision,
            state: summary.state,
            text: output.text,
            sourceTruncatedBefore: output.truncatedBefore,
            maxBytes: maxBytes
        )
    }

    func paneMetadataSnapshot() -> [TerminalContext.PaneMetadata] {
        guard isEnabled else { return [] }
        let snapshot = topologySnapshot()

        return snapshot.windows.flatMap { window in
            window.tabs.flatMap { tab in
                tab.panes.map { pane in
                    if privacy.isPrivate(pane.id) {
                        return TerminalContext.PaneMetadata.privateContext(id: pane.id)
                    }
                    return metadata.metadata(for: pane.id) ?? .unknown(id: pane.id)
                }
            }
        }
    }

    func isPrivate(_ paneID: TerminalContext.PaneID) -> Bool {
        privacy.isPrivate(paneID)
    }

    /// Returns only the native surface required for a restricted pane action.
    /// Private, disabled, closing, and stale panes are never actionable.
    func paneActionSource(
        for paneID: TerminalContext.PaneID
    ) -> PaneActionSource? {
        guard isEnabled else { return nil }
        _ = topologySnapshot()
        guard !privacy.isPrivate(paneID),
              let surfaceKey = paneIDsBySurface.first(where: {
                  $0.value == paneID
              })?.key,
              let surfaceView = observeTopology().surfaceViewsByKey[surfaceKey],
              surfaceView.surface != nil else {
            return nil
        }

        return PaneActionSource(paneID: paneID, surfaceView: surfaceView)
    }

    /// Snapshots live pane identities without exposing terminal content.
    func actionPaneIDsSnapshot() -> Set<TerminalContext.PaneID> {
        guard isEnabled else { return [] }
        _ = topologySnapshot()
        return Set(paneIDsBySurface.values)
    }

    /// Returns only a live, non-private surface for a direct user attachment.
    func attachmentTextSource(
        for paneID: TerminalContext.PaneID
    ) -> AttachmentTextSource? {
        guard isEnabled else { return nil }
        _ = topologySnapshot()
        guard !privacy.isPrivate(paneID),
              let surfaceKey = paneIDsBySurface.first(where: {
                  $0.value == paneID
              })?.key,
              let surfaceView = observeTopology().surfaceViewsByKey[surfaceKey],
              surfaceView.surface != nil else {
            return nil
        }

        return AttachmentTextSource(
            paneID: paneID,
            surfaceView: surfaceView
        )
    }

    /// Internal process anchor for local peer ancestry checks. Process IDs are
    /// never included in Terminal Context metadata or protocol responses.
    func childProcessID(for paneID: TerminalContext.PaneID) -> pid_t? {
        guard isEnabled else { return nil }
        _ = topologySnapshot()
        guard let surfaceKey = paneIDsBySurface.first(where: { $0.value == paneID })?.key else {
            return nil
        }
        return observeTopology().surfaceViewsByKey[surfaceKey]?.childProcessID
    }

    func childProcessIdentity(
        for paneID: TerminalContext.PaneID
    ) -> TerminalContext.LocalProcessIdentity? {
        guard let processID = childProcessID(for: paneID) else { return nil }
        return TerminalContext.LocalProcessIdentity.paneShellRoot(processID: processID)
    }

    @discardableResult
    func setPrivate(
        _ isPrivate: Bool,
        for paneID: TerminalContext.PaneID
    ) throws -> Bool {
        guard isEnabled else { throw TerminalContext.PrivacyError.contextDisabled }
        _ = topologySnapshot()

        let changed = try privacy.setPrivate(
            isPrivate,
            for: paneID,
            livePaneIDs: Set(paneIDsBySurface.values)
        )
        guard changed else { return false }
        onPrivacyStateChanged?(paneID, isPrivate)

        if isPrivate {
            removeContentSources(for: paneID)
            commands.removePane(paneID)
            metadata.removePane(paneID)
        }
        changes.record(.privacy(paneID))
        _ = topologySnapshot()
        return true
    }

    /// Adapts an OSC 133 command start. Command text is accepted only from the
    /// control sequence's decoded cmdline option; cwd comes from OSC 7 state.
    func commandStarted(
        surfaceView: Ghostty.SurfaceView,
        semanticID: UInt64,
        command: String?,
        startedAt: Date = Date()
    ) {
        guard isEnabled else { return }
        _ = topologySnapshot()
        let surfaceKey = ObjectIdentifier(surfaceView)
        guard let paneID = paneIDsBySurface[surfaceKey] else { return }
        guard privacy.allowsContent(for: paneID) else { return }

        let result = commands.start(
            paneID: paneID,
            command: command,
            cwd: surfaceView.pwd,
            at: TerminalContext.Timestamp(rawValue: startedAt)
        )
        let summary: TerminalContext.CommandSummary
        let didStart: Bool
        switch result {
        case .started(let value):
            summary = value
            didStart = true
        case .alreadyRunning(let value):
            summary = value
            didStart = false
        }

        semanticCommandIndex.associate(
            surfaceKey: surfaceKey,
            semanticID: semanticID,
            commandID: summary.id
        )
        if let info = try? surfaceView.semanticCommandInfo(semanticID),
           let updated = commands.advanceRunningContent(
                paneID: paneID,
                to: info.revision,
                outputAvailable: info.available
           ), updated != summary {
            changes.record(.content(paneID))
        }
        semanticCommandIndex.retain(
            surfaceKeys: Set(paneIDsBySurface.keys),
            commandIDs: commands.retainedCommandIDs
        )

        if didStart {
            changes.record(.commands(paneID))
        }
        if metadata.update(makeMetadata(paneID: paneID, surfaceView: surfaceView)) {
            changes.record(.metadata(paneID))
        }
    }

    func commandFinished(
        surfaceView: Ghostty.SurfaceView,
        semanticID: UInt64?,
        exitStatus: Int?,
        durationNanoseconds: UInt64,
        finishedAt: Date = Date()
    ) {
        guard isEnabled else { return }
        _ = topologySnapshot()
        guard let paneID = paneIDsBySurface[ObjectIdentifier(surfaceView)] else { return }
        guard privacy.allowsContent(for: paneID) else { return }

        let surfaceKey = ObjectIdentifier(surfaceView)
        let mappedCommandID = semanticID.flatMap {
            semanticCommandIndex.commandID(surfaceKey: surfaceKey, semanticID: $0)
        }
        if let mappedCommandID,
           commands.command(id: mappedCommandID, for: paneID)?.state == .completed {
            return
        }

        if let semanticID,
           let info = try? surfaceView.semanticCommandInfo(semanticID) {
            _ = commands.advanceRunningContent(
                paneID: paneID,
                to: info.revision,
                outputAvailable: info.available
            )
        }

        let timestamp = TerminalContext.Timestamp(rawValue: finishedAt)
        let completed: TerminalContext.CommandSummary
        if let mappedCommandID {
            guard let value = commands.finish(
                paneID: paneID,
                commandID: mappedCommandID,
                exitStatus: exitStatus,
                at: timestamp
            ) else { return }
            completed = value
        } else {
            completed = commands.recordCompletion(
                paneID: paneID,
                command: nil,
                cwd: nil,
                exitStatus: exitStatus,
                durationNanoseconds: durationNanoseconds,
                at: timestamp
            )
        }
        if let semanticID {
            semanticCommandIndex.associate(
                surfaceKey: surfaceKey,
                semanticID: semanticID,
                commandID: completed.id
            )
        }
        semanticCommandIndex.retain(
            surfaceKeys: Set(paneIDsBySurface.keys),
            commandIDs: commands.retainedCommandIDs
        )
        changes.record(.commands(paneID))
        if metadata.update(makeMetadata(paneID: paneID, surfaceView: surfaceView)) {
            changes.record(.metadata(paneID))
        }
    }

    func waitForChange(
        after revision: TerminalContext.Revision,
        timeoutMilliseconds: UInt64 = TerminalContext.ChangeCoordinator.defaultTimeoutMilliseconds
    ) async throws -> TerminalContext.WaitResult {
        _ = topologySnapshot()
        let shouldPollTopology = isEnabled
        if shouldPollTopology { beginTopologyPolling() }
        defer {
            if shouldPollTopology { endTopologyPolling() }
        }
        return try await changes.wait(
            after: revision,
            timeoutMilliseconds: timeoutMilliseconds
        )
    }

    private func observeTopology() -> NativeObservation {
        let controllers = TerminalController.all
        let controllersByWindow = Dictionary(
            uniqueKeysWithValues: controllers.compactMap { controller in
                controller.window.map { (ObjectIdentifier($0), controller) }
            }
        )

        var seenWindows: Set<NativeWindowIdentity> = []
        var windows: [TopologyObservation.Window] = []
        var surfaceViewsByKey: [ObjectIdentifier: Ghostty.SurfaceView] = [:]

        for controller in controllers {
            guard let window = controller.window else { continue }

            let identity: NativeWindowIdentity
            let tabWindows: [NSWindow]
            if let tabGroup = window.tabGroup {
                identity = .tabGroup(ObjectIdentifier(tabGroup))
                tabWindows = tabGroup.windows
            } else {
                identity = .standalone(ObjectIdentifier(window))
                tabWindows = [window]
            }

            guard seenWindows.insert(identity).inserted else { continue }

            let tabs = tabWindows.compactMap { tabWindow -> TopologyObservation.Tab? in
                guard let tabController = controllersByWindow[ObjectIdentifier(tabWindow)] else {
                    return nil
                }

                let panes = tabController.surfaceTree.map { surfaceView in
                    let key = ObjectIdentifier(surfaceView)
                    surfaceViewsByKey[key] = surfaceView
                    return TopologyObservation.Pane(
                        key: key,
                        id: TerminalContext.PaneID(rawValue: surfaceView.id)
                    )
                }
                guard !panes.isEmpty else { return nil }

                return TopologyObservation.Tab(
                    key: ObjectIdentifier(tabWindow),
                    panes: panes
                )
            }
            guard !tabs.isEmpty else { continue }

            windows.append(TopologyObservation.Window(key: identity, tabs: tabs))
        }

        return NativeObservation(
            topology: TopologyObservation(windows: windows),
            surfaceViewsByKey: surfaceViewsByKey
        )
    }

    private func makeMetadata(
        paneID: TerminalContext.PaneID,
        surfaceView: Ghostty.SurfaceView
    ) -> TerminalContext.PaneMetadata {
        TerminalContext.PaneMetadata(
            id: paneID,
            title: surfaceView.title,
            cwd: surfaceView.pwd,
            foregroundExecutable: nil,
            commandState: commands.paneCommandState(for: paneID),
            lastExitStatus: commands.lastExitStatus(for: paneID),
            isFocused: surfaceView.focused
        )
    }

    private func refreshRunningCommandContentState(
        surfaceViewsByKey: [ObjectIdentifier: Ghostty.SurfaceView]
    ) {
        for (surfaceKey, paneID) in paneIDsBySurface {
            guard privacy.allowsContent(for: paneID),
                  let running = commands.runningCommand(for: paneID),
                  let source = semanticCommandIndex.source(for: running.id),
                  source.surfaceKey == surfaceKey,
                  let surfaceView = surfaceViewsByKey[surfaceKey] else {
                continue
            }

            let info = try? surfaceView.semanticCommandInfo(source.semanticID)
            let updated = commands.advanceRunningContent(
                paneID: paneID,
                to: info?.revision ?? running.contentRevision,
                outputAvailable: info?.available ?? false
            )
            if let updated, updated != running {
                changes.record(.content(paneID))
            }
        }
    }

    private func removeContentSources(for paneID: TerminalContext.PaneID) {
        let commandIDs = Set(commands.commands(for: paneID, limit: Int.max).map(\.id))
        semanticCommandIndex.removeCommands(commandIDs)
    }

    private func beginTopologyPolling() {
        activeWaitCalls += 1
        guard topologyPollTask == nil else { return }

        topologyPollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 100_000_000)
                guard !Task.isCancelled, let self, self.activeWaitCalls > 0 else {
                    return
                }
                _ = self.topologySnapshot()
            }
        }
    }

    private func endTopologyPolling() {
        guard activeWaitCalls > 0 else { return }
        activeWaitCalls -= 1
        guard activeWaitCalls == 0 else { return }

        topologyPollTask?.cancel()
        topologyPollTask = nil
    }
}
