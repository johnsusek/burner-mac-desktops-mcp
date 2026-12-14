// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "burner",
  platforms: [.macOS(.v15)],
  products: [.library(name: "BurnerShared", targets: ["BurnerShared"])],
  dependencies: [.package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", from: "0.12.1")],
  targets: [
    .target(name: "BurnerShared"),
    .executableTarget(name: "BurnerAgent", dependencies: ["BurnerShared"]),
    .executableTarget(name: "burner", dependencies: ["BurnerShared", .product(name: "MCP", package: "swift-sdk")]),
  ],
  swiftLanguageModes: [.v5]
)
