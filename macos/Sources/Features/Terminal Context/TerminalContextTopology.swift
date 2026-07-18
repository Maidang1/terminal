import Foundation

/// Domain types for the local, agent-neutral terminal context model.
enum TerminalContext {}

extension TerminalContext {
    struct EphemeralID<Kind>: RawRepresentable,
                               Codable,
                               Hashable,
                               Sendable,
                               CustomStringConvertible {
        let rawValue: UUID

        init(rawValue: UUID = UUID()) {
            self.rawValue = rawValue
        }

        var description: String { rawValue.uuidString }

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            self.init(rawValue: try container.decode(UUID.self))
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            try container.encode(rawValue)
        }
    }

    enum AppInstanceIdentity {}
    enum WindowIdentity {}
    enum TabIdentity {}
    enum PaneIdentity {}

    typealias AppInstanceID = EphemeralID<AppInstanceIdentity>
    typealias WindowID = EphemeralID<WindowIdentity>
    typealias TabID = EphemeralID<TabIdentity>
    typealias PaneID = EphemeralID<PaneIdentity>

    struct Revision: RawRepresentable, Codable, Hashable, Sendable, Comparable {
        static let zero = Revision(rawValue: 0)

        let rawValue: UInt64

        init(rawValue: UInt64) {
            self.rawValue = rawValue
        }

        static func < (lhs: Revision, rhs: Revision) -> Bool {
            lhs.rawValue < rhs.rawValue
        }

        func advanced() -> Revision {
            let (next, overflow) = rawValue.addingReportingOverflow(1)
            precondition(!overflow, "terminal context revision overflow")
            return Revision(rawValue: next)
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            self.init(rawValue: try container.decode(UInt64.self))
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            try container.encode(rawValue)
        }
    }

    struct TopologySnapshot: Codable, Equatable, Sendable {
        struct Window: Codable, Equatable, Sendable {
            let id: WindowID
            let tabs: [Tab]
        }

        struct Tab: Codable, Equatable, Sendable {
            let id: TabID
            let panes: [Pane]
        }

        struct Pane: Codable, Equatable, Sendable {
            let id: PaneID
        }

        let appInstanceID: AppInstanceID
        let revision: Revision
        let windows: [Window]

        enum CodingKeys: String, CodingKey {
            case appInstanceID = "app_instance_id"
            case revision
            case windows
        }
    }

    struct TopologyObservation<WindowKey: Hashable, TabKey: Hashable, PaneKey: Hashable> {
        struct Window {
            let key: WindowKey
            let tabs: [Tab]
        }

        struct Tab {
            let key: TabKey
            let panes: [Pane]
        }

        struct Pane {
            let key: PaneKey
            let id: PaneID?

            init(key: PaneKey) {
                self.key = key
                self.id = nil
            }

            init(key: PaneKey, id: PaneID) {
                self.key = key
                self.id = id
            }
        }

        let windows: [Window]
    }

    /// Assigns process-lifetime IDs to native UI identities and emits immutable
    /// snapshots. Removed identities are pruned immediately, so reappearing UI
    /// objects receive new IDs rather than reviving stale references.
    struct TopologyModel<WindowKey: Hashable, TabKey: Hashable, PaneKey: Hashable> {
        typealias Observation = TopologyObservation<WindowKey, TabKey, PaneKey>

        private var windowIDs: [WindowKey: WindowID] = [:]
        private var tabIDs: [TabKey: TabID] = [:]
        private var paneIDs: [PaneKey: PaneID] = [:]

        private(set) var snapshot: TopologySnapshot

        init(appInstanceID: AppInstanceID = AppInstanceID()) {
            self.snapshot = TopologySnapshot(
                appInstanceID: appInstanceID,
                revision: .zero,
                windows: []
            )
        }

        func paneID(for key: PaneKey) -> PaneID? {
            paneIDs[key]
        }

        @discardableResult
        mutating func update(_ observation: Observation) -> TopologySnapshot {
            var nextWindowIDs: [WindowKey: WindowID] = [:]
            var nextTabIDs: [TabKey: TabID] = [:]
            var nextPaneIDs: [PaneKey: PaneID] = [:]

            var seenWindowKeys: Set<WindowKey> = []
            var seenTabKeys: Set<TabKey> = []
            var seenPaneKeys: Set<PaneKey> = []

            let windows = observation.windows.compactMap { window -> TopologySnapshot.Window? in
                precondition(
                    seenWindowKeys.insert(window.key).inserted,
                    "duplicate terminal context window identity"
                )

                let tabs = window.tabs.compactMap { tab -> TopologySnapshot.Tab? in
                    precondition(
                        seenTabKeys.insert(tab.key).inserted,
                        "duplicate terminal context tab identity"
                    )

                    let panes = tab.panes.map { pane -> TopologySnapshot.Pane in
                        precondition(
                            seenPaneKeys.insert(pane.key).inserted,
                            "duplicate terminal context pane identity"
                        )

                        let id = paneIDs[pane.key] ?? pane.id ?? PaneID()
                        nextPaneIDs[pane.key] = id
                        return TopologySnapshot.Pane(id: id)
                    }

                    guard !panes.isEmpty else { return nil }

                    let id = tabIDs[tab.key] ?? TabID()
                    nextTabIDs[tab.key] = id
                    return TopologySnapshot.Tab(id: id, panes: panes)
                }

                guard !tabs.isEmpty else { return nil }

                let id = windowIDs[window.key] ?? WindowID()
                nextWindowIDs[window.key] = id
                return TopologySnapshot.Window(id: id, tabs: tabs)
            }

            windowIDs = nextWindowIDs
            tabIDs = nextTabIDs
            paneIDs = nextPaneIDs

            guard windows != snapshot.windows else { return snapshot }

            snapshot = TopologySnapshot(
                appInstanceID: snapshot.appInstanceID,
                revision: snapshot.revision.advanced(),
                windows: windows
            )
            return snapshot
        }
    }
}
