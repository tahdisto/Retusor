// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "RetusorKit",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "RetusorKit", targets: ["Edits", "Film", "Engine", "Decode", "Retouch", "Library", "Export", "Editor"]),
    ],
    targets: [
        .target(name: "Edits"),
        .target(name: "Film", dependencies: ["Edits"], resources: [.process("Resources")]),
        .target(name: "Engine", dependencies: ["Edits", "Film"], resources: [.process("Shaders")]),
        .target(name: "Decode", dependencies: ["Engine", "Edits"]),
        // Without optimization healing a stroke takes seconds, also in tests and while the app is being worked on.
        .target(name: "Retouch", dependencies: ["Engine", "Edits"], swiftSettings: [.unsafeFlags(["-O"])]),
        .target(name: "Library", dependencies: ["Edits"]),
        .target(name: "Export", dependencies: ["Decode", "Engine", "Edits", "Retouch"]),
        .target(name: "Editor", dependencies: ["Edits", "Film", "Engine", "Decode", "Retouch", "Library", "Export"]),
        // Optimized, as it goes through whole pictures pixel by pixel.
        .target(name: "TestSupport", dependencies: ["Engine", "Edits", "Library"], resources: [.process("Resources")], swiftSettings: [.unsafeFlags(["-O"])]),
        .executableTarget(name: "retusor-bench", dependencies: ["Editor", "Library", "Retouch", "TestSupport"], path: "Sources/Bench"),
        .testTarget(name: "EditsTests", dependencies: ["Edits"]),
        .testTarget(name: "FilmTests", dependencies: ["Film", "TestSupport"]),
        .testTarget(name: "EngineTests", dependencies: ["Engine", "TestSupport"]),
        .testTarget(name: "DecodeTests", dependencies: ["Decode", "TestSupport"]),
        .testTarget(name: "RetouchTests", dependencies: ["Retouch", "TestSupport"]),
        .testTarget(name: "LibraryTests", dependencies: ["Library", "TestSupport"]),
        .testTarget(name: "ExportTests", dependencies: ["Export", "Retouch", "TestSupport"]),
        .testTarget(name: "EditorTests", dependencies: ["Editor", "Film", "Retouch", "TestSupport"]),
    ]
)
