import AppKit
import XCTest

final class GhosttyTerminalContextUITests: GhosttyCustomConfigCase {
    override class var defaultTestSuite: XCTestSuite {
        XCTestSuite(forTestCaseClass: Self.self)
    }

    override static var runsForEachTargetApplicationUIConfiguration: Bool { false }

    @MainActor
    func testInspectorEnablementAndPrivateContext() throws {
        try updateConfig(
            """
            shell-integration = none
            macos-titlebar-style = native
            title = "Terminal Context UI Test"
            """
        )

        let app = try ghosttyApplication(defaultsSuite: "GHOSTTY_TERMINAL_CONTEXT_UI")
        app.launchArguments += ["-NSQuitAlwaysKeepsWindows", "NO"]
        app.launchEnvironment["GHOSTTY_CLEAR_USER_DEFAULTS"] = "YES"
        app.launch()

        let terminalWindow = app.windows.firstMatch
        XCTAssertTrue(terminalWindow.waitForExistence(timeout: 5))

        let statusButton = app.buttons["Open Context Inspector"]
        XCTAssertTrue(statusButton.waitForExistence(timeout: 5))
        XCTAssertTrue(terminalWindow.frame.contains(statusButton.frame))
        statusButton.click()

        let inspector = app.windows["Context Inspector"]
        XCTAssertTrue(inspector.waitForExistence(timeout: 5))

        let enabledToggle = inspector.descendants(matching: .any)["TerminalContext.Enabled"]
        XCTAssertTrue(enabledToggle.waitForExistence(timeout: 5))
        XCTAssertEqual(statusButton.value as? String, "Off")
        enabledToggle.click()
        XCTAssertTrue(waitForValue("On", of: statusButton, timeout: 5))

        let privateButton = inspector.buttons["Enter Private Context"]
        XCTAssertTrue(privateButton.waitForExistence(timeout: 5))
        privateButton.click()
        XCTAssertTrue(inspector.buttons["Leave Private Context"].waitForExistence(timeout: 5))

        let screenshot = inspector.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = "Context Inspector"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    func testContextEnabledAtLaunchInjectsDiscoveryEnvironment() throws {
        try updateConfig(
            """
            command = /bin/sh
            shell-integration = none
            macos-titlebar-style = native
            title = "Terminal Context Startup Test"
            """
        )

        let app = try ghosttyApplication(defaultsSuite: "GHOSTTY_TERMINAL_CONTEXT_STARTUP")
        let productsDirectory = try XCTUnwrap(
            ProcessInfo.processInfo.environment["__XCODE_BUILT_PRODUCTS_DIR_PATHS"]?
                .split(separator: ":")
                .first
                .map(String.init)
        )
        let adapterURL = URL(fileURLWithPath: productsDirectory, isDirectory: true)
            .appendingPathComponent("Ghostty.app/Contents/Helpers")
            .appendingPathComponent("terminal-context-mcp-adapter")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: adapterURL.path))
        app.launchArguments += [
            "-NSQuitAlwaysKeepsWindows", "NO",
            "-TerminalContext.Enabled", "YES",
        ]
        app.launchEnvironment["GHOSTTY_CLEAR_USER_DEFAULTS"] = "YES"
        app.launchEnvironment["TERMINAL_CONTEXT_TEST_ADAPTER"] = adapterURL.path
        app.launch()

        let statusButton = app.buttons["Open Context Inspector"]
        XCTAssertTrue(statusButton.waitForExistence(timeout: 5))
        XCTAssertEqual(statusButton.value as? String, "On")

        let terminal = app.descendants(matching: .textView).firstMatch
        XCTAssertTrue(terminal.waitForExistence(timeout: 5))
        terminal.click()

        let command = """
        result=NO_SOCKET_ENV; \
        if [ -n "${TERMINAL_CONTEXT_SOCKET:-}" ]; then \
        result=NO_PANE_ENV; \
        if [ -n "${TERMINAL_PANE_ID:-}" ]; then \
        result=NO_SOCKET_FILE; \
        attempt=0; while [ ! -S "$TERMINAL_CONTEXT_SOCKET" ] && \
        [ "$attempt" -lt 50 ]; do attempt=$((attempt + 1)); sleep 0.1; done; \
        if [ -S "$TERMINAL_CONTEXT_SOCKET" ]; then \
        result=CALL_FAILED; \
        output=$({ \
        /usr/bin/printf '%s\\n' \
        '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}' \
        '{"jsonrpc":"2.0","method":"notifications/initialized","params":{}}'; \
        call=2; while [ "$call" -le 12 ]; do \
        /usr/bin/printf \
        '{"jsonrpc":"2.0","id":%s,"method":"tools/call","params":{"name":"list_surfaces","arguments":{}}}\\n' \
        "$call"; call=$((call + 1)); sleep 1; done; \
        } | "$TERMINAL_CONTEXT_TEST_ADAPTER"); \
        case "$output" in *'"isError":false'*) result=READY;; esac; fi; fi; fi; \
        printf '\\n__TC_MCP_%s__\\n' "$result"
        """
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.setString(command, forType: .string))
        terminal.typeKey("v", modifierFlags: .command)
        terminal.typeKey(.return, modifierFlags: [])

        let allow = app.buttons["Allow Terminal Context Request"]
        XCTAssertTrue(
            allow.waitForExistence(timeout: 8),
            "The first MCP call must present an authorization request."
        )
        allow.click()

        let ready = NSPredicate(format: "value CONTAINS %@", "__TC_MCP_READY__")
        XCTAssertEqual(
            XCTWaiter.wait(
                for: [XCTNSPredicateExpectation(predicate: ready, object: terminal)],
                timeout: 20
            ),
            .completed,
            "A startup-enabled pane must complete a real list_surfaces MCP call."
        )
    }

    @MainActor
    private func waitForValue(
        _ value: String,
        of element: XCUIElement,
        timeout: TimeInterval
    ) -> Bool {
        let predicate = NSPredicate(format: "value == %@", value)
        return XCTWaiter.wait(
            for: [XCTNSPredicateExpectation(predicate: predicate, object: element)],
            timeout: timeout
        ) == .completed
    }
}
