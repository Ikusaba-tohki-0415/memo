// swift-tools-version:6.0
import PackageDescription

let package = Package(
  name: "Memo",
  platforms: [.macOS(.v14)],
  products: [.library(name: "MemoEvents", type: .static, targets: ["MemoEvents"])],
  dependencies: [
    // The SDK without its exporters: nothing in it can reach the network.
    .package(url: "https://github.com/open-telemetry/opentelemetry-swift-core.git", exact: "2.6.1"),
  ],
  targets: [
    .target(name: "MemoEvents", dependencies: [.product(name: "OpenTelemetrySdk", package: "opentelemetry-swift-core")]),
    .target(name: "MemoCore", dependencies: ["MemoEvents"]),
    .executableTarget(name: "Memo", dependencies: ["MemoCore", "MemoEvents"]),
    .executableTarget(name: "memo-check", dependencies: ["MemoCore", "MemoEvents"]),
  ]
)
