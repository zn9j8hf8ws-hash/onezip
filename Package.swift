// swift-tools-version: 5.9

import PackageDescription

let package = Package(
    name: "OneZip",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "OneZip", targets: ["OneZip"]),
        .executable(name: "OneZipCoreChecks", targets: ["OneZipCoreChecks"]),
        .executable(name: "OneZipRoundChecks", targets: ["OneZipRoundChecks"])
    ],
    targets: [
        .target(
            name: "CLibdeflate",
            path: "Sources/CLibdeflate",
            publicHeadersPath: "include",
            cSettings: [
                .headerSearchPath("include")
            ]
        ),
        .target(
            name: "OneZipCore",
            dependencies: ["CLibdeflate"],
            path: "Sources/OneZipCore"
        ),
        .executableTarget(
            name: "OneZip",
            dependencies: ["OneZipCore"],
            path: "Sources/OneZip"
        ),
        .executableTarget(
            name: "OneZipCoreChecks",
            dependencies: ["OneZipCore"],
            path: "Sources/OneZipCoreChecks"
        ),
        .executableTarget(
            name: "OneZipRoundChecks",
            dependencies: ["OneZipCore"],
            path: "Sources/OneZipRoundChecks"
        )
    ]
)
