// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ExhibitCallout",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(name: "ExhibitCallout", path: "Sources/ExhibitCallout")
    ]
)
