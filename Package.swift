// swift-tools-version:5.9
// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)
import PackageDescription

let package = Package(
    name: "VelarCore",
    platforms: [.macOS(.v13)],
    targets: [
        .target(
            name: "CEngine",
            path: "Sources/CEngine",
            // keine -ffast-math: die Lautheitsmessung nutzt -inf als „noch kein Wert“
            cSettings: [.unsafeFlags(["-O3", "-fno-math-errno", "-ffp-contract=fast"])],
            linkerSettings: [
                .linkedFramework("CoreAudio"),
                .linkedFramework("CoreMIDI"),
                .linkedFramework("CoreFoundation"),
            ]
        ),
        .executableTarget(
            name: "VelarCore",
            dependencies: ["CEngine"],
            path: "Sources/VelarCore"
        ),
    ]
)
