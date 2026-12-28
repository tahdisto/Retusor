// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "RetusorKit",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "RetusorKit", targets: ["Edits", "Film", "Engine", "Decode", "Retouch", "Subjects", "Library", "Export", "Editor"]),
    ],
    targets: [
        .target(name: "Edits"),
        .target(name: "Film", dependencies: ["Edits"], resources: [.process("Resources")]),
        .target(name: "Engine", dependencies: ["Edits", "Film"], resources: [.process("Shaders")]),
        .target(name: "Decode", dependencies: ["Engine", "Edits"]),
        // Without optimization healing a stroke takes seconds, also in tests and while the app is being worked on.
        .target(name: "Retouch", dependencies: ["Engine", "Edits"], swiftSettings: [.unsafeFlags(["-O"])]),
        .target(name: "Subjects", dependencies: ["Edits"]),
        .target(name: "Library", dependencies: ["Edits"]),
        .target(name: "Export", dependencies: ["Decode", "Engine", "Edits", "Retouch"]),
        .target(name: "Editor", dependencies: ["Edits", "Film", "Engine", "Decode", "Retouch", "Subjects", "Library", "Export"]),
        // Optimized, as it goes through whole pictures pixel by pixel.
        .target(name: "TestSupport", dependencies: ["Engine", "Edits", "Library"], resources: [.process("Resources")], swiftSettings: [.unsafeFlags(["-O"])]),
        .executableTarget(name: "retusor-bench", dependencies: ["Edits", "Engine", "Decode", "Retouch", "Library", "Export", "Editor", "TestSupport"], path: "Sources/Bench"),
        .testTarget(name: "EditsTests", dependencies: ["Edits"]),
        .testTarget(name: "FilmTests", dependencies: ["Edits", "Film", "TestSupport"]),
        .testTarget(name: "EngineTests", dependencies: ["Edits", "Film", "Engine", "TestSupport"]),
        .testTarget(name: "DecodeTests", dependencies: ["Edits", "Engine", "Decode", "TestSupport"]),
        .testTarget(name: "RetouchTests", dependencies: ["Edits", "Engine", "Retouch", "TestSupport"]),
        .testTarget(name: "SubjectsTests", dependencies: ["Edits", "Subjects"]),
        .testTarget(name: "LibraryTests", dependencies: ["Edits", "Library", "TestSupport"]),
        .testTarget(name: "ExportTests", dependencies: ["Edits", "Engine", "Decode", "Retouch", "Export", "TestSupport"]),
        .testTarget(name: "EditorTests", dependencies: ["Edits", "Film", "Engine", "Decode", "Retouch", "Subjects", "Library", "Export", "Editor", "TestSupport"]),
    ]
)
