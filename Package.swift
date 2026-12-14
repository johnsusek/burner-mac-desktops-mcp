// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "burner",
  platforms: [.macOS(.v15)],
  products: [.library(name: "BurnerShared", targets: ["BurnerShared"])],
  dependencies: [.package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", from: "0.12.1")],
  targets: [
    .target(name: "BurnerCore"),
    .target(name: "BurnerShared", dependencies: ["BurnerCore"]),
    .executableTarget(name: "BurnerAgent", dependencies: ["BurnerCore"]),
    .executableTarget(name: "burner", dependencies: ["BurnerCore", "BurnerShared", .product(name: "MCP", package: "swift-sdk")]),
  ],
  swiftLanguageModes: [.v5]
)
