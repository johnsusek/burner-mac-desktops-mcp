// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "stagehand",
  platforms: [.macOS(.v15)],
  products: [.library(name: "StagehandShared", targets: ["StagehandShared"])],
  dependencies: [.package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", from: "0.12.1")],
  targets: [
    .target(name: "StagehandShared"),
    .executableTarget(name: "StagehandAgent", dependencies: ["StagehandShared"]),
    .executableTarget(name: "stagehand", dependencies: ["StagehandShared", .product(name: "MCP", package: "swift-sdk")]),
  ],
  swiftLanguageModes: [.v5]
)
