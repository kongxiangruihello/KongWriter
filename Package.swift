// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "KongWriter",
    platforms: [.macOS(.v15)],
    products: [.executable(name: "KongWriterProbe", targets: ["KongWriterProbe"])],
    targets: [.executableTarget(name: "KongWriterProbe")]
)
