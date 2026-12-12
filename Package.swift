// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TriMouse",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "TriMouseCore", targets: ["TriMouseCore"]),
        .executable(name: "TriMouse", targets: ["TriMouse"])
    ],
    targets: [
        .target(name: "TriMouseCore"),
        .executableTarget(name: "TriMouse", dependencies: ["TriMouseCore"]),
        // 部分 CLT 版本在并行扫描模块时会漏掉 Swift Testing 宏的搜索目录。
        .testTarget(name: "TriMouseTests", dependencies: ["TriMouseCore"], swiftSettings: [
            .unsafeFlags(["-plugin-path", "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"])
        ])
    ]
)
