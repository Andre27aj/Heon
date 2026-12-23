// swift-tools-version:5.10
// Héon — navigateur natif macOS (Swift + WebKit).
//   HeonCore : logique pure (état, règles, import, filtres…), testée par `swift test`
//   Heon     : l'application (AppKit + SwiftUI + WebKit), assemblée en .app par scripts/build.sh
//   heon     : petit outil en ligne de commande (ouvre des liens / commandes via heon://)
import PackageDescription

let package = Package(
    name: "Heon",
    defaultLocalization: "fr",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Heon", targets: ["Heon"]),
        .executable(name: "heon-cli", targets: ["HeonCLI"]),
    ],
    targets: [
        .target(name: "HeonCore", path: "Sources/HeonCore"),
        .executableTarget(
            name: "Heon",
            dependencies: ["HeonCore"],
            path: "Sources/Heon",
            linkerSettings: [.linkedFramework("WebKit"), .linkedFramework("LocalAuthentication"), .linkedLibrary("sqlite3")]
        ),
        .executableTarget(name: "HeonCLI", dependencies: ["HeonCore"], path: "Sources/HeonCLI"),
        .testTarget(name: "HeonCoreTests", dependencies: ["HeonCore"], path: "Tests/HeonCoreTests"),
    ]
)
