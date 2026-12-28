// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Nevasca",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "Nevasca",
            path: "Sources/Nevasca"
        )
    ]
)
