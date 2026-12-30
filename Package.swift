// swift-tools-version:6.0
import Foundation
import PackageDescription

// Every worktree shares one cache of compiled SDK modules. SwiftPM keeps one per .build, so each clean build compiled
// SwiftUI, AppKit and Foundation again: 103 to 120 s instead of 17 to 25 s (M4, 2026-12-31).
let moduleCache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("memo-swift-modules")
let sharedModules: [SwiftSetting] = [.unsafeFlags(["-module-cache-path", moduleCache.path])]

let package = Package(
  name: "Memo",
  platforms: [.macOS(.v14)],
  targets: [
    .target(name: "MemoCore", swiftSettings: sharedModules),
    .executableTarget(name: "Memo", dependencies: ["MemoCore"], swiftSettings: sharedModules),
    .executableTarget(name: "memo-check", dependencies: ["MemoCore"], swiftSettings: sharedModules),
  ]
)
