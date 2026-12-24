// swift-tools-version: 6.4

import PackageDescription

let swiftSettings: [SwiftSetting] = [
  .defaultIsolation(nil),
  .strictMemorySafety(),
  .treatAllWarnings(as: .error),
  .enableUpcomingFeature("ExistentialAny"),
  .enableUpcomingFeature("MemberImportVisibility"),
  .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
  .enableUpcomingFeature("InferIsolatedConformances"),
]

let package = Package(
  name: "AppTelemetry",
  platforms: [.iOS(.v26), .macOS(.v26)],
  products: [
    .library(name: "AppTelemetry", targets: ["AppTelemetry"])
  ],
  dependencies: [
    // Pinned exactly, so every app ships the SDK version Project Starter tested; a Project Starter release moves it.
    .package(url: "https://github.com/getsentry/sentry-cocoa.git", exact: "9.37.0")
  ],
  targets: [
    .target(
      name: "AppTelemetry",
      dependencies: [.product(name: "Sentry", package: "sentry-cocoa")],
      resources: [.copy("PrivacyInfo.xcprivacy")],
      swiftSettings: swiftSettings
    )
  ],
  swiftLanguageModes: [.v6]
)
