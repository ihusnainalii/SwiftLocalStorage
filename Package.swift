// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "SwiftLocalStorage",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
        .tvOS(.v17),
        .watchOS(.v10),
        .visionOS(.v1),
    ],
    products: [
        .library(name: "SwiftLocalStorage", targets: ["SwiftLocalStorage"]),
        // Optional CloudKit sync adapter (preview). Apps that don't import it never link CloudKit.
        .library(name: "SwiftLocalStorageCloudKit", targets: ["SwiftLocalStorageCloudKit"]),
    ],
    targets: [
        .target(
            name: "SwiftLocalStorage",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .target(
            name: "SwiftLocalStorageCloudKit",
            dependencies: ["SwiftLocalStorage"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "SwiftLocalStorageCloudKitTests",
            dependencies: ["SwiftLocalStorageCloudKit", "SwiftLocalStorage"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        // Not a product: `swift run -c release SwiftLocalStorageBenchmarks`.
        .executableTarget(
            name: "SwiftLocalStorageBenchmarks",
            dependencies: ["SwiftLocalStorage"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "SwiftLocalStorageTests",
            dependencies: ["SwiftLocalStorage"],
            resources: [.copy("Fixtures")],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
