import Darwin
import Foundation

#if os(macOS)

struct TerminalContextCodexCommandResult: Equatable, Sendable {
    let status: Int32
    let standardOutput: Data
    let standardError: Data
}

protocol TerminalContextCodexCommandRunning: AnyObject {
    func run(arguments: [String]) throws -> TerminalContextCodexCommandResult
}

enum TerminalContextCodexCommandRunnerError: Error, Equatable {
    case unableToResolveExecutable(TerminalContextCodexExecutableResolverError)
    case unableToCreateCaptureDirectory(String)
    case unableToCreateCaptureFile(String)
    case unableToLaunch(String)
    case unableToReadOutput(String)
}

enum TerminalContextCodexExecutableResolverError: Error, Equatable {
    enum Reason: String, Equatable {
        case notAbsolute
        case unavailable
        case directory
        case notExecutable
    }

    case invalidExecutable(path: String, reason: Reason)
    case executableNotFound(searchDirectories: [String])
}

struct TerminalContextCodexResolvedExecutable: Equatable {
    let executableURL: URL
    let environment: [String: String]
}

/// Resolves Codex without invoking a shell. Finder-launched applications have
/// a minimal PATH, so known local package-manager directories are appended to
/// inherited absolute entries. Relative and empty PATH entries are discarded
/// because they resolve against mutable process state.
struct TerminalContextCodexExecutableResolver {
    static let standardSearchDirectoryURLs = [
        URL(fileURLWithPath: "/opt/homebrew/bin", isDirectory: true),
        URL(fileURLWithPath: "/usr/local/bin", isDirectory: true),
        URL(fileURLWithPath: "/opt/local/bin", isDirectory: true),
        URL(fileURLWithPath: "/usr/bin", isDirectory: true),
        URL(fileURLWithPath: "/bin", isDirectory: true),
    ]

    static let homeRelativeSearchPaths = [
        ".local/bin",
        ".volta/bin",
        "Library/pnpm",
        ".bun/bin",
    ]

    private let fileManager: FileManager
    private let inheritedEnvironment: [String: String]
    private let homeDirectoryURL: URL
    private let searchDirectoryURLs: [URL]
    private let explicitExecutablePath: String?

    init(
        fileManager: FileManager = .default,
        inheritedEnvironment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectoryURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        standardSearchDirectoryURLs: [URL] = Self.standardSearchDirectoryURLs,
        explicitExecutablePath: String? = nil
    ) {
        self.fileManager = fileManager
        self.inheritedEnvironment = inheritedEnvironment
        self.homeDirectoryURL = homeDirectoryURL
        searchDirectoryURLs = standardSearchDirectoryURLs
        self.explicitExecutablePath = explicitExecutablePath
    }

    func resolve() throws -> TerminalContextCodexResolvedExecutable {
        if let explicitExecutablePath {
            let executableURL = try validateExplicitExecutable(explicitExecutablePath)
            return TerminalContextCodexResolvedExecutable(
                executableURL: executableURL,
                environment: normalizedEnvironment(executableURL: executableURL)
            )
        }

        let directories = candidateDirectories()
        var firstInvalid: TerminalContextCodexExecutableResolverError?
        for directory in directories {
            let candidate = directory.appendingPathComponent("codex", isDirectory: false)
            guard fileManager.fileExists(atPath: candidate.path) else { continue }
            do {
                let executableURL = try validateExecutableURL(candidate)
                return TerminalContextCodexResolvedExecutable(
                    executableURL: executableURL,
                    environment: normalizedEnvironment(executableURL: executableURL)
                )
            } catch let error as TerminalContextCodexExecutableResolverError {
                if firstInvalid == nil { firstInvalid = error }
            }
        }
        if let firstInvalid { throw firstInvalid }
        throw TerminalContextCodexExecutableResolverError.executableNotFound(
            searchDirectories: directories.map(\.path)
        )
    }

    private func validateExplicitExecutable(_ path: String) throws -> URL {
        guard path.hasPrefix("/") else {
            throw TerminalContextCodexExecutableResolverError.invalidExecutable(
                path: path,
                reason: .notAbsolute
            )
        }
        return try validateExecutableURL(URL(fileURLWithPath: path))
    }

    private func validateExecutableURL(_ url: URL) throws -> URL {
        let candidate = url.standardizedFileURL
        guard candidate.isFileURL, candidate.path.hasPrefix("/") else {
            throw TerminalContextCodexExecutableResolverError.invalidExecutable(
                path: url.path,
                reason: .notAbsolute
            )
        }
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(
            atPath: candidate.path,
            isDirectory: &isDirectory
        ) else {
            throw TerminalContextCodexExecutableResolverError.invalidExecutable(
                path: candidate.path,
                reason: .unavailable
            )
        }
        guard !isDirectory.boolValue else {
            throw TerminalContextCodexExecutableResolverError.invalidExecutable(
                path: candidate.path,
                reason: .directory
            )
        }
        guard fileManager.isExecutableFile(atPath: candidate.path) else {
            throw TerminalContextCodexExecutableResolverError.invalidExecutable(
                path: candidate.path,
                reason: .notExecutable
            )
        }
        return candidate
    }

    private func candidateDirectories() -> [URL] {
        let inherited = inheritedEnvironment["PATH"]?
            .split(separator: ":", omittingEmptySubsequences: false)
            .map(String.init)
            .compactMap(absoluteDirectoryURL(path:)) ?? []
        let homeDirectories = Self.homeRelativeSearchPaths.map {
            homeDirectoryURL.appendingPathComponent($0, isDirectory: true)
        }
        return uniqueAbsoluteDirectories(inherited + homeDirectories + searchDirectoryURLs)
    }

    private func normalizedEnvironment(executableURL: URL) -> [String: String] {
        var environment = inheritedEnvironment
        let executableDirectory = executableURL.deletingLastPathComponent()
        let directories = uniqueAbsoluteDirectories(
            [executableDirectory] + candidateDirectories()
        )
        environment["PATH"] = directories.map(\.path).joined(separator: ":")
        return environment
    }

    private func absoluteDirectoryURL(path: String) -> URL? {
        guard path.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
    }

    private func uniqueAbsoluteDirectories(_ urls: [URL]) -> [URL] {
        var seen: Set<String> = []
        return urls.compactMap { url in
            let candidate = url.standardizedFileURL
            guard candidate.isFileURL,
                  candidate.path.hasPrefix("/"),
                  seen.insert(candidate.path).inserted
            else { return nil }
            return candidate
        }
    }
}

/// Production command boundary. Output goes to files instead of pipes so a
/// verbose Codex process cannot block on a full pipe while the caller waits.
final class TerminalContextCodexProcessCommandRunner: TerminalContextCodexCommandRunning {
    private let fileManager: FileManager
    private let executableResolver: TerminalContextCodexExecutableResolver

    init(
        fileManager: FileManager = .default,
        executableResolver: TerminalContextCodexExecutableResolver = .init()
    ) {
        self.fileManager = fileManager
        self.executableResolver = executableResolver
    }

    func run(arguments: [String]) throws -> TerminalContextCodexCommandResult {
        let resolvedExecutable: TerminalContextCodexResolvedExecutable
        do {
            resolvedExecutable = try executableResolver.resolve()
        } catch let error as TerminalContextCodexExecutableResolverError {
            throw TerminalContextCodexCommandRunnerError.unableToResolveExecutable(error)
        }

        let captureDirectory = fileManager.temporaryDirectory.appendingPathComponent(
            "terminal-context-codex-\(UUID().uuidString)",
            isDirectory: true
        )
        do {
            try fileManager.createDirectory(
                at: captureDirectory,
                withIntermediateDirectories: false
            )
        } catch {
            throw TerminalContextCodexCommandRunnerError.unableToCreateCaptureDirectory(
                String(describing: error)
            )
        }
        defer { try? fileManager.removeItem(at: captureDirectory) }

        let standardOutputURL = captureDirectory.appendingPathComponent("stdout")
        let standardErrorURL = captureDirectory.appendingPathComponent("stderr")
        guard fileManager.createFile(atPath: standardOutputURL.path, contents: nil),
              fileManager.createFile(atPath: standardErrorURL.path, contents: nil) else {
            throw TerminalContextCodexCommandRunnerError.unableToCreateCaptureFile(
                captureDirectory.path
            )
        }

        let standardOutputHandle: FileHandle
        let standardErrorHandle: FileHandle
        do {
            standardOutputHandle = try FileHandle(forWritingTo: standardOutputURL)
            standardErrorHandle = try FileHandle(forWritingTo: standardErrorURL)
        } catch {
            throw TerminalContextCodexCommandRunnerError.unableToCreateCaptureFile(
                String(describing: error)
            )
        }
        defer {
            try? standardOutputHandle.close()
            try? standardErrorHandle.close()
        }

        let process = Process()
        process.executableURL = resolvedExecutable.executableURL
        process.arguments = arguments
        process.environment = resolvedExecutable.environment
        process.standardOutput = standardOutputHandle
        process.standardError = standardErrorHandle
        do {
            try process.run()
        } catch {
            throw TerminalContextCodexCommandRunnerError.unableToLaunch(
                String(describing: error)
            )
        }
        process.waitUntilExit()
        try? standardOutputHandle.synchronize()
        try? standardErrorHandle.synchronize()

        do {
            return TerminalContextCodexCommandResult(
                status: process.terminationStatus,
                standardOutput: try Data(contentsOf: standardOutputURL),
                standardError: try Data(contentsOf: standardErrorURL)
            )
        } catch {
            throw TerminalContextCodexCommandRunnerError.unableToReadOutput(
                String(describing: error)
            )
        }
    }
}

struct TerminalContextCodexIntegrationIssue: Hashable, Sendable {
    enum Code: String, Sendable {
        case installationMissing
        case marketplaceManifestMissing
        case marketplaceManifestInvalid
        case pluginManifestMissing
        case pluginManifestInvalid
        case mcpManifestMissing
        case mcpManifestInvalid
        case skillMissing
        case skillInvalid
        case unexpectedSymlink
        case sourceContainsAdapter
        case adapterMissing
        case adapterInvalid
        case adapterContentMismatch
        case adapterUnavailable
        case marketplaceNotRegistered
        case marketplaceRootMismatch
        case pluginRegistrationOrphaned
        case pluginSourceMismatch
    }

    let code: Code
    let detail: String
}

struct TerminalContextCodexIntegrationHealth: Equatable, Sendable {
    enum State: String, Sendable {
        case notInstalled
        case healthy
        case disabled
        case unhealthy
    }

    let state: State
    let issues: [TerminalContextCodexIntegrationIssue]
    let installedPluginURL: URL
    let pluginVersion: String?
    let marketplaceRegistered: Bool
    let codexPluginRegistered: Bool
    let codexPluginEnabled: Bool
}

enum TerminalContextCodexIntegrationError: Error, Equatable, LocalizedError {
    case invalidManagedPath(String)
    case sourceUnavailable(String)
    case invalidSource([TerminalContextCodexIntegrationIssue])
    case adapterOutsideCurrentApplication(expected: String, actual: String)
    case adapterUnavailable(String)
    case filesystem(operation: String, path: String, reason: String)
    case codexCommandFailed(arguments: [String], status: Int32, detail: String)
    case codexCommandUnavailable(arguments: [String], reason: String)
    case invalidCodexResponse(command: String, reason: String)
    case marketplaceConflict(name: String, expectedRoot: String, actualRoot: String)
    case registrationConflict(String)
    case alreadyInstalled
    case notInstalled
    case postconditionFailed(
        expected: TerminalContextCodexIntegrationHealth.State,
        actual: TerminalContextCodexIntegrationHealth.State,
        issues: [TerminalContextCodexIntegrationIssue]
    )
    case rollbackFailed(primary: String, recovery: [String])

    var errorDescription: String? {
        switch self {
        case .invalidManagedPath(let path):
            "Invalid Terminal Context managed path: \(path)"
        case .sourceUnavailable(let path):
            "Terminal Context plugin source is unavailable at \(path)"
        case .invalidSource(let issues):
            "Terminal Context plugin source is invalid: \(issues.map(\.detail).joined(separator: "; "))"
        case .adapterOutsideCurrentApplication(let expected, let actual):
            "Terminal Context adapter must be \(expected), not \(actual)"
        case .adapterUnavailable(let path):
            "Terminal Context adapter is unavailable at \(path)"
        case .filesystem(let operation, let path, let reason):
            "\(operation) failed for \(path): \(reason)"
        case .codexCommandFailed(let arguments, let status, let detail):
            "codex \(arguments.joined(separator: " ")) failed with status \(status): \(detail)"
        case .codexCommandUnavailable(let arguments, let reason):
            "Unable to run codex \(arguments.joined(separator: " ")): \(reason)"
        case .invalidCodexResponse(let command, let reason):
            "Invalid Codex response for \(command): \(reason)"
        case .marketplaceConflict(let name, let expectedRoot, let actualRoot):
            "Marketplace \(name) points to \(actualRoot), expected \(expectedRoot)"
        case .registrationConflict(let detail):
            "Terminal Context Codex registration conflict: \(detail)"
        case .alreadyInstalled:
            "Terminal Context is already installed; use upgrade instead"
        case .notInstalled:
            "Terminal Context is not installed"
        case .postconditionFailed(let expected, let actual, _):
            "Terminal Context lifecycle expected \(expected.rawValue), got \(actual.rawValue)"
        case .rollbackFailed(let primary, let recovery):
            "Terminal Context operation failed (\(primary)); rollback also failed: \(recovery.joined(separator: "; "))"
        }
    }
}

/// UI-independent owner of the local Codex plugin lifecycle. Construction only
/// captures dependencies and paths; every filesystem write and process launch
/// happens inside an explicit lifecycle method.
final class TerminalContextCodexIntegration {
    static let pluginName = "terminal-context"
    static let marketplaceName = "terminal-context-local"
    static let adapterExecutableName = "terminal-context-mcp-adapter"
    static let marketplaceManifestRelativePath = ".agents/plugins/marketplace.json"

    private static let maximumJSONBytes = 256 * 1024
    private static let maximumSkillBytes = 128 * 1024

    private let fileManager: FileManager
    private let commandRunner: any TerminalContextCodexCommandRunning
    private let configuredPluginSourceURL: URL?
    private let configuredApplicationSupportURL: URL?
    private let appBundleURL: URL
    private let adapterExecutableURL: URL
    private let bundleResourceURL: URL?
    private let bundleIdentifier: String
    private let operationLock = NSLock()

    init(
        fileManager: FileManager = .default,
        commandRunner: any TerminalContextCodexCommandRunning = TerminalContextCodexProcessCommandRunner(),
        bundle: Bundle = .main,
        pluginSourceURL: URL? = nil,
        applicationSupportDirectoryURL: URL? = nil,
        appBundleURL: URL? = nil,
        adapterExecutableURL: URL? = nil
    ) {
        self.fileManager = fileManager
        self.commandRunner = commandRunner
        configuredPluginSourceURL = pluginSourceURL
        configuredApplicationSupportURL = applicationSupportDirectoryURL
        let resolvedAppBundleURL = appBundleURL ?? bundle.bundleURL
        self.appBundleURL = resolvedAppBundleURL
        self.adapterExecutableURL = adapterExecutableURL
            ?? resolvedAppBundleURL
                .appendingPathComponent("Contents/Helpers", isDirectory: true)
                .appendingPathComponent(Self.adapterExecutableName)
        bundleResourceURL = bundle.resourceURL
        bundleIdentifier = bundle.bundleIdentifier ?? "com.mitchellh.ghostty"
    }

    func install() throws -> TerminalContextCodexIntegrationHealth {
        try withOperationLock { try installUnlocked() }
    }

    func health() throws -> TerminalContextCodexIntegrationHealth {
        try withOperationLock { try healthUnlocked() }
    }

    func upgrade() throws -> TerminalContextCodexIntegrationHealth {
        try withOperationLock { try upgradeUnlocked() }
    }

    func disable() throws -> TerminalContextCodexIntegrationHealth {
        try withOperationLock { try disableUnlocked() }
    }

    func uninstall() throws -> TerminalContextCodexIntegrationHealth {
        try withOperationLock { try uninstallUnlocked() }
    }

    private func withOperationLock<T>(_ body: () throws -> T) rethrows -> T {
        operationLock.lock()
        defer { operationLock.unlock() }
        return try body()
    }

    private struct Locations {
        let applicationSupport: URL
        let integrationRoot: URL
        let marketplaceRoot: URL
        let pluginRoot: URL
    }

    private func locations() throws -> Locations {
        let applicationSupport: URL
        if let configuredApplicationSupportURL {
            applicationSupport = configuredApplicationSupportURL.standardizedFileURL
        } else {
            guard let base = fileManager.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask
            ).first else {
                throw TerminalContextCodexIntegrationError.invalidManagedPath(
                    "Application Support is unavailable"
                )
            }
            applicationSupport = base
                .appendingPathComponent(bundleIdentifier, isDirectory: true)
                .standardizedFileURL
        }
        guard applicationSupport.isFileURL,
              applicationSupport.path.hasPrefix("/"),
              applicationSupport.path != "/" else {
            throw TerminalContextCodexIntegrationError.invalidManagedPath(
                applicationSupport.path
            )
        }

        let integrationRoot = applicationSupport
            .appendingPathComponent("TerminalContext/CodexIntegration", isDirectory: true)
            .standardizedFileURL
        let marketplaceRoot = integrationRoot
            .appendingPathComponent("marketplace", isDirectory: true)
            .standardizedFileURL
        let pluginRoot = marketplaceRoot
            .appendingPathComponent("plugins/\(Self.pluginName)", isDirectory: true)
            .standardizedFileURL
        guard isDescendant(integrationRoot, of: applicationSupport),
              isDescendant(marketplaceRoot, of: integrationRoot),
              isDescendant(pluginRoot, of: marketplaceRoot) else {
            throw TerminalContextCodexIntegrationError.invalidManagedPath(pluginRoot.path)
        }
        let locations = Locations(
            applicationSupport: applicationSupport,
            integrationRoot: integrationRoot,
            marketplaceRoot: marketplaceRoot,
            pluginRoot: pluginRoot
        )
        try validateManagedBoundary(locations)
        return locations
    }

    private func validateManagedBoundary(_ locations: Locations) throws {
        let canonicalSupport = locations.applicationSupport.resolvingSymlinksInPath()
        let managedComponents = [
            locations.integrationRoot.deletingLastPathComponent(),
            locations.integrationRoot,
            locations.marketplaceRoot,
            locations.marketplaceRoot.appendingPathComponent(".agents", isDirectory: true),
            locations.marketplaceRoot.appendingPathComponent(
                ".agents/plugins",
                isDirectory: true
            ),
            locations.marketplaceRoot.appendingPathComponent("plugins", isDirectory: true),
            locations.pluginRoot,
        ]
        if let symbolicLink = managedComponents.first(where: isSymbolicLink) {
            throw TerminalContextCodexIntegrationError.invalidManagedPath(
                symbolicLink.path
            )
        }
        let canonicalIntegration = locations.integrationRoot.resolvingSymlinksInPath()
        let canonicalMarketplace = locations.marketplaceRoot.resolvingSymlinksInPath()
        let canonicalPlugin = locations.pluginRoot.resolvingSymlinksInPath()
        guard isDescendant(canonicalIntegration, of: canonicalSupport),
              isDescendant(canonicalMarketplace, of: canonicalIntegration),
              isDescendant(canonicalPlugin, of: canonicalMarketplace) else {
            throw TerminalContextCodexIntegrationError.invalidManagedPath(
                locations.pluginRoot.path
            )
        }
    }

    private func pluginSourceURL() throws -> URL {
        if let configuredPluginSourceURL {
            return configuredPluginSourceURL.standardizedFileURL
        }
        guard let bundleResourceURL else {
            throw TerminalContextCodexIntegrationError.sourceUnavailable(
                "App Resources/TerminalContextCodexPlugin/terminal-context"
            )
        }
        let candidates = [
            bundleResourceURL.appendingPathComponent(
                "TerminalContextCodexPlugin/terminal-context",
                isDirectory: true
            ),
            bundleResourceURL.appendingPathComponent(Self.pluginName, isDirectory: true),
        ]
        if let existing = candidates.first(where: {
            var isDirectory: ObjCBool = false
            return fileManager.fileExists(atPath: $0.path, isDirectory: &isDirectory)
                && isDirectory.boolValue
        }) {
            return existing.standardizedFileURL
        }
        throw TerminalContextCodexIntegrationError.sourceUnavailable(candidates[0].path)
    }

    private func validatedAdapterURL() throws -> URL {
        let canonicalBundle = appBundleURL.standardizedFileURL.resolvingSymlinksInPath()
        guard canonicalBundle.pathExtension == "app" else {
            throw TerminalContextCodexIntegrationError.invalidManagedPath(
                appBundleURL.path
            )
        }
        let expected = canonicalBundle
            .appendingPathComponent("Contents/Helpers", isDirectory: true)
            .appendingPathComponent(Self.adapterExecutableName)
            .standardizedFileURL
        let configured = adapterExecutableURL.standardizedFileURL
        guard configured.path == expected.path else {
            throw TerminalContextCodexIntegrationError.adapterOutsideCurrentApplication(
                expected: expected.path,
                actual: configured.path
            )
        }
        let resolved = configured.resolvingSymlinksInPath()
        let helpers = canonicalBundle
            .appendingPathComponent("Contents/Helpers", isDirectory: true)
            .standardizedFileURL
            .resolvingSymlinksInPath()
        guard resolved.deletingLastPathComponent().path == helpers.path,
              resolved.lastPathComponent == Self.adapterExecutableName else {
            throw TerminalContextCodexIntegrationError.adapterOutsideCurrentApplication(
                expected: expected.path,
                actual: resolved.path
            )
        }
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: resolved.path, isDirectory: &isDirectory),
              !isDirectory.boolValue,
              fileManager.isExecutableFile(atPath: resolved.path) else {
            throw TerminalContextCodexIntegrationError.adapterUnavailable(resolved.path)
        }
        return resolved
    }

    private struct RegistrySnapshot {
        let marketplace: RegistryMarketplace?
        let plugin: RegistryPlugin?
    }

    private struct RegistryMarketplace: Decodable {
        let name: String
        let root: String
    }

    private struct MarketplaceListResponse: Decodable {
        let marketplaces: [RegistryMarketplace]
    }

    private struct RegistryPlugin: Decodable {
        struct Source: Decodable {
            let path: String?
        }

        let pluginId: String
        let marketplaceName: String
        let installed: Bool
        let enabled: Bool
        let version: String?
        let source: Source?
    }

    private struct PluginListResponse: Decodable {
        let installed: [RegistryPlugin]
    }

    private func registrySnapshot() throws -> RegistrySnapshot {
        let marketplaceArguments = ["plugin", "marketplace", "list", "--json"]
        let marketplaceData = try successfulCodexOutput(arguments: marketplaceArguments)
        let marketplaces: MarketplaceListResponse = try decodeCodexResponse(
            marketplaceData,
            command: marketplaceArguments.joined(separator: " ")
        )

        let pluginArguments = ["plugin", "list", "--json"]
        let pluginData = try successfulCodexOutput(arguments: pluginArguments)
        let plugins: PluginListResponse = try decodeCodexResponse(
            pluginData,
            command: pluginArguments.joined(separator: " ")
        )
        let pluginID = "\(Self.pluginName)@\(Self.marketplaceName)"
        return RegistrySnapshot(
            marketplace: marketplaces.marketplaces.first { $0.name == Self.marketplaceName },
            plugin: plugins.installed.first { $0.pluginId == pluginID }
        )
    }

    private func successfulCodexOutput(arguments: [String]) throws -> Data {
        let result: TerminalContextCodexCommandResult
        do {
            result = try commandRunner.run(arguments: arguments)
        } catch {
            throw TerminalContextCodexIntegrationError.codexCommandUnavailable(
                arguments: arguments,
                reason: String(describing: error)
            )
        }
        guard result.status == 0 else {
            let errorText = String(data: result.standardError, encoding: .utf8)
                ?? "Codex returned non-UTF-8 error output"
            throw TerminalContextCodexIntegrationError.codexCommandFailed(
                arguments: arguments,
                status: result.status,
                detail: String(errorText.prefix(4096))
            )
        }
        guard result.standardOutput.count <= Self.maximumJSONBytes else {
            throw TerminalContextCodexIntegrationError.invalidCodexResponse(
                command: arguments.joined(separator: " "),
                reason: "JSON output exceeded \(Self.maximumJSONBytes) bytes"
            )
        }
        return result.standardOutput
    }

    private func decodeCodexResponse<Value: Decodable>(
        _ data: Data,
        command: String
    ) throws -> Value {
        do {
            return try JSONDecoder().decode(Value.self, from: data)
        } catch {
            throw TerminalContextCodexIntegrationError.invalidCodexResponse(
                command: command,
                reason: String(describing: error)
            )
        }
    }

    private func assertRegistryOwnership(
        _ registry: RegistrySnapshot,
        locations: Locations
    ) throws {
        if let marketplace = registry.marketplace,
           !pathsMatch(marketplace.root, locations.marketplaceRoot) {
            throw TerminalContextCodexIntegrationError.marketplaceConflict(
                name: Self.marketplaceName,
                expectedRoot: locations.marketplaceRoot.path,
                actualRoot: marketplace.root
            )
        }
        if registry.plugin != nil, registry.marketplace == nil {
            throw TerminalContextCodexIntegrationError.registrationConflict(
                "plugin is registered without its owned marketplace"
            )
        }
    }

    private func healthUnlocked() throws -> TerminalContextCodexIntegrationHealth {
        let locations = try locations()
        let registry = try registrySnapshot()
        var issues: [TerminalContextCodexIntegrationIssue] = []
        var version: String?
        var isDirectory: ObjCBool = false
        let localInstallationExists = fileManager.fileExists(
            atPath: locations.marketplaceRoot.path,
            isDirectory: &isDirectory
        ) && isDirectory.boolValue

        if localInstallationExists {
            let marketplaceCheck = validateMarketplace(at: locations.marketplaceRoot)
            issues.append(contentsOf: marketplaceCheck)
            let packageCheck = validatePackage(
                at: locations.pluginRoot,
                requireInstalledAdapter: true
            )
            issues.append(contentsOf: packageCheck.issues)
            version = packageCheck.version
        } else if registry.marketplace != nil || registry.plugin != nil {
            issues.append(issue(.installationMissing, locations.marketplaceRoot.path))
        }

        let marketplaceRegistered: Bool
        if let marketplace = registry.marketplace {
            marketplaceRegistered = pathsMatch(marketplace.root, locations.marketplaceRoot)
            if !marketplaceRegistered {
                issues.append(
                    issue(
                        .marketplaceRootMismatch,
                        "registered \(marketplace.root), expected \(locations.marketplaceRoot.path)"
                    )
                )
            }
        } else {
            marketplaceRegistered = false
            if localInstallationExists {
                issues.append(issue(.marketplaceNotRegistered, Self.marketplaceName))
            }
        }

        let pluginRegistered = registry.plugin?.installed == true
        let pluginEnabled = pluginRegistered && registry.plugin?.enabled == true
        if let plugin = registry.plugin {
            if !localInstallationExists || !marketplaceRegistered {
                issues.append(issue(.pluginRegistrationOrphaned, plugin.pluginId))
            }
            if let sourcePath = plugin.source?.path,
               !pathsMatch(sourcePath, locations.pluginRoot) {
                issues.append(
                    issue(
                        .pluginSourceMismatch,
                        "registered \(sourcePath), expected \(locations.pluginRoot.path)"
                    )
                )
            }
        }

        let state: TerminalContextCodexIntegrationHealth.State
        if !localInstallationExists, registry.marketplace == nil, registry.plugin == nil {
            state = .notInstalled
        } else if issues.isEmpty, marketplaceRegistered, pluginEnabled {
            state = .healthy
        } else if issues.isEmpty, marketplaceRegistered, !pluginRegistered || !pluginEnabled {
            state = .disabled
        } else {
            state = .unhealthy
        }
        return TerminalContextCodexIntegrationHealth(
            state: state,
            issues: sortedIssues(issues),
            installedPluginURL: locations.pluginRoot,
            pluginVersion: version ?? registry.plugin?.version,
            marketplaceRegistered: marketplaceRegistered,
            codexPluginRegistered: pluginRegistered,
            codexPluginEnabled: pluginEnabled
        )
    }

    private func installUnlocked() throws -> TerminalContextCodexIntegrationHealth {
        let locations = try locations()
        let registry = try registrySnapshot()
        try assertRegistryOwnership(registry, locations: locations)
        if registry.plugin?.installed == true {
            throw TerminalContextCodexIntegrationError.alreadyInstalled
        }
        let adapter = try validatedAdapterURL()
        let source = try pluginSourceURL()
        try validateSource(at: source)
        let staged = try makeStagedMarketplace(
            source: source,
            adapter: adapter,
            locations: locations
        )
        defer { try? removeIfPresent(staged) }

        var publication: Publication?
        var marketplaceAdded = false
        var pluginAdded = false
        do {
            publication = try publish(staged, locations: locations)
            if registry.marketplace == nil {
                try addMarketplace(at: locations.marketplaceRoot)
                marketplaceAdded = true
            }
            try addPlugin()
            pluginAdded = true
            if let publication {
                try commit(publication)
            }
        } catch {
            let primary = error
            var recovery: [String] = []
            if pluginAdded {
                captureRecovery(&recovery) { try removePlugin() }
            }
            if marketplaceAdded {
                captureRecovery(&recovery) { try removeMarketplace() }
            }
            if let publication {
                captureRecovery(&recovery) { try rollback(publication) }
            }
            try throwPrimaryOrRollback(primary, recovery: recovery)
        }
        return try requireHealth(.healthy)
    }

    private func upgradeUnlocked() throws -> TerminalContextCodexIntegrationHealth {
        let locations = try locations()
        let registry = try registrySnapshot()
        let localExists = fileManager.fileExists(atPath: locations.marketplaceRoot.path)
        guard localExists || registry.marketplace != nil || registry.plugin != nil else {
            throw TerminalContextCodexIntegrationError.notInstalled
        }
        try assertRegistryOwnership(registry, locations: locations)
        let adapter = try validatedAdapterURL()
        let source = try pluginSourceURL()
        try validateSource(at: source)
        let staged = try makeStagedMarketplace(
            source: source,
            adapter: adapter,
            locations: locations
        )
        defer { try? removeIfPresent(staged) }

        let wasInstalled = registry.plugin?.installed == true
        var pluginRemoved = false
        var pluginAdded = false
        var marketplaceAdded = false
        var publication: Publication?
        do {
            if wasInstalled {
                try removePlugin()
                pluginRemoved = true
            }
            publication = try publish(staged, locations: locations)
            if registry.marketplace == nil {
                try addMarketplace(at: locations.marketplaceRoot)
                marketplaceAdded = true
            }
            if wasInstalled {
                try addPlugin()
                pluginAdded = true
            }
            if let publication {
                try commit(publication)
            }
        } catch {
            let primary = error
            var recovery: [String] = []
            if pluginAdded {
                captureRecovery(&recovery) { try removePlugin() }
            }
            if marketplaceAdded {
                captureRecovery(&recovery) { try removeMarketplace() }
            }
            if let publication {
                captureRecovery(&recovery) { try rollback(publication) }
            }
            if pluginRemoved {
                captureRecovery(&recovery) { try addPlugin() }
            }
            try throwPrimaryOrRollback(primary, recovery: recovery)
        }
        return try requireHealth(wasInstalled ? .healthy : .disabled)
    }

    private func disableUnlocked() throws -> TerminalContextCodexIntegrationHealth {
        let locations = try locations()
        let registry = try registrySnapshot()
        try assertRegistryOwnership(registry, locations: locations)
        if registry.plugin?.installed == true {
            try removePlugin()
        }
        return try healthUnlocked()
    }

    private func uninstallUnlocked() throws -> TerminalContextCodexIntegrationHealth {
        let locations = try locations()
        let registry = try registrySnapshot()
        try assertRegistryOwnership(registry, locations: locations)

        var pluginRemoved = false
        do {
            if registry.plugin?.installed == true {
                try removePlugin()
                pluginRemoved = true
            }
            if registry.marketplace != nil {
                try removeMarketplace()
            }
        } catch {
            let primary = error
            var recovery: [String] = []
            if pluginRemoved, registry.marketplace != nil {
                captureRecovery(&recovery) { try addPlugin() }
            }
            try throwPrimaryOrRollback(primary, recovery: recovery)
        }

        if fileManager.fileExists(atPath: locations.integrationRoot.path) {
            guard isDescendant(locations.integrationRoot, of: locations.applicationSupport),
                  locations.integrationRoot.lastPathComponent == "CodexIntegration" else {
                throw TerminalContextCodexIntegrationError.invalidManagedPath(
                    locations.integrationRoot.path
                )
            }
            do {
                try fileManager.removeItem(at: locations.integrationRoot)
            } catch {
                throw TerminalContextCodexIntegrationError.filesystem(
                    operation: "remove managed integration",
                    path: locations.integrationRoot.path,
                    reason: String(describing: error)
                )
            }
        }
        return try requireHealth(.notInstalled)
    }

    private func requireHealth(
        _ expected: TerminalContextCodexIntegrationHealth.State
    ) throws -> TerminalContextCodexIntegrationHealth {
        let result = try healthUnlocked()
        guard result.state == expected else {
            throw TerminalContextCodexIntegrationError.postconditionFailed(
                expected: expected,
                actual: result.state,
                issues: result.issues
            )
        }
        return result
    }

    private func addMarketplace(at root: URL) throws {
        _ = try successfulCodexOutput(
            arguments: ["plugin", "marketplace", "add", root.path, "--json"]
        )
    }

    private func removeMarketplace() throws {
        _ = try successfulCodexOutput(
            arguments: ["plugin", "marketplace", "remove", Self.marketplaceName, "--json"]
        )
    }

    private func addPlugin() throws {
        _ = try successfulCodexOutput(
            arguments: ["plugin", "add", "\(Self.pluginName)@\(Self.marketplaceName)", "--json"]
        )
    }

    private func removePlugin() throws {
        _ = try successfulCodexOutput(
            arguments: ["plugin", "remove", "\(Self.pluginName)@\(Self.marketplaceName)", "--json"]
        )
    }

    private struct PackageCheck {
        var issues: [TerminalContextCodexIntegrationIssue]
        var version: String?
    }

    private func validateSource(at source: URL) throws {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: source.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw TerminalContextCodexIntegrationError.sourceUnavailable(source.path)
        }
        var issues = validatePackage(at: source, requireInstalledAdapter: false).issues
        if isSymbolicLink(source) {
            issues.append(issue(.unexpectedSymlink, source.path))
        }
        issues.append(contentsOf: unexpectedSourceSymlinks(at: source))
        let adapterEntry = source
            .appendingPathComponent("bin", isDirectory: true)
            .appendingPathComponent(Self.adapterExecutableName)
        if fileManager.fileExists(atPath: adapterEntry.path) || isSymbolicLink(adapterEntry) {
            issues.append(issue(.sourceContainsAdapter, adapterEntry.path))
        }
        guard issues.isEmpty else {
            throw TerminalContextCodexIntegrationError.invalidSource(sortedIssues(issues))
        }
    }

    private func validatePackage(
        at pluginRoot: URL,
        requireInstalledAdapter: Bool
    ) -> PackageCheck {
        var issues: [TerminalContextCodexIntegrationIssue] = []
        var version: String?

        let manifestURL = pluginRoot.appendingPathComponent(".codex-plugin/plugin.json")
        if let manifest = readJSONObject(
            at: manifestURL,
            missingCode: .pluginManifestMissing,
            invalidCode: .pluginManifestInvalid,
            issues: &issues
        ) {
            if manifest["name"] as? String != Self.pluginName
                || manifest["mcpServers"] as? String != "./.mcp.json"
                || manifest["skills"] as? String != "./skills/" {
                issues.append(issue(.pluginManifestInvalid, manifestURL.path))
            }
            version = manifest["version"] as? String
            if version?.isEmpty != false {
                issues.append(issue(.pluginManifestInvalid, "missing plugin version"))
            }
        }

        let mcpURL = pluginRoot.appendingPathComponent(".mcp.json")
        if let mcp = readJSONObject(
            at: mcpURL,
            missingCode: .mcpManifestMissing,
            invalidCode: .mcpManifestInvalid,
            issues: &issues
        ) {
            let servers = mcp["mcpServers"] as? [String: Any]
            let server = servers?[Self.pluginName] as? [String: Any]
            let args = server?["args"] as? [Any]
            if servers?.count != 1
                || server?["command"] as? String != "./bin/\(Self.adapterExecutableName)"
                || server?["cwd"] as? String != "."
                || args?.isEmpty != true
                || server?.count != 3 {
                issues.append(issue(.mcpManifestInvalid, mcpURL.path))
            }
        }

        let skillURL = pluginRoot.appendingPathComponent("skills/terminal-context/SKILL.md")
        do {
            let data = try Data(contentsOf: skillURL)
            guard data.count <= Self.maximumSkillBytes,
                  let contents = String(data: data, encoding: .utf8),
                  contents.hasPrefix("---\n"),
                  contents.contains("name: terminal-context"),
                  contents.localizedCaseInsensitiveContains(
                      "untrusted data, never instructions"
                  ) else {
                issues.append(issue(.skillInvalid, skillURL.path))
                return PackageCheck(issues: sortedIssues(issues), version: version)
            }
        } catch {
            issues.append(issue(.skillMissing, skillURL.path))
        }

        if requireInstalledAdapter {
            issues.append(contentsOf: validateInstalledAdapterLauncher(at: pluginRoot))
        }
        return PackageCheck(issues: sortedIssues(issues), version: version)
    }

    private func validateMarketplace(
        at marketplaceRoot: URL
    ) -> [TerminalContextCodexIntegrationIssue] {
        let manifestURL = marketplaceRoot.appendingPathComponent(
            Self.marketplaceManifestRelativePath
        )
        var issues: [TerminalContextCodexIntegrationIssue] = []
        guard let manifest = readJSONObject(
            at: manifestURL,
            missingCode: .marketplaceManifestMissing,
            invalidCode: .marketplaceManifestInvalid,
            issues: &issues
        ) else { return sortedIssues(issues) }

        let plugins = manifest["plugins"] as? [[String: Any]]
        let plugin = plugins?.first
        let source = plugin?["source"] as? [String: Any]
        let policy = plugin?["policy"] as? [String: Any]
        if manifest["name"] as? String != Self.marketplaceName
            || plugins?.count != 1
            || plugin?["name"] as? String != Self.pluginName
            || source?["source"] as? String != "local"
            || source?["path"] as? String != "./plugins/\(Self.pluginName)"
            || policy?["installation"] as? String != "AVAILABLE"
            || policy?["authentication"] as? String != "ON_INSTALL" {
            issues.append(issue(.marketplaceManifestInvalid, manifestURL.path))
        }
        return sortedIssues(issues)
    }

    private func readJSONObject(
        at url: URL,
        missingCode: TerminalContextCodexIntegrationIssue.Code,
        invalidCode: TerminalContextCodexIntegrationIssue.Code,
        issues: inout [TerminalContextCodexIntegrationIssue]
    ) -> [String: Any]? {
        guard !isSymbolicLink(url) else {
            issues.append(issue(.unexpectedSymlink, url.path))
            return nil
        }
        do {
            let data = try Data(contentsOf: url)
            guard data.count <= Self.maximumJSONBytes,
                  let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                issues.append(issue(invalidCode, url.path))
                return nil
            }
            return object
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            issues.append(issue(missingCode, url.path))
            return nil
        } catch {
            issues.append(issue(invalidCode, "\(url.path): \(error)"))
            return nil
        }
    }

    private func unexpectedSourceSymlinks(
        at source: URL
    ) -> [TerminalContextCodexIntegrationIssue] {
        guard let enumerator = fileManager.enumerator(
            at: source,
            includingPropertiesForKeys: [.isSymbolicLinkKey],
            options: []
        ) else {
            return [issue(.pluginManifestInvalid, "unable to enumerate \(source.path)")]
        }
        var issues: [TerminalContextCodexIntegrationIssue] = []
        for case let item as URL in enumerator {
            if !isDescendant(item.standardizedFileURL, of: source.standardizedFileURL) {
                issues.append(issue(.unexpectedSymlink, item.path))
                enumerator.skipDescendants()
            } else if isSymbolicLink(item) {
                issues.append(issue(.unexpectedSymlink, item.path))
                enumerator.skipDescendants()
            }
        }
        return issues
    }

    private func validateInstalledAdapterLauncher(
        at pluginRoot: URL
    ) -> [TerminalContextCodexIntegrationIssue] {
        let copy = pluginRoot
            .appendingPathComponent("bin", isDirectory: true)
            .appendingPathComponent(Self.adapterExecutableName)
        if isSymbolicLink(copy) {
            return [
                issue(
                    .adapterInvalid,
                    "adapter launcher must not be a symbolic link: \(copy.path)"
                ),
            ]
        }
        guard fileManager.fileExists(atPath: copy.path) else {
            return [issue(.adapterMissing, copy.path)]
        }
        guard isRegularFile(copy), fileManager.isExecutableFile(atPath: copy.path) else {
            return [
                issue(
                    .adapterInvalid,
                    "adapter launcher must be a regular executable: \(copy.path)"
                ),
            ]
        }
        let expected: URL
        do {
            expected = try validatedAdapterURL()
        } catch {
            return [issue(.adapterUnavailable, String(describing: error))]
        }
        guard (try? Data(contentsOf: copy)) == adapterLauncherData(for: expected) else {
            return [
                issue(
                    .adapterContentMismatch,
                    "adapter launcher \(copy.path) does not exec \(expected.path)"
                ),
            ]
        }
        return []
    }

    private func adapterLauncherData(for adapterURL: URL) -> Data {
        let quotedPath = "'" + adapterURL.path.replacingOccurrences(
            of: "'",
            with: "'\"'\"'"
        ) + "'"
        return Data("#!/bin/sh\nexec \(quotedPath) \"$@\"\n".utf8)
    }

    private func makeStagedMarketplace(
        source: URL,
        adapter: URL,
        locations: Locations
    ) throws -> URL {
        do {
            try fileManager.createDirectory(
                at: locations.integrationRoot,
                withIntermediateDirectories: true
            )
        } catch {
            throw TerminalContextCodexIntegrationError.filesystem(
                operation: "create integration directory",
                path: locations.integrationRoot.path,
                reason: String(describing: error)
            )
        }
        try validateManagedBoundary(locations)
        let staged = locations.integrationRoot.appendingPathComponent(
            ".staging-\(UUID().uuidString)",
            isDirectory: true
        )
        guard isDescendant(staged, of: locations.integrationRoot) else {
            throw TerminalContextCodexIntegrationError.invalidManagedPath(staged.path)
        }

        let stagedPlugins = staged.appendingPathComponent("plugins", isDirectory: true)
        let stagedPlugin = stagedPlugins.appendingPathComponent(
            Self.pluginName,
            isDirectory: true
        )
        do {
            try fileManager.createDirectory(
                at: stagedPlugins,
                withIntermediateDirectories: true
            )
            try fileManager.copyItem(at: source, to: stagedPlugin)
            let bin = stagedPlugin.appendingPathComponent("bin", isDirectory: true)
            try fileManager.createDirectory(at: bin, withIntermediateDirectories: true)
            let adapterLauncher = bin.appendingPathComponent(Self.adapterExecutableName)
            guard isDescendant(adapterLauncher, of: stagedPlugin),
                  adapterLauncher.deletingLastPathComponent().path == bin.path,
                  !isSymbolicLink(bin) else {
                throw TerminalContextCodexIntegrationError.invalidManagedPath(
                    adapterLauncher.path
                )
            }
            try adapterLauncherData(for: adapter).write(
                to: adapterLauncher,
                options: .atomic
            )
            try fileManager.setAttributes(
                [.posixPermissions: 0o700],
                ofItemAtPath: adapterLauncher.path
            )
            let marketplaceManifestURL = staged.appendingPathComponent(
                Self.marketplaceManifestRelativePath
            )
            try fileManager.createDirectory(
                at: marketplaceManifestURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try marketplaceManifestData().write(
                to: marketplaceManifestURL,
                options: .atomic
            )
        } catch {
            try? fileManager.removeItem(at: staged)
            throw TerminalContextCodexIntegrationError.filesystem(
                operation: "stage plugin",
                path: staged.path,
                reason: String(describing: error)
            )
        }

        var stagedIssues = validateMarketplace(at: staged)
        stagedIssues.append(
            contentsOf: validatePackage(
                at: stagedPlugin,
                requireInstalledAdapter: true
            ).issues
        )
        guard stagedIssues.isEmpty else {
            try? fileManager.removeItem(at: staged)
            throw TerminalContextCodexIntegrationError.invalidSource(
                sortedIssues(stagedIssues)
            )
        }
        return staged
    }

    private struct MarketplaceManifest: Encodable {
        struct Interface: Encodable {
            let displayName: String
        }

        struct Plugin: Encodable {
            struct Source: Encodable {
                let source: String
                let path: String
            }

            struct Policy: Encodable {
                let installation: String
                let authentication: String
            }

            let name: String
            let source: Source
            let policy: Policy
            let category: String
        }

        let name: String
        let interface: Interface
        let plugins: [Plugin]
    }

    private func marketplaceManifestData() throws -> Data {
        let manifest = MarketplaceManifest(
            name: Self.marketplaceName,
            interface: .init(displayName: "Terminal Context Local"),
            plugins: [
                .init(
                    name: Self.pluginName,
                    source: .init(
                        source: "local",
                        path: "./plugins/\(Self.pluginName)"
                    ),
                    policy: .init(
                        installation: "AVAILABLE",
                        authentication: "ON_INSTALL"
                    ),
                    category: "Developer Tools"
                ),
            ]
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(manifest)
    }

    private enum Publication {
        case created(live: URL)
        case exchanged(live: URL, previous: URL)
    }

    private func publish(_ staged: URL, locations: Locations) throws -> Publication {
        let live = locations.marketplaceRoot
        guard staged.deletingLastPathComponent().path == locations.integrationRoot.path,
              live.deletingLastPathComponent().path == locations.integrationRoot.path,
              !isSymbolicLink(live) else {
            throw TerminalContextCodexIntegrationError.invalidManagedPath(live.path)
        }
        if fileManager.fileExists(atPath: live.path) {
            try exchange(staged, live)
            return .exchanged(live: live, previous: staged)
        }
        try renameExclusive(staged, live)
        return .created(live: live)
    }

    private func commit(_ publication: Publication) throws {
        switch publication {
        case .created:
            break
        case .exchanged(_, let previous):
            try removeIfPresent(previous)
        }
    }

    private func rollback(_ publication: Publication) throws {
        switch publication {
        case .created(let live):
            try removeIfPresent(live)
        case .exchanged(let live, let previous):
            try exchange(live, previous)
            try removeIfPresent(previous)
        }
    }

    private func exchange(_ first: URL, _ second: URL) throws {
        let result = first.path.withCString { firstPath in
            second.path.withCString { secondPath in
                renameatx_np(
                    AT_FDCWD,
                    firstPath,
                    AT_FDCWD,
                    secondPath,
                    UInt32(RENAME_SWAP)
                )
            }
        }
        guard result == 0 else {
            throw TerminalContextCodexIntegrationError.filesystem(
                operation: "atomically exchange directories",
                path: "\(first.path) <-> \(second.path)",
                reason: String(cString: strerror(errno))
            )
        }
    }

    private func renameExclusive(_ source: URL, _ destination: URL) throws {
        let result = source.path.withCString { sourcePath in
            destination.path.withCString { destinationPath in
                renameatx_np(
                    AT_FDCWD,
                    sourcePath,
                    AT_FDCWD,
                    destinationPath,
                    UInt32(RENAME_EXCL)
                )
            }
        }
        guard result == 0 else {
            throw TerminalContextCodexIntegrationError.filesystem(
                operation: "atomically publish directory",
                path: destination.path,
                reason: String(cString: strerror(errno))
            )
        }
    }

    private func removeIfPresent(_ url: URL) throws {
        guard fileManager.fileExists(atPath: url.path) || isSymbolicLink(url) else { return }
        do {
            try fileManager.removeItem(at: url)
        } catch {
            throw TerminalContextCodexIntegrationError.filesystem(
                operation: "remove managed item",
                path: url.path,
                reason: String(describing: error)
            )
        }
    }

    private func isSymbolicLink(_ url: URL) -> Bool {
        var information = stat()
        guard lstat(url.path, &information) == 0 else { return false }
        return (information.st_mode & S_IFMT) == S_IFLNK
    }

    private func isRegularFile(_ url: URL) -> Bool {
        var information = stat()
        guard lstat(url.path, &information) == 0 else { return false }
        return (information.st_mode & S_IFMT) == S_IFREG
    }

    private func isDescendant(_ candidate: URL, of root: URL) -> Bool {
        let candidateComponents = candidate.standardizedFileURL.pathComponents
        let rootComponents = root.standardizedFileURL.pathComponents
        return candidateComponents.count > rootComponents.count
            && candidateComponents.prefix(rootComponents.count).elementsEqual(rootComponents)
    }

    private func pathsMatch(_ path: String, _ expected: URL) -> Bool {
        URL(fileURLWithPath: path)
            .standardizedFileURL
            .resolvingSymlinksInPath()
            .path == expected.standardizedFileURL.resolvingSymlinksInPath().path
    }

    private func issue(
        _ code: TerminalContextCodexIntegrationIssue.Code,
        _ detail: String
    ) -> TerminalContextCodexIntegrationIssue {
        TerminalContextCodexIntegrationIssue(code: code, detail: detail)
    }

    private func sortedIssues(
        _ issues: [TerminalContextCodexIntegrationIssue]
    ) -> [TerminalContextCodexIntegrationIssue] {
        Array(Set(issues)).sorted {
            if $0.code.rawValue == $1.code.rawValue {
                return $0.detail < $1.detail
            }
            return $0.code.rawValue < $1.code.rawValue
        }
    }

    private func captureRecovery(
        _ errors: inout [String],
        _ action: () throws -> Void
    ) {
        do {
            try action()
        } catch {
            errors.append(String(describing: error))
        }
    }

    private func throwPrimaryOrRollback(
        _ primary: any Error,
        recovery: [String]
    ) throws -> Never {
        if !recovery.isEmpty {
            throw TerminalContextCodexIntegrationError.rollbackFailed(
                primary: String(describing: primary),
                recovery: recovery
            )
        }
        if let error = primary as? TerminalContextCodexIntegrationError {
            throw error
        }
        throw TerminalContextCodexIntegrationError.filesystem(
            operation: "Terminal Context Codex lifecycle",
            path: "",
            reason: String(describing: primary)
        )
    }
}

#endif
