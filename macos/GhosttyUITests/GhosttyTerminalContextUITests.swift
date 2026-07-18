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
