// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "KongWriter",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "KongWriter", targets: ["KongWriter"]),
        .executable(name: "KongWriterProbe", targets: ["KongWriterProbe"])
    ],
    dependencies: [
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", exact: "0.9.19"),
        .package(url: "https://github.com/sparkle-project/Sparkle.git", exact: "2.10.1")
    ],
    targets: [
        .executableTarget(
            name: "KongWriter",
            dependencies: [.product(name: "ZIPFoundation", package: "ZIPFoundation"),
                           .product(name: "Sparkle", package: "Sparkle")],
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
        .executableTarget(name: "KongWriterProbe")
    ]
)
