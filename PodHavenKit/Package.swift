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
    // The database, its models, and its repositories. An extension links everything in a library it
    // imports, so these are apart from what the extensions share.
    .library(name: "PodHavenData", targets: ["PodHavenData"]),
    // The fakes and helpers that the package's tests share with the app's hosted ones.
    .library(name: "PodHavenKitTesting", targets: ["PodHavenKitTesting"]),
  ],
  dependencies: [
    .package(path: "../PodHavenMacros"),
    .package(url: "https://github.com/groue/GRDB.swift", from: "7.12.1"),
    .package(url: "https://github.com/hmlongco/Factory", from: "3.7.1"),
    .package(url: "https://github.com/apple/swift-log.git", from: "1.18.0"),
    .package(url: "https://github.com/pointfreeco/swift-identified-collections", branch: "main"),
    .package(url: "https://github.com/pointfreeco/swift-tagged", from: "0.10.0"),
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
      name: "PodHavenData",
      dependencies: [
        "PodHavenKit",
        .product(name: "FactoryKit", package: "Factory"),
        .product(name: "GRDB", package: "GRDB.swift"),
        .product(name: "IdentifiedCollections", package: "swift-identified-collections"),
        .product(name: "Logging", package: "swift-log"),
        .product(name: "SavedMacro", package: "PodHavenMacros"),
        .product(name: "Tagged", package: "swift-tagged"),
      ],
      swiftSettings: swiftSettings
    ),
    .target(
      name: "PodHavenKitTesting",
      dependencies: [
        "PodHavenData",
        "PodHavenKit",
        .product(name: "FactoryKit", package: "Factory"),
        .product(name: "GRDB", package: "GRDB.swift"),
        .product(name: "IdentifiedCollections", package: "swift-identified-collections"),
        .product(name: "Logging", package: "swift-log"),
        .product(name: "Tagged", package: "swift-tagged"),
      ],
      swiftSettings: swiftSettings
    ),
    .testTarget(
      name: "PodHavenKitTests",
      dependencies: [
        "PodHavenData",
        "PodHavenKit",
        "PodHavenKitTesting",
        .product(name: "FactoryKit", package: "Factory"),
        .product(name: "GRDB", package: "GRDB.swift"),
        .product(name: "IdentifiedCollections", package: "swift-identified-collections"),
        .product(name: "Logging", package: "swift-log"),
        .product(name: "Tagged", package: "swift-tagged"),
      ],
      swiftSettings: swiftSettings
    ),
  ],
  swiftLanguageModes: [.v6]
)
