// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "RetusorKit",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "RetusorKit", targets: ["Edits", "Engine", "Decode", "Library", "Export", "Editor"]),
    ],
    targets: [
        .target(name: "Edits"),
        .target(name: "Engine", dependencies: ["Edits"], resources: [.process("Shaders")]),
        .target(name: "Decode", dependencies: ["Engine", "Edits"]),
        .target(name: "Library", dependencies: ["Edits"]),
        .target(name: "Export", dependencies: ["Decode", "Engine", "Edits"]),
        .target(name: "Editor", dependencies: ["Edits", "Engine", "Decode", "Library", "Export"]),
        .target(name: "TestSupport", dependencies: ["Engine", "Edits"]),
        .executableTarget(name: "retusor-bench", dependencies: ["Editor", "TestSupport"], path: "Sources/Bench"),
        .testTarget(name: "EditsTests", dependencies: ["Edits"]),
        .testTarget(name: "EngineTests", dependencies: ["Engine", "TestSupport"]),
        .testTarget(name: "DecodeTests", dependencies: ["Decode", "TestSupport"]),
        .testTarget(name: "LibraryTests", dependencies: ["Library"]),
        .testTarget(name: "ExportTests", dependencies: ["Export", "TestSupport"]),
        .testTarget(name: "EditorTests", dependencies: ["Editor", "TestSupport"]),
    ]
)
