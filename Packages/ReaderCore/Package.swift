// swift-tools-version: 6.0
import PackageDescription

// macOS is declared only so `swift test` runs on the host (fast loop, no simulator).
// Nothing in this package may import SwiftUI or UIKit.
let package = Package(
    name: "ReaderCore",
    defaultLocalization: "en",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "ReaderModels", targets: ["ReaderModels"]),
        .library(name: "ReaderText", targets: ["ReaderText"]),
        .library(name: "ReaderEPUB", targets: ["ReaderEPUB"]),
        .library(name: "ReaderStore", targets: ["ReaderStore"]),
        .library(name: "ReaderAudio", targets: ["ReaderAudio"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", exact: "7.12.0"),
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", exact: "0.9.20"),
    ],
    targets: [
        .target(name: "ReaderModels"),
        // Language detection, sentences, search folding, RSVP timing, pronunciation.
        .target(name: "ReaderText", dependencies: ["ReaderModels"]),
        // EPUB container, package document, XHTML → blocks + sanitized HTML.
        .target(
            name: "ReaderEPUB",
            dependencies: [
                "ReaderModels", "ReaderText", .product(name: "ZIPFoundation", package: "ZIPFoundation"),
            ]),
        .target(
            name: "ReaderStore",
            dependencies: [
                "ReaderModels", .product(name: "GRDB", package: "GRDB.swift"),
            ]),
        // Speech synthesis to files, audiobook import metadata, export. AVFoundation only.
        .target(name: "ReaderAudio", dependencies: ["ReaderModels", "ReaderText"]),
        .testTarget(name: "ReaderModelsTests", dependencies: ["ReaderModels"]),
        .testTarget(name: "ReaderTextTests", dependencies: ["ReaderText", "ReaderModels"]),
        .testTarget(name: "ReaderEPUBTests", dependencies: ["ReaderEPUB", "ReaderModels", "ReaderText"]),
        .testTarget(name: "ReaderStoreTests", dependencies: ["ReaderStore", "ReaderModels"]),
        .testTarget(
            name: "ReaderAudioTests", dependencies: ["ReaderAudio", "ReaderModels", "ReaderText"],
            exclude: ["Fixtures"]),
    ],
    swiftLanguageModes: [.v6]
)
