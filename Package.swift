// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "stagehand",
  platforms: [.macOS(.v15)],
  targets: [
    .target(name: "StagehandShared"),
    .executableTarget(name: "StagehandAgent", dependencies: ["StagehandShared"]),
    .executableTarget(name: "stagehand", dependencies: ["StagehandShared"]),
  ],
  swiftLanguageModes: [.v5]
)
