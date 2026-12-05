// swift-tools-version:6.0
import PackageDescription

let package = Package(
  name: "Memo",
  platforms: [.macOS(.v14)],
  targets: [
    .target(name: "MemoCore"),
    .executableTarget(name: "Memo", dependencies: ["MemoCore"]),
    .executableTarget(name: "memo-check", dependencies: ["MemoCore"]),
  ]
)
