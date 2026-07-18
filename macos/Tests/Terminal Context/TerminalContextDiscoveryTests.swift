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
