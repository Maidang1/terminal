import Foundation
import Testing
@testable import Ghostty

#if os(macOS)

@Suite(.serialized)
@MainActor
struct TerminalContextCodexIntegrationModelTests {
    @Test func initializationIsInertUntilExplicitRefresh() async {
        let lifecycle = FakeTerminalContextCodexLifecycle()
        let model = TerminalContextCodexIntegrationModel(lifecycle: lifecycle)

        #expect(model.health == nil)
        #expect(model.activity == .idle)
        #expect(model.lastError == nil)
        #expect(!model.isBusy)
        #expect(await lifecycle.invocations().isEmpty)

        #expect(model.refresh())
        #expect(
            await eventually {
                model.health?.state == .notInstalled && !model.isBusy
            }
        )
        #expect(await lifecycle.invocations() == [.refresh])
    }

    @Test func lifecycleRunsOffMainThreadAndPublishesOnMainActor() async throws {
        let lifecycle = ThreadRecordingCodexLifecycle(
            result: makeHealth(.healthy, version: "0.1.0")
        )
        let model = TerminalContextCodexIntegrationModel(lifecycle: lifecycle)

        #expect(model.install())
        #expect(model.activity == .running(.install))
        #expect(
            await eventually {
                model.health?.state == .healthy && model.activity == .idle
            }
        )

        let ranOnMainThread = try #require(lifecycle.ranOnMainThread as Bool?)
        #expect(!ranOnMainThread)
        #expect(model.lastError == nil)
    }

    @Test func successfulOperationsPublishHealthStateTransitions() async {
        let lifecycle = FakeTerminalContextCodexLifecycle(
            behaviors: [
                .install: [.success(makeHealth(.healthy, version: "0.1.0"))],
                .upgrade: [.success(makeHealth(.healthy, version: "0.2.0"))],
                .disable: [.success(makeHealth(.disabled, version: "0.2.0"))],
                .uninstall: [.success(makeHealth(.notInstalled))],
            ]
        )
        let model = TerminalContextCodexIntegrationModel(lifecycle: lifecycle)

        #expect(model.install())
        #expect(await waitForIdle(model))
        #expect(model.health?.pluginVersion == "0.1.0")

        #expect(model.upgrade())
        #expect(await waitForIdle(model))
        #expect(model.health?.pluginVersion == "0.2.0")

        #expect(model.disable())
        #expect(await waitForIdle(model))
        #expect(model.health?.state == .disabled)

        #expect(model.uninstall())
        #expect(await waitForIdle(model))
        #expect(model.health?.state == .notInstalled)
        #expect(
            await lifecycle.invocations() == [
                .install,
                .upgrade,
                .disable,
                .uninstall,
            ]
        )
    }

    @Test func lifecycleErrorIsStructuredAndNextSuccessClearsIt() async {
        let lifecycle = FakeTerminalContextCodexLifecycle(
            behaviors: [
                .refresh: [
                    .failure(.expected("codex unavailable")),
                    .success(makeHealth(.notInstalled)),
                ],
            ]
        )
        let model = TerminalContextCodexIntegrationModel(lifecycle: lifecycle)

        #expect(model.refresh())
        #expect(
            await eventually {
                model.lastError != nil && !model.isBusy
            }
        )
        #expect(model.health == nil)
        #expect(model.lastError?.operation == .refresh)
        #expect(
            model.lastError?.kind == .lifecycle(
                errorType: String(reflecting: FakeTerminalContextCodexLifecycle.TestError.self)
            )
        )
        #expect(model.lastError?.message == "codex unavailable")

        #expect(model.refresh())
        #expect(model.lastError == nil)
        #expect(await waitForIdle(model))
        #expect(model.health?.state == .notInstalled)
        #expect(model.lastError == nil)
    }

    @Test func busyRequestIsRejectedWithoutStartingAnotherOperation() async {
        let lifecycle = FakeTerminalContextCodexLifecycle(
            behaviors: [.install: [.suspended]]
        )
        let model = TerminalContextCodexIntegrationModel(lifecycle: lifecycle)

        #expect(model.install())
        #expect(
            await eventually {
                await lifecycle.invocations() == [.install]
            }
        )
        #expect(!model.upgrade())
        #expect(model.activity == .running(.install))
        #expect(model.lastError?.operation == .upgrade)
        #expect(model.lastError?.kind == .busy(activeOperation: .install))
        #expect(await lifecycle.invocations() == [.install])

        await lifecycle.resumeNext(
            .install,
            with: .success(makeHealth(.healthy, version: "0.1.0"))
        )
        #expect(await waitForIdle(model))
        #expect(model.health?.state == .healthy)
        #expect(model.lastError?.kind == .busy(activeOperation: .install))
    }

    @Test func explicitCancellationIsPublishedAndKeepsOperationsSerial() async {
        let lifecycle = FakeTerminalContextCodexLifecycle(
            behaviors: [
                .install: [.suspended],
                .refresh: [.success(makeHealth(.notInstalled))],
            ]
        )
        let model = TerminalContextCodexIntegrationModel(lifecycle: lifecycle)

        #expect(model.install())
        #expect(
            await eventually {
                await lifecycle.pendingOperationCount() == 1
            }
        )
        #expect(model.cancelCurrentOperation())
        #expect(!model.refresh())
        #expect(model.activity == .running(.install))
        #expect(
            await eventually {
                model.activity == .idle && model.lastError?.kind == .cancelled
            }
        )
        #expect(await lifecycle.cancelledOperations() == [.install])

        #expect(model.refresh())
        #expect(await waitForIdle(model))
        #expect(model.health?.state == .notInstalled)
        #expect(await lifecycle.invocations() == [.install, .refresh])
    }

    @Test func deinitCancelsOutstandingLifecycleOperation() async {
        let lifecycle = FakeTerminalContextCodexLifecycle(
            behaviors: [.install: [.suspended]]
        )
        var model: TerminalContextCodexIntegrationModel? =
            TerminalContextCodexIntegrationModel(lifecycle: lifecycle)
        weak let weakModel = model

        #expect(model?.install() == true)
        #expect(
            await eventually {
                await lifecycle.pendingOperationCount() == 1
            }
        )

        model = nil
        #expect(weakModel == nil)
        #expect(
            await eventually {
                await lifecycle.cancelledOperations() == [.install]
            }
        )
        #expect(await lifecycle.pendingOperationCount() == 0)
    }
}

private actor FakeTerminalContextCodexLifecycle:
    TerminalContextCodexIntegrationLifecycle
{
    enum TestError: Error, Equatable, LocalizedError, Sendable {
        case expected(String)

        var errorDescription: String? {
            switch self {
            case .expected(let message): message
            }
        }
    }

    enum Behavior: Sendable {
        case success(TerminalContextCodexIntegrationHealth)
        case failure(TestError)
        case suspended
    }

    private struct Pending {
        let id: UUID
        let operation: TerminalContextCodexIntegrationModel.Operation
        let continuation: CheckedContinuation<
            TerminalContextCodexIntegrationHealth,
            any Error
        >
    }

    private var queuedBehaviors: [
        TerminalContextCodexIntegrationModel.Operation: [Behavior]
    ]
    private var recordedInvocations: [TerminalContextCodexIntegrationModel.Operation] = []
    private var recordedCancellations: [TerminalContextCodexIntegrationModel.Operation] = []
    private var pending: [UUID: Pending] = [:]

    init(
        behaviors: [
            TerminalContextCodexIntegrationModel.Operation: [Behavior]
        ] = [:]
    ) {
        queuedBehaviors = behaviors
    }

    func install() async throws -> TerminalContextCodexIntegrationHealth {
        try await perform(.install)
    }

    func health() async throws -> TerminalContextCodexIntegrationHealth {
        try await perform(.refresh)
    }

    func upgrade() async throws -> TerminalContextCodexIntegrationHealth {
        try await perform(.upgrade)
    }

    func disable() async throws -> TerminalContextCodexIntegrationHealth {
        try await perform(.disable)
    }

    func uninstall() async throws -> TerminalContextCodexIntegrationHealth {
        try await perform(.uninstall)
    }

    func invocations() -> [TerminalContextCodexIntegrationModel.Operation] {
        recordedInvocations
    }

    func cancelledOperations() -> [TerminalContextCodexIntegrationModel.Operation] {
        recordedCancellations
    }

    func pendingOperationCount() -> Int {
        pending.count
    }

    func resumeNext(
        _ operation: TerminalContextCodexIntegrationModel.Operation,
        with result: Result<TerminalContextCodexIntegrationHealth, TestError>
    ) {
        guard let item = pending.values.first(where: { $0.operation == operation }) else {
            return
        }
        pending[item.id] = nil
        switch result {
        case .success(let health): item.continuation.resume(returning: health)
        case .failure(let error): item.continuation.resume(throwing: error)
        }
    }

    private func perform(
        _ operation: TerminalContextCodexIntegrationModel.Operation
    ) async throws -> TerminalContextCodexIntegrationHealth {
        recordedInvocations.append(operation)
        let behavior = queuedBehaviors[operation]?.isEmpty == false
            ? queuedBehaviors[operation]?.removeFirst()
            : nil
        switch behavior ?? .success(makeHealth(.notInstalled)) {
        case .success(let health):
            return health
        case .failure(let error):
            throw error
        case .suspended:
            return try await suspend(operation)
        }
    }

    private func suspend(
        _ operation: TerminalContextCodexIntegrationModel.Operation
    ) async throws -> TerminalContextCodexIntegrationHealth {
        let id = UUID()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                pending[id] = Pending(
                    id: id,
                    operation: operation,
                    continuation: continuation
                )
            }
        } onCancel: {
            Task { await self.cancel(id: id, operation: operation) }
        }
    }

    private func cancel(
        id: UUID,
        operation: TerminalContextCodexIntegrationModel.Operation
    ) {
        recordedCancellations.append(operation)
        pending.removeValue(forKey: id)?.continuation.resume(
            throwing: CancellationError()
        )
    }
}

private final class ThreadRecordingCodexLifecycle:
    TerminalContextCodexIntegrationLifecycle,
    @unchecked Sendable
{
    private let lock = NSLock()
    private let result: TerminalContextCodexIntegrationHealth
    private var recordedMainThread: Bool?

    var ranOnMainThread: Bool? {
        lock.withLock { recordedMainThread }
    }

    init(result: TerminalContextCodexIntegrationHealth) {
        self.result = result
    }

    func install() async throws -> TerminalContextCodexIntegrationHealth {
        lock.withLock { recordedMainThread = Thread.isMainThread }
        return result
    }

    func health() async throws -> TerminalContextCodexIntegrationHealth { result }
    func upgrade() async throws -> TerminalContextCodexIntegrationHealth { result }
    func disable() async throws -> TerminalContextCodexIntegrationHealth { result }
    func uninstall() async throws -> TerminalContextCodexIntegrationHealth { result }
}

@MainActor
private func waitForIdle(_ model: TerminalContextCodexIntegrationModel) async -> Bool {
    await eventually { !model.isBusy }
}

@MainActor
private func eventually(
    attempts: Int = 500,
    _ condition: @escaping @MainActor () async -> Bool
) async -> Bool {
    for _ in 0..<attempts {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(2))
    }
    return false
}

private func makeHealth(
    _ state: TerminalContextCodexIntegrationHealth.State,
    version: String? = nil
) -> TerminalContextCodexIntegrationHealth {
    TerminalContextCodexIntegrationHealth(
        state: state,
        issues: [],
        installedPluginURL: URL(fileURLWithPath: "/unused-test-plugin"),
        pluginVersion: version,
        marketplaceRegistered: state != .notInstalled,
        codexPluginRegistered: state == .healthy,
        codexPluginEnabled: state == .healthy
    )
}

#endif
