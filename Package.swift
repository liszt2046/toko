// swift-tools-version: 6.0
import Foundation
import PackageDescription

/// Swift 6.4 can lose track of the Swift Testing macros when only the Command
/// Line Tools are installed, and `swift test` then fails with "plugin for
/// module 'TestingMacros' not found". This names the folder for it.
/// https://github.com/swiftlang/swift-build/issues/1870, fixed in Swift 6.5.
func testingMacroSettings() -> [SwiftSetting] {
    #if os(macOS) && compiler(<6.5)
    let files = FileManager.default
    let tools = "/Library/Developer/CommandLineTools"
    let selected = Context.environment["DEVELOPER_DIR"]
        ?? (try? files.destinationOfSymbolicLink(atPath: "/var/db/xcode_select_link"))
        ?? (files.fileExists(atPath: "/Applications/Xcode.app") ? "/Applications/Xcode.app" : tools)
    let plugins = tools + "/usr/lib/swift/host/plugins/testing"
    // Xcode finds its own macros, and must not be given another version's.
    guard selected.hasPrefix(tools), files.fileExists(atPath: plugins) else { return [] }
    return [.unsafeFlags(["-plugin-path", plugins])]
    #else
    return []
    #endif
}

var products: [Product] = [
    .executable(name: "toko-helper", targets: ["toko-helper"])
]

var targets: [Target] = [
    // Everything that can be tested without a screen. Foundation only.
    .target(name: "TokoCore"),
    // The small program Claude Code calls as its status line.
    .executableTarget(name: "toko-helper", dependencies: ["TokoCore"]),
    .testTarget(
        name: "TokoCoreTests",
        dependencies: ["TokoCore"],
        swiftSettings: testingMacroSettings()
    ),
    .testTarget(
        name: "TokoIntegrationTests",
        dependencies: ["TokoCore", "toko-helper"],
        swiftSettings: testingMacroSettings()
    ),
]

// SwiftUI only exists on Apple platforms. Leaving the app target out elsewhere
// lets the core and its tests run on Linux too.
#if os(macOS)
products.append(.executable(name: "Toko", targets: ["Toko"]))
targets.append(.executableTarget(name: "Toko", dependencies: ["TokoCore"]))
#endif

let package = Package(
    name: "Toko",
    platforms: [.macOS(.v15)],
    products: products,
    targets: targets,
    swiftLanguageModes: [.v5]
)
