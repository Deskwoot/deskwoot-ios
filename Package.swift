// swift-tools-version:5.9
import PackageDescription

// The Deskwoot chat SDK: a native visitor chat client of Deskwoot's public
// widget API, with its own native messenger UI. No dependencies:
// Foundation, Security, UIKit, WebKit (only for a help article's body),
// SafariServices, PhotosUI and QuickLook.
// macOS is declared so the core, the UI's logic and their tests run with
// `swift test` on a Mac; everything UIKit sits behind `#if canImport(UIKit)`.
let package = Package(
    name: "Deskwoot",
    defaultLocalization: "en",
    platforms: [
        .iOS(.v15),
        .macOS(.v12),
    ],
    products: [
        .library(name: "Deskwoot", targets: ["Deskwoot"]),
    ],
    targets: [
        .target(
            name: "Deskwoot",
            // The messenger's texts in the widget's 10 languages (generated
            // from the web widget's dictionary) plus the SDK's own table,
            // and the privacy manifest App Store Connect reads.
            resources: [.process("Resources"), .copy("PrivacyInfo.xcprivacy")],
            swiftSettings: [
                // Thread safety is checked by the compiler, not by convention.
                .enableUpcomingFeature("StrictConcurrency"),
            ]
        ),
        .testTarget(
            name: "DeskwootTests",
            dependencies: ["Deskwoot"],
            swiftSettings: [
                .enableUpcomingFeature("StrictConcurrency"),
            ]
        ),
    ],
    swiftLanguageVersions: [.v5]
)
