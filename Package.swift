// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "SwiftLSP",
  platforms: [.macOS(.v15)],
  products: [.executable(name: "swift-lsp", targets: ["SwiftLSP"])],
  dependencies: [
    .package(url: "https://github.com/apple/swift-argument-parser.git", exact: "1.8.2"),
    .package(url: "https://github.com/swiftlang/swift-tools-protocols.git", exact: "0.0.10"),
    .package(url: "https://github.com/swiftlang/swift-subprocess.git", exact: "1.0.2"),
  ],
  targets: [
    .target(name: "SwiftLSPCore"),
    .executableTarget(
      name: "SwiftLSP",
      dependencies: [
        "SwiftLSPCore",
        .product(name: "ArgumentParser", package: "swift-argument-parser"),
        .product(name: "LanguageServerProtocol", package: "swift-tools-protocols"),
        .product(name: "LanguageServerProtocolTransport", package: "swift-tools-protocols"),
        .product(name: "Subprocess", package: "swift-subprocess"),
      ]),
    .testTarget(
      name: "SwiftLSPTests", dependencies: ["SwiftLSP", "SwiftLSPCore"],
      path: "tests/SwiftLSPTests"
    ),
  ],
  swiftLanguageModes: [.v6]
)
