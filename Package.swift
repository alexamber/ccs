// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "CCS",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "ccs", targets: ["CCSCLI"]),
        .executable(name: "CCSApp", targets: ["CCSApp"]),
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1"),
        .package(path: "Vendor/SwiftTerm"),
    ],
    targets: [
        .target(name: "CCSCore"),
        .target(name: "CTerminal", cSettings: [.define("NCURSES_WIDECHAR", to: "1")], linkerSettings: [.linkedLibrary("ncurses")]),
        .executableTarget(name: "CCSCLI", dependencies: ["CCSCore", "CTerminal"]),
        .target(name: "CCSAskUni", dependencies: ["CCSCore"]),
        .testTarget(name: "CCSAskUniTests", dependencies: ["CCSAskUni"]),
        .executableTarget(name: "CCSApp", dependencies: ["CCSAskUni", "CCSCore", .product(name: "Sparkle", package: "Sparkle"),
                                                        .product(name: "SwiftTerm", package: "SwiftTerm")],
                          resources: [.process("Resources")],
                          linkerSettings: [.linkedFramework("Carbon")]),
        .testTarget(name: "CCSCoreTests", dependencies: ["CCSCore"]),
        .testTarget(name: "CCSAppTests", dependencies: ["CCSApp", "CCSAskUni"]),
    ]
)
