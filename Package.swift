// swift-tools-version: 6.0
import PackageDescription

let v5: [SwiftSetting] = [.swiftLanguageMode(.v5)]

let package = Package(
    name: "Hangar",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Hangar", targets: ["Hangar"])],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", from: "1.2.0"),
    ],
    targets: [
        // Reading Hangar's saved state, search and launching. No UI.
        .target(name: "HangarCore", swiftSettings: v5),
        .executableTarget(name: "Hangar", dependencies: ["HangarCore", .product(name: "SwiftTerm", package: "SwiftTerm")],
                          swiftSettings: v5),
        .testTarget(name: "HangarCoreTests", dependencies: ["HangarCore"], swiftSettings: v5),
    ]
)
