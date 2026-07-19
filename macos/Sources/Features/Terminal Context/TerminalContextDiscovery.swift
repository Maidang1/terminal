import Darwin
import Foundation

extension TerminalContext {
    enum Discovery {
        static let socketEnvironmentKey = "TERMINAL_CONTEXT_SOCKET"
        static let paneIDEnvironmentKey = "TERMINAL_PANE_ID"
        static let processAppInstanceID = AppInstanceID()

        static func removeInheritedProcessEnvironment(
            unset: (String) -> Void = { key in
                key.withCString { pointer in
                    _ = Darwin.unsetenv(pointer)
                }
            }
        ) {
            unset(socketEnvironmentKey)
            unset(paneIDEnvironmentKey)
        }

        static func environment(
            from inheritedEnvironment: [String: String],
            isEnabled: Bool,
            socketPath: String?,
            paneID: UUID
        ) -> [String: String] {
            var environment = inheritedEnvironment
            environment.removeValue(forKey: socketEnvironmentKey)
            environment.removeValue(forKey: paneIDEnvironmentKey)

            guard isEnabled, let socketPath = validatedSocketPath(socketPath) else {
                return environment
            }

            environment[socketEnvironmentKey] = socketPath
            environment[paneIDEnvironmentKey] = paneID.uuidString
            return environment
        }

        static func validatedSocketPath(_ path: String?) -> String? {
            guard let path,
                  !path.isEmpty,
                  path.first == "/",
                  !path.contains("\0"),
                  path.utf8.count < MemoryLayout.size(ofValue: sockaddr_un().sun_path) else {
                return nil
            }
            return path
        }

        static func socketURL(
            appInstanceID: AppInstanceID,
            baseDirectoryURL: URL = URL(fileURLWithPath: "/tmp", isDirectory: true)
        ) -> URL {
            BrokerSocket.url(
                appInstanceID: appInstanceID,
                baseDirectoryURL: baseDirectoryURL
            )
        }
    }
}
