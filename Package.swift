// swift-tools-version: 6.0
// Package.swift — builds the MailReserve backup engine (MailReserveKit) and its tests.
// The macOS app in App/ depends on this package; the CLI target arrives in Milestone 1 PR 4.

import PackageDescription

let package = Package(
    name: "MailReserve",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "MailReserveKit", targets: ["MailReserveKit"]),
        .executable(name: "mailreserve", targets: ["mailreserve"]),
    ],
    dependencies: [
        // SQLite index (works on macOS and Linux).
        .package(url: "https://github.com/groue/GRDB.swift.git", exact: "7.12.0"),
        // SHA-256 for message identity: CryptoKit on macOS, the same API on Linux.
        .package(url: "https://github.com/apple/swift-crypto.git", exact: "5.1.1"),
        // IMAP protocol (proven against Gmail and Yahoo in the M0 spike), networking and TLS.
        .package(url: "https://github.com/apple/swift-nio-imap.git", exact: "0.4.0"),
        .package(url: "https://github.com/apple/swift-nio.git", exact: "2.104.0"),
        .package(url: "https://github.com/apple/swift-nio-ssl.git", exact: "2.37.5"),
        // Command-line parsing for the `mailreserve` tool.
        .package(url: "https://github.com/apple/swift-argument-parser.git", exact: "1.8.2"),
    ],
    targets: [
        // The engine: no UI code, and it must also build on Linux (CI runs it there).
        .target(
            name: "MailReserveKit",
            dependencies: [
                .product(name: "GRDB", package: "GRDB.swift"),
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "NIOIMAP", package: "swift-nio-imap"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOSSL", package: "swift-nio-ssl"),
            ]
        ),

        // The command-line tool's commands, as a library so tests can run them.
        .target(
            name: "MailReserveCLI",
            dependencies: [
                "MailReserveKit",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),

        // The `mailreserve` executable: just starts MailReserveCLI.
        .executableTarget(
            name: "mailreserve",
            dependencies: ["MailReserveCLI", .product(name: "ArgumentParser", package: "swift-argument-parser")]
        ),

        // Shared test helpers: a fake IMAP server and temporary folders. Not part of any product.
        .target(name: "MailReserveTestSupport", dependencies: ["MailReserveKit"]),

        // Fast tests with no network access.
        .testTarget(
            name: "MailReserveKitTests",
            dependencies: [
                "MailReserveKit",
                "MailReserveTestSupport",
                .product(name: "GRDB", package: "GRDB.swift"),
                .product(name: "NIOIMAP", package: "swift-nio-imap"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOSSL", package: "swift-nio-ssl"),
            ]
        ),

        .testTarget(
            name: "MailReserveCLITests",
            dependencies: ["MailReserveCLI", "MailReserveTestSupport"]
        ),

        // Tests against a real IMAP server (GreenMail). Skipped unless
        // MAILRESERVE_IMAP_TEST_HOST is set; see scripts/test-integration.sh.
        .testTarget(
            name: "MailReserveIntegrationTests",
            dependencies: ["MailReserveKit"]
        ),
    ]
)
