// swift-tools-version:6.2
// Orkestro X — native macOS connection manager (RDP / SSH / SFTP / FTP).
//
// OrkestroCore has no AppKit and builds on Linux, so its tests run on GitHub's Linux runners.
// OrkestroApp is the macOS app itself (AppKit + SwiftUI).

import PackageDescription

let package = Package(
    name: "OrkestroX",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "OrkestroX", targets: ["OrkestroApp"]),
        .executable(name: "orkestro-ssh-ftp-helper", targets: ["OrkestroNetHelper"])
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-crypto.git", "3.12.3" ..< "4.0.0"),
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", from: "1.5.0")
    ],
    targets: [
        // Argon2 reference implementation (CC0 / Apache-2.0), used for the master password.
        .target(
            name: "CArgon2",
            path: "Sources/CArgon2",
            exclude: ["LICENSE"],
            cSettings: [.define("ARGON2_NO_THREADS")]
        ),
        // libssh2 from Homebrew (macOS) or libssh2-1-dev (Linux tests).
        .systemLibrary(
            name: "CLibSSH2",
            path: "Sources/CLibSSH2",
            pkgConfig: "libssh2",
            providers: [.brew(["libssh2"]), .apt(["libssh2-1-dev"])]
        ),
        // libcurl for FTP/FTPS: the system one on macOS (always there), libcurl4-openssl-dev on Linux.
        // No pkg-config on purpose, so a Homebrew curl is never picked up on the build machine.
        .systemLibrary(
            name: "CLibCurl",
            path: "Sources/CLibCurl"
        ),
        // The macOS sandbox call for the network helper (a no-op on Linux).
        .target(
            name: "CSandbox",
            path: "Sources/CSandbox"
        ),
        .target(
            name: "OrkestroCore",
            dependencies: [
                "CArgon2",
                .product(name: "Crypto", package: "swift-crypto")
            ],
            path: "Sources/OrkestroCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // The network code: SSH and SFTP (libssh2), FTP (libcurl), and the helper's side of the
        // conversation with the app. Only the helper links it: the app itself loads neither
        // library and talks to the helper through OrkestroCore/Net.
        .target(
            name: "OrkestroNet",
            dependencies: ["OrkestroCore", "CLibSSH2", "CLibCurl", "CSandbox"],
            path: "Sources/OrkestroNet",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "OrkestroApp",
            dependencies: [
                "OrkestroCore",
                .product(name: "SwiftTerm", package: "SwiftTerm", condition: .when(platforms: [.macOS]))
            ],
            path: "Sources/OrkestroApp",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // SSH, SFTP and FTP for one tab, in a process of its own (the app starts one per tab).
        // Builds on Linux too: the tests talk to real servers through it.
        .executableTarget(
            name: "OrkestroNetHelper",
            dependencies: ["OrkestroCore", "OrkestroNet"],
            path: "Sources/OrkestroNetHelper",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "OrkestroCoreTests",
            dependencies: ["OrkestroCore", "OrkestroNet", "OrkestroNetHelper"],
            path: "Tests/OrkestroCoreTests",
            resources: [.copy("Fixtures")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
