// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OS9Terminal",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "COS9Terminal", path: "core", exclude: ["tests"],
                sources: ["src"], publicHeadersPath: "include"),
        // What OS-9's bytes mean: no UI and no serial port in it.
        .target(name: "OS9Display"),
        .target(name: "SerialLink"),
        .executableTarget(name: "OS9Terminal", dependencies: ["OS9Display", "SerialLink"]),
        .testTarget(name: "OS9DisplayTests", dependencies: ["OS9Display"],
                    resources: [.copy("Recordings")]),
        .testTarget(name: "SerialLinkTests", dependencies: ["SerialLink"]),
        .testTarget(name: "OS9TerminalTests", dependencies: ["OS9Terminal"]),
    ],
    cLanguageStandard: .c11
)
