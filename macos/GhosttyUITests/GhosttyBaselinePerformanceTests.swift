import AppKit
import XCTest

/// Manual performance baselines for an otherwise unmodified Ghostty build.
///
/// These tests inherit the UI test opt-in from `GhosttyCustomConfigCase` and
/// therefore do not run as part of the normal test suite. Run them explicitly
/// with `IDE_DISABLED_OS_ACTIVITY_DT_MODE=1` and `-only-testing`.
final class GhosttyBaselinePerformanceTests: GhosttyCustomConfigCase {
    override class var defaultTestSuite: XCTestSuite {
        XCTestSuite(forTestCaseClass: Self.self)
    }

    override static var runsForEachTargetApplicationUIConfiguration: Bool { false }

    private static let sustainedOutputLine = String(repeating: "0123456789abcdef", count: 4)
    private static let sustainedOutputLines = 200_000

    @MainActor
    private func performanceApplication(contextEnabled: Bool) throws -> XCUIApplication {
        try updateConfig(
            """
            shell-integration = none
            window-width = 100
            window-height = 30
            """
        )

        let suite = contextEnabled
            ? "GHOSTTY_CONTEXT_ON_PERFORMANCE"
            : "GHOSTTY_BASELINE_PERFORMANCE"
        let app = try ghosttyApplication(defaultsSuite: suite)
        app.launchArguments += [
            "-NSQuitAlwaysKeepsWindows", "NO",
            "-TerminalContext.Enabled", contextEnabled ? "YES" : "NO",
        ]
        app.launchEnvironment["GHOSTTY_CLEAR_USER_DEFAULTS"] = "YES"
        return app
    }

    @MainActor
    func testApplicationLaunchToResponsive() throws {
        try measureApplicationLaunch(contextEnabled: false)
    }

    @MainActor
    func testContextOnApplicationLaunchToResponsive() throws {
        try measureApplicationLaunch(contextEnabled: true)
    }

    @MainActor
    private func measureApplicationLaunch(contextEnabled: Bool) throws {
        let app = try performanceApplication(contextEnabled: contextEnabled)
        let options = XCTMeasureOptions()
        options.iterationCount = 10
        options.invocationOptions = [.manuallyStart, .manuallyStop]

        measure(metrics: [XCTClockMetric()], options: options) {
            app.terminate()

            startMeasuring()
            app.launch()
            stopMeasuring()

            XCTAssertEqual(app.state, .runningForeground)
        }
    }

    @MainActor
    func testIdleMemory() throws {
        try measureIdleMemory(contextEnabled: false)
    }

    @MainActor
    func testContextOnIdleMemory() throws {
        try measureIdleMemory(contextEnabled: true)
    }

    @MainActor
    private func measureIdleMemory(contextEnabled: Bool) throws {
        let app = try performanceApplication(contextEnabled: contextEnabled)
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 5))

        // Let shell startup, font loading, and renderer allocation settle.
        Thread.sleep(forTimeInterval: 5)

        let options = XCTMeasureOptions()
        options.iterationCount = 5
        measure(
            metrics: [XCTMemoryMetric(application: app)],
            options: options
        ) {
            Thread.sleep(forTimeInterval: 1)
        }
    }

    @MainActor
    func testInputToCapturedFrame() throws {
        try measureInputToCapturedFrame(contextEnabled: false)
    }

    @MainActor
    func testContextOnInputToCapturedFrame() throws {
        try measureInputToCapturedFrame(contextEnabled: true)
    }

    @MainActor
    private func measureInputToCapturedFrame(contextEnabled: Bool) throws {
        let app = try performanceApplication(contextEnabled: contextEnabled)
        app.launch()

        let terminal = app.descendants(matching: .textView).firstMatch
        XCTAssertTrue(terminal.waitForExistence(timeout: 5))
        terminal.click()

        let options = XCTMeasureOptions()
        options.iterationCount = 10
        options.invocationOptions = [.manuallyStart, .manuallyStop]
        var iteration = 0

        measure(metrics: [XCTClockMetric()], options: options) {
            iteration += 1
            let token = "baseline\(iteration)x"
            let before = terminal.screenshot().pngRepresentation

            startMeasuring()
            terminal.typeText(token)
            let after = terminal.screenshot().pngRepresentation
            stopMeasuring()

            XCTAssertNotEqual(before, after)
        }
    }

    @MainActor
    @available(macOS 26.0, *)
    func testSustainedOutput() throws {
        try measureSustainedOutput(contextEnabled: false)
    }

    @MainActor
    @available(macOS 26.0, *)
    func testContextOnSustainedOutput() throws {
        try measureSustainedOutput(contextEnabled: true)
    }

    @MainActor
    @available(macOS 26.0, *)
    private func measureSustainedOutput(contextEnabled: Bool) throws {
        let app = try performanceApplication(contextEnabled: contextEnabled)
        app.launch()

        let terminal = app.descendants(matching: .textView).firstMatch
        XCTAssertTrue(terminal.waitForExistence(timeout: 5))
        terminal.click()

        let options = XCTMeasureOptions()
        options.iterationCount = 3
        var iteration = 0

        measure(
            metrics: [
                XCTClockMetric(),
                XCTCPUMetric(application: app),
                XCTMemoryMetric(application: app),
                XCTHitchMetric(application: app),
            ],
            options: options
        ) {
            iteration += 1
            let label = contextEnabled ? "CONTEXT_ON" : "BASELINE"
            let marker = "__GHOSTTY_\(label)_\(iteration)__"
            let command = "/usr/bin/yes \(Self.sustainedOutputLine) " +
                "| /usr/bin/head -n \(Self.sustainedOutputLines); " +
                "printf '__GHOSTTY_%s_%d__\\n' \(label) \(iteration)"

            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            XCTAssertTrue(pasteboard.setString(command, forType: .string))
            terminal.typeKey("v", modifierFlags: .command)
            terminal.typeKey(.return, modifierFlags: [])

            let markerVisible = NSPredicate(format: "value CONTAINS %@", marker)
            let expectation = XCTNSPredicateExpectation(
                predicate: markerVisible,
                object: terminal
            )
            XCTAssertEqual(
                XCTWaiter.wait(for: [expectation], timeout: 60),
                .completed
            )
        }
    }
}
