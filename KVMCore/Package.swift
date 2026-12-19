// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "KVMCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "KVMCore", targets: ["KVMCore"]),
        .executable(name: "kvmprobe", targets: ["kvmprobe"]),
        .executable(name: "KVMPoC", targets: ["KVMPoC"]),
        .executable(name: "KVM", targets: ["KVM"]),
    ],
    dependencies: [
        .package(url: "https://github.com/orlandos-nl/Citadel.git", exact: "0.12.1"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.104.0"),
        // Citadel builds on this fork of apple/swift-nio-ssh; the same range as Citadel's.
        .package(url: "https://github.com/Wellz26/swift-nio-ssh.git", "0.3.4" ..< "0.4.0"),
    ],
    targets: [
        .target(name: "KVMCore", dependencies: [
            .product(name: "Citadel", package: "Citadel"),
            .product(name: "NIOCore", package: "swift-nio"),
            .product(name: "NIOPosix", package: "swift-nio"),
            .product(name: "NIOSSH", package: "swift-nio-ssh"),
        ]),
        .executableTarget(name: "kvmprobe", dependencies: ["KVMCore", .product(name: "NIOSSH", package: "swift-nio-ssh")]),
        .executableTarget(name: "KVMPoC", dependencies: ["KVMCore"]),
        .executableTarget(name: "KVM", dependencies: ["KVMCore"]),
        .testTarget(name: "KVMCoreTests", dependencies: ["KVMCore", .product(name: "Citadel", package: "Citadel")], resources: [.copy("Fixtures")]),
    ]
)
