// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "AutoPower",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(
            name: "AutoPowerCore",
            targets: ["AutoPowerCore"]
        ),
        .executable(
            name: "AutoPower",
            targets: ["AutoPowerApp"]
        )
    ],
    targets: [
        .target(
            name: "AutoPowerCore",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("AppKit")
            ]
        ),
        .executableTarget(
            name: "AutoPowerApp",
            dependencies: ["AutoPowerCore"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("UserNotifications")
            ]
        ),
        .testTarget(
            name: "AutoPowerCoreTests",
            dependencies: ["AutoPowerCore"]
        )
    ]
)
