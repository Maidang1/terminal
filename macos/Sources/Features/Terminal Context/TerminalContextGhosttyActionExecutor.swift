import Foundation
import GhosttyKit

extension TerminalContext {
    @MainActor
    protocol GhosttyActionDriving {
        func containsActionablePane(_ paneID: PaneID) -> Bool
        func highlight(_ paneID: PaneID) throws
        func create(
            from sourcePaneID: PaneID,
            placement: SurfacePlacement
        ) throws -> PaneID
    }
}

/// Thin adapter for the only Ghostty mutations exposed to Terminal Context.
@MainActor
final class TerminalContextGhosttyActionDriver: TerminalContext.GhosttyActionDriving {
    struct Source {
        let currentPWD: () -> String?
        let highlight: () throws -> Void
        let create: (
            TerminalContext.SurfacePlacement,
            Ghostty.SurfaceConfiguration
        ) throws -> UUID
    }

    typealias SourceProvider = (TerminalContext.PaneID) -> Source?

    private let sourceProvider: SourceProvider

    init(store: TerminalContextStore, ghostty: Ghostty.App) {
        self.sourceProvider = { paneID in
            guard let source = store.paneActionSource(for: paneID) else {
                return nil
            }
            let surfaceView = source.surfaceView
            return Source(
                currentPWD: { surfaceView.pwd },
                highlight: { surfaceView.highlight() },
                create: { placement, configuration in
                    try Self.createSurface(
                        from: surfaceView,
                        placement: placement,
                        configuration: configuration,
                        ghostty: ghostty
                    )
                }
            )
        }
    }

    init(sourceProvider: @escaping SourceProvider) {
        self.sourceProvider = sourceProvider
    }

    func containsActionablePane(_ paneID: TerminalContext.PaneID) -> Bool {
        sourceProvider(paneID) != nil
    }

    func highlight(_ paneID: TerminalContext.PaneID) throws {
        guard let source = sourceProvider(paneID) else {
            throw TerminalContext.ActionExecutionError.unavailable
        }
        try source.highlight()
    }

    func create(
        from sourcePaneID: TerminalContext.PaneID,
        placement: TerminalContext.SurfacePlacement
    ) throws -> TerminalContext.PaneID {
        guard let source = sourceProvider(sourcePaneID),
              let pwd = source.currentPWD(),
              !pwd.isEmpty else {
            throw TerminalContext.ActionExecutionError.unavailable
        }

        var configuration = Ghostty.SurfaceConfiguration()
        configuration.workingDirectory = pwd
        configuration.command = nil

        switch placement {
        case .tab:
            configuration.context = GHOSTTY_SURFACE_CONTEXT_TAB
        case .splitHorizontal:
            configuration.context = GHOSTTY_SURFACE_CONTEXT_SPLIT
        case .splitVertical:
            configuration.context = GHOSTTY_SURFACE_CONTEXT_SPLIT
        }

        return TerminalContext.PaneID(
            rawValue: try source.create(placement, configuration)
        )
    }

    private static func createSurface(
        from sourceView: Ghostty.SurfaceView,
        placement: TerminalContext.SurfacePlacement,
        configuration: Ghostty.SurfaceConfiguration,
        ghostty: Ghostty.App
    ) throws -> UUID {
        guard let window = sourceView.window else {
            throw TerminalContext.ActionExecutionError.unavailable
        }

        switch placement {
        case .tab:
            guard let sourceController = window.windowController as? TerminalController,
                  sourceController.surfaceTree.contains(sourceView),
                  window.tabbingMode != .disallowed else {
                throw TerminalContext.ActionExecutionError.unavailable
            }
            if let fullscreenStyle = sourceController.fullscreenStyle,
               fullscreenStyle.isFullscreen,
               !fullscreenStyle.supportsTabs {
                throw TerminalContext.ActionExecutionError.unavailable
            }
            guard let createdController = TerminalController.newTab(
                ghostty,
                from: window,
                withBaseConfig: configuration
            ), createdController.window != nil,
               let root = createdController.surfaceTree.root,
               case .leaf(let createdView) = root else {
                throw TerminalContext.ActionExecutionError.failed
            }
            return createdView.id

        case .splitHorizontal, .splitVertical:
            guard let controller = window.windowController as? BaseTerminalController,
                  controller.surfaceTree.contains(sourceView) else {
                throw TerminalContext.ActionExecutionError.unavailable
            }
            let direction: SplitTree<Ghostty.SurfaceView>.NewDirection = switch placement {
            case .splitHorizontal: .right
            case .splitVertical: .down
            case .tab: preconditionFailure("tab handled above")
            }
            guard let createdView = controller.newSplit(
                at: sourceView,
                direction: direction,
                baseConfig: configuration
            ) else {
                throw TerminalContext.ActionExecutionError.failed
            }
            return createdView.id
        }
    }
}

/// Executes restricted pane actions without accepting a command, cwd, or path.
@MainActor
final class TerminalContextGhosttyActionExecutor: TerminalContext.TerminalActionExecuting {
    private let driver: any TerminalContext.GhosttyActionDriving

    init(driver: any TerminalContext.GhosttyActionDriving) {
        self.driver = driver
    }

    convenience init(
        store: TerminalContextStore,
        ghostty: Ghostty.App
    ) {
        self.init(
            driver: TerminalContextGhosttyActionDriver(
                store: store,
                ghostty: ghostty
            )
        )
    }

    func containsPane(_ paneID: TerminalContext.PaneID) -> Bool {
        driver.containsActionablePane(paneID)
    }

    func reveal(paneID: TerminalContext.PaneID) throws {
        guard driver.containsActionablePane(paneID) else {
            throw TerminalContext.ActionExecutionError.unavailable
        }
        try driver.highlight(paneID)
    }

    func create(
        from sourcePaneID: TerminalContext.PaneID,
        placement: TerminalContext.SurfacePlacement
    ) throws -> TerminalContext.PaneID {
        guard driver.containsActionablePane(sourcePaneID) else {
            throw TerminalContext.ActionExecutionError.unavailable
        }
        return try driver.create(from: sourcePaneID, placement: placement)
    }
}
