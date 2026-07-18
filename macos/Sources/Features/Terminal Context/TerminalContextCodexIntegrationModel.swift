import Combine
import Foundation

#if os(macOS)

/// Async boundary used by the App-facing model. Implementations must support
/// cooperative cancellation, even if the underlying lifecycle call cannot be
/// interrupted after it starts.
protocol TerminalContextCodexIntegrationLifecycle: Sendable {
    func install() async throws -> TerminalContextCodexIntegrationHealth
    func health() async throws -> TerminalContextCodexIntegrationHealth
    func upgrade() async throws -> TerminalContextCodexIntegrationHealth
    func disable() async throws -> TerminalContextCodexIntegrationHealth
    func uninstall() async throws -> TerminalContextCodexIntegrationHealth
}

/// Bridges the synchronous, UI-independent lifecycle service into the async
/// boundary. The model invokes this adapter from a detached worker.
final class TerminalContextCodexIntegrationLifecycleAdapter:
    TerminalContextCodexIntegrationLifecycle,
    @unchecked Sendable
{
    private let integration: TerminalContextCodexIntegration

    init(integration: TerminalContextCodexIntegration = .init()) {
        self.integration = integration
    }

    func install() async throws -> TerminalContextCodexIntegrationHealth {
        try Task.checkCancellation()
        return try integration.install()
    }

    func health() async throws -> TerminalContextCodexIntegrationHealth {
        try Task.checkCancellation()
        return try integration.health()
    }

    func upgrade() async throws -> TerminalContextCodexIntegrationHealth {
        try Task.checkCancellation()
        return try integration.upgrade()
    }

    func disable() async throws -> TerminalContextCodexIntegrationHealth {
        try Task.checkCancellation()
        return try integration.disable()
    }

    func uninstall() async throws -> TerminalContextCodexIntegrationHealth {
        try Task.checkCancellation()
        return try integration.uninstall()
    }
}

@MainActor
final class TerminalContextCodexIntegrationModel: ObservableObject {
    enum Operation: String, Equatable, Sendable {
        case refresh
        case install
        case upgrade
        case disable
        case uninstall
    }

    enum Activity: Equatable, Sendable {
        case idle
        case running(Operation)
    }

    struct Failure: Equatable, Sendable {
        enum Kind: Equatable, Sendable {
            case busy(activeOperation: Operation)
            case cancelled
            case lifecycle(errorType: String)
        }

        let operation: Operation
        let kind: Kind
        let message: String
    }

    @Published private(set) var health: TerminalContextCodexIntegrationHealth?
    @Published private(set) var activity: Activity = .idle
    @Published private(set) var lastError: Failure?

    var isBusy: Bool {
        if case .running = activity { return true }
        return false
    }

    private let lifecycle: any TerminalContextCodexIntegrationLifecycle
    private var operationID: UUID?
    private var operationTask: Task<Void, Never>?

    /// Construction is intentionally inert. Call `refresh()` explicitly before
    /// presenting lifecycle status that depends on the Codex CLI.
    init(
        lifecycle: any TerminalContextCodexIntegrationLifecycle =
            TerminalContextCodexIntegrationLifecycleAdapter()
    ) {
        self.lifecycle = lifecycle
    }

    deinit {
        operationTask?.cancel()
    }

    @discardableResult
    func refresh() -> Bool {
        start(.refresh)
    }

    @discardableResult
    func install() -> Bool {
        start(.install)
    }

    @discardableResult
    func upgrade() -> Bool {
        start(.upgrade)
    }

    @discardableResult
    func disable() -> Bool {
        start(.disable)
    }

    @discardableResult
    func uninstall() -> Bool {
        start(.uninstall)
    }

    /// Requests cooperative cancellation. The model remains busy until the
    /// active worker acknowledges cancellation, preserving operation ordering.
    @discardableResult
    func cancelCurrentOperation() -> Bool {
        guard let operationTask else { return false }
        operationTask.cancel()
        return true
    }

    private func start(_ operation: Operation) -> Bool {
        guard case .idle = activity else {
            guard case .running(let activeOperation) = activity else {
                return false
            }
            lastError = Failure(
                operation: operation,
                kind: .busy(activeOperation: activeOperation),
                message: "Cannot start \(operation.rawValue) while \(activeOperation.rawValue) is running"
            )
            return false
        }

        let id = UUID()
        let lifecycle = lifecycle
        operationID = id
        activity = .running(operation)
        lastError = nil
        operationTask = Task { @MainActor [weak self, lifecycle] in
            do {
                let health = try await Self.runInBackground(
                    operation,
                    lifecycle: lifecycle
                )
                try Task.checkCancellation()
                guard let self else { return }
                self.finish(id: id, health: health)
            } catch is CancellationError {
                guard let self else { return }
                self.finishCancellation(id: id, operation: operation)
            } catch {
                guard let self else { return }
                self.finishFailure(id: id, operation: operation, error: error)
            }
        }
        return true
    }

    nonisolated private static func runInBackground(
        _ operation: Operation,
        lifecycle: any TerminalContextCodexIntegrationLifecycle
    ) async throws -> TerminalContextCodexIntegrationHealth {
        try Task.checkCancellation()
        let worker = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            switch operation {
            case .refresh:
                return try await lifecycle.health()
            case .install:
                return try await lifecycle.install()
            case .upgrade:
                return try await lifecycle.upgrade()
            case .disable:
                return try await lifecycle.disable()
            case .uninstall:
                return try await lifecycle.uninstall()
            }
        }

        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    private func finish(
        id: UUID,
        health: TerminalContextCodexIntegrationHealth
    ) {
        guard operationID == id else { return }
        self.health = health
        resetOperation()
    }

    private func finishCancellation(id: UUID, operation: Operation) {
        guard operationID == id else { return }
        lastError = Failure(
            operation: operation,
            kind: .cancelled,
            message: "\(operation.rawValue.capitalized) was cancelled"
        )
        resetOperation()
    }

    private func finishFailure(id: UUID, operation: Operation, error: any Error) {
        guard operationID == id else { return }
        lastError = Failure(
            operation: operation,
            kind: .lifecycle(errorType: String(reflecting: type(of: error))),
            message: error.localizedDescription
        )
        resetOperation()
    }

    private func resetOperation() {
        operationID = nil
        operationTask = nil
        activity = .idle
    }
}

#endif
