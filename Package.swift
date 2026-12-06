// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Pluginsert",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "Pluginsert",
            path: "Sources/Pluginsert",
            linkerSettings: [
                .linkedFramework("ApplicationServices"),
            ]
        )
    ]
)
