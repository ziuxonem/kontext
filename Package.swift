// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Kontext",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "KontextCore", targets: ["KontextCore"]),
        .executable(name: "Kontext", targets: ["Kontext"]),
        .executable(name: "kontext-cli", targets: ["KontextCLI"]),
    ],
    targets: [
        // All logic: storage, ingest (PDFKit + Vision), search (SQLite FTS5), highlighting.
        // Only system frameworks, no third-party dependencies.
        .target(
            name: "KontextCore",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        // SwiftUI app.
        .executableTarget(name: "Kontext", dependencies: ["KontextCore"]),
        // Command-line front end for indexing/searching without the UI.
        .executableTarget(name: "KontextCLI", dependencies: ["KontextCore"]),
        .testTarget(name: "KontextCoreTests", dependencies: ["KontextCore"]),
    ],
    swiftLanguageModes: [.v5]
)
