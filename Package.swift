// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "ShiftIME",
    platforms: [.macOS(.v12)],
    products: [
        .executable(name: "ShiftIME", targets: ["ShiftIME"])
    ],
    targets: [
        .target(name: "ShiftIMECore"),
        .target(name: "LoginBridge"),
        .executableTarget(name: "ShiftIME", dependencies: ["ShiftIMECore", "LoginBridge"]),
        .executableTarget(
            name: "ShiftIMELiveTestHost",
            dependencies: ["ShiftIMECore"],
            path: "Tools/ShiftIMELiveTestHost"
        ),
        .testTarget(name: "ShiftIMECoreTests", dependencies: ["ShiftIMECore"])
    ],
    swiftLanguageModes: [.v6]
)
