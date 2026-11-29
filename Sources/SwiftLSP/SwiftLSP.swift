import ArgumentParser

@main
struct SwiftLSP: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "swift-lsp",
    abstract: "Read-only Swift navigation through SourceKit-LSP.",
    version: "0.1.0-dev"
  )

  mutating func run() throws {
    throw CleanExit.helpRequest()
  }
}
