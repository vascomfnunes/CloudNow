// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LunaLoopback",
    platforms: [.macOS(.v14), .tvOS(.v17)],
    dependencies: [
        .package(url: "https://github.com/livekit/webrtc-xcframework", exact: "144.7559.10")
    ],
    targets: [
        .executableTarget(name: "AmazonDeviceLogin"),
        .testTarget(name: "AmazonDeviceLoginTests", dependencies: ["AmazonDeviceLogin"]),
        .executableTarget(name: "LunaLoopback", dependencies: [
            .product(name: "LiveKitWebRTC", package: "webrtc-xcframework")
        ], linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path"])])
    ]
)
