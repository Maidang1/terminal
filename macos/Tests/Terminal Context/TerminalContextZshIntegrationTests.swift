import Foundation
import Testing
@testable import Ghostty

struct TerminalContextZshIntegrationTests {
    @Test(
        arguments: [
            ("echo hello", "echo hello"),
            ("print 'a;b%c'", "print 'a%3Bb%25c'"),
            ("print \u{1B}]133;D\u{07}", "print %1B]133%3BD%07"),
            ("printf '中 文'", "printf '中 文'"),
        ]
    )
    func commandLineEncoding(input: String, expected: String) throws {
        let script = try #require(Bundle.main.url(
            forResource: "ghostty-integration",
            withExtension: nil,
            subdirectory: "ghostty/shell-integration/zsh"
        ))
        let process = Process()
        let stdout = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = [
            "-f",
            "-c",
            "source \"$1\"; _ghostty_urlencode_cmdline \"$2\"; print -rn -- \"$REPLY\"",
            "terminal-context-zsh-test",
            script.path,
            input,
        ]
        process.standardOutput = stdout
        process.standardError = Pipe()

        try process.run()
        process.waitUntilExit()
        let data = stdout.fileHandleForReading.readDataToEndOfFile()

        #expect(process.terminationStatus == 0)
        #expect(String(data: data, encoding: .utf8) == expected)
    }

    @Test func commandLineEncodingEscapesOSCCancellationBytes() throws {
        let script = try #require(Bundle.main.url(
            forResource: "ghostty-integration",
            withExtension: nil,
            subdirectory: "ghostty/shell-integration/zsh"
        ))
        let process = Process()
        let stdout = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = [
            "-f",
            "-c",
            "source \"$1\"; " +
                "_ghostty_urlencode_cmdline $'a\\x18b\\x1ac\\x9cd'; " +
                "print -rn -- \"$REPLY\"",
            "terminal-context-zsh-test",
            script.path,
        ]
        process.standardOutput = stdout
        process.standardError = Pipe()

        try process.run()
        process.waitUntilExit()
        let data = stdout.fileHandleForReading.readDataToEndOfFile()

        #expect(process.terminationStatus == 0)
        #expect(String(data: data, encoding: .utf8) == "a%18b%1Ac%9Cd")
    }
}
