import Foundation
import Testing
@testable import Ghostty

struct TerminalContextTopologyTests {
    private typealias Model = TerminalContext.TopologyModel<String, String, String>
    private typealias Observation = TerminalContext.TopologyObservation<String, String, String>

    private let appInstanceID = TerminalContext.AppInstanceID(
        rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000001")!
    )

    private func observation(
        _ windows: [(String, [(String, [String])])]
    ) -> Observation {
        Observation(windows: windows.map { window in
            Observation.Window(
                key: window.0,
                tabs: window.1.map { tab in
                    Observation.Tab(
                        key: tab.0,
                        panes: tab.1.map(Observation.Pane.init(key:))
                    )
                }
            )
        })
    }

    @Test func emptyModelStartsAtRevisionZero() {
        let model = Model(appInstanceID: appInstanceID)

        #expect(model.snapshot.appInstanceID == appInstanceID)
        #expect(model.snapshot.revision == .zero)
        #expect(model.snapshot.windows.isEmpty)
    }

    @Test func firstTopologyProducesCanonicalSnapshot() throws {
        var model = Model(appInstanceID: appInstanceID)

        let snapshot = model.update(observation([
            ("window-1", [
                ("tab-1", ["pane-1", "pane-2"]),
                ("tab-2", ["pane-3"]),
            ]),
        ]))

        #expect(snapshot.revision.rawValue == 1)
        let window = try #require(snapshot.windows.first)
        #expect(window.tabs.count == 2)
        #expect(window.tabs[0].panes.count == 2)
        #expect(window.tabs[1].panes.count == 1)
    }

    @Test func unchangedTopologyKeepsIDsAndRevision() {
        var model = Model(appInstanceID: appInstanceID)
        let current = observation([
            ("window-1", [("tab-1", ["pane-1", "pane-2"])]),
        ])

        let first = model.update(current)
        let second = model.update(current)

        #expect(second == first)
        #expect(second.revision.rawValue == 1)
    }

    @Test func callerProvidedPaneIDIsUsedInSnapshot() {
        var model = Model(appInstanceID: appInstanceID)
        let paneID = TerminalContext.PaneID(
            rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000002")!
        )
        let current = Observation(windows: [
            Observation.Window(
                key: "window-1",
                tabs: [
                    Observation.Tab(
                        key: "tab-1",
                        panes: [Observation.Pane(key: "pane-1", id: paneID)]
                    ),
                ]
            ),
        ])

        let snapshot = model.update(current)

        #expect(snapshot.windows[0].tabs[0].panes[0].id == paneID)
    }

    @Test func reorderingPanesAdvancesRevisionWithoutChangingIDs() throws {
        var model = Model(appInstanceID: appInstanceID)
        let first = model.update(observation([
            ("window-1", [("tab-1", ["pane-1", "pane-2"])]),
        ]))

        let second = model.update(observation([
            ("window-1", [("tab-1", ["pane-2", "pane-1"])]),
        ]))

        #expect(second.revision.rawValue == 2)
        #expect(second.windows[0].id == first.windows[0].id)
        #expect(second.windows[0].tabs[0].id == first.windows[0].tabs[0].id)
        #expect(second.windows[0].tabs[0].panes[0].id == first.windows[0].tabs[0].panes[1].id)
        #expect(second.windows[0].tabs[0].panes[1].id == first.windows[0].tabs[0].panes[0].id)
    }

    @Test func removedIdentitiesAreNeverRevived() {
        var model = Model(appInstanceID: appInstanceID)
        let populated = observation([
            ("window-1", [("tab-1", ["pane-1"])]),
        ])

        let first = model.update(populated)
        let empty = model.update(observation([]))
        let reopened = model.update(populated)

        #expect(empty.revision.rawValue == 2)
        #expect(reopened.revision.rawValue == 3)
        #expect(reopened.windows[0].id != first.windows[0].id)
        #expect(reopened.windows[0].tabs[0].id != first.windows[0].tabs[0].id)
        #expect(reopened.windows[0].tabs[0].panes[0].id != first.windows[0].tabs[0].panes[0].id)
    }

    @Test func emptyContainersAreNotExposed() {
        var model = Model(appInstanceID: appInstanceID)

        let snapshot = model.update(observation([
            ("empty-window", [("empty-tab", [])]),
        ]))

        #expect(snapshot.revision == .zero)
        #expect(snapshot.windows.isEmpty)
    }

    @Test func appInstancesHaveIndependentIdentitySpaces() {
        var first = Model()
        var second = Model()
        let current = observation([
            ("window-1", [("tab-1", ["pane-1"])]),
        ])

        let firstSnapshot = first.update(current)
        let secondSnapshot = second.update(current)

        #expect(firstSnapshot.appInstanceID != secondSnapshot.appInstanceID)
        #expect(firstSnapshot.windows[0].id != secondSnapshot.windows[0].id)
        #expect(firstSnapshot.windows[0].tabs[0].id != secondSnapshot.windows[0].tabs[0].id)
        #expect(firstSnapshot.windows[0].tabs[0].panes[0].id != secondSnapshot.windows[0].tabs[0].panes[0].id)
    }

    @Test func snapshotEncodingMatchesProtocolShape() throws {
        var model = Model(appInstanceID: appInstanceID)
        let snapshot = model.update(observation([
            ("window-1", [("tab-1", ["pane-1"])]),
        ]))

        let data = try JSONEncoder().encode(snapshot)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let windows = try #require(json["windows"] as? [[String: Any]])
        let tabs = try #require(windows.first?["tabs"] as? [[String: Any]])
        let panes = try #require(tabs.first?["panes"] as? [[String: Any]])

        #expect(json["app_instance_id"] as? String == appInstanceID.rawValue.uuidString)
        #expect((json["revision"] as? NSNumber)?.uint64Value == 1)
        #expect(windows.first?["id"] is String)
        #expect(tabs.first?["id"] is String)
        #expect(panes.first?["id"] is String)
    }
}
