import Foundation
import XCTest
@testable import TerminalContextAdapterCore

final class RepositoryGroupingTests: XCTestCase {
    func testFindsRepositoryFromNestedWorkingDirectory() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let nested = root.appendingPathComponent("Sources/Feature", isDirectory: true)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent(".git", isDirectory: true),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        XCTAssertEqual(
            FilesystemRepositoryLocator().repositoryRoot(for: nested.path),
            root.path
        )
    }

    func testRejectsRelativeAndOversizePaths() {
        let locator = FilesystemRepositoryLocator()
        XCTAssertNil(locator.repositoryRoot(for: "relative/path"))
        XCTAssertNil(
            locator.repositoryRoot(
                for: "/" + String(repeating: "a", count: 4 * 1024)
            )
        )
    }
}
