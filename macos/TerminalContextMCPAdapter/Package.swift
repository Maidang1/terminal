// swift-tools-version: 6.1

import PackageDescription

let package = Package(
    name: "TerminalContextMCPAdapter",
    platforms: [
        .macOS(.v13),
    ],
    products: [
        .library(
            name: "TerminalContextAdapterCore",
            targets: ["TerminalContextAdapterCore"]
        ),
        .executable(
            name: "terminal-context-mcp-adapter",
            targets: ["TerminalContextMCPAdapter"]
        ),
    ],
    dependencies: [
        .package(
            url: "https://github.com/modelcontextprotocol/swift-sdk.git",
            exact: "0.12.1"
        ),
    ],
    targets: [
        .target(
            name: "TerminalContextAdapterCore",
            linkerSettings: [
                .linkedFramework("Security"),
            ]
        ),
        .executableTarget(
            name: "TerminalContextMCPAdapter",
            dependencies: [
                "TerminalContextAdapterCore",
                .product(name: "MCP", package: "swift-sdk"),
            ]
        ),
        .testTarget(
            name: "TerminalContextAdapterCoreTests",
            dependencies: ["TerminalContextAdapterCore"]
        ),
    ]
)
