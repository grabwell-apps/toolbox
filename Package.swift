// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "GrabwellToolbox",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "MacApp", targets: ["MacApp"])],
    targets: [
        // Everything that can be tested without a screen: settings, the tool registry, shortcuts, updates, backups,
        // the command line and URL scheme, settings search, logs. Later milestones add each tool's logic here.
        .target(name: "ToolboxCore"),
        .testTarget(name: "ToolboxCoreTests", dependencies: ["ToolboxCore"]),
        // Reads an NVMe drive's health log through the interface IOKit publishes (C, because it is a COM-style plug-in).
        .target(name: "CNVMe", linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("CoreFoundation")]),
        // The menu bar app.
        .executableTarget(name: "MacApp", dependencies: ["ToolboxCore", "CNVMe"]),
    ]
)
