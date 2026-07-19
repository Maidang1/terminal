import Darwin
import Foundation
import Testing
@testable import Ghostty

struct TerminalContextDiscoveryTests {
    private let paneID = UUID(uuidString: "00000000-0000-4000-8000-000000000401")!

    @Test func disabledRemovesDiscoveryVariables() {
        let environment = TerminalContext.Discovery.environment(
            from: inheritedEnvironment,
            isEnabled: false,
            socketPath: "/tmp/current/context.sock",
            paneID: paneID
        )

        #expect(environment == ["PRESERVED": "value"])
    }

    @Test func missingSocketRemovesDiscoveryVariables() {
        let environment = TerminalContext.Discovery.environment(
            from: inheritedEnvironment,
            isEnabled: true,
            socketPath: nil,
            paneID: paneID
        )

        #expect(environment == ["PRESERVED": "value"])
    }

    @Test func staleDiscoveryVariablesAreReplaced() {
        let environment = TerminalContext.Discovery.environment(
            from: inheritedEnvironment,
            isEnabled: true,
            socketPath: "/tmp/current/context.sock",
            paneID: paneID
        )

        #expect(environment == [
            "PRESERVED": "value",
            "TERMINAL_CONTEXT_SOCKET": "/tmp/current/context.sock",
            "TERMINAL_PANE_ID": paneID.uuidString,
        ])
    }

    @Test func enabledInjectsOnlyDiscoveryMetadata() {
        let environment = TerminalContext.Discovery.environment(
            from: ["PRESERVED": "value"],
            isEnabled: true,
            socketPath: "/tmp/current/context.sock",
            paneID: paneID
        )

        #expect(environment == [
            "PRESERVED": "value",
            "TERMINAL_CONTEXT_SOCKET": "/tmp/current/context.sock",
            "TERMINAL_PANE_ID": paneID.uuidString,
        ])
        #expect(environment.keys.allSatisfy { !$0.localizedCaseInsensitiveContains("token") })
    }

    @Test func invalidSocketPathIsUnavailable() {
        #expect(TerminalContext.Discovery.validatedSocketPath("") == nil)
        #expect(TerminalContext.Discovery.validatedSocketPath("relative/context.sock") == nil)
        #expect(TerminalContext.Discovery.validatedSocketPath("/tmp/bad\0path") == nil)

        let maximumBytes = MemoryLayout.size(ofValue: sockaddr_un().sun_path)
        let longestValid = "/" + String(repeating: "x", count: maximumBytes - 2)
        let tooLong = "/" + String(repeating: "x", count: maximumBytes - 1)
        #expect(TerminalContext.Discovery.validatedSocketPath(longestValid) == longestValid)
        #expect(TerminalContext.Discovery.validatedSocketPath(tooLong) == nil)
    }

    @Test func appInstanceHasPredictableBoundedSocketPath() {
        let appInstanceID = TerminalContext.AppInstanceID(
            rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000402")!
        )

        let socketURL = TerminalContext.Discovery.socketURL(
            appInstanceID: appInstanceID
        )

        #expect(socketURL.path == "/tmp/gty.ctx.00000000-0000-4000-8000-000000000402/context.sock")
        #expect(TerminalContext.Discovery.validatedSocketPath(socketURL.path) != nil)
    }

    @Test @MainActor func startupDiscoveryAndStoreShareAppInstance() {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let preferences = TerminalContext.Preferences(defaults: defaults)
        let store = TerminalContextStore(
            preferences: preferences,
            appInstanceID: TerminalContext.Discovery.processAppInstanceID
        )

        #expect(store.appInstanceID == TerminalContext.Discovery.processAppInstanceID)
        #expect(
            TerminalContext.Discovery.socketURL(appInstanceID: store.appInstanceID) ==
                TerminalContext.Discovery.socketURL(
                    appInstanceID: TerminalContext.Discovery.processAppInstanceID
                )
        )
    }

    @Test @MainActor func launchArgumentOverridesPersistedEnablement() {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: "TerminalContext.Enabled")

        #expect(TerminalContext.Preferences.persistedEnabledValue(
            defaults: defaults,
            arguments: ["Ghostty", "-TerminalContext.Enabled", "YES"]
        ))
        #expect(!TerminalContext.Preferences.persistedEnabledValue(
            defaults: defaults,
            arguments: ["Ghostty"]
        ))
    }

    @Test func processSanitizationRemovesOnlyDiscoveryVariables() {
        var removedKeys: [String] = []
        TerminalContext.Discovery.removeInheritedProcessEnvironment {
            removedKeys.append($0)
        }

        #expect(removedKeys == [
            "TERMINAL_CONTEXT_SOCKET",
            "TERMINAL_PANE_ID",
        ])
    }

    private var inheritedEnvironment: [String: String] {
        [
            "PRESERVED": "value",
            "TERMINAL_CONTEXT_SOCKET": "/tmp/stale/context.sock",
            "TERMINAL_PANE_ID": "stale-pane",
        ]
    }
}
