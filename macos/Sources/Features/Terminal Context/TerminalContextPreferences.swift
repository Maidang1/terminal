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
            self.isEnabled = defaults.bool(forKey: Key.enabled)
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
