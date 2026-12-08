// swift-tools-version:5.7
// 5.7 keeps the project buildable with Xcode 14 on older Intel Macs (macOS 12+).
import PackageDescription

let package = Package(
    name: "humanmouse",
    platforms: [.macOS(.v11)],
    products: [
        .library(name: "HumanMotion", targets: ["HumanMotion"]),
        .executable(name: "humanmouse", targets: ["humanmouse"]),
    ],
    targets: [
        // Pure-Swift motor model: no OS dependencies, portable and unit-testable.
        .target(name: "HumanMotion"),
        // Command-line tool: posts the generated motion as real CGEvents on macOS.
        .executableTarget(name: "humanmouse", dependencies: ["HumanMotion"]),
        .testTarget(name: "HumanMotionTests", dependencies: ["HumanMotion"]),
    ]
)
