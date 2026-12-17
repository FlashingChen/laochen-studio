// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "laochen-studio",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "LaochenCore", targets: ["LaochenCore"]),
        .library(name: "LaochenIPC", targets: ["LaochenIPC"]),
        .library(name: "LaochenCapture", targets: ["LaochenCapture"]),
        .library(name: "LaochenRender", targets: ["LaochenRender"]),
        .executable(name: "LaochenStudio", targets: ["LaochenStudio"]),
        .executable(name: "laochen", targets: ["laochen"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.5.0"),
    ],
    targets: [
        .target(name: "LaochenCore"),
        .target(name: "LaochenIPC"),
        .target(name: "LaochenCapture", dependencies: ["LaochenCore"]),
        .target(name: "LaochenRender", dependencies: ["LaochenCore"]),
        // Everything the app does lives in this library so tests can import it; the executable is one line.
        .target(
            name: "LaochenStudioKit",
            dependencies: ["LaochenCore", "LaochenIPC", "LaochenCapture", "LaochenRender"]
        ),
        .executableTarget(
            name: "LaochenStudio",
            dependencies: ["LaochenStudioKit"]
        ),
        .executableTarget(
            name: "laochen",
            dependencies: [
                "LaochenIPC",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .testTarget(name: "LaochenCoreTests", dependencies: ["LaochenCore"]),
        .testTarget(name: "LaochenIPCTests", dependencies: ["LaochenIPC"]),
        .testTarget(name: "LaochenRenderTests", dependencies: ["LaochenRender", "LaochenCore"]),
        .testTarget(name: "LaochenCaptureTests", dependencies: ["LaochenCapture", "LaochenCore"]),
        .testTarget(name: "LaochenStudioTests", dependencies: ["LaochenStudioKit", "LaochenCore", "LaochenRender", "LaochenIPC"]),
    ]
)
