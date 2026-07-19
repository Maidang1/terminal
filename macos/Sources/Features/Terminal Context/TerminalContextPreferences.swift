import Combine
import Foundation

extension TerminalContext {
    /// Context preferences live in macOS application preferences rather than
    /// Ghostty's terminal configuration file.
    @MainActor
    final class Preferences: ObservableObject {
        private enum Key {
            static let enabled = "TerminalContext.Enabled"
        }

        private let defaults: UserDefaults

        @Published private(set) var isEnabled: Bool

        init(defaults: UserDefaults = .ghostty) {
            self.defaults = defaults
            self.isEnabled = Self.persistedEnabledValue(defaults: defaults)
        }

        static func persistedEnabledValue(
            defaults: UserDefaults = .ghostty,
            arguments: [String] = ProcessInfo.processInfo.arguments
        ) -> Bool {
            var argumentOverride: Bool?
            for index in arguments.indices where arguments[index] == "-\(Key.enabled)" {
                let valueIndex = arguments.index(after: index)
                guard arguments.indices.contains(valueIndex) else { continue }
                argumentOverride = (arguments[valueIndex] as NSString).boolValue
            }
            if let argumentOverride { return argumentOverride }
            return defaults.bool(forKey: Key.enabled)
        }

        @discardableResult
        func setEnabled(_ enabled: Bool) -> Bool {
            guard enabled != isEnabled else { return false }
            defaults.set(enabled, forKey: Key.enabled)
            isEnabled = enabled
            return true
        }
    }
}
