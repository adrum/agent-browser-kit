// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "agent-browser-kit",
    platforms: [.iOS(.v18), .macOS(.v15), .visionOS(.v2)],
    products: [
        .library(name: "AgentBrowserProtocol", targets: ["AgentBrowserProtocol"]),
        .library(name: "AgentBrowserScripts", targets: ["AgentBrowserScripts"]),
        .library(name: "AgentBrowserClient", targets: ["AgentBrowserClient"]),
        .library(name: "AgentBrowserHub", targets: ["AgentBrowserHub"]),
        .library(name: "AgentBrowserViewer", targets: ["AgentBrowserViewer"]),
    ],
    targets: [
        .target(name: "AgentBrowserProtocol"),
        .target(name: "AgentBrowserScripts", resources: [.copy("Resources")]),
        .target(name: "AgentBrowserClient", dependencies: ["AgentBrowserProtocol", "AgentBrowserScripts"]),
        .target(name: "AgentBrowserHub", dependencies: ["AgentBrowserProtocol"]),
        .target(name: "AgentBrowserViewer", dependencies: ["AgentBrowserProtocol"]),
        .testTarget(name: "AgentBrowserProtocolTests", dependencies: ["AgentBrowserProtocol"]),
        .testTarget(name: "AgentBrowserHubTests", dependencies: ["AgentBrowserHub", "AgentBrowserProtocol", "AgentBrowserViewer"]),
        .testTarget(name: "AgentBrowserClientTests", dependencies: ["AgentBrowserClient", "AgentBrowserProtocol"]),
    ]
)
