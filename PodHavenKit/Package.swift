// swift-tools-version: 6.4

import PackageDescription

let swiftSettings: [SwiftSetting] = [
  .defaultIsolation(nil),
  .strictMemorySafety(),
  .treatAllWarnings(as: .error),
  .enableUpcomingFeature("ExistentialAny"),
  .enableUpcomingFeature("InternalImportsByDefault"),
  .enableUpcomingFeature("MemberImportVisibility"),
  .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
  .enableUpcomingFeature("InferIsolatedConformances"),
]

let package = Package(
  name: "PodHavenKit",
  platforms: [.iOS(.v27), .macOS(.v27)],
  products: [
    .library(name: "PodHavenKit", targets: ["PodHavenKit"]),
    // The fakes and helpers that the package's tests share with the app's hosted ones.
    .library(name: "PodHavenKitTesting", targets: ["PodHavenKitTesting"]),
  ],
  dependencies: [
    .package(url: "https://github.com/hmlongco/Factory", from: "3.7.1"),
    .package(url: "https://github.com/apple/swift-log.git", from: "1.18.0"),
    .package(url: "https://github.com/pointfreeco/swift-identified-collections", branch: "main"),
  ],
  targets: [
    .target(
      name: "PodHavenKit",
      dependencies: [
        .product(name: "FactoryKit", package: "Factory"),
        .product(name: "IdentifiedCollections", package: "swift-identified-collections"),
        .product(name: "Logging", package: "swift-log"),
      ],
      swiftSettings: swiftSettings
    ),
    .target(
      name: "PodHavenKitTesting",
      dependencies: [
        "PodHavenKit",
        .product(name: "FactoryKit", package: "Factory"),
        .product(name: "Logging", package: "swift-log"),
      ],
      swiftSettings: swiftSettings
    ),
    .testTarget(
      name: "PodHavenKitTests",
      dependencies: [
        "PodHavenKit",
        "PodHavenKitTesting",
        .product(name: "FactoryKit", package: "Factory"),
        .product(name: "Logging", package: "swift-log"),
      ],
      swiftSettings: swiftSettings
    ),
  ],
  swiftLanguageModes: [.v6]
)
