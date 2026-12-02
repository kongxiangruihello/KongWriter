// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "KongWriter",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "KongWriter", targets: ["KongWriter"]),
        .executable(name: "KongWriterProbe", targets: ["KongWriterProbe"])
    ],
    dependencies: [.package(url: "https://github.com/weichsel/ZIPFoundation.git", exact: "0.9.19")],
    targets: [
        .executableTarget(name: "KongWriter", dependencies: [.product(name: "ZIPFoundation", package: "ZIPFoundation")]),
        .executableTarget(name: "KongWriterProbe")
    ]
)
