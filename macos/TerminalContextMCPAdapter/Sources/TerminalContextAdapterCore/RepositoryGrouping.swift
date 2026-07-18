import Foundation

public protocol RepositoryLocating: Sendable {
    func repositoryRoot(for workingDirectory: String) -> String?
}

public struct FilesystemRepositoryLocator: RepositoryLocating {
    public static let maximumPathBytes = 4 * 1024
    public static let maximumAncestorDepth = 64

    public init() {}

    public func repositoryRoot(for workingDirectory: String) -> String? {
        guard workingDirectory.hasPrefix("/"),
              workingDirectory.utf8.count <= Self.maximumPathBytes else {
            return nil
        }

        var isDirectory: ObjCBool = false
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: workingDirectory, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            return nil
        }

        var candidate = URL(fileURLWithPath: workingDirectory, isDirectory: true)
            .standardizedFileURL
            .resolvingSymlinksInPath()
        for _ in 0..<Self.maximumAncestorDepth {
            if fileManager.fileExists(
                atPath: candidate.appendingPathComponent(".git").path
            ) {
                return candidate.path
            }
            let parent = candidate.deletingLastPathComponent()
            guard parent.path != candidate.path else { return nil }
            candidate = parent
        }
        return nil
    }
}

public enum RepositoryGrouping {
    public static let maximumPaneCount = 256

    public static func addingGroups(
        to surfaces: JSONValue,
        locator: any RepositoryLocating
    ) -> JSONValue {
        guard case .object(var result) = surfaces,
              case .array(let panes)? = result["panes"] else {
            return surfaces
        }

        var groupedPaneIDs: [String: Set<String>] = [:]
        for pane in panes.prefix(maximumPaneCount) {
            guard case .object(let fields) = pane,
                  let paneID = fields["id"]?.stringValue,
                  let workingDirectory = fields["cwd"]?.stringValue,
                  let root = locator.repositoryRoot(for: workingDirectory) else {
                continue
            }
            groupedPaneIDs[root, default: []].insert(paneID)
        }

        result["repositories"] = .array(
            groupedPaneIDs.keys.sorted().map { root in
                .object([
                    "root": .string(root),
                    "pane_ids": .array(
                        groupedPaneIDs[root, default: []]
                            .sorted()
                            .map(JSONValue.string)
                    ),
                ])
            }
        )
        return .object(result)
    }
}
