import Foundation

extension TerminalContext {
    enum PrivacyError: Error, Equatable {
        case contextDisabled
        case paneNotFound(PaneID)
    }

    /// Private Context is deliberately process-local. It is never written to
    /// preferences or restoration state.
    struct PrivacyModel {
        private var privatePaneIDs: Set<PaneID> = []

        func isPrivate(_ paneID: PaneID) -> Bool {
            privatePaneIDs.contains(paneID)
        }

        func allowsContent(for paneID: PaneID) -> Bool {
            !isPrivate(paneID)
        }

        @discardableResult
        mutating func setPrivate(
            _ isPrivate: Bool,
            for paneID: PaneID,
            livePaneIDs: Set<PaneID>
        ) throws -> Bool {
            guard livePaneIDs.contains(paneID) else {
                throw PrivacyError.paneNotFound(paneID)
            }

            if isPrivate {
                return privatePaneIDs.insert(paneID).inserted
            }
            return privatePaneIDs.remove(paneID) != nil
        }

        mutating func removePanes(notIn livePaneIDs: Set<PaneID>) {
            privatePaneIDs.formIntersection(livePaneIDs)
        }

        mutating func removeAll() {
            privatePaneIDs.removeAll(keepingCapacity: false)
        }
    }
}
