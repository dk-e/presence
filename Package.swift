// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "Presence",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(
            name: "Presence",
            targets: ["Presence"]
        )
    ],
    targets: [
        // Everything that can be decided without touching the system: config
        // parsing, app filtering, beat scheduling and the wire format. Kept
        // apart so it can be tested without launching a menubar app.
        .target(
            name: "PresenceCore"
        ),
        .executableTarget(
            name: "Presence",
            dependencies: ["PresenceCore"]
        ),
        .testTarget(
            name: "PresenceCoreTests",
            dependencies: ["PresenceCore"]
        ),
    ]
)
